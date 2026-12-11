package api

import (
	"net/http"
	"os"
	"path/filepath"
	"testing"

	"nutvault/internal/config"
	"nutvault/internal/store"
)

// 回归测试：清空回收站不得误删同路径的活跃记录。
//
// 复现路径：删除 /logo.png 进回收站 → 上传同名 /logo.png（新 ID，活跃）→ 清空回收站。
// PurgeTree 此前按路径匹配且不带 deleted_at 过滤，会把新活跃记录连同标签与托管密码
// 一并删掉，物理文件留在磁盘上成为孤儿。
func TestTrashPurgeKeepsActiveResourceAtSamePath(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	old := seedFile(t, srv, "/logo.png", "old")
	deleteResource(t, srv, admin, old.ID)

	fresh := seedFile(t, srv, "/logo.png", "fresh")
	if err := srv.store.PutSecret(t.Context(), fresh.ID, &store.Secret{
		Cipher: "aes-256-gcm", KDF: "pbkdf2-sha256", Iterations: 1000,
		Salt: "c2FsdA==", Nonce: "bm9uY2U=", Ciphertext: "Y2lwaGVy",
		UpdatedAt: srv.now(),
	}); err != nil {
		t.Fatalf("保存托管密码失败: %v", err)
	}

	if rec := request(t, srv, http.MethodDelete, "/api/trash", nil, admin); rec.Code != http.StatusNoContent {
		t.Fatalf("清空回收站状态码 = %d, 期望 204, 响应: %s", rec.Code, rec.Body.String())
	}

	if _, err := srv.store.GetByID(t.Context(), fresh.ID); err != nil {
		t.Fatalf("活跃记录被误删: %v", err)
	}
	if _, err := srv.store.GetSecret(t.Context(), fresh.ID); err != nil {
		t.Errorf("活跃记录的托管密码被误删: %v", err)
	}
	if data, err := os.ReadFile(srv.absPath("/logo.png")); err != nil || string(data) != "fresh" {
		t.Errorf("活跃文件内容被破坏: %q, err = %v", data, err)
	}
	// 原路径被活跃记录占用，purgeTrashItem 拒绝删除，回收站条目保留待管理员处理；
	// 关键是活跃记录与其托管密码完好（上方断言）。
	if _, err := srv.store.GetDeleted(t.Context(), old.ID); err != nil {
		t.Errorf("冲突条目应保留在回收站: %v", err)
	}
	trash := request(t, srv, http.MethodGet, "/api/trash", nil, admin)
	if decodeBody(t, trash)["total"] != float64(1) {
		t.Errorf("冲突条目应仍在回收站: %s", trash.Body.String())
	}
}

// 回归测试：目录变体——删除目录 /d → 重建 /d 及其子项 → 清空回收站，新子树不得被删。
func TestTrashPurgeKeepsActiveSubtreeAtSamePath(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	oldDir := seedDir(t, srv, "/d")
	seedFile(t, srv, "/d/a.png", "x")
	deleteResource(t, srv, admin, oldDir.ID)

	freshDir := seedDir(t, srv, "/d")
	freshInner := seedFile(t, srv, "/d/a.png", "y")

	if rec := request(t, srv, http.MethodDelete, "/api/trash", nil, admin); rec.Code != http.StatusNoContent {
		t.Fatalf("清空回收站状态码 = %d, 期望 204, 响应: %s", rec.Code, rec.Body.String())
	}

	if _, err := srv.store.GetByID(t.Context(), freshDir.ID); err != nil {
		t.Fatalf("活跃目录记录被误删: %v", err)
	}
	if _, err := srv.store.GetByID(t.Context(), freshInner.ID); err != nil {
		t.Fatalf("活跃子项记录被误删: %v", err)
	}
	if data, err := os.ReadFile(srv.absPath("/d/a.png")); err != nil || string(data) != "y" {
		t.Errorf("活跃文件内容被破坏: %q, err = %v", data, err)
	}
}

// 回归测试：单个彻底清除在原路径被活跃记录占用时返回 409，且现有文件不被破坏。
func TestTrashPurgeConflictWithActiveResource(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	old := seedFile(t, srv, "/logo.png", "old")
	deleteResource(t, srv, admin, old.ID)

	seedFile(t, srv, "/logo.png", "fresh")

	if rec := request(t, srv, http.MethodDelete, "/api/trash/"+old.ID, nil, admin); rec.Code != http.StatusConflict {
		t.Fatalf("状态码 = %d, 期望 409, 响应: %s", rec.Code, rec.Body.String())
	}

	if data, err := os.ReadFile(srv.absPath("/logo.png")); err != nil || string(data) != "fresh" {
		t.Errorf("现有文件被破坏: %q, err = %v", data, err)
	}
	// 冲突时回收站条目保留，管理员可先还原改名或另择路径处理。
	if _, err := srv.store.GetDeleted(t.Context(), old.ID); err != nil {
		t.Errorf("冲突后回收站条目应保留: %v", err)
	}
	// 冲突条目仍占用回收站目录。
	mustExist(t, filepath.Join(srv.cfg.DataDir, config.TrashDirName, old.ID))
}
