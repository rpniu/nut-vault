package api

import (
	"net/http"
	"testing"

	"nutvault/internal/auth"
)

// loginPending 创建用户并登录，返回仍带待改密标记的 access token（决策 24）。
func loginPending(t *testing.T, srv *Server, au *auth.Service, username, password, role string) string {
	t.Helper()
	if _, err := au.CreateUser(t.Context(), username, password, role); err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	tokens, _, err := au.Login(t.Context(), username, password)
	if err != nil {
		t.Fatalf("登录失败: %v", err)
	}
	return tokens.AccessToken
}

// TestMustChangePasswordBlocksBusinessAPIs 验证待改密账号访问业务接口被拦截（决策 24）。
func TestMustChangePasswordBlocksBusinessAPIs(t *testing.T) {
	srv, au, _ := newTestServer(t)
	token := loginPending(t, srv, au, "alice", "secret123", auth.RoleUser)

	blocked := []struct {
		method string
		path   string
	}{
		{http.MethodGet, "/api/resources"},
		{http.MethodGet, "/api/stats"},
		{http.MethodGet, "/api/audit"},
		{http.MethodGet, "/api/users"},
		{http.MethodGet, "/api/pending"},
		{http.MethodGet, "/api/trash"},
	}
	for _, tc := range blocked {
		rec := request(t, srv, tc.method, tc.path, nil, token)
		if rec.Code != http.StatusForbidden {
			t.Errorf("%s %s 状态码 = %d, 期望 403", tc.method, tc.path, rec.Code)
		}
	}
}

// TestMustChangePasswordAllowsAuthAPIs 验证待改密账号仍可访问登录态与改密接口（决策 24）。
//
// 放行续期是为了避免 access token 过期后无法换新而被卡死。
func TestMustChangePasswordAllowsAuthAPIs(t *testing.T) {
	srv, au, _ := newTestServer(t)
	token := loginPending(t, srv, au, "alice", "secret123", auth.RoleUser)

	rec := request(t, srv, http.MethodGet, "/api/auth/me", nil, token)
	if rec.Code != http.StatusOK {
		t.Fatalf("GET /api/auth/me 状态码 = %d, 期望 200, 响应: %s", rec.Code, rec.Body.String())
	}
	user, ok := decodeBody(t, rec)["must_change_password"].(bool)
	if !ok || !user {
		t.Errorf("/api/auth/me 应返回 must_change_password = true, 响应: %s", rec.Body.String())
	}

	// 改密接口本身必须放行，否则无法解除限制。
	rec = request(t, srv, http.MethodPatch, "/api/auth/password",
		map[string]string{"old_password": "secret123", "new_password": "newpass123"}, token)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("PATCH /api/auth/password 状态码 = %d, 期望 204, 响应: %s", rec.Code, rec.Body.String())
	}
}

// TestMustChangePasswordClearedAfterChange 验证改密后重新登录即解除限制（决策 24）。
func TestMustChangePasswordClearedAfterChange(t *testing.T) {
	srv, au, _ := newTestServer(t)
	created, err := au.CreateUser(t.Context(), "alice", "secret123", auth.RoleUser)
	if err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}

	pendingToken, _, err := au.Login(t.Context(), "alice", "secret123")
	if err != nil {
		t.Fatalf("登录失败: %v", err)
	}
	if rec := request(t, srv, http.MethodGet, "/api/resources", nil, pendingToken.AccessToken); rec.Code != http.StatusForbidden {
		t.Fatalf("改密前访问业务接口状态码 = %d, 期望 403", rec.Code)
	}

	if err := au.ChangePassword(t.Context(), created.ID, "secret123", "newpass123"); err != nil {
		t.Fatalf("改密失败: %v", err)
	}
	afterToken, _, err := au.Login(t.Context(), "alice", "newpass123")
	if err != nil {
		t.Fatalf("改密后登录失败: %v", err)
	}

	rec := request(t, srv, http.MethodGet, "/api/resources", nil, afterToken.AccessToken)
	if rec.Code != http.StatusOK {
		t.Errorf("改密后访问业务接口状态码 = %d, 期望 200, 响应: %s", rec.Code, rec.Body.String())
	}

	// 改密后 me 不应再带标记。
	rec = request(t, srv, http.MethodGet, "/api/auth/me", nil, afterToken.AccessToken)
	if rec.Code != http.StatusOK {
		t.Fatalf("改密后 /api/auth/me 状态码 = %d", rec.Code)
	}
	if must, ok := decodeBody(t, rec)["must_change_password"].(bool); !ok || must {
		t.Errorf("改密后 must_change_password 应为 false, 响应: %s", rec.Body.String())
	}
}

// TestLoginResponseCarriesMustChange 验证登录响应带标记，供前端引导改密（决策 24）。
func TestLoginResponseCarriesMustChange(t *testing.T) {
	srv, au, _ := newTestServer(t)
	if _, err := au.CreateUser(t.Context(), "alice", "secret123", auth.RoleUser); err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}

	rec := request(t, srv, http.MethodPost, "/api/auth/login",
		map[string]string{"username": "alice", "password": "secret123"}, "")
	if rec.Code != http.StatusOK {
		t.Fatalf("登录状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}
	user, ok := decodeBody(t, rec)["user"].(map[string]any)
	if !ok {
		t.Fatalf("登录响应缺少 user: %s", rec.Body.String())
	}
	if must, ok := user["must_change_password"].(bool); !ok || !must {
		t.Errorf("登录响应 user.must_change_password 应为 true, 实际: %v", user["must_change_password"])
	}
}

// TestAdminResetPasswordRequiresChange 验证管理员重置他人密码后该用户须改密（决策 24）。
func TestAdminResetPasswordRequiresChange(t *testing.T) {
	srv, au, _ := newTestServer(t)
	adminToken, _ := loginAs(t, srv, au, "root", "adminpass", auth.RoleAdmin)

	// 管理员创建用户。
	rec := request(t, srv, http.MethodPost, "/api/users",
		map[string]string{"username": "bob", "password": "bobpass123", "role": auth.RoleUser}, adminToken)
	if rec.Code != http.StatusCreated {
		t.Fatalf("创建用户状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}
	body := decodeBody(t, rec)
	if must, ok := body["must_change_password"].(bool); !ok || !must {
		t.Errorf("新建用户响应 must_change_password 应为 true, 响应: %s", rec.Body.String())
	}

	bobID := int64(body["id"].(float64))

	// bob 完成首次改密后不再受限。
	if err := au.ChangePassword(t.Context(), bobID, "bobpass123", "bobnewpass"); err != nil {
		t.Fatalf("bob 首次改密失败: %v", err)
	}
	bobTokens, _, err := au.Login(t.Context(), "bob", "bobnewpass")
	if err != nil {
		t.Fatalf("bob 登录失败: %v", err)
	}
	if rec := request(t, srv, http.MethodGet, "/api/resources", nil, bobTokens.AccessToken); rec.Code != http.StatusOK {
		t.Fatalf("bob 改密后访问业务接口状态码 = %d, 期望 200", rec.Code)
	}

	// 管理员重置 bob 的密码，bob 须再次改密。
	rec = request(t, srv, http.MethodPatch, "/api/users/"+formatInt(bobID),
		map[string]string{"password": "resetpass"}, adminToken)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("重置密码状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}

	resetTokens, _, err := au.Login(t.Context(), "bob", "resetpass")
	if err != nil {
		t.Fatalf("bob 用重置密码登录失败: %v", err)
	}
	if rec := request(t, srv, http.MethodGet, "/api/resources", nil, resetTokens.AccessToken); rec.Code != http.StatusForbidden {
		t.Errorf("重置密码后访问业务接口状态码 = %d, 期望 403", rec.Code)
	}
}
