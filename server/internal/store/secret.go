package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"

	"nutvault/internal/model"
)

// Secret 是资源托管的加密密码（决策 21、67）。
//
// 服务端只保存密文与派生参数，不持有明文，也不持有解密密钥。
type Secret struct {
	// Cipher 是对称加密算法，如 aes-256-gcm。
	Cipher string
	// KDF 是密钥派生函数，如 pbkdf2-sha256。
	KDF string
	// Iterations 是密钥派生的迭代次数。
	Iterations int
	// Salt、Nonce、Ciphertext 均为 base64 编码的字符串。
	Salt       string
	Nonce      string
	Ciphertext string
	UpdatedAt  time.Time
}

// GetSecret 读取资源托管的密码密文，未托管时返回 ErrNotFound。
func (s *Store) GetSecret(ctx context.Context, resourceID string) (*Secret, error) {
	row := s.db.QueryRowContext(ctx, `
		SELECT cipher, kdf, iterations, salt, nonce, ciphertext, updated_at
		FROM resource_secrets WHERE resource_id = ?`, resourceID)

	var (
		sec       Secret
		updatedAt string
	)
	err := row.Scan(&sec.Cipher, &sec.KDF, &sec.Iterations, &sec.Salt, &sec.Nonce,
		&sec.Ciphertext, &updatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("读取托管密码失败: %w", err)
	}
	if sec.UpdatedAt, err = model.ParseTime(updatedAt); err != nil {
		return nil, fmt.Errorf("解析 updated_at 失败: %w", err)
	}
	return &sec, nil
}

// PutSecret 保存或覆盖资源托管的密码密文。资源不存在时返回 ErrNotFound。
func (s *Store) PutSecret(ctx context.Context, resourceID string, sec *Secret) error {
	var exists int
	err := s.db.QueryRowContext(ctx,
		`SELECT COUNT(*) FROM resources WHERE id = ? AND deleted_at IS NULL`, resourceID).Scan(&exists)
	if err != nil {
		return fmt.Errorf("检查资源是否存在失败: %w", err)
	}
	if exists == 0 {
		return ErrNotFound
	}

	_, err = s.db.ExecContext(ctx, `
		INSERT INTO resource_secrets (resource_id, cipher, kdf, iterations, salt, nonce, ciphertext, updated_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT(resource_id) DO UPDATE SET
			cipher = excluded.cipher,
			kdf = excluded.kdf,
			iterations = excluded.iterations,
			salt = excluded.salt,
			nonce = excluded.nonce,
			ciphertext = excluded.ciphertext,
			updated_at = excluded.updated_at`,
		resourceID, sec.Cipher, sec.KDF, sec.Iterations, sec.Salt, sec.Nonce,
		sec.Ciphertext, model.FormatTime(sec.UpdatedAt))
	if err != nil {
		return fmt.Errorf("保存托管密码失败: %w", err)
	}
	return nil
}

// DeleteSecret 删除资源托管的密码密文，未托管时不做任何改动。
func (s *Store) DeleteSecret(ctx context.Context, resourceID string) error {
	if _, err := s.db.ExecContext(ctx,
		`DELETE FROM resource_secrets WHERE resource_id = ?`, resourceID); err != nil {
		return fmt.Errorf("删除托管密码失败: %w", err)
	}
	return nil
}
