package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"

	"nutvault/internal/model"
)

// PendingItem 是一条待审核记录（决策 56、74）。
//
// 物理文件完整落盘在数据目录的 .pending/<StorageName>，审核通过后移入正式目录
// 并入库，驳回则删除文件与本记录。
type PendingItem struct {
	ID   string
	Name string
	// TargetPath 是审核通过后的目标目录。
	TargetPath string
	Size       int64
	Kind       string
	MIME       string
	Hash       string
	// StorageName 是文件在 .pending/ 下的文件名。
	StorageName string
	UploaderID  int64
	Uploader    string
	UploadedAt  time.Time
}

// pendingColumns 是待审核查询的固定列清单。
const pendingColumns = `id, name, target_path, size, kind, mime, hash, storage_name,
	uploader_id, uploader, uploaded_at`

// CreatePending 保存待审核记录。
func (s *Store) CreatePending(ctx context.Context, p *PendingItem) error {
	_, err := s.db.ExecContext(ctx, `
		INSERT INTO pending_items (`+pendingColumns+`)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
		p.ID, p.Name, p.TargetPath, p.Size, p.Kind, p.MIME, p.Hash, p.StorageName,
		p.UploaderID, p.Uploader, model.FormatTime(p.UploadedAt),
	)
	if err != nil {
		return fmt.Errorf("保存待审核记录失败: %w", err)
	}
	return nil
}

// GetPending 按 ID 读取待审核记录，不存在时返回 ErrNotFound。
func (s *Store) GetPending(ctx context.Context, id string) (*PendingItem, error) {
	row := s.db.QueryRowContext(ctx,
		`SELECT `+pendingColumns+` FROM pending_items WHERE id = ?`, id)
	p, err := scanPending(row)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("读取待审核记录失败: %w", err)
	}
	return p, nil
}

// ListPending 返回全部待审核记录，按上传时间升序。
func (s *Store) ListPending(ctx context.Context) ([]*PendingItem, error) {
	rows, err := s.db.QueryContext(ctx,
		`SELECT `+pendingColumns+` FROM pending_items ORDER BY uploaded_at ASC, id ASC`)
	if err != nil {
		return nil, fmt.Errorf("列出待审核记录失败: %w", err)
	}
	defer rows.Close()

	items := []*PendingItem{}
	for rows.Next() {
		p, err := scanPending(rows)
		if err != nil {
			return nil, fmt.Errorf("扫描待审核记录失败: %w", err)
		}
		items = append(items, p)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("遍历待审核记录失败: %w", err)
	}
	return items, nil
}

// DeletePending 删除待审核记录。
func (s *Store) DeletePending(ctx context.Context, id string) error {
	if _, err := s.db.ExecContext(ctx,
		`DELETE FROM pending_items WHERE id = ?`, id); err != nil {
		return fmt.Errorf("删除待审核记录失败: %w", err)
	}
	return nil
}

// CountPending 返回待审核数量与占用字节数，用于统计页与健康检查。
func (s *Store) CountPending(ctx context.Context) (count int, totalSize int64, err error) {
	err = s.db.QueryRowContext(ctx,
		`SELECT COUNT(*), COALESCE(SUM(size), 0) FROM pending_items`).Scan(&count, &totalSize)
	if err != nil {
		return 0, 0, fmt.Errorf("统计待审核失败: %w", err)
	}
	return count, totalSize, nil
}

// scanPending 按 pendingColumns 的顺序扫描一行待审核记录。
func scanPending(sc scanner) (*PendingItem, error) {
	var (
		p          PendingItem
		uploadedAt string
	)
	if err := sc.Scan(
		&p.ID, &p.Name, &p.TargetPath, &p.Size, &p.Kind, &p.MIME, &p.Hash,
		&p.StorageName, &p.UploaderID, &p.Uploader, &uploadedAt,
	); err != nil {
		return nil, err
	}

	var err error
	if p.UploadedAt, err = model.ParseTime(uploadedAt); err != nil {
		return nil, fmt.Errorf("解析 uploaded_at 失败: %w", err)
	}
	return &p, nil
}
