package api

import (
	"net/http"
	"net/url"
	"testing"

	"nutvault/internal/store"
)

// userItems 查询用户列表。
func userItems(t *testing.T, srv *Server, token string) []map[string]any {
	t.Helper()
	rec := request(t, srv, http.MethodGet, "/api/users", nil, token)
	if rec.Code != http.StatusOK {
		t.Fatalf("列出用户状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}
	return itemsOf(t, decodeBody(t, rec))
}

// findUser 按用户名查找用户。
func findUser(items []map[string]any, username string) map[string]any {
	for _, item := range items {
		if item["username"] == username {
			return item
		}
	}
	return nil
}

func TestListUsers(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin := loginViaHTTP(t, srv, au, "root", "adminpass", "admin")
	loginViaHTTP(t, srv, au, "alice", "secret123", "user")

	items := userItems(t, srv, admin)
	if len(items) != 2 {
		t.Fatalf("用户数 = %d, 期望 2", len(items))
	}

	alice := findUser(items, "alice")
	if alice == nil {
		t.Fatal("缺少 alice")
	}
	if alice["role"] != "user" || alice["disabled"] != false {
		t.Errorf("alice = %v", alice)
	}
	if _, ok := alice["created_at"].(string); !ok {
		t.Errorf("created_at = %v", alice["created_at"])
	}
	// 登录过的用户有最近登录时间。
	if _, ok := alice["last_login_at"].(string); !ok {
		t.Errorf("last_login_at = %v", alice["last_login_at"])
	}
	// 用户对象不应包含密码哈希。
	if _, ok := alice["password_hash"]; ok {
		t.Error("用户对象不应包含密码哈希")
	}
}

func TestCreateUser(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin := loginViaHTTP(t, srv, au, "root", "adminpass", "admin")

	rec := request(t, srv, http.MethodPost, "/api/users", map[string]string{
		"username": "bob", "password": "secret123", "role": "user",
	}, admin)
	if rec.Code != http.StatusCreated {
		t.Fatalf("状态码 = %d, 期望 201, 响应: %s", rec.Code, rec.Body.String())
	}
	body := decodeBody(t, rec)
	if body["username"] != "bob" || body["role"] != "user" || body["disabled"] != false {
		t.Errorf("响应 = %s", rec.Body.String())
	}

	// 新用户可登录。
	login := request(t, srv, http.MethodPost, "/api/auth/login",
		map[string]string{"username": "bob", "password": "secret123"}, "")
	if login.Code != http.StatusOK {
		t.Errorf("新用户登录状态码 = %d", login.Code)
	}

	// 用户名已存在。
	dup := request(t, srv, http.MethodPost, "/api/users", map[string]string{
		"username": "bob", "password": "otherpass", "role": "user",
	}, admin)
	if dup.Code != http.StatusConflict {
		t.Errorf("重复用户名状态码 = %d, 期望 409", dup.Code)
	}
	if got := decodeBody(t, dup)["error"]; got != "用户名已存在" {
		t.Errorf("错误文案 = %v", got)
	}

	// 参数非法。
	invalid := []map[string]string{
		{"username": "", "password": "x", "role": "user"},
		{"username": "carol", "password": "", "role": "user"},
		{"username": "carol", "password": "x", "role": "superuser"},
	}
	for _, body := range invalid {
		if rec := request(t, srv, http.MethodPost, "/api/users", body, admin); rec.Code != http.StatusBadRequest {
			t.Errorf("请求 %v 状态码 = %d, 期望 400", body, rec.Code)
		}
	}

	// 创建动作留痕。
	logs := auditItems(t, srv, admin, "action="+url.QueryEscape(store.ActionUserCreate))
	if findAudit(logs, store.ActionUserCreate, "bob") == nil {
		t.Errorf("缺少创建用户日志: %v", logs)
	}
}

func TestUpdateUser(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin := loginViaHTTP(t, srv, au, "root", "adminpass", "admin")
	aliceToken := loginViaHTTP(t, srv, au, "alice", "secret123", "user")

	alice := findUser(userItems(t, srv, admin), "alice")
	if alice == nil {
		t.Fatal("缺少 alice")
	}
	aliceID := int64(alice["id"].(float64))

	// 提升角色。
	role := "admin"
	if rec := request(t, srv, http.MethodPatch, "/api/users/"+formatInt(aliceID),
		map[string]any{"role": role}, admin); rec.Code != http.StatusNoContent {
		t.Fatalf("提升角色状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}
	if got := findUser(userItems(t, srv, admin), "alice")["role"]; got != "admin" {
		t.Errorf("角色 = %v", got)
	}

	// 重置密码。
	if rec := request(t, srv, http.MethodPatch, "/api/users/"+formatInt(aliceID),
		map[string]any{"password": "newpass123"}, admin); rec.Code != http.StatusNoContent {
		t.Fatalf("重置密码状态码 = %d", rec.Code)
	}
	login := request(t, srv, http.MethodPost, "/api/auth/login",
		map[string]string{"username": "alice", "password": "newpass123"}, "")
	if login.Code != http.StatusOK {
		t.Errorf("新密码登录状态码 = %d", login.Code)
	}

	// 禁用后 refresh token 立即失效。
	refresh := decodeBody(t, login)["refresh_token"].(string)
	if rec := request(t, srv, http.MethodPatch, "/api/users/"+formatInt(aliceID),
		map[string]any{"disabled": true}, admin); rec.Code != http.StatusNoContent {
		t.Fatalf("禁用状态码 = %d", rec.Code)
	}
	if got := findUser(userItems(t, srv, admin), "alice")["disabled"]; got != true {
		t.Errorf("disabled = %v", got)
	}
	renew := request(t, srv, http.MethodPost, "/api/auth/refresh",
		map[string]string{"refresh_token": refresh}, "")
	if renew.Code != http.StatusUnauthorized {
		t.Errorf("禁用后续期状态码 = %d, 期望 401", renew.Code)
	}
	// 被禁用的用户不能登录。
	if rec := request(t, srv, http.MethodPost, "/api/auth/login",
		map[string]string{"username": "alice", "password": "newpass123"}, ""); rec.Code != http.StatusUnauthorized {
		t.Errorf("禁用后登录状态码 = %d, 期望 401", rec.Code)
	}
	// 启用 token_version 实时吊销后，禁用用户会让原 access token 立即失效。
	if rec := request(t, srv, http.MethodGet, "/api/auth/me", nil, aliceToken); rec.Code != http.StatusUnauthorized {
		t.Errorf("禁用后 access token 状态码 = %d, 期望 401（实时吊销）", rec.Code)
	}

	// 参数非法与用户不存在。
	if rec := request(t, srv, http.MethodPatch, "/api/users/"+formatInt(aliceID),
		map[string]any{}, admin); rec.Code != http.StatusBadRequest {
		t.Errorf("空更新状态码 = %d, 期望 400", rec.Code)
	}
	if rec := request(t, srv, http.MethodPatch, "/api/users/"+formatInt(aliceID),
		map[string]any{"role": "root"}, admin); rec.Code != http.StatusBadRequest {
		t.Errorf("非法角色状态码 = %d, 期望 400", rec.Code)
	}
	if rec := request(t, srv, http.MethodPatch, "/api/users/9999",
		map[string]any{"role": "user"}, admin); rec.Code != http.StatusNotFound {
		t.Errorf("用户不存在状态码 = %d, 期望 404", rec.Code)
	}
	if rec := request(t, srv, http.MethodPatch, "/api/users/abc",
		map[string]any{"role": "user"}, admin); rec.Code != http.StatusBadRequest {
		t.Errorf("非法 ID 状态码 = %d, 期望 400", rec.Code)
	}
}

func TestDeleteUser(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin := loginViaHTTP(t, srv, au, "root", "adminpass", "admin")
	loginViaHTTP(t, srv, au, "alice", "secret123", "user")

	alice := findUser(userItems(t, srv, admin), "alice")
	aliceID := int64(alice["id"].(float64))

	if rec := request(t, srv, http.MethodDelete, "/api/users/"+formatInt(aliceID), nil, admin); rec.Code != http.StatusNoContent {
		t.Fatalf("状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}
	if findUser(userItems(t, srv, admin), "alice") != nil {
		t.Error("用户未被删除")
	}
	if rec := request(t, srv, http.MethodDelete, "/api/users/"+formatInt(aliceID), nil, admin); rec.Code != http.StatusNotFound {
		t.Errorf("重复删除状态码 = %d, 期望 404", rec.Code)
	}
}

func TestLastAdminProtection(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin := loginViaHTTP(t, srv, au, "root", "adminpass", "admin")

	root := findUser(userItems(t, srv, admin), "root")
	rootID := int64(root["id"].(float64))

	// 唯一管理员不能被删除、禁用或降级。
	if rec := request(t, srv, http.MethodDelete, "/api/users/"+formatInt(rootID), nil, admin); rec.Code != http.StatusBadRequest {
		t.Errorf("删除唯一管理员状态码 = %d, 期望 400", rec.Code)
	}
	if got := decodeBody(t, request(t, srv, http.MethodDelete, "/api/users/"+formatInt(rootID), nil, admin))["error"]; got != "不能删除最后一个管理员" {
		t.Errorf("错误文案 = %v", got)
	}
	if rec := request(t, srv, http.MethodPatch, "/api/users/"+formatInt(rootID),
		map[string]any{"disabled": true}, admin); rec.Code != http.StatusBadRequest {
		t.Errorf("禁用唯一管理员状态码 = %d, 期望 400", rec.Code)
	}
	if rec := request(t, srv, http.MethodPatch, "/api/users/"+formatInt(rootID),
		map[string]any{"role": "user"}, admin); rec.Code != http.StatusBadRequest {
		t.Errorf("降级唯一管理员状态码 = %d, 期望 400", rec.Code)
	}

	// 有第二个管理员后即可删除。
	second := request(t, srv, http.MethodPost, "/api/users", map[string]string{
		"username": "admin2", "password": "pass2pass", "role": "admin",
	}, admin)
	if second.Code != http.StatusCreated {
		t.Fatalf("创建第二个管理员状态码 = %d", second.Code)
	}
	if rec := request(t, srv, http.MethodDelete, "/api/users/"+formatInt(rootID), nil, admin); rec.Code != http.StatusNoContent {
		t.Errorf("删除管理员状态码 = %d, 期望 204", rec.Code)
	}
}

func TestUserManagementPermissions(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, user := adminAndUser(t, srv, au)

	alice := findUser(userItems(t, srv, admin), "alice")
	aliceID := int64(alice["id"].(float64))

	requests := []struct {
		method string
		path   string
		body   any
	}{
		{http.MethodGet, "/api/users", nil},
		{http.MethodPost, "/api/users", map[string]string{"username": "x", "password": "y", "role": "user"}},
		{http.MethodPatch, "/api/users/" + formatInt(aliceID), map[string]any{"role": "admin"}},
		{http.MethodDelete, "/api/users/" + formatInt(aliceID), nil},
	}
	for _, req := range requests {
		if rec := request(t, srv, req.method, req.path, req.body, user); rec.Code != http.StatusForbidden {
			t.Errorf("普通用户 %s %s 状态码 = %d, 期望 403", req.method, req.path, rec.Code)
		}
		if rec := request(t, srv, req.method, req.path, req.body, ""); rec.Code != http.StatusUnauthorized {
			t.Errorf("未登录 %s %s 状态码 = %d, 期望 401", req.method, req.path, rec.Code)
		}
	}

	// 越权请求不改动状态。
	if findUser(userItems(t, srv, admin), "alice") == nil {
		t.Error("用户被越权删除")
	}
	if findUser(userItems(t, srv, admin), "x") != nil {
		t.Error("用户被越权创建")
	}
}
