package api

import (
	"net/http"
	"os"
	"path/filepath"
	"testing"

	"nutvault/internal/config"
	"nutvault/internal/thumb"
)

// deleteResource 通过接口软删除资源。
func deleteResource(t *testing.T, srv *Server, token, id string) {
	t.Helper()
	rec := request(t, srv, http.MethodDelete, "/api/resources/"+id, nil, token)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("删除资源状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}
}

func TestTrashList(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	dir := seedDir(t, srv, "/素材")
	seedDir(t, srv, "/素材/活动")
	inner := seedFile(t, srv, "/素材/活动/海报.png", "12345")
	file := seedFile(t, srv, "/其他.png", "123")

	deleteResource(t, srv, admin, dir.ID)
	deleteResource(t, srv, admin, file.ID)

	rec := request(t, srv, http.MethodGet, "/api/trash", nil, admin)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}

	body := decodeBody(t, rec)
	if body["total"] != float64(2) {
		t.Errorf("total = %v, 期望 2（目录与子孙只算一项）", body["total"])
	}
	if body["total_size"] != float64(8) {
		t.Errorf("total_size = %v, 期望 8（5 + 3）", body["total_size"])
	}
	if body["threshold_exceeded"] != false {
		t.Errorf("threshold_exceeded = %v, 期望 false", body["threshold_exceeded"])
	}

	items := itemsOf(t, body)
	if len(items) != 2 {
		t.Fatalf("items 数量 = %d", len(items))
	}
	byID := map[string]map[string]any{}
	for _, item := range items {
		byID[item["id"].(string)] = item
	}
	if _, ok := byID[inner.ID]; ok {
		t.Error("子孙不应作为顶层条目出现")
	}

	dirItem := byID[dir.ID]
	if dirItem["type"] != "dir" || dirItem["name"] != "素材" || dirItem["original_path"] != "/素材" {
		t.Errorf("目录条目 = %v", dirItem)
	}
	if dirItem["deleted_by"] != "root" {
		t.Errorf("deleted_by = %v", dirItem["deleted_by"])
	}
	if _, ok := dirItem["deleted_at"].(string); !ok {
		t.Errorf("deleted_at = %v", dirItem["deleted_at"])
	}
	if dirItem["size"] != float64(0) {
		t.Errorf("目录 size = %v, 期望 0", dirItem["size"])
	}

	fileItem := byID[file.ID]
	if fileItem["type"] != "file" || fileItem["original_path"] != "/其他.png" || fileItem["size"] != float64(3) {
		t.Errorf("文件条目 = %v", fileItem)
	}
}

func TestTrashThresholdExceeded(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	file := seedFile(t, srv, "/big.bin", "0123456789")
	deleteResource(t, srv, admin, file.ID)

	srv.cfg.TrashWarnBytes = 5
	rec := request(t, srv, http.MethodGet, "/api/trash", nil, admin)
	if decodeBody(t, rec)["threshold_exceeded"] != true {
		t.Errorf("超过阈值时应告警: %s", rec.Body.String())
	}

	srv.cfg.TrashWarnBytes = 100
	rec = request(t, srv, http.MethodGet, "/api/trash", nil, admin)
	if decodeBody(t, rec)["threshold_exceeded"] != false {
		t.Errorf("未超阈值时不应告警: %s", rec.Body.String())
	}
}

func TestTrashRestoreFile(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	file := seedFile(t, srv, "/素材/logo.png", "content")
	deleteResource(t, srv, admin, file.ID)
	mustNotExist(t, srv.absPath(file.Path))

	rec := request(t, srv, http.MethodPost, "/api/trash/"+file.ID+"/restore", nil, admin)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200, 响应: %s", rec.Code, rec.Body.String())
	}

	resource, ok := decodeBody(t, rec)["resource"].(map[string]any)
	if !ok || resource["path"] != "/素材/logo.png" || resource["id"] != file.ID {
		t.Errorf("还原结果 = %s", rec.Body.String())
	}
	mustExist(t, srv.absPath(file.Path))
	if data, err := os.ReadFile(srv.absPath(file.Path)); err != nil || string(data) != "content" {
		t.Errorf("还原后内容 = %q, err = %v", data, err)
	}

	// 还原后不再出现在回收站，列表中可见。
	trash := request(t, srv, http.MethodGet, "/api/trash", nil, admin)
	if decodeBody(t, trash)["total"] != float64(0) {
		t.Errorf("还原后回收站应为空: %s", trash.Body.String())
	}
	list := request(t, srv, http.MethodGet, "/api/resources?path=/素材", nil, admin)
	if decodeBody(t, list)["total"] != float64(1) {
		t.Errorf("还原后列表应可见: %s", list.Body.String())
	}

	// 未删除的资源不能还原。
	if rec := request(t, srv, http.MethodPost, "/api/trash/"+file.ID+"/restore", nil, admin); rec.Code != http.StatusNotFound {
		t.Errorf("重复还原状态码 = %d, 期望 404", rec.Code)
	}
}

func TestTrashRestoreDirectory(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	dir := seedDir(t, srv, "/素材")
	seedDir(t, srv, "/素材/活动")
	inner := seedFile(t, srv, "/素材/活动/海报.png", "x")
	deleteResource(t, srv, admin, dir.ID)

	rec := request(t, srv, http.MethodPost, "/api/trash/"+dir.ID+"/restore", nil, admin)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}

	// 整树还原：物理文件与子孙记录都恢复。
	mustExist(t, srv.absPath("/素材/活动/海报.png"))
	if _, err := srv.store.GetByID(t.Context(), inner.ID); err != nil {
		t.Errorf("子孙记录未还原: %v", err)
	}
	list := request(t, srv, http.MethodGet, "/api/resources?path=/素材/活动", nil, admin)
	if decodeBody(t, list)["total"] != float64(1) {
		t.Errorf("还原后子孙列表 = %s", list.Body.String())
	}
}

func TestTrashRestoreConflict(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	file := seedFile(t, srv, "/logo.png", "old")
	deleteResource(t, srv, admin, file.ID)

	// 原路径被新资源占用。
	seedFile(t, srv, "/logo.png", "new")

	rec := request(t, srv, http.MethodPost, "/api/trash/"+file.ID+"/restore", nil, admin)
	if rec.Code != http.StatusConflict {
		t.Fatalf("状态码 = %d, 期望 409, 响应: %s", rec.Code, rec.Body.String())
	}
	if got := decodeBody(t, rec)["error"]; got != "原路径已被占用" {
		t.Errorf("错误文案 = %v", got)
	}

	// 冲突时回收站条目保留，现有文件不被覆盖。
	trash := request(t, srv, http.MethodGet, "/api/trash", nil, admin)
	if decodeBody(t, trash)["total"] != float64(1) {
		t.Errorf("冲突后回收站条目应保留: %s", trash.Body.String())
	}
	if data, err := os.ReadFile(srv.absPath("/logo.png")); err != nil || string(data) != "new" {
		t.Errorf("现有文件被覆盖: %q, err = %v", data, err)
	}
}

func TestTrashPurge(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	// 生成缩略图，验证彻底清除时一并清理。
	file := seedFile(t, srv, "/素材/海报.png", "placeholder")
	writeTestImage(t, srv, "/素材/海报.png", 400, 200)
	if rec := getFile(t, srv, "/api/resources/"+file.ID+"/thumb", admin, nil); rec.Code != http.StatusOK {
		t.Fatalf("生成缩略图状态码 = %d", rec.Code)
	}
	cachePath := srv.thumbs.Path(file.ID, thumb.DefaultWidth)
	mustExist(t, cachePath)

	deleteResource(t, srv, admin, file.ID)
	trashAbs := filepath.Join(srv.cfg.DataDir, config.TrashDirName, file.ID)
	mustExist(t, trashAbs)

	rec := request(t, srv, http.MethodDelete, "/api/trash/"+file.ID, nil, admin)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("状态码 = %d, 期望 204, 响应: %s", rec.Code, rec.Body.String())
	}

	mustNotExist(t, trashAbs)
	mustNotExist(t, cachePath)
	if _, err := srv.store.GetDeleted(t.Context(), file.ID); err == nil {
		t.Error("彻底清除后记录仍存在")
	}
	trash := request(t, srv, http.MethodGet, "/api/trash", nil, admin)
	if decodeBody(t, trash)["total"] != float64(0) {
		t.Errorf("彻底清除后回收站应为空: %s", trash.Body.String())
	}

	if rec := request(t, srv, http.MethodDelete, "/api/trash/"+file.ID, nil, admin); rec.Code != http.StatusNotFound {
		t.Errorf("重复清除状态码 = %d, 期望 404", rec.Code)
	}
}

func TestTrashPurgeDirectory(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	dir := seedDir(t, srv, "/素材")
	seedDir(t, srv, "/素材/活动")
	inner := seedFile(t, srv, "/素材/活动/海报.png", "x")
	deleteResource(t, srv, admin, dir.ID)

	rec := request(t, srv, http.MethodDelete, "/api/trash/"+dir.ID, nil, admin)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}

	mustNotExist(t, filepath.Join(srv.cfg.DataDir, config.TrashDirName, dir.ID))
	if _, err := srv.store.GetDeleted(t.Context(), inner.ID); err == nil {
		t.Error("子孙记录未彻底删除")
	}
}

func TestTrashEmpty(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	dir := seedDir(t, srv, "/素材")
	seedFile(t, srv, "/素材/a.png", "x")
	file := seedFile(t, srv, "/b.png", "y")
	deleteResource(t, srv, admin, dir.ID)
	deleteResource(t, srv, admin, file.ID)

	rec := request(t, srv, http.MethodDelete, "/api/trash", nil, admin)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("状态码 = %d, 期望 204, 响应: %s", rec.Code, rec.Body.String())
	}

	entries, err := os.ReadDir(filepath.Join(srv.cfg.DataDir, config.TrashDirName))
	if err != nil {
		t.Fatalf("读取回收站目录失败: %v", err)
	}
	if len(entries) != 0 {
		t.Errorf("回收站目录仍有 %d 项", len(entries))
	}
	trash := request(t, srv, http.MethodGet, "/api/trash", nil, admin)
	if decodeBody(t, trash)["total"] != float64(0) || decodeBody(t, trash)["total_size"] != float64(0) {
		t.Errorf("清空后回收站应为空: %s", trash.Body.String())
	}

	// 空回收站重复清空仍返回 204。
	if rec := request(t, srv, http.MethodDelete, "/api/trash", nil, admin); rec.Code != http.StatusNoContent {
		t.Errorf("重复清空状态码 = %d", rec.Code)
	}
}

func TestTrashPermissions(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, user := adminAndUser(t, srv, au)
	file := seedFile(t, srv, "/a.png", "x")
	deleteResource(t, srv, admin, file.ID)

	requests := []struct {
		method string
		path   string
	}{
		{http.MethodGet, "/api/trash"},
		{http.MethodPost, "/api/trash/" + file.ID + "/restore"},
		{http.MethodDelete, "/api/trash/" + file.ID},
		{http.MethodDelete, "/api/trash"},
	}
	for _, req := range requests {
		if rec := request(t, srv, req.method, req.path, nil, user); rec.Code != http.StatusForbidden {
			t.Errorf("普通用户 %s %s 状态码 = %d, 期望 403", req.method, req.path, rec.Code)
		}
		if rec := request(t, srv, req.method, req.path, nil, ""); rec.Code != http.StatusUnauthorized {
			t.Errorf("未登录 %s %s 状态码 = %d, 期望 401", req.method, req.path, rec.Code)
		}
	}

	// 越权请求不改动状态。
	if rec := request(t, srv, http.MethodGet, "/api/trash", nil, admin); decodeBody(t, rec)["total"] != float64(1) {
		t.Errorf("回收站内容被改动: %s", rec.Body.String())
	}
}

func TestTrashNotFound(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	if rec := request(t, srv, http.MethodPost, "/api/trash/deadbeef/restore", nil, admin); rec.Code != http.StatusNotFound {
		t.Errorf("还原不存在条目状态码 = %d, 期望 404", rec.Code)
	}
	if rec := request(t, srv, http.MethodDelete, "/api/trash/deadbeef", nil, admin); rec.Code != http.StatusNotFound {
		t.Errorf("清除不存在条目状态码 = %d, 期望 404", rec.Code)
	}
}
