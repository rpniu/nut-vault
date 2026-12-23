package api

import (
	"context"
	"log"
	"net/http"
	"strings"
	"time"

	"nutvault/internal/auth"
)

// CORS 响应头取值（契约「跨域」一节）。
const (
	corsAllowOrigin   = "*"
	corsAllowMethods  = "GET,POST,PUT,PATCH,DELETE,OPTIONS"
	corsAllowHeaders  = "Content-Type, Authorization, Range, If-None-Match, X-Archive-Password"
	corsExposeHeaders = "Content-Length, Content-Range, Accept-Ranges, ETag, Content-Disposition"
)

// 未登录与权限不足的统一文案。
const (
	msgUnauthorized = "未登录或登录已过期"
	msgForbidden    = "需要管理员权限"
	msgInternal     = "服务器内部错误"
	// msgMustChangePassword 是待改密账号访问受限接口时的文案（决策 24）。
	msgMustChangePassword = "请先修改密码"
)

// identity 是当前请求的登录身份。
type identity struct {
	UserID   int64
	Username string
	Role     string
	// MustChangePassword 取自 token 载荷，供 /api/auth/me 返回（决策 24）。
	MustChangePassword bool
}

// IsAdmin 返回当前身份是否为管理员。
func (i identity) IsAdmin() bool {
	return i.Role == auth.RoleAdmin
}

type contextKey int

const identityKey contextKey = iota

// identityFrom 从请求上下文取出登录身份。
func identityFrom(ctx context.Context) (identity, bool) {
	id, ok := ctx.Value(identityKey).(identity)
	return id, ok
}

// withIdentity 把登录身份写入上下文。
func withIdentity(ctx context.Context, id identity) context.Context {
	return context.WithValue(ctx, identityKey, id)
}

// cors 为所有响应附加 CORS 头，OPTIONS 预检返回 204。
func cors(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("Access-Control-Allow-Origin", corsAllowOrigin)
		h.Set("Access-Control-Allow-Methods", corsAllowMethods)
		h.Set("Access-Control-Allow-Headers", corsAllowHeaders)
		h.Set("Access-Control-Expose-Headers", corsExposeHeaders)

		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(w, r)
	})
}

// recoverMiddleware 捕获处理过程中的 panic，避免进程退出。
func recoverMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if rec := recover(); rec != nil {
				log.Printf("处理 %s %s 时发生 panic: %v", r.Method, r.URL.Path, rec)
				writeError(w, http.StatusInternalServerError, msgInternal)
			}
		}()
		next.ServeHTTP(w, r)
	})
}

// logMiddleware 记录访问日志。读操作不写入操作日志（决策 37），此处仅为运行日志。
func logMiddleware(next http.Handler) http.Handler {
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

// authenticated 校验 access token 并注入登录身份。
//
// access token 只验签名、不查库（决策 15），因此账号被禁用后其 access token
// 在过期前（最长 15 分钟）仍有效；refresh token 已被同步删除，续期即失效。
func (s *Server) authenticated(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		token := bearerToken(r)
		if token == "" {
			writeError(w, http.StatusUnauthorized, msgUnauthorized)
			return
		}

		claims, err := s.auth.Verify(token)
		if err != nil {
			writeError(w, http.StatusUnauthorized, msgUnauthorized)
			return
		}
		// 实时吊销校验（T7-2）：禁用、删号、降权、改密或重置密码后旧 access token 立即失效。
		if err := s.auth.ValidateAccessToken(r.Context(), claims); err != nil {
			writeError(w, http.StatusUnauthorized, msgUnauthorized)
			return
		}

		id := identity{
			UserID:             claims.UserID,
			Username:           claims.Username,
			Role:               claims.Role,
			MustChangePassword: claims.MustChangePassword,
		}

		// 待改密账号只能访问改密与登录态相关接口（决策 24）。标记取自 token 载荷，
		// 不查库；改密后重新登录签发的 token 不再带该标记。
		if claims.MustChangePassword && !mustChangeAllowed(r.URL.Path) {
			writeError(w, http.StatusForbidden, msgMustChangePassword)
			return
		}

		next.ServeHTTP(w, r.WithContext(withIdentity(r.Context(), id)))
	})
}

// mustChangeAllowed 判断待改密账号是否可访问该路径（决策 24）。
//
// 放行续期接口是为了避免 access token 过期后无法换新而被卡死；放行 me 与
// logout 让前端能识别待改密状态并允许退出。
func mustChangeAllowed(path string) bool {
	switch path {
	case "/api/auth/me", "/api/auth/password", "/api/auth/refresh", "/api/auth/logout":
		return true
	}
	return false
}

// adminOnly 在 authenticated 基础上要求管理员角色（决策 32）。
func (s *Server) adminOnly(next http.Handler) http.Handler {
	return s.authenticated(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		id, ok := identityFrom(r.Context())
		if !ok || !id.IsAdmin() {
			writeError(w, http.StatusForbidden, msgForbidden)
			return
		}
		next.ServeHTTP(w, r)
	}))
}

// bearerToken 取出 Authorization 头中的 Bearer 令牌。
func bearerToken(r *http.Request) string {
	header := r.Header.Get("Authorization")
	const prefix = "Bearer "
	if len(header) <= len(prefix) || !strings.EqualFold(header[:len(prefix)], prefix) {
		return ""
	}
	return strings.TrimSpace(header[len(prefix):])
}
