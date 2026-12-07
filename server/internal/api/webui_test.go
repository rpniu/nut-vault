package api

import (
	"io/fs"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// adminAssetPath 返回构建产物中某个 assets 文件的路径，用于验证静态资源响应。
func adminAssetPath(t *testing.T) string {
	t.Helper()

	sub, err := fs.Sub(webuiFS, "webui")
	if err != nil {
		t.Fatalf("读取嵌入目录失败: %v", err)
	}

	entries, err := fs.ReadDir(sub, "assets")
	if err != nil {
		t.Fatalf("读取 assets 失败: %v", err)
	}
	for _, entry := range entries {
		if strings.HasSuffix(entry.Name(), ".js") {
			return "/admin/assets/" + entry.Name()
		}
	}
	t.Fatal("构建产物中没有 js 文件")
	return ""
}

func TestAdminIndex(t *testing.T) {
	srv, _, _ := newTestServer(t)

	rec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/admin/", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200", rec.Code)
	}
	if ct := rec.Header().Get("Content-Type"); !strings.HasPrefix(ct, "text/html") {
		t.Errorf("Content-Type = %q", ct)
	}
	if cc := rec.Header().Get("Cache-Control"); cc != "no-cache" {
		t.Errorf("Cache-Control = %q, 期望 no-cache", cc)
	}
	if body := rec.Body.String(); !strings.Contains(body, "<div id=\"app\">") {
		t.Errorf("响应不是管理页入口: %s", body)
	}
}

// TestAdminSpaFallback 覆盖前端路由路径回退到入口页面。
func TestAdminSpaFallback(t *testing.T) {
	srv, _, _ := newTestServer(t)

	for _, path := range []string{"/admin/dashboard", "/admin/resources", "/admin/users/1", "/admin/nonexistent"} {
		rec := httptest.NewRecorder()
		srv.Handler().ServeHTTP(rec, httptest.NewRequest(http.MethodGet, path, nil))
		if rec.Code != http.StatusOK {
			t.Errorf("%s 状态码 = %d, 期望 200", path, rec.Code)
			continue
		}
		if !strings.Contains(rec.Body.String(), "<div id=\"app\">") {
			t.Errorf("%s 未回退到入口页面", path)
		}
	}
}

func TestAdminAssets(t *testing.T) {
	srv, _, _ := newTestServer(t)
	path := adminAssetPath(t)

	rec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec, httptest.NewRequest(http.MethodGet, path, nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200", rec.Code)
	}
	if cc := rec.Header().Get("Cache-Control"); !strings.Contains(cc, "immutable") {
		t.Errorf("Cache-Control = %q, 期望包含 immutable", cc)
	}
	if rec.Body.Len() == 0 {
		t.Error("静态资源响应为空")
	}
}

func TestAdminRedirects(t *testing.T) {
	srv, _, _ := newTestServer(t)

	// /admin 重定向到 /admin/。
	rec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/admin", nil))
	if rec.Code != http.StatusMovedPermanently {
		t.Errorf("/admin 状态码 = %d, 期望 301", rec.Code)
	}
	if loc := rec.Header().Get("Location"); loc != "/admin/" {
		t.Errorf("Location = %q", loc)
	}

	// 根路径跳到管理页。
	root := httptest.NewRecorder()
	srv.Handler().ServeHTTP(root, httptest.NewRequest(http.MethodGet, "/", nil))
	if root.Code != http.StatusFound {
		t.Errorf("/ 状态码 = %d, 期望 302", root.Code)
	}
	if loc := root.Header().Get("Location"); loc != "/admin/" {
		t.Errorf("Location = %q", loc)
	}
}

// TestAdminDoesNotShadowAPI 覆盖接口路径不被管理页兜底吞掉。
func TestAdminDoesNotShadowAPI(t *testing.T) {
	srv, _, _ := newTestServer(t)

	health := httptest.NewRecorder()
	srv.Handler().ServeHTTP(health, httptest.NewRequest(http.MethodGet, "/api/health", nil))
	if health.Code != http.StatusOK || !strings.HasPrefix(health.Header().Get("Content-Type"), "application/json") {
		t.Errorf("健康检查被管理页兜底: %d %s", health.Code, health.Header().Get("Content-Type"))
	}

	missing := httptest.NewRecorder()
	srv.Handler().ServeHTTP(missing, httptest.NewRequest(http.MethodGet, "/api/nonexistent", nil))
	if missing.Code != http.StatusNotFound {
		t.Errorf("未知接口状态码 = %d, 期望 404", missing.Code)
	}
	if !strings.Contains(missing.Body.String(), "接口不存在") {
		t.Errorf("未知接口未返回 JSON 错误体: %s", missing.Body.String())
	}
}

// TestAdminRequiresLoginOnClient 覆盖管理页本身不需要鉴权（前端负责登录校验）。
func TestAdminRequiresLoginOnClient(t *testing.T) {
	srv, _, _ := newTestServer(t)

	// 入口页面公开可访问，登录态由前端路由与接口鉴权保证。
	rec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/admin/login", nil))
	if rec.Code != http.StatusOK {
		t.Errorf("登录页状态码 = %d, 期望 200", rec.Code)
	}

	// 接口仍然需要鉴权。
	api := httptest.NewRecorder()
	srv.Handler().ServeHTTP(api, httptest.NewRequest(http.MethodGet, "/api/stats", nil))
	if api.Code != http.StatusUnauthorized {
		t.Errorf("统计接口状态码 = %d, 期望 401", api.Code)
	}
}
