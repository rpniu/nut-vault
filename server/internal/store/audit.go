package store

import (
	"context"
	"encoding/base64"
	"fmt"
	"strconv"
	"time"
	"unicode/utf8"

	"nutvault/internal/model"
)

// maxAuditFieldRunes 是操作日志各文本字段的长度上限（按字符计）。
const maxAuditFieldRunes = 256

// truncateRunes 按字符截断字符串，超长时截掉尾部。
func truncateRunes(s string, max int) string {
	if utf8.RuneCountInString(s) <= max {
		return s
	}
	return string([]rune(s)[:max])
}

// 操作日志的动作取值（契约「操作日志」一节）。
const (
	ActionResourceCreate     = "resource.create"
	ActionResourceUpdate     = "resource.update"
	ActionResourceDelete     = "resource.delete"
	ActionResourceMove       = "resource.move"
	ActionResourceTag        = "resource.tag"
	ActionPendingApprove     = "pending.approve"
	ActionPendingReject      = "pending.reject"
	ActionTrashRestore       = "trash.restore"
	ActionTrashPurge         = "trash.purge"
	ActionConsistencyResolve = "consistency.resolve"
	ActionUserCreate         = "user.create"
	ActionUserUpdate         = "user.update"
	ActionUserDelete         = "user.delete"
	ActionAuthLogin          = "auth.login"
)

// 操作结果取值。
const (
	ResultOK    = "ok"
	ResultError = "error"
)

// AuditEntry 是一条操作日志（决策 37）。
//
// 只记录写操作与校准动作，读操作不记录，避免日志膨胀。
type AuditEntry struct {
	ID       int64
	UserID   int64
	Username string
	Action   string
	// Target 是操作对象，通常为资源路径。
	Target string
	// Result 取 ok 或 error。
	Result string
	// Detail 是补充说明，可为空。
	Detail *string
	At     time.Time
}

// AuditParams 是操作日志的查询条件。
type AuditParams struct {
	// UserID 按操作人过滤，nil 表示不过滤。
	UserID *int64
	// Action 按动作过滤，空串表示不过滤。
	Action string
	// From 与 To 按时间过滤，nil 表示不过滤。
	From *time.Time
	To   *time.Time
	// Cursor 是上一页返回的 next_cursor。
	Cursor string
	// Limit 是每页条数，0 表示使用默认值。
	Limit int
}

// AuditResult 是操作日志的查询结果。
type AuditResult struct {
	Items      []*AuditEntry
	NextCursor string
	HasMore    bool
}

// 审计分页条数约束。
const (
	DefaultAuditLimit = 50
	MaxAuditLimit     = 200
)

// RecordAudit 写入一条操作日志。
//
// 各文本字段按字符截断到 maxAuditFieldRunes：未认证的登录失败会把提交的用户名原样
// 写入 target 与 username，不限制长度时单条日志可达请求体上限（1 MB），可被用来撑爆库。
func (s *Store) RecordAudit(ctx context.Context, e *AuditEntry) error {
	var detail any
	if e.Detail != nil {
		detail = truncateRunes(*e.Detail, maxAuditFieldRunes)
	}

	_, err := s.db.ExecContext(ctx, `
		INSERT INTO audit_logs (user_id, username, action, target, result, detail, at)
		VALUES (?, ?, ?, ?, ?, ?, ?)`,
		e.UserID, truncateRunes(e.Username, maxAuditFieldRunes), e.Action,
		truncateRunes(e.Target, maxAuditFieldRunes), e.Result, detail, model.FormatTime(e.At))
	if err != nil {
		return fmt.Errorf("写入操作日志失败: %w", err)
	}
	return nil
}

// ListAudit 按时间倒序分页查询操作日志。
func (s *Store) ListAudit(ctx context.Context, p AuditParams) (*AuditResult, error) {
	limit := p.Limit
	if limit == 0 {
		limit = DefaultAuditLimit
	}
	if limit < 1 || limit > MaxAuditLimit {
		return nil, fmt.Errorf("%w: limit 取值范围为 1~%d", ErrInvalidParam, MaxAuditLimit)
	}

	where := []string{"1 = 1"}
	var args []any

	if p.UserID != nil {
		where = append(where, "user_id = ?")
		args = append(args, *p.UserID)
	}
	if p.Action != "" {
		where = append(where, "action = ?")
		args = append(args, p.Action)
	}
	if p.From != nil {
		where = append(where, "at >= ?")
		args = append(args, model.FormatTime(*p.From))
	}
	if p.To != nil {
		where = append(where, "at <= ?")
		args = append(args, model.FormatTime(*p.To))
	}
	if p.Cursor != "" {
		id, err := decodeAuditCursor(p.Cursor)
		if err != nil {
			return nil, err
		}
		where = append(where, "id < ?")
		args = append(args, id)
	}

	query := `SELECT id, user_id, username, action, target, result, detail, at
		FROM audit_logs WHERE ` + joinAnd(where) + ` ORDER BY id DESC LIMIT ?`
	args = append(args, limit+1)

	rows, err := s.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("查询操作日志失败: %w", err)
	}
	defer rows.Close()

	items := []*AuditEntry{}
	for rows.Next() {
		var (
			e   AuditEntry
			at  string
			det *string
		)
		if err := rows.Scan(&e.ID, &e.UserID, &e.Username, &e.Action, &e.Target,
			&e.Result, &det, &at); err != nil {
			return nil, fmt.Errorf("扫描操作日志失败: %w", err)
		}
		e.Detail = det
		if e.At, err = model.ParseTime(at); err != nil {
			return nil, fmt.Errorf("解析 at 失败: %w", err)
		}
		items = append(items, &e)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("遍历操作日志失败: %w", err)
	}

	result := &AuditResult{HasMore: len(items) > limit}
	if result.HasMore {
		items = items[:limit]
	}
	result.Items = items
	if result.HasMore && len(items) > 0 {
		result.NextCursor = encodeAuditCursor(items[len(items)-1].ID)
	}
	return result, nil
}

// joinAnd 用 AND 连接条件片段。
func joinAnd(clauses []string) string {
	out := ""
	for i, c := range clauses {
		if i > 0 {
			out += " AND "
		}
		out += c
	}
	return out
}

func encodeAuditCursor(id int64) string {
	return base64.StdEncoding.EncodeToString([]byte(strconv.FormatInt(id, 10)))
}

func decodeAuditCursor(raw string) (int64, error) {
	data, err := base64.StdEncoding.DecodeString(raw)
	if err != nil {
		return 0, fmt.Errorf("%w: 游标无法解码", ErrInvalidCursor)
	}
	id, err := strconv.ParseInt(string(data), 10, 64)
	if err != nil {
		return 0, fmt.Errorf("%w: 游标无法解析", ErrInvalidCursor)
	}
	return id, nil
}
