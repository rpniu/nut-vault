// Command nutvault 是 NutVault 服务端入口：装配配置与依赖、启动 HTTP 服务并优雅退出。
package main

import (
	"bufio"
	"context"
	"errors"
	"flag"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"nutvault/internal/api"
	"nutvault/internal/auth"
	"nutvault/internal/config"
	"nutvault/internal/store"
)

const (
	shutdownTimeout = 10 * time.Second
	// uploadCleanupInterval 是过期上传会话的清理间隔（决策 73）。
	uploadCleanupInterval = time.Hour
)

func main() {
	if len(os.Args) > 1 && os.Args[1] == "reset-password" {
		if err := runResetPassword(os.Args[2:]); err != nil {
			log.Fatalf("重置密码失败: %v", err)
		}
		return
	}
	if err := run(); err != nil {
		log.Fatalf("启动失败: %v", err)
	}
}

func run() error {
	cfg, err := config.Load()
	if err != nil {
		return fmt.Errorf("读取配置失败: %w", err)
	}
	if err := cfg.EnsureDirs(); err != nil {
		return fmt.Errorf("初始化数据目录失败: %w", err)
	}

	st, err := store.Open(cfg.DBPath)
	if err != nil {
		return fmt.Errorf("打开元数据库失败: %w", err)
	}
	defer st.Close()

	authSvc, err := auth.NewService(st.DB(), auth.Options{Secret: cfg.JWTSecret})
	if err != nil {
		return fmt.Errorf("初始化鉴权失败: %w", err)
	}

	// 用户表为空时创建管理员，初始密码只在启动日志中出现一次（决策 13）。
	password, created, err := authSvc.EnsureAdmin(context.Background())
	if err != nil {
		return fmt.Errorf("初始化管理员账号失败: %w", err)
	}

	apiSrv := api.New(cfg, st, authSvc)

	// 启动时扫描一次元数据与磁盘的一致性，只列出差异，不做任何改动（决策 5）。
	if count, err := apiSrv.ScanConsistency(context.Background()); err != nil {
		log.Printf("启动时一致性扫描失败: %v", err)
	} else if count > 0 {
		log.Printf("一致性扫描发现 %d 处差异，请在管理页「差异校准」中处理", count)
	}

	srv := &http.Server{
		Addr:              ":" + cfg.Port,
		Handler:           apiSrv.Handler(),
		ReadHeaderTimeout: 10 * time.Second,
		// 读写超时覆盖整个请求体与响应，慢速客户端不能长期占用连接与文件句柄。
		// 取值放宽到分钟级：分片上传与大文件、压缩包流式下载在慢链路上也需要时间。
		ReadTimeout:  5 * time.Minute,
		WriteTimeout: 30 * time.Minute,
		IdleTimeout:  2 * time.Minute,
	}

	// 收到 SIGINT 或 SIGTERM 后停止接收新请求，等待在途请求处理完毕再退出。
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	// 过期上传会话在启动时清理一次，之后按固定间隔在后台清理（决策 73）。
	go func() {
		cleanup := func() {
			cleaned, err := apiSrv.CleanupExpiredUploads(context.Background())
			if err != nil {
				log.Printf("清理过期上传会话失败: %v", err)
				return
			}
			if cleaned > 0 {
				log.Printf("已清理 %d 个过期上传会话", cleaned)
			}
			if cfg.TrashAutoPurgeDays > 0 {
				purged, err := apiSrv.PurgeExpiredTrash(context.Background())
				if err != nil {
					log.Printf("自动清理过期回收站条目失败: %v", err)
					return
				}
				if purged > 0 {
					log.Printf("已自动清理 %d 个超过 %d 天的回收站条目", purged, cfg.TrashAutoPurgeDays)
				}
			}
		}

		cleanup()
		ticker := time.NewTicker(uploadCleanupInterval)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				cleanup()
			}
		}
	}()

	errCh := make(chan error, 1)
	go func() {
		log.Printf("NutVault 监听所有网卡 :%s", cfg.Port)
		log.Printf("本地打开 http://localhost:%s", cfg.Port)
		if cfg.EnvFile != "" {
			log.Printf("已加载配置文件 %s", cfg.EnvFile)
		}
		log.Printf("数据根 %s：资源 %s，运行时 %s，元数据库 %s",
			cfg.DataDir, cfg.LibraryRoot(), cfg.RuntimeRoot(), cfg.DBPath)
		if cfg.JWTSecretGenerated {
			log.Printf("未配置 NUTVAULT_JWT_SECRET，已生成随机密钥；进程重启后此前签发的 access token 全部失效")
		}
		if created {
			log.Printf("已创建管理员账号 %s，初始密码：%s", auth.AdminUsername, password)
		}
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			errCh <- err
		}
	}()

	select {
	case err := <-errCh:
		return err
	case <-ctx.Done():
		log.Println("收到退出信号，正在关闭服务")
	}

	shutdownCtx, cancel := context.WithTimeout(context.Background(), shutdownTimeout)
	defer cancel()
	return srv.Shutdown(shutdownCtx)
}

// runResetPassword 是本地应急恢复子命令：自动复用 config.Load()（含 .env）定位数据库，
// 在同一个流程内重置密码（Go 原生 $2a$ bcrypt）、解除禁用、递增 token_version、
// 吊销全部 refresh token，并清空该用户的 login_attempts 限流记录。
func runResetPassword(args []string) error {
	fs := flag.NewFlagSet("reset-password", flag.ContinueOnError)
	username := fs.String("username", auth.AdminUsername, "要重置密码的用户名")
	password := fs.String("password", "", "新密码；留空时从标准输入读取")
	keepDisabled := fs.Bool("keep-disabled", false, "保留账号禁用状态（默认重置时自动启用）")
	mustChange := fs.Bool("must-change", false, "标记下次登录必须再次修改密码")
	if err := fs.Parse(args); err != nil {
		return err
	}

	newPassword := *password
	if newPassword == "" {
		fmt.Printf("为 %s 输入新密码（8 字符 ~ 72 字节）：", *username)
		line, err := bufio.NewReader(os.Stdin).ReadString('\n')
		if err != nil && line == "" {
			return fmt.Errorf("读取新密码失败: %w", err)
		}
		newPassword = strings.TrimRight(line, "\r\n")
	}

	cfg, err := config.Load()
	if err != nil {
		return fmt.Errorf("读取配置失败: %w", err)
	}
	st, err := store.Open(cfg.DBPath)
	if err != nil {
		return fmt.Errorf("打开元数据库 %s 失败: %w", cfg.DBPath, err)
	}
	defer st.Close()

	authSvc, err := auth.NewService(st.DB(), auth.Options{Secret: cfg.JWTSecret})
	if err != nil {
		return fmt.Errorf("初始化鉴权失败: %w", err)
	}

	ctx := context.Background()
	user, err := authSvc.ResetPasswordByUsername(ctx, *username, newPassword, !*keepDisabled, *mustChange)
	if err != nil {
		return err
	}
	if err := st.ClearLoginAttemptsForUser(ctx, user.Username); err != nil {
		return fmt.Errorf("密码已更新，但清除登录限流记录失败: %w", err)
	}

	if cfg.EnvFile != "" {
		fmt.Printf("已加载配置: %s\n", cfg.EnvFile)
	}
	fmt.Printf("数据库: %s\n", cfg.DBPath)
	fmt.Printf("已重置用户: %s（id=%d，disabled=%v，must_change_password=%v，token_version=%d）\n",
		user.Username, user.ID, user.Disabled, user.MustChangePassword, user.TokenVersion)
	fmt.Println("已吊销旧 refresh token 并清除全部登录失败/延迟记录，现在可直接登录。")
	return nil
}
