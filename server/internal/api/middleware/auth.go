package middleware

import (
	"net/http"
	"strings"

	"nutvault/internal/api/httpx"
	"nutvault/internal/auth"
)

// 未登录与权限不足的统一文案。
const (
	MsgUnauthorized = "未登录或登录已过期"
	MsgForbidden    = "需要管理员权限"
	// MsgMustChangePassword 是待改密账号访问受限接口时的文案（决策 24）。
	MsgMustChangePassword = "请先修改密码"
)

// Authenticated 校验 access token 并注入登录身份。
//
// access token 先验签名，再做实时吊销校验（T7-2）：禁用、删号、降权、改密或重置密码后
// 旧 access token 立即失效。
func Authenticated(authSvc *auth.Service, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		token := BearerToken(r)
		if token == "" {
			httpx.WriteError(w, http.StatusUnauthorized, MsgUnauthorized)
			return
		}

		claims, err := authSvc.Verify(token)
		if err != nil {
			httpx.WriteError(w, http.StatusUnauthorized, MsgUnauthorized)
			return
		}
		if err := authSvc.ValidateAccessToken(r.Context(), claims); err != nil {
			httpx.WriteError(w, http.StatusUnauthorized, MsgUnauthorized)
			return
		}

		id := Identity{
			UserID:             claims.UserID,
			Username:           claims.Username,
			Role:               claims.Role,
			MustChangePassword: claims.MustChangePassword,
		}

		// 待改密账号只能访问改密与登录态相关接口（决策 24）。标记取自 token 载荷，
		// 不查库；改密后重新登录签发的 token 不再带该标记。
		if claims.MustChangePassword && !mustChangeAllowed(r.URL.Path) {
			httpx.WriteError(w, http.StatusForbidden, MsgMustChangePassword)
			return
		}

		next.ServeHTTP(w, r.WithContext(WithIdentity(r.Context(), id)))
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

// AdminOnly 在 Authenticated 基础上要求管理员角色（决策 32）。
func AdminOnly(authSvc *auth.Service, next http.Handler) http.Handler {
	return Authenticated(authSvc, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		id, ok := IdentityFrom(r.Context())
		if !ok || !id.IsAdmin() {
			httpx.WriteError(w, http.StatusForbidden, MsgForbidden)
			return
		}
		next.ServeHTTP(w, r)
	}))
}

// BearerToken 取出 Authorization 头中的 Bearer 令牌。
func BearerToken(r *http.Request) string {
	header := r.Header.Get("Authorization")
	const prefix = "Bearer "
	if len(header) <= len(prefix) || !strings.EqualFold(header[:len(prefix)], prefix) {
		return ""
	}
	return strings.TrimSpace(header[len(prefix):])
}
