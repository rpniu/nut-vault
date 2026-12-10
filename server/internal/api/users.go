package api

import (
	"errors"
	"log"
	"net/http"
	"strconv"

	"nutvault/internal/auth"
	"nutvault/internal/model"
	"nutvault/internal/store"
)

// userDetailDTO 是用户管理的对外对象，比 /api/auth/me 多出状态与时间字段。
type userDetailDTO struct {
	ID                 int64   `json:"id"`
	Username           string  `json:"username"`
	Role               string  `json:"role"`
	Disabled           bool    `json:"disabled"`
	MustChangePassword bool    `json:"must_change_password"`
	CreatedAt          string  `json:"created_at"`
	LastLoginAt        *string `json:"last_login_at"`
}

type createUserRequest struct {
	Username string `json:"username"`
	Password string `json:"password"`
	Role     string `json:"role"`
}

type updateUserRequest struct {
	Role     *string `json:"role"`
	Disabled *bool   `json:"disabled"`
	Password *string `json:"password"`
}

func toUserDetailDTO(u *auth.User) userDetailDTO {
	dto := userDetailDTO{
		ID:                 u.ID,
		Username:           u.Username,
		Role:               u.Role,
		Disabled:           u.Disabled,
		MustChangePassword: u.MustChangePassword,
		CreatedAt:          model.FormatTime(u.CreatedAt),
	}
	if u.LastLoginAt != nil {
		formatted := model.FormatTime(*u.LastLoginAt)
		dto.LastLoginAt = &formatted
	}
	return dto
}

// handleListUsers 列出全部用户。管理员专用。
func (s *Server) handleListUsers(w http.ResponseWriter, r *http.Request) {
	users, err := s.auth.ListUsers(r.Context())
	if err != nil {
		log.Printf("列出用户失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	items := make([]userDetailDTO, len(users))
	for i, u := range users {
		items[i] = toUserDetailDTO(u)
	}
	writeJSON(w, http.StatusOK, map[string]any{"items": items})
}

// handleCreateUser 创建用户。管理员专用。
func (s *Server) handleCreateUser(w http.ResponseWriter, r *http.Request) {
	id, ok := identityFrom(r.Context())
	if !ok {
		writeError(w, http.StatusUnauthorized, msgUnauthorized)
		return
	}

	var req createUserRequest
	if err := decodeJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "请求体格式错误")
		return
	}

	user, err := s.auth.CreateUser(r.Context(), req.Username, req.Password, req.Role)
	if err != nil {
		switch {
		case errors.Is(err, auth.ErrUsernameTaken):
			s.auditError(r.Context(), id, store.ActionUserCreate, req.Username, "用户名已存在")
			writeError(w, http.StatusConflict, "用户名已存在")
		case errors.Is(err, auth.ErrInvalidInput):
			s.auditError(r.Context(), id, store.ActionUserCreate, req.Username, err.Error())
			writeError(w, http.StatusBadRequest, err.Error())
		default:
			log.Printf("创建用户失败: %v", err)
			writeError(w, http.StatusInternalServerError, msgInternal)
		}
		return
	}

	s.auditOK(r.Context(), id, store.ActionUserCreate, user.Username, "角色 "+user.Role)
	writeJSON(w, http.StatusCreated, toUserDetailDTO(user))
}

// handleUpdateUser 局部更新用户：角色、禁用状态与密码。管理员专用。
//
// 禁用用户时同步删除其全部 refresh token（决策 15）。
func (s *Server) handleUpdateUser(w http.ResponseWriter, r *http.Request) {
	id, ok := identityFrom(r.Context())
	if !ok {
		writeError(w, http.StatusUnauthorized, msgUnauthorized)
		return
	}

	userID, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil {
		writeError(w, http.StatusBadRequest, "用户 ID 必须为整数")
		return
	}

	var req updateUserRequest
	if err := decodeJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "请求体格式错误")
		return
	}
	if req.Role == nil && req.Disabled == nil && req.Password == nil {
		writeError(w, http.StatusBadRequest, "没有需要更新的字段")
		return
	}

	target, err := s.auth.GetUser(r.Context(), userID)
	if err != nil {
		if errors.Is(err, auth.ErrUserNotFound) {
			writeError(w, http.StatusNotFound, "用户不存在")
			return
		}
		log.Printf("读取用户失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	patch := auth.UserPatch{Role: req.Role, Disabled: req.Disabled, Password: req.Password}
	if err := s.auth.UpdateUser(r.Context(), userID, patch); err != nil {
		switch {
		case errors.Is(err, auth.ErrLastAdmin):
			s.auditError(r.Context(), id, store.ActionUserUpdate, target.Username, "不能使系统失去最后一个管理员")
			writeError(w, http.StatusBadRequest, "不能使系统失去最后一个管理员")
		case errors.Is(err, auth.ErrInvalidInput):
			s.auditError(r.Context(), id, store.ActionUserUpdate, target.Username, err.Error())
			writeError(w, http.StatusBadRequest, err.Error())
		case errors.Is(err, auth.ErrUserNotFound):
			writeError(w, http.StatusNotFound, "用户不存在")
		default:
			log.Printf("更新用户失败: %v", err)
			writeError(w, http.StatusInternalServerError, msgInternal)
		}
		return
	}

	s.auditOK(r.Context(), id, store.ActionUserUpdate, target.Username, describeUserPatch(req))
	writeNoContent(w)
}

// handleDeleteUser 删除用户。管理员专用。
func (s *Server) handleDeleteUser(w http.ResponseWriter, r *http.Request) {
	id, ok := identityFrom(r.Context())
	if !ok {
		writeError(w, http.StatusUnauthorized, msgUnauthorized)
		return
	}

	userID, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil {
		writeError(w, http.StatusBadRequest, "用户 ID 必须为整数")
		return
	}

	target, err := s.auth.GetUser(r.Context(), userID)
	if err != nil {
		if errors.Is(err, auth.ErrUserNotFound) {
			writeError(w, http.StatusNotFound, "用户不存在")
			return
		}
		log.Printf("读取用户失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	if err := s.auth.DeleteUser(r.Context(), userID); err != nil {
		switch {
		case errors.Is(err, auth.ErrLastAdmin):
			s.auditError(r.Context(), id, store.ActionUserDelete, target.Username, "不能删除最后一个管理员")
			writeError(w, http.StatusBadRequest, "不能删除最后一个管理员")
		case errors.Is(err, auth.ErrUserNotFound):
			writeError(w, http.StatusNotFound, "用户不存在")
		default:
			log.Printf("删除用户失败: %v", err)
			writeError(w, http.StatusInternalServerError, msgInternal)
		}
		return
	}

	s.auditOK(r.Context(), id, store.ActionUserDelete, target.Username, "")
	writeNoContent(w)
}

// describeUserPatch 把更新内容整理为操作日志的补充说明。
func describeUserPatch(req updateUserRequest) string {
	parts := []string{}
	if req.Role != nil {
		parts = append(parts, "角色 "+*req.Role)
	}
	if req.Disabled != nil {
		if *req.Disabled {
			parts = append(parts, "禁用")
		} else {
			parts = append(parts, "启用")
		}
	}
	if req.Password != nil {
		parts = append(parts, "重置密码")
	}
	out := ""
	for i, p := range parts {
		if i > 0 {
			out += "，"
		}
		out += p
	}
	return out
}
