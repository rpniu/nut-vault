// Command nutvault 是 NutVault 服务端入口：装配配置、启动 HTTP 服务并优雅退出。
package main

import (
	"context"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"
)

// version 是服务端版本号，客户端据此判断主版本是否兼容（决策 48）。
// 构建时可通过 -ldflags "-X main.version=x.y.z" 覆盖。
var version = "0.1.0"

const (
	defaultPort     = "8080"
	maxUploadBytes  = 2 << 30 // 单文件上传上限 2 GB（决策 43）
	chunkSize       = 5 << 20 // 分片大小 5 MB（决策 73）
	shutdownTimeout = 10 * time.Second
)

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
	mux := http.NewServeMux()
	mux.HandleFunc("GET /api/health", handleHealth)

	srv := &http.Server{
		Addr:              ":" + port(),
		Handler:           mux,
		ReadHeaderTimeout: 10 * time.Second,
	}

	// 收到 SIGINT 或 SIGTERM 后停止接收新请求，等待在途请求处理完毕再退出。
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	errCh := make(chan error, 1)
	go func() {
		log.Printf("NutVault %s 监听 http://localhost%s", version, srv.Addr)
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

// port 返回监听端口，未配置 PORT 时使用默认值。
func port() string {
	if p := os.Getenv("PORT"); p != "" {
		return p
	}
	return defaultPort
}

// handleHealth 响应健康检查。资源与待审核数量在存储层接入后由实际数据填充。
func handleHealth(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, healthResponse{
		Status:         "ok",
		Version:        version,
		MaxUploadBytes: maxUploadBytes,
		ChunkSize:      chunkSize,
	})
}

func writeJSON(w http.ResponseWriter, code int, body any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(code)
	if err := json.NewEncoder(w).Encode(body); err != nil {
		log.Printf("写入响应失败: %v", err)
	}
}
