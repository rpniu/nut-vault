// Package middleware 提供 HTTP 传输层通用中间件（CORS、异常恢复、访问日志、鉴权）。
package middleware

import (
	"context"

	"nutvault/internal/auth"
)

// Identity 是当前请求的登录身份。
type Identity struct {
	UserID   int64
	Username string
	Role     string
	// MustChangePassword 取自 token 载荷，供 /api/auth/me 返回（决策 24）。
	MustChangePassword bool
}

// IsAdmin 返回当前身份是否为管理员。
func (i Identity) IsAdmin() bool {
	return i.Role == auth.RoleAdmin
}

type contextKey int

const identityKey contextKey = iota

// IdentityFrom 从请求上下文取出登录身份。
func IdentityFrom(ctx context.Context) (Identity, bool) {
	id, ok := ctx.Value(identityKey).(Identity)
	return id, ok
}

// WithIdentity 把登录身份写入上下文。
func WithIdentity(ctx context.Context, id Identity) context.Context {
	return context.WithValue(ctx, identityKey, id)
}
