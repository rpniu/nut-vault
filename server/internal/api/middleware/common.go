package middleware

import (
	"log"
	"net/http"
	"time"

	"nutvault/internal/api/httpx"
)

// CORS 响应头取值（契约「跨域」一节）。
const (
	CORSAllowOrigin   = "*"
	CORSAllowMethods  = "GET,POST,PUT,PATCH,DELETE,OPTIONS"
	CORSAllowHeaders  = "Content-Type, Authorization, Range, If-None-Match, X-Archive-Password"
	CORSExposeHeaders = "Content-Length, Content-Range, Accept-Ranges, ETag, Content-Disposition"
)

// CORS 为所有响应附加 CORS 头，OPTIONS 预检返回 204。
func CORS(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("Access-Control-Allow-Origin", CORSAllowOrigin)
		h.Set("Access-Control-Allow-Methods", CORSAllowMethods)
		h.Set("Access-Control-Allow-Headers", CORSAllowHeaders)
		h.Set("Access-Control-Expose-Headers", CORSExposeHeaders)

		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(w, r)
	})
}

// Recover 捕获处理过程中的 panic，避免进程退出。
func Recover(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if rec := recover(); rec != nil {
				log.Printf("处理 %s %s 时发生 panic: %v", r.Method, r.URL.Path, rec)
				httpx.WriteError(w, http.StatusInternalServerError, httpx.MsgInternal)
			}
		}()
		next.ServeHTTP(w, r)
	})
}

// Log 记录访问日志。读操作不写入操作日志（决策 37），此处仅为运行日志。
func Log(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		rec := &statusRecorder{ResponseWriter: w, status: http.StatusOK}
		next.ServeHTTP(rec, r)
		// 只记路径不记查询串：压缩包密码等敏感参数经查询串传递，不能落进运行日志。
		log.Printf("%s %s %d %s", r.Method, r.URL.Path, rec.status, time.Since(start).Round(time.Millisecond))
	})
}

// statusRecorder 记录响应状态码。
type statusRecorder struct {
	http.ResponseWriter
	status  int
	written bool
}

func (w *statusRecorder) WriteHeader(code int) {
	if !w.written {
		w.status = code
		w.written = true
	}
	w.ResponseWriter.WriteHeader(code)
}

func (w *statusRecorder) Write(b []byte) (int, error) {
	w.written = true
	return w.ResponseWriter.Write(b)
}

// Flush 转发底层刷新能力，供流式响应使用。
func (w *statusRecorder) Flush() {
	if f, ok := w.ResponseWriter.(http.Flusher); ok {
		f.Flush()
	}
}
