package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"

	"nutvault/internal/model"
)

// UploadSession 是一次分片上传的会话元数据（决策 44、73）。
//
// 分片文件由接口层存放在运行时目录的 .uploads/<UploadID>/ 下，本结构只记录
// 会话参数与有效期。
type UploadSession struct {
	UploadID    string
	Filename    string
	TargetPath  string
	Size        int64
	TotalChunks int
	// OnConflict 取 reject 或 rename（决策 11）。
	OnConflict string
	// Hash 是客户端预先计算的完整文件哈希，可为空。
	Hash     string
	UserID   int64
	Username string
	// CreatedAt 与 ExpiresAt 为会话创建时间与过期时间，过期后由清理任务回收。
	CreatedAt time.Time
	ExpiresAt time.Time
}

// uploadColumns 是会话查询的固定列清单。
const uploadColumns = `upload_id, filename, target_path, size, total_chunks, on_conflict,
	hash, user_id, username, created_at, expires_at`

// CreateUploadSession 保存上传会话。
func (s *Store) CreateUploadSession(ctx context.Context, sess *UploadSession) error {
	_, err := s.db.ExecContext(ctx, `
		INSERT INTO upload_sessions (`+uploadColumns+`)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
		sess.UploadID, sess.Filename, sess.TargetPath, sess.Size, sess.TotalChunks,
		sess.OnConflict, sess.Hash, sess.UserID, sess.Username,
		model.FormatTime(sess.CreatedAt), model.FormatTime(sess.ExpiresAt),
	)
	if err != nil {
		return fmt.Errorf("保存上传会话失败: %w", err)
	}
	return nil
}

// GetUploadSession 按 ID 读取上传会话，不存在时返回 ErrNotFound。
func (s *Store) GetUploadSession(ctx context.Context, uploadID string) (*UploadSession, error) {
	row := s.db.QueryRowContext(ctx,
		`SELECT `+uploadColumns+` FROM upload_sessions WHERE upload_id = ?`, uploadID)

	var (
		sess      UploadSession
		createdAt string
		expiresAt string
	)
	err := row.Scan(
		&sess.UploadID, &sess.Filename, &sess.TargetPath, &sess.Size, &sess.TotalChunks,
		&sess.OnConflict, &sess.Hash, &sess.UserID, &sess.Username, &createdAt, &expiresAt,
	)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("读取上传会话失败: %w", err)
	}

	if sess.CreatedAt, err = model.ParseTime(createdAt); err != nil {
		return nil, fmt.Errorf("解析 created_at 失败: %w", err)
	}
	if sess.ExpiresAt, err = model.ParseTime(expiresAt); err != nil {
		return nil, fmt.Errorf("解析 expires_at 失败: %w", err)
	}
	return &sess, nil
}

// DeleteUploadSession 删除上传会话记录。
func (s *Store) DeleteUploadSession(ctx context.Context, uploadID string) error {
	if _, err := s.db.ExecContext(ctx,
		`DELETE FROM upload_sessions WHERE upload_id = ?`, uploadID); err != nil {
		return fmt.Errorf("删除上传会话失败: %w", err)
	}
	return nil
}

// ListExpiredUploadSessions 返回过期时间早于 now 的会话 ID，用于清理任务。
func (s *Store) ListExpiredUploadSessions(ctx context.Context, now time.Time) ([]string, error) {
	rows, err := s.db.QueryContext(ctx,
		`SELECT upload_id FROM upload_sessions WHERE expires_at < ? ORDER BY expires_at ASC`,
		model.FormatTime(now))
	if err != nil {
		return nil, fmt.Errorf("列出过期上传会话失败: %w", err)
	}
	defer rows.Close()

	ids := []string{}
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			return nil, fmt.Errorf("扫描过期上传会话失败: %w", err)
		}
		ids = append(ids, id)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("遍历过期上传会话失败: %w", err)
	}
	return ids, nil
}
