package store

import (
	"context"
	"errors"
	"testing"
	"time"

	"nutvault/internal/model"
)

// recordAudit 写入一条测试日志。
func recordAudit(t *testing.T, s *Store, userID int64, username, action, target, result string, at time.Time) {
	t.Helper()
	if err := s.RecordAudit(context.Background(), &AuditEntry{
		UserID: userID, Username: username, Action: action,
		Target: target, Result: result, At: at,
	}); err != nil {
		t.Fatalf("写入操作日志失败: %v", err)
	}
}

func TestRecordAndListAudit(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()
	at := time.Date(2026, 12, 6, 10, 0, 0, 0, time.UTC)

	detail := "补充说明"
	if err := s.RecordAudit(ctx, &AuditEntry{
		UserID: 1, Username: "admin", Action: ActionResourceDelete,
		Target: "/素材/logo.png", Result: ResultOK, Detail: &detail, At: at,
	}); err != nil {
		t.Fatalf("写入操作日志失败: %v", err)
	}

	res, err := s.ListAudit(ctx, AuditParams{})
	if err != nil {
		t.Fatalf("查询操作日志失败: %v", err)
	}
	if len(res.Items) != 1 || res.HasMore || res.NextCursor != "" {
		t.Fatalf("结果 = %d 条, has_more = %v", len(res.Items), res.HasMore)
	}

	entry := res.Items[0]
	if entry.UserID != 1 || entry.Username != "admin" || entry.Action != ActionResourceDelete {
		t.Errorf("条目 = %+v", entry)
	}
	if entry.Target != "/素材/logo.png" || entry.Result != ResultOK {
		t.Errorf("条目 = %+v", entry)
	}
	if entry.Detail == nil || *entry.Detail != detail {
		t.Errorf("detail = %v", entry.Detail)
	}
	if !entry.At.Equal(at) {
		t.Errorf("at = %v, 期望 %v", entry.At, at)
	}

	// detail 为空时存为 NULL。
	recordAudit(t, s, 2, "alice", ActionAuthLogin, "alice", ResultError, at.Add(time.Minute))
	res, err = s.ListAudit(ctx, AuditParams{})
	if err != nil {
		t.Fatalf("查询操作日志失败: %v", err)
	}
	if len(res.Items) != 2 || res.Items[0].Detail != nil {
		t.Errorf("最新条目 = %+v", res.Items[0])
	}
}

func TestListAuditOrderAndPaging(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()
	base := time.Date(2026, 12, 6, 10, 0, 0, 0, time.UTC)

	for i := 0; i < 5; i++ {
		recordAudit(t, s, 1, "admin", ActionResourceCreate, "/a"+string(rune('0'+i)), ResultOK, base.Add(time.Duration(i)*time.Minute))
	}

	// 按 id 倒序，即最新的在前。
	first, err := s.ListAudit(ctx, AuditParams{Limit: 2})
	if err != nil {
		t.Fatalf("首页查询失败: %v", err)
	}
	if len(first.Items) != 2 || !first.HasMore || first.NextCursor == "" {
		t.Fatalf("首页 = %d 条, has_more = %v", len(first.Items), first.HasMore)
	}
	if first.Items[0].Target != "/a4" || first.Items[1].Target != "/a3" {
		t.Errorf("首页顺序 = %s, %s", first.Items[0].Target, first.Items[1].Target)
	}

	second, err := s.ListAudit(ctx, AuditParams{Limit: 2, Cursor: first.NextCursor})
	if err != nil {
		t.Fatalf("第二页查询失败: %v", err)
	}
	if second.Items[0].Target != "/a2" || second.Items[1].Target != "/a1" {
		t.Errorf("第二页顺序 = %s, %s", second.Items[0].Target, second.Items[1].Target)
	}

	third, err := s.ListAudit(ctx, AuditParams{Limit: 2, Cursor: second.NextCursor})
	if err != nil {
		t.Fatalf("第三页查询失败: %v", err)
	}
	if len(third.Items) != 1 || third.HasMore || third.NextCursor != "" {
		t.Errorf("末页 = %d 条, has_more = %v", len(third.Items), third.HasMore)
	}
}

func TestListAuditFilters(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()
	base := time.Date(2026, 12, 6, 10, 0, 0, 0, time.UTC)

	recordAudit(t, s, 1, "admin", ActionResourceDelete, "/a", ResultOK, base)
	recordAudit(t, s, 2, "alice", ActionResourceDelete, "/b", ResultOK, base.Add(time.Hour))
	recordAudit(t, s, 2, "alice", ActionAuthLogin, "alice", ResultOK, base.Add(2*time.Hour))

	// 按操作人。
	userID := int64(2)
	byUser, err := s.ListAudit(ctx, AuditParams{UserID: &userID})
	if err != nil || len(byUser.Items) != 2 {
		t.Errorf("按操作人 = %d 条, err = %v", len(byUser.Items), err)
	}

	// 按动作。
	byAction, err := s.ListAudit(ctx, AuditParams{Action: ActionResourceDelete})
	if err != nil || len(byAction.Items) != 2 {
		t.Errorf("按动作 = %d 条, err = %v", len(byAction.Items), err)
	}

	// 按时间区间。
	from := base.Add(30 * time.Minute)
	to := base.Add(90 * time.Minute)
	byTime, err := s.ListAudit(ctx, AuditParams{From: &from, To: &to})
	if err != nil || len(byTime.Items) != 1 || byTime.Items[0].Target != "/b" {
		t.Errorf("按时间 = %d 条, err = %v", len(byTime.Items), err)
	}

	// 组合条件。
	combined, err := s.ListAudit(ctx, AuditParams{UserID: &userID, Action: ActionAuthLogin})
	if err != nil || len(combined.Items) != 1 || combined.Items[0].Username != "alice" {
		t.Errorf("组合条件 = %d 条, err = %v", len(combined.Items), err)
	}

	// 无匹配。
	none, err := s.ListAudit(ctx, AuditParams{Action: ActionTrashPurge})
	if err != nil || len(none.Items) != 0 {
		t.Errorf("无匹配 = %d 条, err = %v", len(none.Items), err)
	}
}

func TestListAuditInvalidParams(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	if _, err := s.ListAudit(ctx, AuditParams{Limit: MaxAuditLimit + 1}); !errors.Is(err, ErrInvalidParam) {
		t.Errorf("limit 越界错误 = %v, 期望 ErrInvalidParam", err)
	}
	if _, err := s.ListAudit(ctx, AuditParams{Limit: -1}); !errors.Is(err, ErrInvalidParam) {
		t.Errorf("limit 为负错误 = %v, 期望 ErrInvalidParam", err)
	}
	if _, err := s.ListAudit(ctx, AuditParams{Cursor: "not-base64!!"}); !errors.Is(err, ErrInvalidCursor) {
		t.Errorf("非法游标错误 = %v, 期望 ErrInvalidCursor", err)
	}
	if _, err := s.ListAudit(ctx, AuditParams{Cursor: "YWJj"}); !errors.Is(err, ErrInvalidCursor) {
		t.Errorf("非数字游标错误 = %v, 期望 ErrInvalidCursor", err)
	}

	// limit 为 0 使用默认值。
	if _, err := s.ListAudit(ctx, AuditParams{Limit: 0}); err != nil {
		t.Errorf("limit 为 0 时应使用默认值: %v", err)
	}
}

func TestAuditUsesFixedWidthTime(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()
	at := time.Date(2026, 12, 6, 13, 58, 5, 344770300, time.UTC)

	recordAudit(t, s, 1, "admin", ActionUserCreate, "alice", ResultOK, at)

	var stored string
	if err := s.db.QueryRowContext(ctx, `SELECT at FROM audit_logs`).Scan(&stored); err != nil {
		t.Fatalf("读取 at 失败: %v", err)
	}
	if stored != model.FormatTime(at) {
		t.Errorf("库中 at = %q, 期望 %q", stored, model.FormatTime(at))
	}
}
