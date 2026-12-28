package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"

	"nutvault/internal/model"
)

// LoginAttempt 是持久化在 SQLite 中的单条登录失败计数。
type LoginAttempt struct {
	Failures    int
	LastFailure time.Time
	LockedUntil time.Time
}

// GetLoginAttempt 查询指定 key（用户名+IP）的登录失败记录。
func (s *Store) GetLoginAttempt(ctx context.Context, key string) (LoginAttempt, bool, error) {
	var (
		out         LoginAttempt
		lastFailure string
		lockedUntil string
	)
	err := s.db.QueryRowContext(
		ctx,
		`SELECT failures, last_failure, locked_until FROM login_attempts WHERE attempt_key = ?`,
		key,
	).Scan(&out.Failures, &lastFailure, &lockedUntil)
	if errors.Is(err, sql.ErrNoRows) {
		return LoginAttempt{}, false, nil
	}
	if err != nil {
		return LoginAttempt{}, false, fmt.Errorf("查询登录限流记录失败: %w", err)
	}
	if lastFailure != "" {
		if out.LastFailure, err = model.ParseTime(lastFailure); err != nil {
			return LoginAttempt{}, false, fmt.Errorf("解析 last_failure 失败: %w", err)
		}
	}
	if lockedUntil != "" {
		if out.LockedUntil, err = model.ParseTime(lockedUntil); err != nil {
			return LoginAttempt{}, false, fmt.Errorf("解析 locked_until 失败: %w", err)
		}
	}
	return out, true, nil
}

// UpsertLoginAttempt 写入或更新指定 key 的登录失败计数。
func (s *Store) UpsertLoginAttempt(ctx context.Context, key string, attempt LoginAttempt) error {
	lockedStr := ""
	if !attempt.LockedUntil.IsZero() {
		lockedStr = model.FormatTime(attempt.LockedUntil)
	}
	_, err := s.db.ExecContext(
		ctx,
		`INSERT INTO login_attempts (attempt_key, failures, last_failure, locked_until)
		 VALUES (?, ?, ?, ?)
		 ON CONFLICT(attempt_key) DO UPDATE SET
		   failures = excluded.failures,
		   last_failure = excluded.last_failure,
		   locked_until = excluded.locked_until`,
		key, attempt.Failures, model.FormatTime(attempt.LastFailure), lockedStr,
	)
	if err != nil {
		return fmt.Errorf("写入登录限流记录失败: %w", err)
	}
	return nil
}

// DeleteLoginAttempt 清除指定 key 的失败计数（登录成功或管理员解锁时调用）。
func (s *Store) DeleteLoginAttempt(ctx context.Context, key string) error {
	_, err := s.db.ExecContext(ctx, `DELETE FROM login_attempts WHERE attempt_key = ?`, key)
	if err != nil {
		return fmt.Errorf("删除登录限流记录失败: %w", err)
	}
	return nil
}

// PruneLoginAttempts 清理已过期且未处于锁定状态的记录，避免表无限增长。
func (s *Store) PruneLoginAttempts(ctx context.Context, expireBefore, now time.Time) error {
	_, err := s.db.ExecContext(
		ctx,
		`DELETE FROM login_attempts WHERE last_failure < ? AND (locked_until = '' OR locked_until <= ?)`,
		model.FormatTime(expireBefore), model.FormatTime(now),
	)
	if err != nil {
		return fmt.Errorf("清理过期登录限流记录失败: %w", err)
	}
	return nil
}

// ClearLoginAttemptsForUser 清除指定用户在所有来源 IP 下的登录失败/延迟记录。
func (s *Store) ClearLoginAttemptsForUser(ctx context.Context, username string) error {
	pattern := escapeLike(username) + "\x00%"
	_, err := s.db.ExecContext(ctx, `DELETE FROM login_attempts WHERE attempt_key LIKE ? ESCAPE '\'`, pattern)
	if err != nil {
		return fmt.Errorf("清除用户登录限流记录失败: %w", err)
	}
	return nil
}
