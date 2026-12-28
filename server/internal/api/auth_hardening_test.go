package api

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"
	"unicode/utf8"

	"nutvault/internal/auth"
	"nutvault/internal/store"
)

// requestChunked 发送 chunked 编码的请求：httptest 不会为被包装的 reader 推断
// ContentLength，值因此是 -1，与真实客户端的流式上传一致。
func requestChunked(t *testing.T, srv *Server, method, path string, body any, token string) *httptest.ResponseRecorder {
	t.Helper()

	raw, err := json.Marshal(body)
	if err != nil {
		t.Fatalf("序列化请求体失败: %v", err)
	}
	req := httptest.NewRequest(method, path, struct{ io.Reader }{bytes.NewReader(raw)})
	req.Header.Set("Content-Type", "application/json")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}

	rec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec, req)
	return rec
}

// TestLoginRateLimit 连续失败后施加渐进式延迟，不会硬性禁用；输入正确密码仍可登录并清零。
func TestLoginRateLimit(t *testing.T) {
	srv, au, clock := newTestServer(t)
	srv.loginLimiter.now = clock.Now
	var waited []time.Duration
	srv.loginLimiter.waitFn = func(_ context.Context, d time.Duration) error {
		waited = append(waited, d)
		return nil
	}
	if _, err := au.CreateUser(t.Context(), "alice", "secret123", auth.RoleUser); err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}

	login := func(password string) *httptest.ResponseRecorder {
		return request(t, srv, http.MethodPost, "/api/auth/login",
			map[string]string{"username": "alice", "password": password}, "")
	}

	for i := 1; i <= 5; i++ {
		if rec := login("wrongpass"); rec.Code != http.StatusUnauthorized {
			t.Fatalf("第 %d 次失败登录状态码 = %d, 期望 401", i, rec.Code)
		}
	}

	// 前 2 次失败无延迟，第 3/4 次后分别触发 1s/2s 延迟，第 5 次后触发 4s 延迟。
	wantWaited := []time.Duration{1 * time.Second, 2 * time.Second}
	if len(waited) != len(wantWaited) {
		t.Fatalf("等待次数 = %d, 期望 %d (waited=%v)", len(waited), len(wantWaited), waited)
	}
	for i, w := range wantWaited {
		if waited[i] != w {
			t.Errorf("第 %d 次等待时长 = %v, 期望 %v", i+1, waited[i], w)
		}
	}

	// 即使连续失败多次，输入正确密码仍可正常登录（不被 429 禁用）。
	if rec := login("secret123"); rec.Code != http.StatusOK {
		t.Fatalf("多次失败后用正确密码登录状态码 = %d, 期望 200, 响应: %s", rec.Code, rec.Body.String())
	}
	if waited[len(waited)-1] != 4*time.Second {
		t.Errorf("第 5 次失败后的等待时长 = %v, 期望 4s", waited[len(waited)-1])
	}
	// 登录成功后计数清零：紧接着的尝试无需等待。
	waited = nil
	if rec := login("wrongpass"); rec.Code != http.StatusUnauthorized {
		t.Fatalf("清零后登录状态码 = %d, 期望 401", rec.Code)
	}
	if len(waited) != 0 {
		t.Errorf("登录成功清零后不应产生延迟，实际 = %v", waited)
	}
}

// TestLoginSuccessResetsFailures 登录成功后失败计数清零，不会因零星失败触发延迟。
func TestLoginSuccessResetsFailures(t *testing.T) {
	srv, au, clock := newTestServer(t)
	srv.loginLimiter.now = clock.Now
	var waited []time.Duration
	srv.loginLimiter.waitFn = func(_ context.Context, d time.Duration) error {
		waited = append(waited, d)
		return nil
	}
	if _, err := au.CreateUser(t.Context(), "alice", "secret123", auth.RoleUser); err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}

	login := func(password string) *httptest.ResponseRecorder {
		return request(t, srv, http.MethodPost, "/api/auth/login",
			map[string]string{"username": "alice", "password": password}, "")
	}

	for i := 0; i < loginDelayThreshold; i++ {
		if rec := login("wrongpass"); rec.Code != http.StatusUnauthorized {
			t.Fatalf("失败登录状态码 = %d, 期望 401", rec.Code)
		}
	}
	if rec := login("secret123"); rec.Code != http.StatusOK {
		t.Fatalf("成功登录状态码 = %d, 期望 200", rec.Code)
	}
	// 计数已清零：再错 2 次仍无延迟。
	for i := 0; i < loginDelayThreshold; i++ {
		if rec := login("wrongpass"); rec.Code != http.StatusUnauthorized {
			t.Fatalf("成功后第 %d 次失败登录状态码 = %d, 期望 401", i+1, rec.Code)
		}
	}
	if len(waited) != 0 {
		t.Errorf("零星失败清零后不应触发延迟，实际 = %v", waited)
	}
}

// TestLoginRateLimitAppliesToUnknownUser 不存在的用户名同样触发渐进式延迟，
// 否则可以用是否延迟探测账号是否存在。
func TestLoginRateLimitAppliesToUnknownUser(t *testing.T) {
	srv, _, clock := newTestServer(t)
	srv.loginLimiter.now = clock.Now
	var waited []time.Duration
	srv.loginLimiter.waitFn = func(_ context.Context, d time.Duration) error {
		waited = append(waited, d)
		return nil
	}

	for i := 0; i < loginDelayThreshold+2; i++ {
		rec := request(t, srv, http.MethodPost, "/api/auth/login",
			map[string]string{"username": "ghost", "password": "x"}, "")
		if rec.Code != http.StatusUnauthorized {
			t.Fatalf("第 %d 次失败登录状态码 = %d, 期望 401", i+1, rec.Code)
		}
	}
	if len(waited) != 1 || waited[0] != time.Second {
		t.Errorf("不存在的用户应同样触发渐进式延迟 [1s]，实际 = %v", waited)
	}
}

// TestLogoutCannotRevokeOtherUsersToken 登出只能吊销自己名下的令牌。
func TestLogoutCannotRevokeOtherUsersToken(t *testing.T) {
	srv, au, _ := newTestServer(t)
	aliceAccess, _ := loginAs(t, srv, au, "alice", "secret123", auth.RoleUser)
	_, bobRefresh := loginAs(t, srv, au, "bob", "secret123", auth.RoleUser)

	rec := request(t, srv, http.MethodPost, "/api/auth/logout",
		map[string]string{"refresh_token": bobRefresh}, aliceAccess)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("登出状态码 = %d, 期望 204, 响应: %s", rec.Code, rec.Body.String())
	}

	renew := request(t, srv, http.MethodPost, "/api/auth/refresh",
		map[string]string{"refresh_token": bobRefresh}, "")
	if renew.Code != http.StatusOK {
		t.Errorf("他人令牌被吊销：续期状态码 = %d, 期望 200", renew.Code)
	}
}

// loginRefresh 通过登录接口再签发一条 refresh token，用于验证同账号多会话。
func loginRefresh(t *testing.T, srv *Server, username, password string) string {
	t.Helper()

	rec := request(t, srv, http.MethodPost, "/api/auth/login",
		map[string]string{"username": username, "password": password}, "")
	if rec.Code != http.StatusOK {
		t.Fatalf("登录状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}
	token, _ := decodeBody(t, rec)["refresh_token"].(string)
	if token == "" {
		t.Fatal("登录响应缺少 refresh_token")
	}
	return token
}

// TestLogoutChunkedBodyRevokesOnlyGivenToken chunked 请求体必须被解析：
// 修复前 ContentLength 为 -1 会把带令牌的请求当成无请求体，退化成吊销全部令牌。
func TestLogoutChunkedBodyRevokesOnlyGivenToken(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, first := loginAs(t, srv, au, "alice", "secret123", auth.RoleUser)
	second := loginRefresh(t, srv, "alice", "secret123")

	rec := requestChunked(t, srv, http.MethodPost, "/api/auth/logout",
		map[string]string{"refresh_token": first}, access)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("登出状态码 = %d, 期望 204, 响应: %s", rec.Code, rec.Body.String())
	}

	if renew := request(t, srv, http.MethodPost, "/api/auth/refresh",
		map[string]string{"refresh_token": first}, ""); renew.Code != http.StatusUnauthorized {
		t.Errorf("指定的令牌未吊销：续期状态码 = %d, 期望 401", renew.Code)
	}
	if renew := request(t, srv, http.MethodPost, "/api/auth/refresh",
		map[string]string{"refresh_token": second}, ""); renew.Code != http.StatusOK {
		t.Errorf("同账号的另一条令牌被误吊销：续期状态码 = %d, 期望 200", renew.Code)
	}
}

// TestChangePasswordRevokesRefreshTokens 改密后旧 refresh token 不能再续期。
func TestChangePasswordRevokesRefreshTokens(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, refresh := loginAs(t, srv, au, "alice", "secret123", auth.RoleUser)

	rec := request(t, srv, http.MethodPatch, "/api/auth/password",
		map[string]string{"old_password": "secret123", "new_password": "newpass123"}, access)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("改密状态码 = %d, 期望 204, 响应: %s", rec.Code, rec.Body.String())
	}

	renew := request(t, srv, http.MethodPost, "/api/auth/refresh",
		map[string]string{"refresh_token": refresh}, "")
	if renew.Code != http.StatusUnauthorized {
		t.Errorf("改密后旧令牌仍可续期：状态码 = %d, 期望 401", renew.Code)
	}
}

// TestPasswordRules 创建用户与改密都拒绝过短与超过 72 字节的密码。
func TestPasswordRules(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin := loginViaHTTP(t, srv, au, "root", "adminpass", auth.RoleAdmin)

	rejected := []struct {
		name     string
		username string
		password string
	}{
		{"过短", "short", "short12"},
		{"超长", "long", strings.Repeat("a", 73)},
	}
	for _, tc := range rejected {
		rec := request(t, srv, http.MethodPost, "/api/users",
			map[string]string{"username": tc.username, "password": tc.password, "role": auth.RoleUser}, admin)
		if rec.Code != http.StatusBadRequest {
			t.Errorf("%s密码状态码 = %d, 期望 400, 响应: %s", tc.name, rec.Code, rec.Body.String())
		}
	}

	accepted := []struct {
		name     string
		username string
		password string
	}{
		{"恰好 8 字符", "min", "12345678"},
		{"恰好 72 字节", "max", strings.Repeat("a", 72)},
	}
	for _, tc := range accepted {
		rec := request(t, srv, http.MethodPost, "/api/users",
			map[string]string{"username": tc.username, "password": tc.password, "role": auth.RoleUser}, admin)
		if rec.Code != http.StatusCreated {
			t.Errorf("%s密码状态码 = %d, 期望 201, 响应: %s", tc.name, rec.Code, rec.Body.String())
		}
	}

	// 改密同样受约束。
	access, _ := loginAs(t, srv, au, "alice", "secret123", auth.RoleUser)
	rec := request(t, srv, http.MethodPatch, "/api/auth/password",
		map[string]string{"old_password": "secret123", "new_password": "short12"}, access)
	if rec.Code != http.StatusBadRequest {
		t.Errorf("改密用短密码状态码 = %d, 期望 400", rec.Code)
	}
}

// TestAuditTruncatesLongFields 未认证的登录失败会把超长用户名写入操作日志，
// 各字段必须按字符截断，否则单条日志可达请求体上限。
func TestAuditTruncatesLongFields(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin := loginViaHTTP(t, srv, au, "root", "adminpass", auth.RoleAdmin)

	long := strings.Repeat("名", 1000)
	rec := request(t, srv, http.MethodPost, "/api/auth/login",
		map[string]string{"username": long, "password": "x"}, "")
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("登录状态码 = %d, 期望 401", rec.Code)
	}

	logs := auditItems(t, srv, admin, "action="+url.QueryEscape(store.ActionAuthLogin))
	if len(logs) == 0 {
		t.Fatal("缺少登录失败日志")
	}
	entry := logs[0]
	for _, field := range []string{"username", "target"} {
		value, _ := entry[field].(string)
		if got := utf8.RuneCountInString(value); got != 256 {
			t.Errorf("%s 长度 = %d, 期望 256", field, got)
		}
	}
}
