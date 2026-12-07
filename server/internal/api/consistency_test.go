package api

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"

	"nutvault/internal/config"
	"nutvault/internal/model"
)

// scanDiffs 触发一次扫描并返回差异清单。
func scanDiffs(t *testing.T, srv *Server, token string) []map[string]any {
	t.Helper()
	rec := request(t, srv, http.MethodGet, "/api/consistency/diff", nil, token)
	if rec.Code != http.StatusOK {
		t.Fatalf("扫描状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}
	body := decodeBody(t, rec)
	if _, ok := body["scanned_at"].(string); !ok {
		t.Errorf("响应缺少 scanned_at: %s", rec.Body.String())
	}
	raw, ok := body["diffs"].([]any)
	if !ok {
		t.Fatalf("响应缺少 diffs: %s", rec.Body.String())
	}
	out := make([]map[string]any, len(raw))
	for i, item := range raw {
		out[i] = item.(map[string]any)
	}
	return out
}

// findDiff 按类型与路径查找差异。
func findDiff(diffs []map[string]any, diffType, path string) map[string]any {
	for _, diff := range diffs {
		if diff["type"] != diffType {
			continue
		}
		if path == "" || diff["path"] == path {
			return diff
		}
	}
	return nil
}

// resolve 提交一条差异的处理请求。
func resolve(t *testing.T, srv *Server, token string, diffID int, action string) *httptest.ResponseRecorder {
	t.Helper()
	return request(t, srv, http.MethodPost, "/api/consistency/resolve",
		map[string]any{"diff_id": diffID, "action": action}, token)
}

func TestConsistencyNoDiff(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	seedDir(t, srv, "/素材")
	seedFile(t, srv, "/素材/logo.png", "x")

	diffs := scanDiffs(t, srv, admin)
	if len(diffs) != 0 {
		t.Errorf("一致时不应有差异: %v", diffs)
	}
}

func TestConsistencyDiskOnly(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)
	ctx := t.Context()

	// 磁盘上有、库中没有的文件。
	seedDir(t, srv, "/素材")
	if err := os.WriteFile(srv.absPath("/素材/stray.png"), []byte("stray"), 0o644); err != nil {
		t.Fatalf("写入文件失败: %v", err)
	}

	diffs := scanDiffs(t, srv, admin)
	diff := findDiff(diffs, diffDiskOnly, "/素材/stray.png")
	if diff == nil {
		t.Fatalf("缺少 disk_only 差异: %v", diffs)
	}
	if diff["size"] != float64(5) {
		t.Errorf("size = %v, 期望 5", diff["size"])
	}
	actions, _ := diff["actions"].([]any)
	if len(actions) != 3 || actions[0] != actionRegister || actions[1] != actionIgnore || actions[2] != actionDeleteFile {
		t.Errorf("actions = %v", diff["actions"])
	}

	// 登记入库。
	rec := resolve(t, srv, admin, int(diff["id"].(float64)), actionRegister)
	if rec.Code != http.StatusOK {
		t.Fatalf("登记状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}
	if body := decodeBody(t, rec); body["ok"] != true || body["remaining"] != float64(0) {
		t.Errorf("响应 = %s", rec.Body.String())
	}

	res, err := srv.store.GetByPath(ctx, "/素材/stray.png")
	if err != nil {
		t.Fatalf("登记后记录不存在: %v", err)
	}
	if res.Kind != model.KindImage || res.Size != 5 || res.Hash == "" {
		t.Errorf("登记的记录 = %+v", res)
	}
	// 登记后不再有差异。
	if diffs := scanDiffs(t, srv, admin); len(diffs) != 0 {
		t.Errorf("登记后仍有差异: %v", diffs)
	}
}

func TestConsistencyDiskOnlyIgnore(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	if err := os.WriteFile(srv.absPath("/stray.png"), []byte("x"), 0o644); err != nil {
		t.Fatalf("写入文件失败: %v", err)
	}

	diff := findDiff(scanDiffs(t, srv, admin), diffDiskOnly, "/stray.png")
	if diff == nil {
		t.Fatal("缺少 disk_only 差异")
	}
	if rec := resolve(t, srv, admin, int(diff["id"].(float64)), actionIgnore); rec.Code != http.StatusOK {
		t.Fatalf("忽略状态码 = %d", rec.Code)
	}

	// 忽略不改动磁盘，也不登记；本次运行内不再列出。
	mustExist(t, srv.absPath("/stray.png"))
	if diffs := scanDiffs(t, srv, admin); len(diffs) != 0 {
		t.Errorf("忽略后不应再列出: %v", diffs)
	}
}

func TestConsistencyDiskOnlyDeleteFile(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	if err := os.MkdirAll(srv.absPath("/stray"), 0o755); err != nil {
		t.Fatalf("创建目录失败: %v", err)
	}
	if err := os.WriteFile(srv.absPath("/stray/a.png"), []byte("x"), 0o644); err != nil {
		t.Fatalf("写入文件失败: %v", err)
	}

	diff := findDiff(scanDiffs(t, srv, admin), diffDiskOnly, "/stray")
	if diff == nil {
		t.Fatal("缺少 disk_only 差异")
	}
	if rec := resolve(t, srv, admin, int(diff["id"].(float64)), actionDeleteFile); rec.Code != http.StatusOK {
		t.Fatalf("删除状态码 = %d", rec.Code)
	}

	mustNotExist(t, srv.absPath("/stray"))
	if diffs := scanDiffs(t, srv, admin); len(diffs) != 0 {
		t.Errorf("删除后仍有差异: %v", diffs)
	}
}

func TestConsistencyDBOnly(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)
	ctx := t.Context()

	file := seedFile(t, srv, "/missing.png", "x")
	if err := os.Remove(srv.absPath(file.Path)); err != nil {
		t.Fatalf("删除物理文件失败: %v", err)
	}

	diffs := scanDiffs(t, srv, admin)
	diff := findDiff(diffs, diffDBOnly, "/missing.png")
	if diff == nil {
		t.Fatalf("缺少 db_only 差异: %v", diffs)
	}
	if diff["resource_id"] != file.ID {
		t.Errorf("resource_id = %v, 期望 %v", diff["resource_id"], file.ID)
	}
	actions, _ := diff["actions"].([]any)
	if len(actions) != 2 || actions[0] != actionDeleteRecord || actions[1] != actionMarkLost {
		t.Errorf("actions = %v", diff["actions"])
	}

	// 删除记录。
	if rec := resolve(t, srv, admin, int(diff["id"].(float64)), actionDeleteRecord); rec.Code != http.StatusOK {
		t.Fatalf("删除记录状态码 = %d", rec.Code)
	}
	if _, err := srv.store.GetByID(ctx, file.ID); err == nil {
		t.Error("记录未删除")
	}
	if diffs := scanDiffs(t, srv, admin); len(diffs) != 0 {
		t.Errorf("处理后仍有差异: %v", diffs)
	}
}

func TestConsistencyDBOnlyMarkLost(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)
	ctx := t.Context()

	file := seedFile(t, srv, "/missing.png", "x")
	if err := os.Remove(srv.absPath(file.Path)); err != nil {
		t.Fatalf("删除物理文件失败: %v", err)
	}

	diff := findDiff(scanDiffs(t, srv, admin), diffDBOnly, "/missing.png")
	if diff == nil {
		t.Fatal("缺少 db_only 差异")
	}
	if rec := resolve(t, srv, admin, int(diff["id"].(float64)), actionMarkLost); rec.Code != http.StatusOK {
		t.Fatalf("标记丢失状态码 = %d", rec.Code)
	}

	// 记录退出活跃集：列表不可见，回收站中可见但无法还原。
	if _, err := srv.store.GetByID(ctx, file.ID); err == nil {
		t.Error("标记丢失后记录仍可读取")
	}
	deleted, err := srv.store.GetDeleted(ctx, file.ID)
	if err != nil {
		t.Fatalf("标记丢失后应可从回收站读取: %v", err)
	}
	if deleted.TrashPath != "" {
		t.Errorf("标记丢失的记录不应有回收站路径, 实际 %q", deleted.TrashPath)
	}
	if rec := request(t, srv, http.MethodPost, "/api/trash/"+file.ID+"/restore", nil, admin); rec.Code != http.StatusBadRequest {
		t.Errorf("标记丢失的记录不应可还原, 状态码 = %d", rec.Code)
	}
	if diffs := scanDiffs(t, srv, admin); len(diffs) != 0 {
		t.Errorf("处理后仍有差异: %v", diffs)
	}
}

func TestConsistencyPathMismatch(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)
	ctx := t.Context()

	// 文件被外部移动：库中仍在原路径，磁盘上已在新路径。
	seedDir(t, srv, "/素材")
	seedDir(t, srv, "/归档")
	file := seedFile(t, srv, "/素材/a.png", "content")
	if err := os.Rename(srv.absPath("/素材/a.png"), srv.absPath("/归档/a.png")); err != nil {
		t.Fatalf("移动文件失败: %v", err)
	}

	diffs := scanDiffs(t, srv, admin)
	var mismatch map[string]any
	for _, diff := range diffs {
		if diff["type"] == diffPathMismatch {
			mismatch = diff
		}
	}
	if mismatch == nil {
		t.Fatalf("缺少 path_mismatch 差异: %v", diffs)
	}
	if mismatch["db_path"] != "/素材/a.png" || mismatch["disk_path"] != "/归档/a.png" {
		t.Errorf("路径 = %v / %v", mismatch["db_path"], mismatch["disk_path"])
	}
	if mismatch["resource_id"] != file.ID {
		t.Errorf("resource_id = %v", mismatch["resource_id"])
	}

	// 采用磁盘路径。
	if rec := resolve(t, srv, admin, int(mismatch["id"].(float64)), actionUseDisk); rec.Code != http.StatusOK {
		t.Fatalf("采用磁盘路径状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}
	res, err := srv.store.GetByID(ctx, file.ID)
	if err != nil {
		t.Fatalf("读取记录失败: %v", err)
	}
	if res.Path != "/归档/a.png" || res.ParentPath != "/归档" {
		t.Errorf("记录路径 = %q / %q", res.Path, res.ParentPath)
	}
	if diffs := scanDiffs(t, srv, admin); len(diffs) != 0 {
		t.Errorf("处理后仍有差异: %v", diffs)
	}
}

func TestConsistencyPathMismatchUseDB(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)
	ctx := t.Context()

	seedDir(t, srv, "/素材")
	seedDir(t, srv, "/归档")
	file := seedFile(t, srv, "/素材/a.png", "content")
	if err := os.Rename(srv.absPath("/素材/a.png"), srv.absPath("/归档/a.png")); err != nil {
		t.Fatalf("移动文件失败: %v", err)
	}

	var mismatch map[string]any
	for _, diff := range scanDiffs(t, srv, admin) {
		if diff["type"] == diffPathMismatch {
			mismatch = diff
		}
	}
	if mismatch == nil {
		t.Fatal("缺少 path_mismatch 差异")
	}

	// 采用库路径：把磁盘文件移回记录所在位置。
	if rec := resolve(t, srv, admin, int(mismatch["id"].(float64)), actionUseDB); rec.Code != http.StatusOK {
		t.Fatalf("采用库路径状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}
	mustExist(t, srv.absPath("/素材/a.png"))
	mustNotExist(t, srv.absPath("/归档/a.png"))

	res, err := srv.store.GetByID(ctx, file.ID)
	if err != nil || res.Path != "/素材/a.png" {
		t.Errorf("记录 = %+v, err = %v", res, err)
	}
	if diffs := scanDiffs(t, srv, admin); len(diffs) != 0 {
		t.Errorf("处理后仍有差异: %v", diffs)
	}
}

// TestConsistencyRegisterDirectory 覆盖登记目录时连同子孙一并登记。
func TestConsistencyRegisterDirectory(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)
	ctx := t.Context()

	if err := os.MkdirAll(srv.absPath("/外部/子"), 0o755); err != nil {
		t.Fatalf("创建目录失败: %v", err)
	}
	if err := os.WriteFile(srv.absPath("/外部/子/a.png"), []byte("x"), 0o644); err != nil {
		t.Fatalf("写入文件失败: %v", err)
	}

	diff := findDiff(scanDiffs(t, srv, admin), diffDiskOnly, "/外部")
	if diff == nil {
		t.Fatal("缺少 disk_only 差异")
	}
	if rec := resolve(t, srv, admin, int(diff["id"].(float64)), actionRegister); rec.Code != http.StatusOK {
		t.Fatalf("登记状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}

	for _, path := range []string{"/外部", "/外部/子", "/外部/子/a.png"} {
		if _, err := srv.store.GetByPath(ctx, path); err != nil {
			t.Errorf("路径 %s 未登记: %v", path, err)
		}
	}
	if diffs := scanDiffs(t, srv, admin); len(diffs) != 0 {
		t.Errorf("登记后仍有差异: %v", diffs)
	}
}

// TestConsistencyIgnoresReservedDirs 覆盖固定子目录与数据库文件不参与扫描。
func TestConsistencyIgnoresReservedDirs(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	for _, dir := range []string{config.ThumbsDirName, config.PendingDirName, config.UploadsDirName, config.TrashDirName} {
		if err := os.MkdirAll(filepath.Join(srv.cfg.DataDir, dir), 0o755); err != nil {
			t.Fatalf("创建目录失败: %v", err)
		}
		if err := os.WriteFile(filepath.Join(srv.cfg.DataDir, dir, "inner.bin"), []byte("x"), 0o644); err != nil {
			t.Fatalf("写入文件失败: %v", err)
		}
	}
	// 数据库文件位于数据目录内。
	srv.cfg.DBPath = filepath.Join(srv.cfg.DataDir, "nutvault.db")
	if err := os.WriteFile(srv.cfg.DBPath, []byte("db"), 0o644); err != nil {
		t.Fatalf("写入数据库文件失败: %v", err)
	}

	if diffs := scanDiffs(t, srv, admin); len(diffs) != 0 {
		t.Errorf("固定子目录与数据库文件不应算作差异: %v", diffs)
	}
}

func TestConsistencyResolveErrors(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, user := adminAndUser(t, srv, au)

	if err := os.WriteFile(srv.absPath("/stray.png"), []byte("x"), 0o644); err != nil {
		t.Fatalf("写入文件失败: %v", err)
	}
	diff := findDiff(scanDiffs(t, srv, admin), diffDiskOnly, "/stray.png")
	if diff == nil {
		t.Fatal("缺少 disk_only 差异")
	}
	diffID := int(diff["id"].(float64))

	// 不存在的差异。
	if rec := resolve(t, srv, admin, 9999, actionRegister); rec.Code != http.StatusNotFound {
		t.Errorf("不存在差异状态码 = %d, 期望 404", rec.Code)
	}
	// 该差异不支持的动作。
	if rec := resolve(t, srv, admin, diffID, actionDeleteRecord); rec.Code != http.StatusBadRequest {
		t.Errorf("不支持的动作状态码 = %d, 期望 400", rec.Code)
	}
	// 重复处理。
	if rec := resolve(t, srv, admin, diffID, actionIgnore); rec.Code != http.StatusOK {
		t.Fatalf("首次处理状态码 = %d", rec.Code)
	}
	if rec := resolve(t, srv, admin, diffID, actionIgnore); rec.Code != http.StatusNotFound {
		t.Errorf("重复处理状态码 = %d, 期望 404", rec.Code)
	}

	// 权限。
	if rec := request(t, srv, http.MethodGet, "/api/consistency/diff", nil, user); rec.Code != http.StatusForbidden {
		t.Errorf("普通用户扫描状态码 = %d, 期望 403", rec.Code)
	}
	if rec := request(t, srv, http.MethodPost, "/api/consistency/resolve",
		map[string]any{"diff_id": diffID, "action": actionIgnore}, user); rec.Code != http.StatusForbidden {
		t.Errorf("普通用户处理状态码 = %d, 期望 403", rec.Code)
	}
	if rec := request(t, srv, http.MethodGet, "/api/consistency/diff", nil, ""); rec.Code != http.StatusUnauthorized {
		t.Errorf("未登录状态码 = %d, 期望 401", rec.Code)
	}
}

func TestScanConsistencyCount(t *testing.T) {
	srv, au, _ := newTestServer(t)
	adminAndUser(t, srv, au)

	if err := os.WriteFile(srv.absPath("/stray.png"), []byte("x"), 0o644); err != nil {
		t.Fatalf("写入文件失败: %v", err)
	}

	count, err := srv.ScanConsistency(t.Context())
	if err != nil {
		t.Fatalf("扫描失败: %v", err)
	}
	if count != 1 {
		t.Errorf("差异数 = %d, 期望 1", count)
	}
}
