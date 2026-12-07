package store

import (
	"context"
	"fmt"
	"strings"

	"nutvault/internal/model"
)

// replaceTags 整体替换资源的标签集合，标签在写入前统一规范化（决策 42）。
func replaceTags(ctx context.Context, tx execer, resourceID string, tags []string) error {
	if _, err := tx.ExecContext(ctx,
		`DELETE FROM resource_tags WHERE resource_id = ?`, resourceID); err != nil {
		return fmt.Errorf("清空标签失败: %w", err)
	}

	for _, tag := range model.NormalizeTags(tags) {
		if _, err := tx.ExecContext(ctx,
			`INSERT INTO resource_tags (resource_id, tag) VALUES (?, ?)`, resourceID, tag); err != nil {
			return fmt.Errorf("写入标签失败: %w", err)
		}
	}
	return nil
}

// loadTags 批量填充资源的标签，避免逐条查询。
func (s *Store) loadTags(ctx context.Context, list []*model.Resource) error {
	if len(list) == 0 {
		return nil
	}

	placeholders := make([]string, len(list))
	args := make([]any, len(list))
	index := make(map[string]*model.Resource, len(list))
	for i, r := range list {
		placeholders[i] = "?"
		args[i] = r.ID
		index[r.ID] = r
	}

	rows, err := s.db.QueryContext(ctx,
		`SELECT resource_id, tag FROM resource_tags
		 WHERE resource_id IN (`+strings.Join(placeholders, ",")+`)
		 ORDER BY resource_id ASC, tag ASC`, args...)
	if err != nil {
		return fmt.Errorf("批量读取标签失败: %w", err)
	}
	defer rows.Close()

	for rows.Next() {
		var id, tag string
		if err := rows.Scan(&id, &tag); err != nil {
			return fmt.Errorf("扫描标签失败: %w", err)
		}
		if r, ok := index[id]; ok {
			r.Tags = append(r.Tags, tag)
		}
	}
	if err := rows.Err(); err != nil {
		return fmt.Errorf("遍历标签失败: %w", err)
	}
	return nil
}

// ListTags 返回库中已有标签，按使用次数降序、名称升序，
// 供输入时的自动补全使用（决策 42）。
func (s *Store) ListTags(ctx context.Context) ([]string, error) {
	rows, err := s.db.QueryContext(ctx, `
		SELECT t.tag, COUNT(*) AS uses
		FROM resource_tags t
		JOIN resources r ON r.id = t.resource_id AND r.deleted_at IS NULL
		GROUP BY t.tag
		ORDER BY uses DESC, t.tag ASC`)
	if err != nil {
		return nil, fmt.Errorf("列出标签失败: %w", err)
	}
	defer rows.Close()

	tags := []string{}
	for rows.Next() {
		var tag string
		var uses int
		if err := rows.Scan(&tag, &uses); err != nil {
			return nil, fmt.Errorf("扫描标签失败: %w", err)
		}
		tags = append(tags, tag)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("遍历标签失败: %w", err)
	}
	return tags, nil
}

// writeContentIndex 重写资源在全文索引中的内容行。
//
// 内容列只在此时写入，因此文件名的重命名与移动不影响内容索引。
func writeContentIndex(ctx context.Context, tx execer, id, content string) error {
	if _, err := tx.ExecContext(ctx,
		`DELETE FROM resource_fts WHERE resource_id = ?`, id); err != nil {
		return fmt.Errorf("清理内容索引失败: %w", err)
	}
	if _, err := tx.ExecContext(ctx,
		`INSERT INTO resource_fts (resource_id, content) VALUES (?, ?)`, id, content); err != nil {
		return fmt.Errorf("写入内容索引失败: %w", err)
	}
	return nil
}
