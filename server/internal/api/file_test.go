package api

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
)

// getFile 发送 GET 请求，可附带额外请求头。
func getFile(t *testing.T, srv *Server, path, token string, headers map[string]string) *httptest.ResponseRecorder {
	t.Helper()

	req := httptest.NewRequest(http.MethodGet, path, nil)
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	for k, v := range headers {
		req.Header.Set(k, v)
	}

	rec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec, req)
	return rec
}

func TestResourceFileFull(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	content := "hello nutvault"
	file := seedFile(t, srv, "/notes.txt", content)

	rec := getFile(t, srv, "/api/resources/"+file.ID+"/file", access, nil)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200", rec.Code)
	}
	if rec.Body.String() != content {
		t.Errorf("内容 = %q, 期望 %q", rec.Body.String(), content)
	}

	wantETag := fmt.Sprintf(`"%s-%d"`, file.ID, len(content))
	if got := rec.Header().Get("ETag"); got != wantETag {
		t.Errorf("ETag = %q, 期望 %q", got, wantETag)
	}
	if got := rec.Header().Get("Cache-Control"); got != immutableCache {
		t.Errorf("Cache-Control = %q, 期望 %q", got, immutableCache)
	}
	if got := rec.Header().Get("Accept-Ranges"); got != "bytes" {
		t.Errorf("Accept-Ranges = %q, 期望 bytes", got)
	}
	if got := rec.Header().Get("Content-Type"); !strings.HasPrefix(got, "text/plain") {
		t.Errorf("Content-Type = %q", got)
	}
	if got := rec.Header().Get("Content-Disposition"); got != "" {
		t.Errorf("未指定 download 时不应下发附件头, 实际 %q", got)
	}
}

func TestResourceFileRange(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")
	file := seedFile(t, srv, "/notes.txt", "0123456789")

	rec := getFile(t, srv, "/api/resources/"+file.ID+"/file", access,
		map[string]string{"Range": "bytes=2-5"})
	if rec.Code != http.StatusPartialContent {
		t.Fatalf("状态码 = %d, 期望 206", rec.Code)
	}
	if rec.Body.String() != "2345" {
		t.Errorf("分段内容 = %q, 期望 2345", rec.Body.String())
	}
	if got := rec.Header().Get("Content-Range"); got != "bytes 2-5/10" {
		t.Errorf("Content-Range = %q, 期望 bytes 2-5/10", got)
	}

	// 后缀区间。
	suffix := getFile(t, srv, "/api/resources/"+file.ID+"/file", access,
		map[string]string{"Range": "bytes=-3"})
	if suffix.Code != http.StatusPartialContent || suffix.Body.String() != "789" {
		t.Errorf("后缀区间 = %d %q", suffix.Code, suffix.Body.String())
	}
}

func TestResourceFileRangeOutOfBounds(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")
	file := seedFile(t, srv, "/notes.txt", "0123456789")

	rec := getFile(t, srv, "/api/resources/"+file.ID+"/file", access,
		map[string]string{"Range": "bytes=100-200"})
	if rec.Code != http.StatusRequestedRangeNotSatisfiable {
		t.Fatalf("状态码 = %d, 期望 416", rec.Code)
	}
	if got := rec.Header().Get("Content-Range"); got != "bytes */10" {
		t.Errorf("Content-Range = %q, 期望 bytes */10", got)
	}
}

func TestResourceFileConditional(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")
	file := seedFile(t, srv, "/notes.txt", "0123456789")

	first := getFile(t, srv, "/api/resources/"+file.ID+"/file", access, nil)
	etag := first.Header().Get("ETag")
	if etag == "" {
		t.Fatal("响应缺少 ETag")
	}

	rec := getFile(t, srv, "/api/resources/"+file.ID+"/file", access,
		map[string]string{"If-None-Match": etag})
	if rec.Code != http.StatusNotModified {
		t.Fatalf("状态码 = %d, 期望 304", rec.Code)
	}
	if rec.Body.Len() != 0 {
		t.Errorf("304 响应不应带正文, 实际 %q", rec.Body.String())
	}

	// ETag 不匹配时返回完整内容。
	other := getFile(t, srv, "/api/resources/"+file.ID+"/file", access,
		map[string]string{"If-None-Match": `"other"`})
	if other.Code != http.StatusOK {
		t.Errorf("ETag 不匹配状态码 = %d, 期望 200", other.Code)
	}
}

func TestResourceFileDownloadHeader(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	cases := []struct {
		name      string
		wantASCII string
		wantUTF8  string
	}{
		{"logo.png", "logo.png", "logo.png"},
		{"活动海报.png", "____.png", "%E6%B4%BB%E5%8A%A8%E6%B5%B7%E6%8A%A5.png"},
		{"a b.png", "a b.png", "a%20b.png"},
		{"100%.png", "100%.png", "100%25.png"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			file := seedFile(t, srv, "/"+tc.name, "x")
			rec := getFile(t, srv, "/api/resources/"+file.ID+"/file?download=1", access, nil)
			if rec.Code != http.StatusOK {
				t.Fatalf("状态码 = %d", rec.Code)
			}

			got := rec.Header().Get("Content-Disposition")
			want := fmt.Sprintf(`attachment; filename="%s"; filename*=UTF-8''%s`, tc.wantASCII, tc.wantUTF8)
			if got != want {
				t.Errorf("Content-Disposition = %q, 期望 %q", got, want)
			}
		})
	}
}

// TestContentDisposition 覆盖附件头的构造，含文件系统不允许出现的字符。
func TestContentDisposition(t *testing.T) {
	cases := map[string]string{
		"logo.png":    `attachment; filename="logo.png"; filename*=UTF-8''logo.png`,
		"活动.png":      `attachment; filename="__.png"; filename*=UTF-8''%E6%B4%BB%E5%8A%A8.png`,
		"a b.png":     `attachment; filename="a b.png"; filename*=UTF-8''a%20b.png`,
		"100%.png":    `attachment; filename="100%.png"; filename*=UTF-8''100%25.png`,
		`a"b.png`:     `attachment; filename="a_b.png"; filename*=UTF-8''a%22b.png`,
		`a\b.png`:     `attachment; filename="a_b.png"; filename*=UTF-8''a%5Cb.png`,
		"a\nb.png":    `attachment; filename="a_b.png"; filename*=UTF-8''a%0Ab.png`,
		"file(1).png": `attachment; filename="file(1).png"; filename*=UTF-8''file%281%29.png`,
	}
	for name, want := range cases {
		if got := contentDisposition(name); got != want {
			t.Errorf("contentDisposition(%q) = %q, 期望 %q", name, got, want)
		}
	}
}

func TestResourceFileNotFound(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	if rec := getFile(t, srv, "/api/resources/deadbeef/file", access, nil); rec.Code != http.StatusNotFound {
		t.Errorf("资源不存在状态码 = %d, 期望 404", rec.Code)
	}

	// 记录存在但物理文件缺失。
	file := seedFile(t, srv, "/gone.txt", "x")
	if err := os.Remove(srv.absPath(file.Path)); err != nil {
		t.Fatalf("删除物理文件失败: %v", err)
	}
	rec := getFile(t, srv, "/api/resources/"+file.ID+"/file", access, nil)
	if rec.Code != http.StatusNotFound {
		t.Errorf("文件缺失状态码 = %d, 期望 404", rec.Code)
	}
	if got := decodeBody(t, rec)["error"]; got != "资源文件不存在" {
		t.Errorf("错误文案 = %v", got)
	}
}

func TestResourceFileDirectory(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")
	dir := seedDir(t, srv, "/素材")

	rec := getFile(t, srv, "/api/resources/"+dir.ID+"/file", access, nil)
	if rec.Code != http.StatusBadRequest {
		t.Errorf("目录状态码 = %d, 期望 400", rec.Code)
	}
}

func TestResourceFileUnauthorized(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")
	file := seedFile(t, srv, "/a.txt", "x")

	if rec := getFile(t, srv, "/api/resources/"+file.ID+"/file", "", nil); rec.Code != http.StatusUnauthorized {
		t.Errorf("未登录状态码 = %d, 期望 401", rec.Code)
	}
	_ = access
}
