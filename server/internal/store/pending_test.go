package store

import (
	"context"
	"errors"
	"testing"
	"time"

	"nutvault/internal/model"
)

func newPending(id, name, targetPath string, size int64, uploadedAt time.Time) *PendingItem {
	return &PendingItem{
		ID:          id,
		Name:        name,
		TargetPath:  targetPath,
		Size:        size,
		Kind:        string(model.KindOf(name)),
		MIME:        model.MIMEOf(name),
		Hash:        model.HashPrefix + id,
		StorageName: id,
		UploaderID:  3,
		Uploader:    "alice",
		UploadedAt:  uploadedAt,
	}
}

func TestPendingCRUD(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()
	base := time.Date(2026, 12, 6, 10, 0, 0, 0, time.UTC)

	first := newPending("p1", "poster.jpg", "/素材", 2048, base.Add(time.Hour))
	second := newPending("p2", "notes.txt", "/", 1024, base)

	if err := s.CreatePending(ctx, first); err != nil {
		t.Fatalf("保存待审核项失败: %v", err)
	}
	if err := s.CreatePending(ctx, second); err != nil {
		t.Fatalf("保存待审核项失败: %v", err)
	}

	got, err := s.GetPending(ctx, "p1")
	if err != nil {
		t.Fatalf("读取待审核项失败: %v", err)
	}
	if got.Name != "poster.jpg" || got.TargetPath != "/素材" || got.Size != 2048 ||
		got.Kind != "image" || got.StorageName != "p1" || got.Uploader != "alice" {
		t.Errorf("读取结果 = %+v", got)
	}
	if !got.UploadedAt.Equal(first.UploadedAt) {
		t.Errorf("uploaded_at = %v, 期望 %v", got.UploadedAt, first.UploadedAt)
	}

	// 列表按上传时间升序。
	list, err := s.ListPending(ctx)
	if err != nil {
		t.Fatalf("列出待审核项失败: %v", err)
	}
	if len(list) != 2 || list[0].ID != "p2" || list[1].ID != "p1" {
		t.Errorf("列表顺序 = %v, 期望 [p2 p1]", list)
	}

	count, totalSize, err := s.CountPending(ctx)
	if err != nil {
		t.Fatalf("统计待审核失败: %v", err)
	}
	if count != 2 || totalSize != 3072 {
		t.Errorf("统计 = %d / %d, 期望 2 / 3072", count, totalSize)
	}

	if err := s.DeletePending(ctx, "p1"); err != nil {
		t.Fatalf("删除待审核项失败: %v", err)
	}
	if _, err := s.GetPending(ctx, "p1"); !errors.Is(err, ErrNotFound) {
		t.Errorf("删除后读取错误 = %v, 期望 ErrNotFound", err)
	}
	if err := s.DeletePending(ctx, "p1"); err != nil {
		t.Errorf("重复删除失败: %v", err)
	}

	count, totalSize, err = s.CountPending(ctx)
	if err != nil || count != 1 || totalSize != 1024 {
		t.Errorf("删除后统计 = %d / %d, err = %v", count, totalSize, err)
	}
}

func TestCountPendingEmpty(t *testing.T) {
	s := openTestStore(t)
	count, totalSize, err := s.CountPending(context.Background())
	if err != nil || count != 0 || totalSize != 0 {
		t.Errorf("空表统计 = %d / %d, err = %v", count, totalSize, err)
	}
}
