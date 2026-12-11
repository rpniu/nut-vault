package api

import (
	"net/http"
	"os"
	"testing"
)

// TestResolveRejectsStaleDiskOnly 扫描之后同名路径已被登记时，按旧差异 ID 删除文件
// 会删掉刚登记的新文件，必须拒绝。
func TestResolveRejectsStaleDiskOnly(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	seedDir(t, srv, "/素材")
	if err := os.WriteFile(srv.absPath("/素材/stray.png"), []byte("stray"), 0o644); err != nil {
		t.Fatalf("写入文件失败: %v", err)
	}

	diff := findDiff(scanDiffs(t, srv, admin), diffDiskOnly, "/素材/stray.png")
	if diff == nil {
		t.Fatal("缺少 disk_only 差异")
	}
	id := int(diff["id"].(float64))

	// 扫描之后有人登记了同名资源。
	seedFile(t, srv, "/素材/stray.png", "new")

	rec := resolve(t, srv, admin, id, actionDeleteFile)
	if rec.Code != http.StatusConflict {
		t.Fatalf("状态码 = %d, 期望 409, 响应: %s", rec.Code, rec.Body.String())
	}
	mustExist(t, srv.absPath("/素材/stray.png"))
	if _, err := srv.store.GetByPath(t.Context(), "/素材/stray.png"); err != nil {
		t.Errorf("记录不应被删除: %v", err)
	}
}

// TestResolveRejectsVanishedDiskFile 扫描之后磁盘文件已消失时，登记应被拒绝。
func TestResolveRejectsVanishedDiskFile(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	if err := os.WriteFile(srv.absPath("/stray.png"), []byte("stray"), 0o644); err != nil {
		t.Fatalf("写入文件失败: %v", err)
	}
	diff := findDiff(scanDiffs(t, srv, admin), diffDiskOnly, "/stray.png")
	if diff == nil {
		t.Fatal("缺少 disk_only 差异")
	}
	id := int(diff["id"].(float64))

	if err := os.Remove(srv.absPath("/stray.png")); err != nil {
		t.Fatalf("删除文件失败: %v", err)
	}

	rec := resolve(t, srv, admin, id, actionRegister)
	if rec.Code != http.StatusConflict {
		t.Fatalf("状态码 = %d, 期望 409, 响应: %s", rec.Code, rec.Body.String())
	}
}

// TestResolveRejectsStaleDBOnly 扫描之后文件已回到磁盘时，按旧差异 ID 删除记录会
// 误删已有文件的资源，必须拒绝。
func TestResolveRejectsStaleDBOnly(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	res := seedFile(t, srv, "/素材/logo.png", "x")
	if err := os.Remove(srv.absPath("/素材/logo.png")); err != nil {
		t.Fatalf("删除文件失败: %v", err)
	}

	diff := findDiff(scanDiffs(t, srv, admin), diffDBOnly, "/素材/logo.png")
	if diff == nil {
		t.Fatal("缺少 db_only 差异")
	}
	id := int(diff["id"].(float64))

	// 扫描之后文件被放回。
	if err := os.WriteFile(srv.absPath("/素材/logo.png"), []byte("x"), 0o644); err != nil {
		t.Fatalf("写回文件失败: %v", err)
	}

	rec := resolve(t, srv, admin, id, actionDeleteRecord)
	if rec.Code != http.StatusConflict {
		t.Fatalf("状态码 = %d, 期望 409, 响应: %s", rec.Code, rec.Body.String())
	}
	if _, err := srv.store.GetByID(t.Context(), res.ID); err != nil {
		t.Errorf("记录不应被删除: %v", err)
	}
}
