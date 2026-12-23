package store

import (
	"context"
	"fmt"
	"time"

	"nutvault/internal/model"
)

// IgnoreConsistencyPath 持久化记录被管理员忽略的一致性差异路径。
func (s *Store) IgnoreConsistencyPath(ctx context.Context, path, ignoredBy string, at time.Time) error {
	if path == "" {
		return ErrInvalidParam
	}
	_, err := s.db.ExecContext(
		ctx,
		`INSERT OR REPLACE INTO consistency_ignored (path, ignored_by, ignored_at) VALUES (?, ?, ?)`,
		path, ignoredBy, model.FormatTime(at),
	)
	if err != nil {
		return fmt.Errorf("写入一致性忽略记录失败: %w", err)
	}
	return nil
}

// UnignoreConsistencyPath 取消忽略指定路径，使其在下次扫描时重新列出。
func (s *Store) UnignoreConsistencyPath(ctx context.Context, path string) error {
	_, err := s.db.ExecContext(ctx, `DELETE FROM consistency_ignored WHERE path = ?`, path)
	if err != nil {
		return fmt.Errorf("删除一致性忽略记录失败: %w", err)
	}
	return nil
}

// ListIgnoredConsistencyPaths 返回全部已持久化忽略的路径集合。
func (s *Store) ListIgnoredConsistencyPaths(ctx context.Context) (map[string]struct{}, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT path FROM consistency_ignored`)
	if err != nil {
		return nil, fmt.Errorf("查询一致性忽略记录失败: %w", err)
	}
	defer rows.Close()

	ignored := map[string]struct{}{}
	for rows.Next() {
		var path string
		if err := rows.Scan(&path); err != nil {
			return nil, fmt.Errorf("读取一致性忽略记录失败: %w", err)
		}
		ignored[path] = struct{}{}
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("遍历一致性忽略记录失败: %w", err)
	}
	return ignored, nil
}
