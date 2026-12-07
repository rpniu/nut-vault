// Command nutvault 是 NutVault 服务端入口：装配配置、启动 HTTP 服务并优雅退出。
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"nutvault/internal/config"
)

// version 是服务端版本号，客户端据此判断主版本是否兼容（决策 48）。
// 构建时可通过 -ldflags "-X main.version=x.y.z" 覆盖。
var version = "0.1.0"

const shutdownTimeout = 10 * time.Second

// healthResponse 是 GET /api/health 的响应体，字段与 docs/API.md 一致。
type healthResponse struct {
	Status         string `json:"status"`
	Version        string `json:"version"`
	ResourceCount  int    `json:"resource_count"`
	PendingCount   int    `json:"pending_count"`
	MaxUploadBytes int64  `json:"max_upload_bytes"`
	ChunkSize      int64  `json:"chunk_size"`
}

func main() {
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

	mux := http.NewServeMux()
	mux.HandleFunc("GET /api/health", func(w http.ResponseWriter, r *http.Request) {
		handleHealth(w, r, cfg)
	})

	srv := &http.Server{
		Addr:              ":" + cfg.Port,
		Handler:           mux,
		ReadHeaderTimeout: 10 * time.Second,
	}

	// 收到 SIGINT 或 SIGTERM 后停止接收新请求，等待在途请求处理完毕再退出。
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	errCh := make(chan error, 1)
	go func() {
		log.Printf("NutVault %s 监听 http://localhost%s", version, srv.Addr)
		if cfg.EnvFile != "" {
			log.Printf("已加载配置文件 %s", cfg.EnvFile)
		}
		log.Printf("数据目录 %s，元数据库 %s", cfg.DataDir, cfg.DBPath)
		if cfg.JWTSecretGenerated {
			log.Printf("未配置 NUTVAULT_JWT_SECRET，已生成随机密钥；进程重启后此前签发的 access token 全部失效")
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

// handleHealth 响应健康检查。资源与待审核数量在存储层接入后由实际数据填充。
func handleHealth(w http.ResponseWriter, _ *http.Request, cfg *config.Config) {
	writeJSON(w, http.StatusOK, healthResponse{
		Status:         "ok",
		Version:        version,
		MaxUploadBytes: cfg.MaxUploadBytes,
		ChunkSize:      config.ChunkSize,
	})
}

func writeJSON(w http.ResponseWriter, code int, body any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(code)
	if err := json.NewEncoder(w).Encode(body); err != nil {
		log.Printf("写入响应失败: %v", err)
	}
}
