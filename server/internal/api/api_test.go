package api

import (
	"bytes"
	"encoding/json"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"golang.org/x/crypto/bcrypt"

	"nutvault/internal/api/middleware"
	"nutvault/internal/auth"
	"nutvault/internal/config"
	"nutvault/internal/store"
)

// TestMain 丢弃测试期间的运行日志，避免淹没测试结果。
// 设置 NUTVAULT_TEST_LOG=1 时保留日志，便于排查失败用例。
func TestMain(m *testing.M) {
	if os.Getenv("NUTVAULT_TEST_LOG") == "" {
		log.SetOutput(io.Discard)
	}
	os.Exit(m.Run())
}

// fakeClock 是可推进的测试时钟。
type fakeClock struct {
	mu  sync.Mutex
	now time.Time
}

func newFakeClock() *fakeClock {
	return &fakeClock{now: time.Date(2026, 12, 6, 10, 0, 0, 0, time.UTC)}
}

func (c *fakeClock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.now
}

func (c *fakeClock) Advance(d time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.now = c.now.Add(d)
}

const testVersion = "0.1.0"

// newTestServer 创建使用内存库与测试时钟的接口层实例。
func newTestServer(t *testing.T) (*Server, *auth.Service, *fakeClock) {
	t.Helper()

	st, err := store.OpenMemory("api-" + strings.ReplaceAll(t.Name(), "/", "-"))
	if err != nil {
		t.Fatalf("打开内存库失败: %v", err)
	}
	t.Cleanup(func() { st.Close() })

	clock := newFakeClock()
	au, err := auth.NewService(st.DB(), auth.Options{
		Secret:     "test-secret",
		BcryptCost: bcrypt.MinCost,
		Now:        clock.Now,
	})
	if err != nil {
		t.Fatalf("创建鉴权服务失败: %v", err)
	}

	cfg := &config.Config{
		Port:           "8080",
		DataDir:        t.TempDir(),
		MaxUploadBytes: 2 << 30,
		TrashWarnBytes: int64(config.DefaultTrashWarnMB) << 20,
		JWTSecret:      "test-secret",
	}
	return New(cfg, st, au, testVersion), au, clock
}

// request 构造并执行一次请求。
func request(t *testing.T, srv *Server, method, path string, body any, token string) *httptest.ResponseRecorder {
	t.Helper()

	var reader *bytes.Reader
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			t.Fatalf("序列化请求体失败: %v", err)
		}
		reader = bytes.NewReader(raw)
	} else {
		reader = bytes.NewReader(nil)
	}

	req := httptest.NewRequest(method, path, reader)
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}

	rec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec, req)
	return rec
}

// decodeBody 解析响应体为 map。
func decodeBody(t *testing.T, rec *httptest.ResponseRecorder) map[string]any {
	t.Helper()
	var out map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatalf("解析响应体失败: %v, 内容: %s", err, rec.Body.String())
	}
	return out
}

// loginAs 创建用户并登录，返回 access token 与 refresh token。
//
// 新建账号默认待改密（决策 24），这里先改一次密码模拟用户完成首次改密，
// 否则拿到的 token 会被中间件拦截，访问业务接口一律 403。
func loginAs(t *testing.T, srv *Server, au *auth.Service, username, password, role string) (string, string) {
	t.Helper()
	created, err := au.CreateUser(t.Context(), username, password, role)
	if err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	if err := au.ChangePassword(t.Context(), created.ID, password, password); err != nil {
		t.Fatalf("清除待改密标记失败: %v", err)
	}
	tokens, _, err := au.Login(t.Context(), username, password)
	if err != nil {
		t.Fatalf("登录失败: %v", err)
	}
	return tokens.AccessToken, tokens.RefreshToken
}

func TestHealth(t *testing.T) {
	srv, _, _ := newTestServer(t)

	rec := request(t, srv, http.MethodGet, "/api/health", nil, "")
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200", rec.Code)
	}
	if ct := rec.Header().Get("Content-Type"); ct != "application/json; charset=utf-8" {
		t.Errorf("Content-Type = %q", ct)
	}

	body := decodeBody(t, rec)
	if body["status"] != "ok" {
		t.Errorf("响应体 = %v", body)
	}
	if _, exists := body["version"]; exists {
		t.Errorf("不应返回 version 字段, 实际响应体 = %v", body)
	}
	if body["resource_count"] != float64(0) || body["pending_count"] != float64(0) {
		t.Errorf("计数 = %v / %v, 期望 0", body["resource_count"], body["pending_count"])
	}
	if body["max_upload_bytes"] != float64(2<<30) || body["chunk_size"] != float64(5<<20) {
		t.Errorf("上限与分片 = %v / %v", body["max_upload_bytes"], body["chunk_size"])
	}
}

func TestCORSHeaders(t *testing.T) {
	srv, _, _ := newTestServer(t)

	rec := request(t, srv, http.MethodGet, "/api/health", nil, "")
	want := map[string]string{
		"Access-Control-Allow-Origin":   middleware.CORSAllowOrigin,
		"Access-Control-Allow-Methods":  middleware.CORSAllowMethods,
		"Access-Control-Allow-Headers":  middleware.CORSAllowHeaders,
		"Access-Control-Expose-Headers": middleware.CORSExposeHeaders,
	}
	for header, value := range want {
		if got := rec.Header().Get(header); got != value {
			t.Errorf("%s = %q, 期望 %q", header, got, value)
		}
	}

	preflight := request(t, srv, http.MethodOptions, "/api/resources", nil, "")
	if preflight.Code != http.StatusNoContent {
		t.Errorf("预检状态码 = %d, 期望 204", preflight.Code)
	}
	if got := preflight.Header().Get("Access-Control-Allow-Origin"); got != middleware.CORSAllowOrigin {
		t.Errorf("预检响应缺少 CORS 头: %q", got)
	}
}

func TestLoginEndpoint(t *testing.T) {
	srv, au, _ := newTestServer(t)

	if _, err := au.CreateUser(t.Context(), "alice", "secret123", auth.RoleUser); err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}

	rec := request(t, srv, http.MethodPost, "/api/auth/login",
		map[string]string{"username": "alice", "password": "secret123"}, "")
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200, 响应: %s", rec.Code, rec.Body.String())
	}

	body := decodeBody(t, rec)
	if body["access_token"] == "" || body["refresh_token"] == "" {
		t.Errorf("响应缺少 token: %v", body)
	}
	if body["expires_in"] != float64(int64(auth.DefaultAccessTTL/time.Second)) {
		t.Errorf("expires_in = %v", body["expires_in"])
	}
	user, ok := body["user"].(map[string]any)
	if !ok || user["username"] != "alice" || user["role"] != auth.RoleUser {
		t.Errorf("user = %v", body["user"])
	}

	wrong := request(t, srv, http.MethodPost, "/api/auth/login",
		map[string]string{"username": "alice", "password": "wrong"}, "")
	if wrong.Code != http.StatusUnauthorized {
		t.Errorf("密码错误状态码 = %d, 期望 401", wrong.Code)
	}
	if got := decodeBody(t, wrong)["error"]; got != "用户名或密码错误" {
		t.Errorf("错误文案 = %v", got)
	}

	missing := request(t, srv, http.MethodPost, "/api/auth/login",
		map[string]string{"username": "alice"}, "")
	if missing.Code != http.StatusBadRequest {
		t.Errorf("缺少字段状态码 = %d, 期望 400", missing.Code)
	}

	req := httptest.NewRequest(http.MethodPost, "/api/auth/login", strings.NewReader("{invalid"))
	rec = httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec, req)
	if rec.Code != http.StatusBadRequest {
		t.Errorf("非法 JSON 状态码 = %d, 期望 400", rec.Code)
	}
}

func TestMeEndpoint(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", auth.RoleUser)

	rec := request(t, srv, http.MethodGet, "/api/auth/me", nil, access)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200", rec.Code)
	}
	body := decodeBody(t, rec)
	if body["username"] != "alice" || body["role"] != auth.RoleUser {
		t.Errorf("响应体 = %v", body)
	}
	if _, ok := body["id"]; !ok {
		t.Errorf("响应缺少 id: %v", body)
	}
}

func TestUnauthorized(t *testing.T) {
	srv, au, clock := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", auth.RoleUser)

	cases := []struct {
		name  string
		token string
	}{
		{"无 token", ""},
		{"无效 token", "not-a-token"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			rec := request(t, srv, http.MethodGet, "/api/auth/me", nil, tc.token)
			if rec.Code != http.StatusUnauthorized {
				t.Errorf("状态码 = %d, 期望 401", rec.Code)
			}
			if got := decodeBody(t, rec)["error"]; got != msgUnauthorized {
				t.Errorf("错误文案 = %v, 期望 %q", got, msgUnauthorized)
			}
		})
	}

	// 缺少 Bearer 前缀时视为未登录。
	rawReq := httptest.NewRequest(http.MethodGet, "/api/auth/me", nil)
	rawReq.Header.Set("Authorization", access)
	rawRec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rawRec, rawReq)
	if rawRec.Code != http.StatusUnauthorized {
		t.Errorf("缺少 Bearer 前缀状态码 = %d, 期望 401", rawRec.Code)
	}

	// access token 过期后返回 401。
	clock.Advance(auth.DefaultAccessTTL + time.Second)
	rec := request(t, srv, http.MethodGet, "/api/auth/me", nil, access)
	if rec.Code != http.StatusUnauthorized {
		t.Errorf("过期 token 状态码 = %d, 期望 401", rec.Code)
	}
}

func TestRefreshEndpoint(t *testing.T) {
	srv, au, clock := newTestServer(t)
	_, refresh := loginAs(t, srv, au, "alice", "secret123", auth.RoleUser)

	clock.Advance(time.Minute)
	rec := request(t, srv, http.MethodPost, "/api/auth/refresh",
		map[string]string{"refresh_token": refresh}, "")
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200, 响应: %s", rec.Code, rec.Body.String())
	}
	body := decodeBody(t, rec)
	if body["access_token"] == "" || body["refresh_token"] != refresh {
		t.Errorf("响应体 = %v", body)
	}

	invalid := request(t, srv, http.MethodPost, "/api/auth/refresh",
		map[string]string{"refresh_token": "deadbeef"}, "")
	if invalid.Code != http.StatusUnauthorized {
		t.Errorf("无效 token 状态码 = %d, 期望 401", invalid.Code)
	}

	missing := request(t, srv, http.MethodPost, "/api/auth/refresh", map[string]string{}, "")
	if missing.Code != http.StatusBadRequest {
		t.Errorf("缺少字段状态码 = %d, 期望 400", missing.Code)
	}
}

func TestLogoutEndpoint(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, refresh := loginAs(t, srv, au, "alice", "secret123", auth.RoleUser)

	rec := request(t, srv, http.MethodPost, "/api/auth/logout",
		map[string]string{"refresh_token": refresh}, access)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("状态码 = %d, 期望 204", rec.Code)
	}

	after := request(t, srv, http.MethodPost, "/api/auth/refresh",
		map[string]string{"refresh_token": refresh}, "")
	if after.Code != http.StatusUnauthorized {
		t.Errorf("退出后续期状态码 = %d, 期望 401", after.Code)
	}

	// 未登录不能退出。
	if rec := request(t, srv, http.MethodPost, "/api/auth/logout", nil, ""); rec.Code != http.StatusUnauthorized {
		t.Errorf("未登录退出状态码 = %d, 期望 401", rec.Code)
	}
}

func TestLogoutWithoutBodyRevokesAll(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, first := loginAs(t, srv, au, "alice", "secret123", auth.RoleUser)

	tokens, _, err := au.Login(t.Context(), "alice", "secret123")
	if err != nil {
		t.Fatalf("再次登录失败: %v", err)
	}

	rec := request(t, srv, http.MethodPost, "/api/auth/logout", nil, access)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("状态码 = %d, 期望 204", rec.Code)
	}

	for _, token := range []string{first, tokens.RefreshToken} {
		after := request(t, srv, http.MethodPost, "/api/auth/refresh",
			map[string]string{"refresh_token": token}, "")
		if after.Code != http.StatusUnauthorized {
			t.Errorf("退出后续期状态码 = %d, 期望 401", after.Code)
		}
	}
}

func TestChangePasswordEndpoint(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", auth.RoleUser)

	wrong := request(t, srv, http.MethodPatch, "/api/auth/password",
		map[string]string{"old_password": "wrong", "new_password": "newpass123"}, access)
	if wrong.Code != http.StatusBadRequest {
		t.Errorf("旧密码错误状态码 = %d, 期望 400", wrong.Code)
	}
	if got := decodeBody(t, wrong)["error"]; got != "旧密码错误" {
		t.Errorf("错误文案 = %v", got)
	}

	missing := request(t, srv, http.MethodPatch, "/api/auth/password",
		map[string]string{"old_password": "secret123"}, access)
	if missing.Code != http.StatusBadRequest {
		t.Errorf("缺少字段状态码 = %d, 期望 400", missing.Code)
	}

	ok := request(t, srv, http.MethodPatch, "/api/auth/password",
		map[string]string{"old_password": "secret123", "new_password": "newpass123"}, access)
	if ok.Code != http.StatusNoContent {
		t.Fatalf("状态码 = %d, 期望 204", ok.Code)
	}

	login := request(t, srv, http.MethodPost, "/api/auth/login",
		map[string]string{"username": "alice", "password": "newpass123"}, "")
	if login.Code != http.StatusOK {
		t.Errorf("新密码登录状态码 = %d, 期望 200", login.Code)
	}
}

func TestAdminOnlyMiddleware(t *testing.T) {
	srv, au, _ := newTestServer(t)
	// 临时注册一个仅管理员可用的接口。
	srv.mux.Handle("DELETE /api/test/admin", srv.adminOnly(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		writeNoContent(w)
	})))

	userAccess, _ := loginAs(t, srv, au, "alice", "secret123", auth.RoleUser)
	adminAccess, _ := loginAs(t, srv, au, "root", "adminpass", auth.RoleAdmin)

	if rec := request(t, srv, http.MethodDelete, "/api/test/admin", nil, userAccess); rec.Code != http.StatusForbidden {
		t.Errorf("普通用户状态码 = %d, 期望 403", rec.Code)
	} else if got := decodeBody(t, rec)["error"]; got != msgForbidden {
		t.Errorf("错误文案 = %v, 期望 %q", got, msgForbidden)
	}

	if rec := request(t, srv, http.MethodDelete, "/api/test/admin", nil, adminAccess); rec.Code != http.StatusNoContent {
		t.Errorf("管理员状态码 = %d, 期望 204", rec.Code)
	}

	if rec := request(t, srv, http.MethodDelete, "/api/test/admin", nil, ""); rec.Code != http.StatusUnauthorized {
		t.Errorf("无 token 状态码 = %d, 期望 401", rec.Code)
	}
	if rec := request(t, srv, http.MethodDelete, "/api/test/admin", nil, "bad-token"); rec.Code != http.StatusUnauthorized {
		t.Errorf("无效 token 状态码 = %d, 期望 401", rec.Code)
	}
}

func TestRecoverMiddleware(t *testing.T) {
	srv, _, _ := newTestServer(t)
	srv.mux.HandleFunc("GET /api/test/panic", func(http.ResponseWriter, *http.Request) {
		panic("boom")
	})

	rec := request(t, srv, http.MethodGet, "/api/test/panic", nil, "")
	if rec.Code != http.StatusInternalServerError {
		t.Fatalf("状态码 = %d, 期望 500", rec.Code)
	}
	if got := decodeBody(t, rec)["error"]; got != msgInternal {
		t.Errorf("错误文案 = %v, 期望 %q", got, msgInternal)
	}
}

func TestUnknownRoute(t *testing.T) {
	srv, _, _ := newTestServer(t)

	rec := request(t, srv, http.MethodGet, "/api/nonexistent", nil, "")
	if rec.Code != http.StatusNotFound {
		t.Fatalf("状态码 = %d, 期望 404", rec.Code)
	}
	if got := decodeBody(t, rec)["error"]; got != "接口不存在" {
		t.Errorf("错误文案 = %v", got)
	}
}

func TestBearerToken(t *testing.T) {
	cases := map[string]string{
		"Bearer abc":    "abc",
		"bearer abc":    "abc",
		"BEARER  abc  ": "abc",
		"Basic abc":     "",
		"Bearer":        "",
		"Bearer ":       "",
		"":              "",
		"abc":           "",
	}
	for header, want := range cases {
		req := httptest.NewRequest(http.MethodGet, "/", nil)
		if header != "" {
			req.Header.Set("Authorization", header)
		}
		if got := bearerToken(req); got != want {
			t.Errorf("bearerToken(%q) = %q, 期望 %q", header, got, want)
		}
	}
}
