package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strings"
	"time"
	"unicode/utf8"

	"nutvault/internal/model"
)

// Create 插入一条资源记录及其标签，并同步全文索引。
//
// 目标路径已存在未删除资源时返回 ErrConflict。内容索引此时为空，
// 纯文本文件由调用方随后通过 SetContent 写入。
func (s *Store) Create(ctx context.Context, r *model.Resource) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("开启事务失败: %w", err)
	}
	defer tx.Rollback()

	taken, err := pathTaken(ctx, tx, r.Path, "")
	if err != nil {
		return err
	}
	if taken {
		return ErrConflict
	}

	_, err = tx.ExecContext(ctx, `
		INSERT INTO resources (id, type, name, path, parent_path, kind, mime, size, hash,
			encrypted, created_at, updated_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
		r.ID, string(r.Type), r.Name, r.Path, r.ParentPath, string(r.Kind), r.MIME,
		r.Size, r.Hash, boolToInt(r.Encrypted),
		model.FormatTime(r.CreatedAt), model.FormatTime(r.UpdatedAt),
	)
	if err != nil {
		return fmt.Errorf("插入资源失败: %w", err)
	}

	if err := replaceTags(ctx, tx, r.ID, r.Tags); err != nil {
		return err
	}

	return tx.Commit()
}

// GetByID 按 ID 读取未删除的资源。
func (s *Store) GetByID(ctx context.Context, id string) (*model.Resource, error) {
	row := s.db.QueryRowContext(ctx,
		`SELECT `+resourceColumns+` FROM resources r WHERE r.id = ? AND r.deleted_at IS NULL`, id)

	r, err := scanResource(row)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("读取资源失败: %w", err)
	}

	if err := s.loadTags(ctx, []*model.Resource{r}); err != nil {
		return nil, err
	}
	return r, nil
}

// GetByPath 按路径读取未删除的资源。
func (s *Store) GetByPath(ctx context.Context, path string) (*model.Resource, error) {
	row := s.db.QueryRowContext(ctx,
		`SELECT `+resourceColumns+` FROM resources r WHERE r.path = ? AND r.deleted_at IS NULL`, path)

	r, err := scanResource(row)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("读取资源失败: %w", err)
	}

	if err := s.loadTags(ctx, []*model.Resource{r}); err != nil {
		return nil, err
	}
	return r, nil
}

// FindByHash 按内容哈希查找未删除的资源，用于重复检测（决策 9）。
// 不存在时返回 ErrNotFound。
func (s *Store) FindByHash(ctx context.Context, hash string) (*model.Resource, error) {
	if hash == "" {
		return nil, ErrNotFound
	}
	row := s.db.QueryRowContext(ctx,
		`SELECT `+resourceColumns+` FROM resources r
		 WHERE r.hash = ? AND r.deleted_at IS NULL
		 ORDER BY r.created_at ASC, r.id ASC LIMIT 1`, hash)

	r, err := scanResource(row)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("按哈希查找资源失败: %w", err)
	}
	return r, nil
}

// PathExists 判断路径是否已被未删除的资源占用。
func (s *Store) PathExists(ctx context.Context, path string) (bool, error) {
	return pathTaken(ctx, s.db, path, "")
}

// Update 更新资源的可变字段（名称、路径、标签、加密标记、更新时间），并同步全文索引。
//
// 新路径被其他未删除资源占用时返回 ErrConflict。
func (s *Store) Update(ctx context.Context, r *model.Resource) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("开启事务失败: %w", err)
	}
	defer tx.Rollback()

	if err := updateResource(ctx, tx, r); err != nil {
		return err
	}

	// 内容索引不随名称、路径与标签变化，无需在此同步。
	return tx.Commit()
}

// updateResource 在给定事务内更新资源本身并同步标签，供 Update 与 MoveTree 共用。
func updateResource(ctx context.Context, tx *sql.Tx, r *model.Resource) error {
	taken, err := pathTaken(ctx, tx, r.Path, r.ID)
	if err != nil {
		return err
	}
	if taken {
		return ErrConflict
	}

	res, err := tx.ExecContext(ctx, `
		UPDATE resources
		SET name = ?, path = ?, parent_path = ?, kind = ?, mime = ?, size = ?, hash = ?,
		    encrypted = ?, updated_at = ?
		WHERE id = ? AND deleted_at IS NULL`,
		r.Name, r.Path, r.ParentPath, string(r.Kind), r.MIME, r.Size, r.Hash,
		boolToInt(r.Encrypted), model.FormatTime(r.UpdatedAt), r.ID,
	)
	if err != nil {
		return fmt.Errorf("更新资源失败: %w", err)
	}
	affected, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("读取影响行数失败: %w", err)
	}
	if affected == 0 {
		return ErrNotFound
	}

	if err := replaceTags(ctx, tx, r.ID, r.Tags); err != nil {
		return err
	}

	return nil
}

// SetContent 写入资源的内容索引，仅用于纯文本文件（决策 31）。
func (s *Store) SetContent(ctx context.Context, id, content string) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("开启事务失败: %w", err)
	}
	defer tx.Rollback()

	var exists int
	err = tx.QueryRowContext(ctx,
		`SELECT COUNT(*) FROM resources WHERE id = ? AND deleted_at IS NULL`, id).Scan(&exists)
	if err != nil {
		return fmt.Errorf("检查资源是否存在失败: %w", err)
	}
	if exists == 0 {
		return ErrNotFound
	}

	if err := writeContentIndex(ctx, tx, id, content); err != nil {
		return err
	}
	return tx.Commit()
}

// SoftDeleteTree 把资源标记为已删除；资源为目录时连同全部子孙一起标记（决策 8）。
//
// trashPath 是该资源在回收站中的位置，子孙的回收站路径为 trashPath 拼上相对子路径。
// 返回被标记的记录数。
func (s *Store) SoftDeleteTree(ctx context.Context, id, deletedBy, trashPath string, at time.Time) (int, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return 0, fmt.Errorf("开启事务失败: %w", err)
	}
	defer tx.Rollback()

	var path string
	err = tx.QueryRowContext(ctx,
		`SELECT path FROM resources WHERE id = ? AND deleted_at IS NULL`, id).Scan(&path)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, ErrNotFound
	}
	if err != nil {
		return 0, fmt.Errorf("读取资源路径失败: %w", err)
	}

	// substr 按字符计数（而非字节），因此前缀长度用字符数计算；
	// 路径恒以 / 开头，从第 prefixLen 个字符起即为相对子路径。
	prefixLen := utf8.RuneCountInString(path) + 1
	res, err := tx.ExecContext(ctx, `
		UPDATE resources
		SET deleted_at = ?, deleted_by = ?, trash_path = ? || substr(path, ?)
		WHERE deleted_at IS NULL AND (path = ? OR path LIKE ? ESCAPE '\')`,
		model.FormatTime(at), deletedBy, trashPath, prefixLen, path, likePrefix(path),
	)
	if err != nil {
		return 0, fmt.Errorf("标记删除失败: %w", err)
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

// UpdateSubtreePaths 把目录下的全部未删除子孙的路径前缀从 oldPath 改为 newPath。
//
// 用于目录的重命名与移动：物理目录树整体平移后，子孙记录的 path 与 parent_path
// 同步改写。目录自身不在改写范围内，由调用方通过 Update 更新。
// 返回被改写的记录数。
func (s *Store) UpdateSubtreePaths(ctx context.Context, oldPath, newPath string, at time.Time) (int, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return 0, fmt.Errorf("开启事务失败: %w", err)
	}
	defer tx.Rollback()

	affected, err := updateSubtreePaths(ctx, tx, oldPath, newPath, at)
	if err != nil {
		return 0, err
	}

	if err := tx.Commit(); err != nil {
		return 0, fmt.Errorf("提交事务失败: %w", err)
	}
	return affected, nil
}

// updateSubtreePaths 在给定事务内改写子树路径，供 UpdateSubtreePaths 与 MoveTree
// （需要与目录自身的更新落在同一事务）共用。
func updateSubtreePaths(ctx context.Context, tx *sql.Tx, oldPath, newPath string, at time.Time) (int, error) {
	// substr 按字符计数（而非字节），因此前缀长度用字符数计算。
	// 路径恒以 / 开头，从第 prefixLen 个字符起即为相对子路径。
	prefixLen := utf8.RuneCountInString(oldPath) + 1
	res, err := tx.ExecContext(ctx, `
		UPDATE resources
		SET path = ? || substr(path, ?),
		    parent_path = ? || substr(parent_path, ?),
		    updated_at = ?
		WHERE deleted_at IS NULL AND path LIKE ? ESCAPE '\'`,
		newPath, prefixLen, newPath, prefixLen, model.FormatTime(at), likePrefix(oldPath))
	if err != nil {
		return 0, fmt.Errorf("改写子树路径失败: %w", err)
	}
	affected, err := res.RowsAffected()
	if err != nil {
		return 0, fmt.Errorf("读取影响行数失败: %w", err)
	}
	return int(affected), nil
}

// MoveTree 在同一事务内更新目录自身并改写其全部未删除子孙的路径前缀。
//
// 目录移动必须原子完成：分两步提交时，若子孙改写失败而目录自身已提交，目录记录指向
// 新路径、子孙记录仍指向旧路径，而旧路径的物理目录已被移走，整树成为 db_only 差异
// （决策 1、5）。因此这里把两步放进同一事务，任一失败整体回滚，调用方只需把物理文件
// 移回原位即可回到一致状态。
//
// r.Path 必须已经是移动后的新路径；oldPath 是移动前的路径。返回被改写的子孙记录数，
// 目录自身不存在或已删除时返回 ErrNotFound。
func (s *Store) MoveTree(ctx context.Context, r *model.Resource, oldPath string, at time.Time) (int, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return 0, fmt.Errorf("开启事务失败: %w", err)
	}
	defer tx.Rollback()

	if err := updateResource(ctx, tx, r); err != nil {
		return 0, err
	}

	affected := 0
	if r.IsDir() {
		affected, err = updateSubtreePaths(ctx, tx, oldPath, r.Path, at)
		if err != nil {
			return 0, err
		}
	}

	if err := tx.Commit(); err != nil {
		return 0, fmt.Errorf("提交事务失败: %w", err)
	}
	return affected, nil
}

// ListDescendants 列出目录下的全部未删除子孙（不含目录自身），按路径排序。
func (s *Store) ListDescendants(ctx context.Context, path string) ([]*model.Resource, error) {
	rows, err := s.db.QueryContext(ctx,
		`SELECT `+resourceColumns+` FROM resources r
		 WHERE r.deleted_at IS NULL AND r.path LIKE ? ESCAPE '\'
		 ORDER BY r.path ASC`, likePrefix(path))
	if err != nil {
		return nil, fmt.Errorf("列出子孙资源失败: %w", err)
	}
	defer rows.Close()

	var list []*model.Resource
	for rows.Next() {
		r, err := scanResource(rows)
		if err != nil {
			return nil, fmt.Errorf("扫描子孙资源失败: %w", err)
		}
		list = append(list, r)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("遍历子孙资源失败: %w", err)
	}
	return list, nil
}

// ListAllActive 列出全部未删除资源，用于一致性扫描与统计。
//
// 十万级资源一次性载入内存可接受；扫描是低频操作，不做分页。
func (s *Store) ListAllActive(ctx context.Context) ([]*model.Resource, error) {
	rows, err := s.db.QueryContext(ctx,
		`SELECT `+resourceColumns+` FROM resources r WHERE r.deleted_at IS NULL ORDER BY r.path ASC`)
	if err != nil {
		return nil, fmt.Errorf("列出全部资源失败: %w", err)
	}
	defer rows.Close()

	list := []*model.Resource{}
	for rows.Next() {
		r, err := scanResource(rows)
		if err != nil {
			return nil, fmt.Errorf("扫描资源失败: %w", err)
		}
		list = append(list, r)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("遍历资源失败: %w", err)
	}
	return list, nil
}

// DeleteActiveTree 删除未删除资源及其全部子孙的记录。返回被删除的记录数。
//
// 用于一致性校准中「库有、磁盘无」的记录清理；物理文件本就不存在。
func (s *Store) DeleteActiveTree(ctx context.Context, id string) (int, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return 0, fmt.Errorf("开启事务失败: %w", err)
	}
	defer tx.Rollback()

	var path string
	err = tx.QueryRowContext(ctx,
		`SELECT path FROM resources WHERE id = ? AND deleted_at IS NULL`, id).Scan(&path)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, ErrNotFound
	}
	if err != nil {
		return 0, fmt.Errorf("读取资源路径失败: %w", err)
	}

	res, err := tx.ExecContext(ctx,
		`DELETE FROM resources WHERE path = ? OR path LIKE ? ESCAPE '\'`, path, likePrefix(path))
	if err != nil {
		return 0, fmt.Errorf("删除资源记录失败: %w", err)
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

// SetEncrypted 更新资源的加密标记。
//
// 加密压缩包在列目录树时即可识别，识别结果回写到记录中，供列表接口直接下发。
func (s *Store) SetEncrypted(ctx context.Context, id string, encrypted bool) error {
	if _, err := s.db.ExecContext(ctx,
		`UPDATE resources SET encrypted = ? WHERE id = ?`, boolToInt(encrypted), id); err != nil {
		return fmt.Errorf("更新加密标记失败: %w", err)
	}
	return nil
}

// CountChildren 统计目录的直接子项数量（不含已删除）。
func (s *Store) CountChildren(ctx context.Context, parentPath string) (int, error) {
	var n int
	err := s.db.QueryRowContext(ctx,
		`SELECT COUNT(*) FROM resources WHERE parent_path = ? AND deleted_at IS NULL`, parentPath).Scan(&n)
	if err != nil {
		return 0, fmt.Errorf("统计子项数量失败: %w", err)
	}
	return n, nil
}

// ResourceStats 是资源库的整体统计。
type ResourceStats struct {
	// Total 是未删除的资源总数（含目录）。
	Total int
	// TotalSize 是未删除资源的占用字节数。
	TotalSize int64
	// ByKind 是各类别文件数量，不含目录。
	ByKind map[string]int
}

// ResourceStats 统计未删除资源的数量、占用与类别分布。
func (s *Store) ResourceStats(ctx context.Context) (*ResourceStats, error) {
	stats := &ResourceStats{ByKind: map[string]int{}}

	if err := s.db.QueryRowContext(ctx,
		`SELECT COUNT(*), COALESCE(SUM(size), 0) FROM resources WHERE deleted_at IS NULL`).
		Scan(&stats.Total, &stats.TotalSize); err != nil {
		return nil, fmt.Errorf("统计资源失败: %w", err)
	}

	rows, err := s.db.QueryContext(ctx,
		`SELECT kind, COUNT(*) FROM resources
		 WHERE deleted_at IS NULL AND type = 'file' AND kind <> ''
		 GROUP BY kind`)
	if err != nil {
		return nil, fmt.Errorf("统计类别分布失败: %w", err)
	}
	defer rows.Close()

	for rows.Next() {
		var kind string
		var count int
		if err := rows.Scan(&kind, &count); err != nil {
			return nil, fmt.Errorf("扫描类别分布失败: %w", err)
		}
		stats.ByKind[kind] = count
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("遍历类别分布失败: %w", err)
	}
	return stats, nil
}

// CountActive 统计未删除的资源总数（含目录），用于健康检查与统计页。
func (s *Store) CountActive(ctx context.Context) (int, error) {
	var n int
	if err := s.db.QueryRowContext(ctx,
		`SELECT COUNT(*) FROM resources WHERE deleted_at IS NULL`).Scan(&n); err != nil {
		return 0, fmt.Errorf("统计资源总数失败: %w", err)
	}
	return n, nil
}

// queryer 抽象 *sql.DB 与 *sql.Tx 的查询能力。
type queryer interface {
	QueryContext(ctx context.Context, query string, args ...any) (*sql.Rows, error)
	QueryRowContext(ctx context.Context, query string, args ...any) *sql.Row
}

// pathTaken 判断路径是否被未删除的资源占用，excludeID 用于更新时排除自身。
func pathTaken(ctx context.Context, q queryer, path, excludeID string) (bool, error) {
	var n int
	err := q.QueryRowContext(ctx,
		`SELECT COUNT(*) FROM resources WHERE path = ? AND deleted_at IS NULL AND id <> ?`,
		path, excludeID).Scan(&n)
	if err != nil {
		return false, fmt.Errorf("检查路径占用失败: %w", err)
	}
	return n > 0, nil
}

// likePrefix 构造「以 path 为前缀的子路径」匹配模式，path 中的 % _ \ 按字面量处理。
func likePrefix(path string) string {
	return escapeLike(path) + "/%"
}

// escapeLike 转义 LIKE 模式中的通配符，配合 ESCAPE '\' 使用。
func escapeLike(s string) string {
	replacer := strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`)
	return replacer.Replace(s)
}

func boolToInt(b bool) int {
	if b {
		return 1
	}
	return 0
}
