package api

import (
	"net/http"
	"os"
	"path/filepath"
	"testing"

	"nutvault/internal/model"
)

// archiveEntries 取出压缩包列表响应中的 entries。
func archiveEntries(t *testing.T, body map[string]any) []map[string]any {
	t.Helper()
	raw, ok := body["entries"].([]any)
	if !ok {
		t.Fatalf("响应缺少 entries: %v", body)
	}
	out := make([]map[string]any, len(raw))
	for i, item := range raw {
		out[i] = item.(map[string]any)
	}
	return out
}

// rarSamplePassword 与 libarchive 测试样本的密码一致。
const rarSamplePassword = "12345678"

// copyRarSample 把 archive 包的测试样本复制到数据目录并登记为资源。
func copyRarSample(t *testing.T, srv *Server, name, relPath string) *model.Resource {
	t.Helper()

	raw, err := os.ReadFile(filepath.Join("..", "archive", "testdata", name))
	if err != nil {
		t.Fatalf("读取样本失败: %v", err)
	}

	// 先登记记录，再写入真实样本，避免占位内容覆盖。
	resource := seedFile(t, srv, relPath, "placeholder")
	abs := srv.absPath(relPath)
	if err := os.MkdirAll(filepath.Dir(abs), 0o755); err != nil {
		t.Fatalf("创建目录失败: %v", err)
	}
	if err := os.WriteFile(abs, raw, 0o644); err != nil {
		t.Fatalf("写入样本失败: %v", err)
	}
	return resource
}

// TestArchiveRarHeaderEncrypted 覆盖头部加密的 rar：无密码连条目都读不到。
func TestArchiveRarHeaderEncrypted(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)
	resource := copyRarSample(t, srv, "rar_encryption_header.rar", "/header.rar")

	// 未提供密码。
	rec := getFile(t, srv, "/api/resources/"+resource.ID+"/archive", admin, nil)
	if rec.Code != 400 {
		t.Fatalf("状态码 = %d, 期望 400, 响应: %s", rec.Code, rec.Body.String())
	}
	if got := decodeBody(t, rec)["error"]; got != "需要密码" {
		t.Errorf("错误文案 = %v", got)
	}

	// 密码错误。
	rec = getFile(t, srv, "/api/resources/"+resource.ID+"/archive?password=wrong", admin, nil)
	if rec.Code != 403 {
		t.Fatalf("状态码 = %d, 期望 403, 响应: %s", rec.Code, rec.Body.String())
	}
	if got := decodeBody(t, rec)["error"]; got != "密码错误" {
		t.Errorf("错误文案 = %v", got)
	}

	// 密码正确：列出条目。
	rec = getFile(t, srv, "/api/resources/"+resource.ID+"/archive?password="+rarSamplePassword, admin, nil)
	if rec.Code != 200 {
		t.Fatalf("状态码 = %d, 期望 200, 响应: %s", rec.Code, rec.Body.String())
	}
	body := decodeBody(t, rec)
	if body["format"] != "rar" || body["encrypted"] != true || body["total_entries"] != float64(2) {
		t.Errorf("响应 = %s", rec.Body.String())
	}
	entries := archiveEntries(t, body)
	found := false
	for _, entry := range entries {
		if entry["name"] == "foo.txt" && entry["size"] == float64(16) {
			found = true
		}
	}
	if !found {
		t.Errorf("条目 = %v", entries)
	}

	// 密码正确：读取内部文件。
	entryRec := getFile(t, srv,
		"/api/resources/"+resource.ID+"/archive/entry?path=foo.txt&password="+rarSamplePassword, admin, nil)
	if entryRec.Code != 200 {
		t.Fatalf("读取条目状态码 = %d, 响应: %s", entryRec.Code, entryRec.Body.String())
	}
	if entryRec.Body.String() != "data of foo.txt\n" {
		t.Errorf("内容 = %q", entryRec.Body.String())
	}
}

// TestArchiveRarDataEncrypted 覆盖仅数据加密的 rar：可先列条目，读取才要密码。
func TestArchiveRarDataEncrypted(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)
	resource := copyRarSample(t, srv, "rar_encryption_data.rar", "/data.rar")

	// 无密码可列出条目。
	rec := getFile(t, srv, "/api/resources/"+resource.ID+"/archive", admin, nil)
	if rec.Code != 200 {
		t.Fatalf("列表状态码 = %d, 期望 200, 响应: %s", rec.Code, rec.Body.String())
	}
	body := decodeBody(t, rec)
	if body["encrypted"] != true || body["total_entries"] != float64(2) {
		t.Errorf("响应 = %s", rec.Body.String())
	}

	// 无密码读取条目 → 需要密码。
	entryURL := "/api/resources/" + resource.ID + "/archive/entry?path=foo.txt"
	rec = getFile(t, srv, entryURL, admin, nil)
	if rec.Code != 400 {
		t.Fatalf("读取状态码 = %d, 期望 400, 响应: %s", rec.Code, rec.Body.String())
	}
	if got := decodeBody(t, rec)["error"]; got != "需要密码" {
		t.Errorf("错误文案 = %v", got)
	}

	// 密码错误 → 密码错误。
	rec = getFile(t, srv, entryURL+"&password=wrong", admin, nil)
	if rec.Code != 403 {
		t.Fatalf("错误密码状态码 = %d, 期望 403, 响应: %s", rec.Code, rec.Body.String())
	}

	// 密码正确 → 内容。
	rec = getFile(t, srv, entryURL+"&password="+rarSamplePassword, admin, nil)
	if rec.Code != 200 || rec.Body.String() != "data of foo.txt\n" {
		t.Errorf("读取结果 = %d %q", rec.Code, rec.Body.String())
	}

	// 条目内容已回写 encrypted 标记。
	detail := request(t, srv, http.MethodGet, "/api/resources/"+resource.ID, nil, admin)
	if decodeBody(t, detail)["encrypted"] != true {
		t.Errorf("encrypted 未回写: %s", detail.Body.String())
	}
}

// TestArchiveRarPartiallyEncrypted 覆盖部分条目加密的 rar。
func TestArchiveRarPartiallyEncrypted(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)
	resource := copyRarSample(t, srv, "rar_encryption_partially.rar", "/partially.rar")

	rec := getFile(t, srv, "/api/resources/"+resource.ID+"/archive?password="+rarSamplePassword, admin, nil)
	if rec.Code != 200 {
		t.Fatalf("状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}

	rec = getFile(t, srv,
		"/api/resources/"+resource.ID+"/archive/entry?path=bar.txt&password="+rarSamplePassword, admin, nil)
	if rec.Code != 200 || rec.Body.String() != "data of bar.txt\n" {
		t.Errorf("读取结果 = %d %q", rec.Code, rec.Body.String())
	}
}
