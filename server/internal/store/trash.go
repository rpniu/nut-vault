package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"

	"nutvault/internal/model"
)

// TrashItem 是回收站中的一个顶层条目（决策 7、8、35）。
//
// 目录被删除时连同子孙整树移入回收站，子孙不单独出现在列表中。
type TrashItem struct {
	ID   string
	Type model.Type
	Name string
	// OriginalPath 是删除前的路径，还原时据此落回。
	OriginalPath string
	Size         int64
	DeletedAt    time.Time
	DeletedBy    string
	// TrashPath 是资源在回收站中的相对路径，以正斜杠表示。
	TrashPath string
}

// ListTrash 返回回收站中的顶层条目，按删除时间倒序，以及回收站总占用字节数。
func (s *Store) ListTrash(ctx context.Context) ([]*TrashItem, int64, error) {
	rows, err := s.db.QueryContext(ctx, `
		SELECT r.id, r.type, r.name, r.path, r.size, r.deleted_at, r.deleted_by, r.trash_path
		FROM resources r
		WHERE r.deleted_at IS NOT NULL
		  AND NOT EXISTS (
		    SELECT 1 FROM resources p
		    WHERE p.path = r.parent_path AND p.deleted_at IS NOT NULL
		  )
		ORDER BY r.deleted_at DESC, r.id ASC`)
	if err != nil {
		return nil, 0, fmt.Errorf("列出回收站失败: %w", err)
	}
	defer rows.Close()

	items := []*TrashItem{}
	for rows.Next() {
		var (
			item      TrashItem
			typeStr   string
			deletedAt string
		)
		if err := rows.Scan(&item.ID, &typeStr, &item.Name, &item.OriginalPath, &item.Size,
			&deletedAt, &item.DeletedBy, &item.TrashPath); err != nil {
			return nil, 0, fmt.Errorf("扫描回收站条目失败: %w", err)
		}
		item.Type = model.Type(typeStr)
		if item.DeletedAt, err = model.ParseTime(deletedAt); err != nil {
			return nil, 0, fmt.Errorf("解析 deleted_at 失败: %w", err)
		}
		items = append(items, &item)
	}
	if err := rows.Err(); err != nil {
		return nil, 0, fmt.Errorf("遍历回收站条目失败: %w", err)
	}

	var totalSize int64
	if err := s.db.QueryRowContext(ctx,
		`SELECT COALESCE(SUM(size), 0) FROM resources WHERE deleted_at IS NOT NULL`).Scan(&totalSize); err != nil {
		return nil, 0, fmt.Errorf("统计回收站占用失败: %w", err)
	}
	return items, totalSize, nil
}

// GetDeleted 按 ID 读取已删除的资源记录，不存在或未删除时返回 ErrNotFound。
func (s *Store) GetDeleted(ctx context.Context, id string) (*model.Resource, error) {
	row := s.db.QueryRowContext(ctx, `
		SELECT `+resourceColumns+`, r.deleted_at, r.deleted_by, r.trash_path
		FROM resources r WHERE r.id = ? AND r.deleted_at IS NOT NULL`, id)

	var (
		r         model.Resource
		typeStr   string
		kindStr   string
		encrypted int
		createdAt string
		updatedAt string
		deletedAt string
		trashPath sql.NullString
	)
	err := row.Scan(
		&r.ID, &typeStr, &r.Name, &r.Path, &r.ParentPath, &kindStr, &r.MIME,
		&r.Size, &r.Hash, &encrypted, &createdAt, &updatedAt,
		&deletedAt, &r.DeletedBy, &trashPath,
	)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("读取已删除资源失败: %w", err)
	}

	r.Type = model.Type(typeStr)
	r.Kind = model.Kind(kindStr)
	r.Encrypted = encrypted != 0
	r.Tags = []string{}
	r.TrashPath = trashPath.String
	if r.CreatedAt, err = model.ParseTime(createdAt); err != nil {
		return nil, fmt.Errorf("解析 created_at 失败: %w", err)
	}
	if r.UpdatedAt, err = model.ParseTime(updatedAt); err != nil {
		return nil, fmt.Errorf("解析 updated_at 失败: %w", err)
	}
	if r.DeletedAt, err = model.ParseTime(deletedAt); err != nil {
		return nil, fmt.Errorf("解析 deleted_at 失败: %w", err)
	}
	return &r, nil
}

// RestoreTree 清除资源及其全部子孙的删除标记。返回被还原的记录数。
func (s *Store) RestoreTree(ctx context.Context, id string, at time.Time) (int, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return 0, fmt.Errorf("开启事务失败: %w", err)
	}
	defer tx.Rollback()

	var path string
	err = tx.QueryRowContext(ctx,
		`SELECT path FROM resources WHERE id = ? AND deleted_at IS NOT NULL`, id).Scan(&path)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, ErrNotFound
	}
	if err != nil {
		return 0, fmt.Errorf("读取资源路径失败: %w", err)
	}

	res, err := tx.ExecContext(ctx, `
		UPDATE resources
		SET deleted_at = NULL, deleted_by = NULL, trash_path = NULL, updated_at = ?
		WHERE deleted_at IS NOT NULL AND (path = ? OR path LIKE ? ESCAPE '\')`,
		model.FormatTime(at), path, likePrefix(path))
	if err != nil {
		return 0, fmt.Errorf("还原资源失败: %w", err)
	}
	affected, err := res.RowsAffected()
	if err != nil {
		return 0, fmt.Errorf("读取影响行数失败: %w", err)
	}

	if err := tx.Commit(); err != nil {
		return 0, fmt.Errorf("提交事务失败: %w", err)
	}
	return int(affected), nil
}

// PurgeTree 彻底删除资源及其全部子孙的记录。返回被删除的记录数。
//
// 关联的标签与托管密码随外键一并删除。
//
// 删除范围必须带 deleted_at IS NOT NULL：唯一索引 idx_resources_active_path 只约束
// 活跃记录（store.go），资源进回收站后原路径即被释放，可以被新资源重新占用。若此处
// 不过滤，清空回收站会把同路径的活跃记录连同其标签与托管密码一并删掉，物理文件则留在
// 磁盘上成为孤儿。还原（RestoreTree）与软删除（SoftDeleteTree）都带该过滤，此处与
// 它们保持一致。
func (s *Store) PurgeTree(ctx context.Context, id string) (int, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return 0, fmt.Errorf("开启事务失败: %w", err)
	}
	defer tx.Rollback()

	var path string
	err = tx.QueryRowContext(ctx,
		`SELECT path FROM resources WHERE id = ? AND deleted_at IS NOT NULL`, id).Scan(&path)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, ErrNotFound
	}
	if err != nil {
		return 0, fmt.Errorf("读取资源路径失败: %w", err)
	}

	res, err := tx.ExecContext(ctx,
		`DELETE FROM resources WHERE deleted_at IS NOT NULL AND (path = ? OR path LIKE ? ESCAPE '\')`, path, likePrefix(path))
	if err != nil {
		return 0, fmt.Errorf("彻底删除资源失败: %w", err)
	}
	affected, err := res.RowsAffected()
	if err != nil {
		return 0, fmt.Errorf("读取影响行数失败: %w", err)
	}

	if err := tx.Commit(); err != nil {
		return 0, fmt.Errorf("提交事务失败: %w", err)
	}
	return int(affected), nil
}

// ListDeletedTree 列出已删除资源及其全部子孙，用于彻底清除前清理缩略图等附属数据。
func (s *Store) ListDeletedTree(ctx context.Context, id string) ([]*model.Resource, error) {
	root, err := s.GetDeleted(ctx, id)
	if err != nil {
		return nil, err
	}

	rows, err := s.db.QueryContext(ctx,
		`SELECT `+resourceColumns+` FROM resources r
		 WHERE r.deleted_at IS NOT NULL AND r.path LIKE ? ESCAPE '\'
		 ORDER BY r.path ASC`, likePrefix(root.Path))
	if err != nil {
		return nil, fmt.Errorf("列出已删除子孙失败: %w", err)
	}
	defer rows.Close()

	list := []*model.Resource{root}
	for rows.Next() {
		r, err := scanResource(rows)
		if err != nil {
			return nil, fmt.Errorf("扫描已删除子孙失败: %w", err)
		}
		list = append(list, r)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("遍历已删除子孙失败: %w", err)
	}
	return list, nil
}
