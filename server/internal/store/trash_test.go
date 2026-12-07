package store

import (
	"context"
	"errors"
	"testing"

	"nutvault/internal/model"
)

// deleteResource 软删除一个资源（目录连同子孙）。
func deleteResource(t *testing.T, s *Store, id string) {
	t.Helper()
	if _, err := s.SoftDeleteTree(context.Background(), id, "admin", id, model.Now()); err != nil {
		t.Fatalf("软删除 %s 失败: %v", id, err)
	}
}

func TestListTrashTopLevelOnly(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newDir("d1", "/素材"))
	mustCreate(t, s, newDir("d2", "/素材/活动"))
	mustCreate(t, s, newFile("f1", "/素材/活动/海报.png"))
	mustCreate(t, s, newFile("f2", "/其他.png"))

	deleteResource(t, s, "d1")
	deleteResource(t, s, "f2")

	items, totalSize, err := s.ListTrash(ctx)
	if err != nil {
		t.Fatalf("列出回收站失败: %v", err)
	}
	if len(items) != 2 {
		t.Fatalf("顶层条目数 = %d, 期望 2（目录与其子孙只算一项）", len(items))
	}

	byID := map[string]*TrashItem{}
	for _, item := range items {
		byID[item.ID] = item
	}
	dir, ok := byID["d1"]
	if !ok || dir.OriginalPath != "/素材" || dir.TrashPath != "d1" || dir.DeletedBy != "admin" {
		t.Errorf("目录条目 = %+v", dir)
	}
	if dir.DeletedAt.IsZero() {
		t.Error("条目缺少删除时间")
	}
	if _, ok := byID["f2"]; !ok {
		t.Error("缺少独立删除的文件条目")
	}
	if _, ok := byID["d2"]; ok {
		t.Error("子孙不应作为顶层条目出现")
	}

	// 总占用包含子孙。
	if totalSize != 0 {
		t.Errorf("total_size = %d, 期望 0（测试数据大小均为 0）", totalSize)
	}

	// 子孙随目录整树进入回收站，可按 ID 读取，但不作为顶层条目出现。
	if _, err := s.GetDeleted(ctx, "f1"); err != nil {
		t.Errorf("子孙应处于已删除状态: %v", err)
	}
}

func TestGetDeleted(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newFile("f1", "/a.png"))
	if _, err := s.GetDeleted(ctx, "f1"); !errors.Is(err, ErrNotFound) {
		t.Errorf("未删除资源读取错误 = %v, 期望 ErrNotFound", err)
	}

	deleteResource(t, s, "f1")
	got, err := s.GetDeleted(ctx, "f1")
	if err != nil {
		t.Fatalf("读取已删除资源失败: %v", err)
	}
	if got.Path != "/a.png" || got.DeletedBy != "admin" || got.TrashPath != "f1" {
		t.Errorf("已删除资源 = %+v", got)
	}
	if got.DeletedAt.IsZero() {
		t.Error("缺少删除时间")
	}
	if _, err := s.GetDeleted(ctx, "missing"); !errors.Is(err, ErrNotFound) {
		t.Errorf("不存在资源读取错误 = %v", err)
	}
}

func TestRestoreTree(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newDir("d1", "/素材"))
	mustCreate(t, s, newDir("d2", "/素材/活动"))
	mustCreate(t, s, newFile("f1", "/素材/活动/海报.png"))
	deleteResource(t, s, "d1")

	affected, err := s.RestoreTree(ctx, "d1", model.Now())
	if err != nil {
		t.Fatalf("还原失败: %v", err)
	}
	if affected != 3 {
		t.Errorf("还原条数 = %d, 期望 3", affected)
	}

	for _, id := range []string{"d1", "d2", "f1"} {
		if _, err := s.GetByID(ctx, id); err != nil {
			t.Errorf("资源 %s 未还原: %v", id, err)
		}
	}
	if _, err := s.GetDeleted(ctx, "d1"); !errors.Is(err, ErrNotFound) {
		t.Errorf("还原后仍可从回收站读取, err = %v", err)
	}

	// 未删除的资源不能还原。
	if _, err := s.RestoreTree(ctx, "d1", model.Now()); !errors.Is(err, ErrNotFound) {
		t.Errorf("重复还原错误 = %v, 期望 ErrNotFound", err)
	}
}

func TestPurgeTree(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newDir("d1", "/素材"))
	mustCreate(t, s, newFile("f1", "/素材/a.png"))
	mustCreate(t, s, newFile("f2", "/其他.png"))

	// 关联数据：标签与托管密码应随记录一并删除。
	tagged := newFile("f1", "/素材/a.png")
	tagged.Tags = []string{"素材"}
	if err := s.Update(ctx, tagged); err != nil {
		t.Fatalf("设置标签失败: %v", err)
	}
	if err := s.PutSecret(ctx, "f1", &Secret{
		Cipher: "aes-256-gcm", KDF: "pbkdf2-sha256", Iterations: 1000,
		Salt: "c2FsdA==", Nonce: "bm9uY2U=", Ciphertext: "Y2lwaGVy", UpdatedAt: model.Now(),
	}); err != nil {
		t.Fatalf("保存托管密码失败: %v", err)
	}

	deleteResource(t, s, "d1")

	affected, err := s.PurgeTree(ctx, "d1")
	if err != nil {
		t.Fatalf("彻底删除失败: %v", err)
	}
	if affected != 2 {
		t.Errorf("删除条数 = %d, 期望 2", affected)
	}

	if _, err := s.GetDeleted(ctx, "d1"); !errors.Is(err, ErrNotFound) {
		t.Errorf("记录仍存在, err = %v", err)
	}
	if _, err := s.GetSecret(ctx, "f1"); !errors.Is(err, ErrNotFound) {
		t.Errorf("托管密码未随记录删除, err = %v", err)
	}
	var tags int
	if err := s.db.QueryRowContext(ctx,
		`SELECT COUNT(*) FROM resource_tags WHERE resource_id = 'f1'`).Scan(&tags); err != nil {
		t.Fatalf("统计标签失败: %v", err)
	}
	if tags != 0 {
		t.Errorf("标签未随记录删除, 剩余 %d 条", tags)
	}

	// 范围外的资源不受影响。
	if _, err := s.GetByID(ctx, "f2"); err != nil {
		t.Errorf("范围外资源被误删: %v", err)
	}
	if _, err := s.PurgeTree(ctx, "d1"); !errors.Is(err, ErrNotFound) {
		t.Errorf("重复彻底删除错误 = %v", err)
	}
}

func TestListDeletedTree(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newDir("d1", "/素材"))
	mustCreate(t, s, newDir("d2", "/素材/活动"))
	mustCreate(t, s, newFile("f1", "/素材/活动/海报.png"))
	deleteResource(t, s, "d1")

	tree, err := s.ListDeletedTree(ctx, "d1")
	if err != nil {
		t.Fatalf("列出已删除子树失败: %v", err)
	}
	if len(tree) != 3 || tree[0].ID != "d1" {
		t.Fatalf("子树 = %d 条, 首项 = %s", len(tree), tree[0].ID)
	}

	if _, err := s.ListDeletedTree(ctx, "missing"); !errors.Is(err, ErrNotFound) {
		t.Errorf("不存在资源错误 = %v", err)
	}
}
