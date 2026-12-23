package api

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"

	"nutvault/internal/config"
	"nutvault/internal/model"
	"nutvault/internal/store"
)

func TestPurgeExpiredTrashDisabledByDefault(t *testing.T) {
	srv, au, clock := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)
	srv.cfg.TrashAutoPurgeDays = 0

	file := seedFile(t, srv, "/old.txt", "data")
	deleteResource(t, srv, admin, file.ID)

	// 将时钟拨后一年，默认关闭（0 天）时也不应清理。
	clock.Advance(365 * 24 * time.Hour)

	purged, err := srv.PurgeExpiredTrash(context.Background())
	if err != nil {
		t.Fatalf("PurgeExpiredTrash 失败: %v", err)
	}
	if purged != 0 {
		t.Fatalf("期望清理 0 项，实际 %d", purged)
	}
	items, _, err := srv.store.ListTrash(context.Background())
	if err != nil || len(items) != 1 {
		t.Fatalf("回收站条目应保留，items=%d err=%v", len(items), err)
	}
}

func TestPurgeExpiredTrash(t *testing.T) {
	srv, au, clock := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)
	srv.cfg.TrashAutoPurgeDays = 30

	t0 := clock.now
	oldFile := seedFile(t, srv, "/old.txt", "old-content")
	deleteResource(t, srv, admin, oldFile.ID)

	newFile := seedFile(t, srv, "/recent.txt", "recent-content")
	deleteResource(t, srv, admin, newFile.ID)

	// 将旧条目删除时间调整为 31 天前，新条目为 5 天前。
	oldDeletedAt := t0.AddDate(0, 0, -31)
	newDeletedAt := t0.AddDate(0, 0, -5)
	if _, err := srv.store.DB().Exec(
		`UPDATE resources SET deleted_at = ? WHERE id = ?`,
		model.FormatTime(oldDeletedAt), oldFile.ID,
	); err != nil {
		t.Fatalf("更新旧条目 deleted_at 失败: %v", err)
	}
	if _, err := srv.store.DB().Exec(
		`UPDATE resources SET deleted_at = ? WHERE id = ?`,
		model.FormatTime(newDeletedAt), newFile.ID,
	); err != nil {
		t.Fatalf("更新新条目 deleted_at 失败: %v", err)
	}

	purged, err := srv.PurgeExpiredTrash(context.Background())
	if err != nil {
		t.Fatalf("PurgeExpiredTrash 失败: %v", err)
	}
	if purged != 1 {
		t.Fatalf("期望清理 1 项，实际 %d", purged)
	}

	// 旧条目物理文件与记录均已删除，新条目保留。
	oldTrashAbs := filepath.Join(srv.cfg.RuntimeRoot(), config.TrashDirName, oldFile.ID)
	if _, err := os.Stat(oldTrashAbs); !os.IsNotExist(err) {
		t.Errorf("旧条目物理文件应已删除, err=%v", err)
	}
	items, _, err := srv.store.ListTrash(context.Background())
	if err != nil {
		t.Fatalf("ListTrash 失败: %v", err)
	}
	if len(items) != 1 || items[0].ID != newFile.ID {
		t.Fatalf("回收站应仅剩 recent.txt, 实际=%+v", items)
	}

	// 审计日志记录了 system 执行的清理动作。
	res, err := srv.store.ListAudit(context.Background(), store.AuditParams{Action: store.ActionTrashPurge})
	if err != nil {
		t.Fatalf("ListAudit 失败: %v", err)
	}
	if len(res.Items) != 1 || res.Items[0].Username != "system" {
		t.Errorf("期望 1 条 system 清理审计日志, 实际=%+v", res.Items)
	}
}
