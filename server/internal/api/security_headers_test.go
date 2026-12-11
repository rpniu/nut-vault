package api

import (
	"net/http"
	"strings"
	"testing"

	"nutvault/internal/auth"
)

// TestUserContentSecurityHeaders 用户上传内容的响应必须带 nosniff 与沙箱 CSP：
// 浏览器直接打开 HTML 或 SVG 时不得在同源下执行脚本。
func TestUserContentSecurityHeaders(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", auth.RoleUser)
	res := seedFile(t, srv, "/素材/note.html", "<script>alert(1)</script>")

	rec := request(t, srv, http.MethodGet, "/api/resources/"+res.ID+"/file", nil, access)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200, 响应: %s", rec.Code, rec.Body.String())
	}
	if got := rec.Header().Get("X-Content-Type-Options"); got != "nosniff" {
		t.Errorf("X-Content-Type-Options = %q, 期望 nosniff", got)
	}
	if got := rec.Header().Get("Content-Security-Policy"); !strings.Contains(got, "sandbox") {
		t.Errorf("Content-Security-Policy = %q, 期望含 sandbox", got)
	}
}

// TestAdminSecurityHeaders 管理页响应必须禁止被嵌入框架并限制资源来源。
func TestAdminSecurityHeaders(t *testing.T) {
	srv, _, _ := newTestServer(t)

	rec := request(t, srv, http.MethodGet, "/admin/", nil, "")
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200", rec.Code)
	}
	if got := rec.Header().Get("X-Frame-Options"); got != "DENY" {
		t.Errorf("X-Frame-Options = %q, 期望 DENY", got)
	}
	if got := rec.Header().Get("X-Content-Type-Options"); got != "nosniff" {
		t.Errorf("X-Content-Type-Options = %q, 期望 nosniff", got)
	}
	if got := rec.Header().Get("Referrer-Policy"); got != "no-referrer" {
		t.Errorf("Referrer-Policy = %q, 期望 no-referrer", got)
	}
	csp := rec.Header().Get("Content-Security-Policy")
	for _, want := range []string{
		"frame-ancestors 'none'",
		"img-src 'self' data: blob:",
		"media-src 'self' blob:",
		"frame-src 'self' blob:",
	} {
		if !strings.Contains(csp, want) {
			t.Errorf("Content-Security-Policy = %q，期望含 %q", csp, want)
		}
	}
}
