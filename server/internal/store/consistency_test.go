package store

import (
	"context"
	"testing"
	"time"
)

func TestConsistencyIgnoredPaths(t *testing.T) {
	s, err := OpenMemory("consistency_ignored")
	if err != nil {
		t.Fatalf("打开内存库失败: %v", err)
	}
	defer s.Close()

	ctx := context.Background()
	now := time.Date(2026, 12, 23, 10, 0, 0, 0, time.UTC)

	if err := s.IgnoreConsistencyPath(ctx, "/orphan.txt", "admin", now); err != nil {
		t.Fatalf("IgnoreConsistencyPath 失败: %v", err)
	}
	if err := s.IgnoreConsistencyPath(ctx, "/dir/a.png", "admin", now); err != nil {
		t.Fatalf("IgnoreConsistencyPath 第二个路径失败: %v", err)
	}

	got, err := s.ListIgnoredConsistencyPaths(ctx)
	if err != nil {
		t.Fatalf("ListIgnoredConsistencyPaths 失败: %v", err)
	}
	if len(got) != 2 {
		t.Fatalf("忽略数量 = %d, 期望 2", len(got))
	}
	if _, ok := got["/orphan.txt"]; !ok {
		t.Error("缺少 /orphan.txt")
	}

	if err := s.UnignoreConsistencyPath(ctx, "/orphan.txt"); err != nil {
		t.Fatalf("UnignoreConsistencyPath 失败: %v", err)
	}
	got, err = s.ListIgnoredConsistencyPaths(ctx)
	if err != nil {
		t.Fatalf("取消忽略后查询失败: %v", err)
	}
	if _, ok := got["/orphan.txt"]; ok {
		t.Error("/orphan.txt 应已被移除")
	}
	if len(got) != 1 {
		t.Fatalf("取消忽略后数量 = %d, 期望 1", len(got))
	}
}
