package api

import (
	"context"
	"net/http"

	"nutvault/internal/api/httpx"
	"nutvault/internal/api/middleware"
)

// 以下别名与转发函数保持 package api 内现有处理器与测试兼容；
// 实际实现已迁移至 internal/api/middleware 与 internal/api/httpx。
const (
	msgUnauthorized       = middleware.MsgUnauthorized
	msgForbidden          = middleware.MsgForbidden
	msgInternal           = httpx.MsgInternal
	msgMustChangePassword = middleware.MsgMustChangePassword
)

type identity = middleware.Identity

func identityFrom(ctx context.Context) (identity, bool) {
	return middleware.IdentityFrom(ctx)
}

func withIdentity(ctx context.Context, id identity) context.Context {
	return middleware.WithIdentity(ctx, id)
}

func cors(next http.Handler) http.Handler {
	return middleware.CORS(next)
}

func recoverMiddleware(next http.Handler) http.Handler {
	return middleware.Recover(next)
}

func logMiddleware(next http.Handler) http.Handler {
	return middleware.Log(next)
}

func (s *Server) authenticated(next http.Handler) http.Handler {
	return middleware.Authenticated(s.auth, next)
}

func (s *Server) adminOnly(next http.Handler) http.Handler {
	return middleware.AdminOnly(s.auth, next)
}

func bearerToken(r *http.Request) string {
	return middleware.BearerToken(r)
}
