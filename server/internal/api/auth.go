package api

import (
	"errors"
	"log"
	"net/http"

	"nutvault/internal/auth"
	"nutvault/internal/store"
)

// userDTO 是对外的用户对象。
type userDTO struct {
	ID       int64  `json:"id"`
	Username string `json:"username"`
	Role     string `json:"role"`
	// MustChangePassword 为 true 时客户端应引导用户改密（决策 24）。
	MustChangePassword bool `json:"must_change_password"`
}

// tokenResponse 是登录与续期的响应体。
type tokenResponse struct {
	AccessToken  string  `json:"access_token"`
	RefreshToken string  `json:"refresh_token"`
	ExpiresIn    int64   `json:"expires_in"`
	User         userDTO `json:"user"`
}

type loginRequest struct {
	Username string `json:"username"`
	Password string `json:"password"`
}

type refreshRequest struct {
	RefreshToken string `json:"refresh_token"`
}

type logoutRequest struct {
	RefreshToken string `json:"refresh_token"`
}

type changePasswordRequest struct {
	OldPassword string `json:"old_password"`
	NewPassword string `json:"new_password"`
}

func toUserDTO(u *auth.User) userDTO {
	return userDTO{
		ID:                 u.ID,
		Username:           u.Username,
		Role:               u.Role,
		MustChangePassword: u.MustChangePassword,
	}
}

// handleLogin 校验用户名与密码并签发凭证。
func (s *Server) handleLogin(w http.ResponseWriter, r *http.Request) {
	var req loginRequest
	if err := decodeJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "请求体格式错误")
		return
	}
	if req.Username == "" || req.Password == "" {
		writeError(w, http.StatusBadRequest, "用户名与密码不能为空")
		return
	}

	// 登录失败时没有身份，日志中的操作人记为提交的用户名。
	attempt := identity{Username: req.Username}

	attemptKey := loginAttemptKey(req.Username, r)

	// 串行化同一 key 的登录尝试，避免并发请求同时绕过渐进式延迟并打满 bcrypt。
	unlock, err := s.loginLimiter.lockKey(r.Context(), attemptKey)
	if err != nil {
		return
	}
	defer unlock()

	// 按连续失败次数施加渐进式延迟，不硬性禁用账号，暂不启用人机验证。
	if delay := s.loginLimiter.waitDuration(attemptKey); delay > 0 {
		if err := s.loginLimiter.wait(r.Context(), delay); err != nil {
			return
		}
	}

	tokens, user, err := s.auth.Login(r.Context(), req.Username, req.Password)
	if err != nil {
		if errors.Is(err, auth.ErrInvalidCredentials) {
			s.loginLimiter.failWithContext(r.Context(), attemptKey)
			s.auditError(r.Context(), attempt, store.ActionAuthLogin, req.Username, "用户名或密码错误")
			writeError(w, http.StatusUnauthorized, "用户名或密码错误")
			return
		}
		s.auditError(r.Context(), attempt, store.ActionAuthLogin, req.Username, msgInternal)
		log.Printf("登录失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	s.loginLimiter.reset(attemptKey)
	s.auditOK(r.Context(), identity{UserID: user.ID, Username: user.Username, Role: user.Role},
		store.ActionAuthLogin, user.Username, "")

	writeJSON(w, http.StatusOK, tokenResponse{
		AccessToken:  tokens.AccessToken,
		RefreshToken: tokens.RefreshToken,
		ExpiresIn:    tokens.ExpiresIn,
		User:         toUserDTO(user),
	})
}

// handleRefresh 用 refresh token 换新的 access token。
func (s *Server) handleRefresh(w http.ResponseWriter, r *http.Request) {
	var req refreshRequest
	if err := decodeJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "请求体格式错误")
		return
	}
	if req.RefreshToken == "" {
		writeError(w, http.StatusBadRequest, "缺少 refresh_token")
		return
	}

	tokens, user, err := s.auth.Refresh(r.Context(), req.RefreshToken)
	if err != nil {
		if errors.Is(err, auth.ErrRefreshInvalid) {
			writeError(w, http.StatusUnauthorized, "登录已过期，请重新登录")
			return
		}
		log.Printf("续期失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	writeJSON(w, http.StatusOK, tokenResponse{
		AccessToken:  tokens.AccessToken,
		RefreshToken: tokens.RefreshToken,
		ExpiresIn:    tokens.ExpiresIn,
		User:         toUserDTO(user),
	})
}

// handleLogout 删除 refresh token。
//
// 请求体带 refresh_token 时只删除该条，否则删除当前用户的全部 token。
func (s *Server) handleLogout(w http.ResponseWriter, r *http.Request) {
	id, ok := identityFrom(r.Context())
	if !ok {
		writeError(w, http.StatusUnauthorized, msgUnauthorized)
		return
	}

	// 请求体可选：带 refresh_token 时只删除该条（仅限当前用户名下），否则删除全部。
	// 不能用 ContentLength 判断有无请求体：chunked 编码下它是 -1，会把带令牌的请求
	// 误判为无请求体，退化成吊销全部令牌。
	var req logoutRequest
	hasBody, err := decodeOptionalJSON(r, &req)
	if err != nil {
		writeError(w, http.StatusBadRequest, "请求体格式错误")
		return
	}

	if hasBody && req.RefreshToken != "" {
		err = s.auth.RevokeRefresh(r.Context(), req.RefreshToken, id.UserID)
	} else {
		err = s.auth.RevokeAllRefresh(r.Context(), id.UserID)
	}
	if err != nil {
		log.Printf("退出登录失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	writeNoContent(w)
}

// handleMe 返回当前登录用户。
func (s *Server) handleMe(w http.ResponseWriter, r *http.Request) {
	id, ok := identityFrom(r.Context())
	if !ok {
		writeError(w, http.StatusUnauthorized, msgUnauthorized)
		return
	}
	writeJSON(w, http.StatusOK, userDTO{
		ID:                 id.UserID,
		Username:           id.Username,
		Role:               id.Role,
		MustChangePassword: id.MustChangePassword,
	})
}

// handleChangePassword 修改当前用户自己的密码（决策 16，普通用户也可调用）。
func (s *Server) handleChangePassword(w http.ResponseWriter, r *http.Request) {
	id, ok := identityFrom(r.Context())
	if !ok {
		writeError(w, http.StatusUnauthorized, msgUnauthorized)
		return
	}

	var req changePasswordRequest
	if err := decodeJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "请求体格式错误")
		return
	}
	if req.OldPassword == "" || req.NewPassword == "" {
		writeError(w, http.StatusBadRequest, "旧密码与新密码不能为空")
		return
	}

	err := s.auth.ChangePassword(r.Context(), id.UserID, req.OldPassword, req.NewPassword)
	switch {
	case err == nil:
		writeNoContent(w)
	case errors.Is(err, auth.ErrOldPasswordMismatch):
		writeError(w, http.StatusBadRequest, "旧密码错误")
	case errors.Is(err, auth.ErrInvalidInput):
		writeError(w, http.StatusBadRequest, err.Error())
	case errors.Is(err, auth.ErrUserNotFound):
		writeError(w, http.StatusUnauthorized, msgUnauthorized)
	default:
		log.Printf("修改密码失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
	}
}
