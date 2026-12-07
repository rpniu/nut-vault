package api

import (
	"archive/zip"
	"bytes"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"nutvault/internal/archive"
)

// writeZip 在资源路径上写入一个 zip 压缩包，返回其中的条目与内容。
func writeZip(t *testing.T, srv *Server, relPath string, files map[string]string, dirs []string) {
	t.Helper()

	buf := &bytes.Buffer{}
	zw := zip.NewWriter(buf)
	for _, dir := range dirs {
		if _, err := zw.CreateHeader(&zip.FileHeader{Name: dir + "/", Method: zip.Store}); err != nil {
			t.Fatalf("写入目录条目失败: %v", err)
		}
	}
	for name, content := range files {
		w, err := zw.Create(name)
		if err != nil {
			t.Fatalf("创建条目失败: %v", err)
		}
		if _, err := io.WriteString(w, content); err != nil {
			t.Fatalf("写入条目失败: %v", err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatalf("关闭压缩包失败: %v", err)
	}

	abs := srv.absPath(relPath)
	if err := os.MkdirAll(filepath.Dir(abs), 0o755); err != nil {
		t.Fatalf("创建目录失败: %v", err)
	}
	if err := os.WriteFile(abs, buf.Bytes(), 0o644); err != nil {
		t.Fatalf("写入压缩包失败: %v", err)
	}
}

func TestArchiveList(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	file := seedFile(t, srv, "/pack.zip", "placeholder")
	writeZip(t, srv, "/pack.zip", map[string]string{
		"docs/readme.md": "hello nutvault",
		"a.txt":          "plain text",
	}, []string{"docs"})

	rec := getFile(t, srv, "/api/resources/"+file.ID+"/archive", access, nil)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200, 响应: %s", rec.Code, rec.Body.String())
	}

	body := decodeBody(t, rec)
	if body["format"] != archive.FormatZip || body["encrypted"] != false {
		t.Errorf("格式与加密标记 = %v / %v", body["format"], body["encrypted"])
	}
	if body["total_entries"] != float64(3) {
		t.Errorf("total_entries = %v, 期望 3", body["total_entries"])
	}
	if body["uncompressed_size"] != float64(len("hello nutvault")+len("plain text")) {
		t.Errorf("uncompressed_size = %v", body["uncompressed_size"])
	}

	entries, ok := body["entries"].([]any)
	if !ok || len(entries) != 3 {
		t.Fatalf("entries = %v", body["entries"])
	}
	first := entries[0].(map[string]any)
	if first["name"] != "docs/" || first["is_dir"] != true || first["size"] != float64(0) {
		t.Errorf("目录条目 = %v", first)
	}
	if _, ok := first["modified_at"]; ok {
		t.Error("目录条目不应带 modified_at")
	}

	var readme map[string]any
	for _, raw := range entries {
		e := raw.(map[string]any)
		if e["name"] == "docs/readme.md" {
			readme = e
		}
	}
	if readme == nil {
		t.Fatal("缺少 docs/readme.md 条目")
	}
	if readme["is_dir"] != false || readme["size"] != float64(len("hello nutvault")) {
		t.Errorf("文件条目 = %v", readme)
	}
	if _, ok := readme["modified_at"].(string); !ok {
		t.Errorf("文件条目缺少 modified_at: %v", readme)
	}
}

func TestArchiveEntry(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	file := seedFile(t, srv, "/pack.zip", "placeholder")
	writeZip(t, srv, "/pack.zip", map[string]string{
		"docs/readme.md": "hello nutvault",
		"a.txt":          "0123456789",
	}, []string{"docs"})

	rec := getFile(t, srv,
		"/api/resources/"+file.ID+"/archive/entry?path=docs/readme.md", access, nil)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200, 响应: %s", rec.Code, rec.Body.String())
	}
	if rec.Body.String() != "hello nutvault" {
		t.Errorf("内容 = %q", rec.Body.String())
	}
	if got := rec.Header().Get("Content-Type"); !strings.HasPrefix(got, "text/markdown") {
		t.Errorf("Content-Type = %q", got)
	}
	if rec.Header().Get("ETag") == "" {
		t.Error("响应缺少 ETag")
	}
	if got := rec.Header().Get("Cache-Control"); got != immutableCache {
		t.Errorf("Cache-Control = %q", got)
	}

	// Range 分段：向前定位通过丢弃中间数据实现。
	rangeRec := getFile(t, srv,
		"/api/resources/"+file.ID+"/archive/entry?path=a.txt", access,
		map[string]string{"Range": "bytes=4-6"})
	if rangeRec.Code != http.StatusPartialContent {
		t.Fatalf("Range 状态码 = %d, 期望 206", rangeRec.Code)
	}
	if rangeRec.Body.String() != "456" {
		t.Errorf("分段内容 = %q, 期望 456", rangeRec.Body.String())
	}

	// 条件请求。
	etag := rec.Header().Get("ETag")
	notModified := getFile(t, srv,
		"/api/resources/"+file.ID+"/archive/entry?path=docs/readme.md", access,
		map[string]string{"If-None-Match": etag})
	if notModified.Code != http.StatusNotModified {
		t.Errorf("条件请求状态码 = %d, 期望 304", notModified.Code)
	}
}

func TestArchiveEntryErrors(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	file := seedFile(t, srv, "/pack.zip", "placeholder")
	writeZip(t, srv, "/pack.zip", map[string]string{"a.txt": "x"}, []string{"docs"})
	text := seedFile(t, srv, "/notes.txt", "x")

	cases := []struct {
		name string
		url  string
		want int
	}{
		{"缺少 path", "/api/resources/" + file.ID + "/archive/entry", http.StatusBadRequest},
		{"条目不存在", "/api/resources/" + file.ID + "/archive/entry?path=missing.txt", http.StatusNotFound},
		{"条目是目录", "/api/resources/" + file.ID + "/archive/entry?path=docs/", http.StatusNotFound},
		{"资源不是压缩包", "/api/resources/" + text.ID + "/archive", http.StatusBadRequest},
		{"资源不是压缩包读取条目", "/api/resources/" + text.ID + "/archive/entry?path=a.txt", http.StatusBadRequest},
		{"资源不存在", "/api/resources/deadbeef/archive", http.StatusNotFound},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			rec := getFile(t, srv, tc.url, access, nil)
			if rec.Code != tc.want {
				t.Errorf("状态码 = %d, 期望 %d, 响应: %s", rec.Code, tc.want, rec.Body.String())
			}
			if _, ok := decodeBody(t, rec)["error"].(string); !ok {
				t.Errorf("响应缺少 error 字段: %s", rec.Body.String())
			}
		})
	}

	// 未登录。
	if rec := getFile(t, srv, "/api/resources/"+file.ID+"/archive", "", nil); rec.Code != http.StatusUnauthorized {
		t.Errorf("未登录状态码 = %d, 期望 401", rec.Code)
	}
}

func TestArchiveCorrupt(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	file := seedFile(t, srv, "/broken.zip", "not a zip")

	rec := getFile(t, srv, "/api/resources/"+file.ID+"/archive", access, nil)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("状态码 = %d, 期望 400", rec.Code)
	}
	if got := decodeBody(t, rec)["error"]; got != "压缩包已损坏" {
		t.Errorf("错误文案 = %v", got)
	}
}

// TestArchiveEncryptedFlag 回写资源对象的 encrypted 字段。
func TestArchiveEncryptedFlag(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	file := seedFile(t, srv, "/pack.zip", "placeholder")
	writeZip(t, srv, "/pack.zip", map[string]string{"a.txt": "x"}, nil)

	if rec := getFile(t, srv, "/api/resources/"+file.ID+"/archive", access, nil); rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d", rec.Code)
	}

	detail := request(t, srv, http.MethodGet, "/api/resources/"+file.ID, nil, access)
	if got := decodeBody(t, detail)["encrypted"]; got != false {
		t.Errorf("encrypted = %v, 期望 false", got)
	}
}

func TestParseRange(t *testing.T) {
	const size = 10
	cases := []struct {
		header      string
		start, end  int64
		partial     bool
		satisfiable bool
	}{
		{"", 0, 9, false, true},
		{"bytes=0-4", 0, 4, true, true},
		{"bytes=4-", 4, 9, true, true},
		{"bytes=-3", 7, 9, true, true},
		{"bytes=0-99", 0, 9, true, true},
		{"bytes=9-9", 9, 9, true, true},
		{"bytes=0-0", 0, 0, true, true},
		{"bytes=10-", 0, 0, false, false},
		{"bytes=5-2", 0, 0, false, false},
		{"bytes=abc", 0, 0, false, false},
		{"bytes=-0", 0, 0, false, false},
		{"items=0-4", 0, 9, false, true},
		{"bytes=0-4,6-8", 0, 9, false, true},
	}
	for _, tc := range cases {
		start, end, partial, satisfiable := parseRange(tc.header, size)
		if start != tc.start || end != tc.end || partial != tc.partial || satisfiable != tc.satisfiable {
			t.Errorf("parseRange(%q) = %d-%d partial=%v ok=%v, 期望 %d-%d partial=%v ok=%v",
				tc.header, start, end, partial, satisfiable, tc.start, tc.end, tc.partial, tc.satisfiable)
		}
	}

	// 空文件没有可满足的区间。
	if _, _, partial, ok := parseRange("bytes=0-1", 0); partial || !ok {
		t.Errorf("空文件的区间 = partial=%v ok=%v, 期望 false 与 true", partial, ok)
	}
}

func TestMatchesETag(t *testing.T) {
	cases := map[string]bool{
		`"abc"`:      true,
		`*`:          true,
		`"x", "abc"`: true,
		`W/"abc"`:    true,
		`"other"`:    false,
		`"ab"`:       false,
		``:           false,
	}
	for header, want := range cases {
		if got := matchesETag(header, `"abc"`); got != want {
			t.Errorf("matchesETag(%q) = %v, 期望 %v", header, got, want)
		}
	}
	if matchesETag(`"abc"`, "") {
		t.Error("当前 ETag 为空时不应命中")
	}
}
