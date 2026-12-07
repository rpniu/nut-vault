package store

import (
	"context"
	"errors"
	"testing"
	"time"

	"nutvault/internal/model"
)

func TestUploadSessionCRUD(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()
	now := model.Now()

	sess := &UploadSession{
		UploadID:    "u-abc",
		Filename:    "logo.png",
		TargetPath:  "/素材",
		Size:        10 << 20,
		TotalChunks: 2,
		OnConflict:  "reject",
		Hash:        model.HashPrefix + "abc",
		UserID:      7,
		Username:    "alice",
		CreatedAt:   now,
		ExpiresAt:   now.Add(24 * time.Hour),
	}
	if err := s.CreateUploadSession(ctx, sess); err != nil {
		t.Fatalf("保存会话失败: %v", err)
	}

	got, err := s.GetUploadSession(ctx, "u-abc")
	if err != nil {
		t.Fatalf("读取会话失败: %v", err)
	}
	if got.Filename != sess.Filename || got.TargetPath != sess.TargetPath || got.Size != sess.Size ||
		got.TotalChunks != sess.TotalChunks || got.OnConflict != sess.OnConflict || got.Hash != sess.Hash ||
		got.UserID != sess.UserID || got.Username != sess.Username {
		t.Errorf("读取结果 = %+v", got)
	}
	if !got.CreatedAt.Equal(sess.CreatedAt) || !got.ExpiresAt.Equal(sess.ExpiresAt) {
		t.Errorf("时间字段 = %v / %v", got.CreatedAt, got.ExpiresAt)
	}

	if err := s.DeleteUploadSession(ctx, "u-abc"); err != nil {
		t.Fatalf("删除会话失败: %v", err)
	}
	if _, err := s.GetUploadSession(ctx, "u-abc"); !errors.Is(err, ErrNotFound) {
		t.Errorf("删除后读取错误 = %v, 期望 ErrNotFound", err)
	}
	// 重复删除不报错。
	if err := s.DeleteUploadSession(ctx, "u-abc"); err != nil {
		t.Errorf("重复删除失败: %v", err)
	}
}

func TestListExpiredUploadSessions(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()
	base := time.Date(2026, 12, 6, 10, 0, 0, 0, time.UTC)

	expiries := map[string]time.Time{
		"u-1": base.Add(1 * time.Hour),
		"u-2": base.Add(25 * time.Hour),
		"u-3": base.Add(2 * time.Hour),
	}
	for id, expiresAt := range expiries {
		sess := &UploadSession{
			UploadID: id, Filename: "a.bin", TargetPath: "/", Size: 10, TotalChunks: 1,
			OnConflict: "reject", UserID: 1, Username: "alice",
			CreatedAt: base, ExpiresAt: expiresAt,
		}
		if err := s.CreateUploadSession(ctx, sess); err != nil {
			t.Fatalf("保存会话 %s 失败: %v", id, err)
		}
	}

	ids, err := s.ListExpiredUploadSessions(ctx, base.Add(24*time.Hour))
	if err != nil {
		t.Fatalf("列出过期会话失败: %v", err)
	}
	if len(ids) != 2 || ids[0] != "u-1" || ids[1] != "u-3" {
		t.Errorf("过期会话 = %v, 期望 [u-1 u-3]（按过期时间升序）", ids)
	}

	none, err := s.ListExpiredUploadSessions(ctx, base)
	if err != nil || len(none) != 0 {
		t.Errorf("无过期会话时应为空, 得到 %v, err = %v", none, err)
	}
}
