package auth

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/base64"
	"errors"
	"fmt"
	"strings"
	"unicode/utf8"

	"golang.org/x/crypto/bcrypt"

	"nutvault/internal/model"
)

// 密码长度约束（docs/API.md「密码规则」）。
const (
	minPasswordRunes = 8
	// maxPasswordBytes 是 bcrypt 的输入上限，超出时哈希函数直接报错。
	maxPasswordBytes = 72
)

// validatePassword 校验密码长度：不少于 minPasswordRunes 个字符、不超过 maxPasswordBytes 字节。
//
// 上限按字节而非字符：bcrypt 只取前 72 字节，超长密码会被静默截断，
// 必须在进入哈希前拒绝，否则用户会以为长密码更安全。
func validatePassword(password string) error {
	if n := utf8.RuneCountInString(password); n < minPasswordRunes {
		return fmt.Errorf("%w: 密码至少 %d 个字符", ErrInvalidInput, minPasswordRunes)
	}
	if len(password) > maxPasswordBytes {
		return fmt.Errorf("%w: 密码不能超过 %d 字节", ErrInvalidInput, maxPasswordBytes)
	}
	return nil
}

// AdminUsername 是首个管理员的固定用户名（决策 13）。
const AdminUsername = "admin"

// ErrOldPasswordMismatch 表示改密码时旧密码不符。
var ErrOldPasswordMismatch = errors.New("旧密码错误")

// adminPasswordBytes 是自动生成的管理员密码随机字节数。
const adminPasswordBytes = 12

// EnsureAdmin 在用户表为空时创建管理员账号（决策 13）。
//
// 返回新建账号的明文密码，该密码仅此一次可见，由入口打印到启动日志。
// 用户表非空时不做任何改动，返回 created 为 false。
func (s *Service) EnsureAdmin(ctx context.Context) (password string, created bool, err error) {
	var count int
	if err := s.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM users`).Scan(&count); err != nil {
		return "", false, fmt.Errorf("统计用户数失败: %w", err)
	}
	if count > 0 {
		return "", false, nil
	}

	password, err = randomPassword()
	if err != nil {
		return "", false, err
	}
	if _, err := s.CreateUser(ctx, AdminUsername, password, RoleAdmin); err != nil {
		return "", false, err
	}
	return password, true, nil
}

// randomPassword 生成管理员初始密码。
func randomPassword() (string, error) {
	buf := make([]byte, adminPasswordBytes)
	if _, err := rand.Read(buf); err != nil {
		return "", fmt.Errorf("生成初始密码失败: %w", err)
	}
	return base64.RawURLEncoding.EncodeToString(buf), nil
}

// CreateUser 创建用户。用户名已存在时返回 ErrUsernameTaken。
//
// 新建账号一律标记为待改密（决策 24）：初始密码由管理员设定或由服务端随机生成，
// 都不应由使用者长期沿用。
func (s *Service) CreateUser(ctx context.Context, username, password, role string) (*User, error) {
	username = strings.TrimSpace(username)
	if username == "" {
		return nil, fmt.Errorf("%w: 用户名不能为空", ErrInvalidInput)
	}
	if err := validatePassword(password); err != nil {
		return nil, err
	}
	if role != RoleAdmin && role != RoleUser {
		return nil, fmt.Errorf("%w: 未知角色 %q", ErrInvalidInput, role)
	}

	hash, err := bcrypt.GenerateFromPassword([]byte(password), s.bcryptCost)
	if err != nil {
		return nil, fmt.Errorf("生成密码哈希失败: %w", err)
	}

	res, err := s.db.ExecContext(ctx,
		`INSERT INTO users (username, password_hash, role, disabled, must_change_password, created_at)
		 VALUES (?, ?, ?, 0, 1, ?)`,
		username, string(hash), role, model.FormatTime(s.now()))
	if err != nil {
		if isUniqueViolation(err) {
			return nil, ErrUsernameTaken
		}
		return nil, fmt.Errorf("创建用户失败: %w", err)
	}

	id, err := res.LastInsertId()
	if err != nil {
		return nil, fmt.Errorf("读取新用户 ID 失败: %w", err)
	}
	return s.GetUser(ctx, id)
}

// GetUser 按 ID 读取用户。
func (s *Service) GetUser(ctx context.Context, id int64) (*User, error) {
	return getUser(ctx, s.db, id)
}

// ListUsers 返回全部用户，按 ID 升序。
func (s *Service) ListUsers(ctx context.Context) ([]*User, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT `+userColumns+` FROM users ORDER BY id ASC`)
	if err != nil {
		return nil, fmt.Errorf("列出用户失败: %w", err)
	}
	defer rows.Close()

	users := []*User{}
	for rows.Next() {
		u, err := scanUser(rows)
		if err != nil {
			return nil, fmt.Errorf("扫描用户失败: %w", err)
		}
		users = append(users, u)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("遍历用户失败: %w", err)
	}
	return users, nil
}

// CountUsers 返回用户总数与已禁用数量。
func (s *Service) CountUsers(ctx context.Context) (total, disabled int, err error) {
	err = s.db.QueryRowContext(ctx,
		`SELECT COUNT(*), COALESCE(SUM(disabled), 0) FROM users`).Scan(&total, &disabled)
	if err != nil {
		return 0, 0, fmt.Errorf("统计用户失败: %w", err)
	}
	return total, disabled, nil
}

// UserPatch 是用户管理的局部更新，nil 字段保持原值。
type UserPatch struct {
	Role     *string
	Disabled *bool
	Password *string
}

// UpdateUser 局部更新用户。
//
// 禁用、改密或改角色时同步删除其全部 refresh token（决策 15）。操作会使系统失去
// 最后一个可用管理员时返回 ErrLastAdmin。
func (s *Service) UpdateUser(ctx context.Context, id int64, patch UserPatch) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("开启事务失败: %w", err)
	}
	defer tx.Rollback()

	var (
		role       string
		disabled   int
		hash       string
		mustChange int
	)
	err = tx.QueryRowContext(ctx,
		`SELECT role, disabled, password_hash, must_change_password FROM users WHERE id = ?`, id).
		Scan(&role, &disabled, &hash, &mustChange)
	if errors.Is(err, sql.ErrNoRows) {
		return ErrUserNotFound
	}
	if err != nil {
		return fmt.Errorf("读取用户失败: %w", err)
	}
	wasActiveAdmin := role == RoleAdmin && disabled == 0

	if patch.Role != nil {
		if *patch.Role != RoleAdmin && *patch.Role != RoleUser {
			return fmt.Errorf("%w: 未知角色 %q", ErrInvalidInput, *patch.Role)
		}
		role = *patch.Role
	}
	if patch.Disabled != nil {
		disabled = boolToInt(*patch.Disabled)
	}
	if patch.Password != nil {
		if err := validatePassword(*patch.Password); err != nil {
			return err
		}
		newHash, err := bcrypt.GenerateFromPassword([]byte(*patch.Password), s.bcryptCost)
		if err != nil {
			return fmt.Errorf("生成密码哈希失败: %w", err)
		}
		hash = string(newHash)
		// 管理员设定的密码不应由使用者长期沿用（决策 24）。
		mustChange = 1
	}

	// 仅当更新使一个可用管理员失效时，才需确认仍有其他可用管理员。
	if wasActiveAdmin && (role != RoleAdmin || disabled != 0) {
		var activeAdmins int
		err := tx.QueryRowContext(ctx,
			`SELECT COUNT(*) FROM users WHERE role = ? AND disabled = 0 AND id <> ?`,
			RoleAdmin, id).Scan(&activeAdmins)
		if err != nil {
			return fmt.Errorf("统计管理员数量失败: %w", err)
		}
		if activeAdmins == 0 {
			return ErrLastAdmin
		}
	}

	revoke := (patch.Disabled != nil && *patch.Disabled) || patch.Password != nil || patch.Role != nil
	if revoke {
		if _, err := tx.ExecContext(ctx,
			`UPDATE users SET role = ?, disabled = ?, password_hash = ?, must_change_password = ?, token_version = token_version + 1 WHERE id = ?`,
			role, disabled, hash, mustChange, id); err != nil {
			return fmt.Errorf("更新用户失败: %w", err)
		}
		if _, err := tx.ExecContext(ctx,
			`DELETE FROM refresh_tokens WHERE user_id = ?`, id); err != nil {
			return fmt.Errorf("删除 refresh token 失败: %w", err)
		}
	} else {
		if _, err := tx.ExecContext(ctx,
			`UPDATE users SET role = ?, disabled = ?, password_hash = ?, must_change_password = ? WHERE id = ?`,
			role, disabled, hash, mustChange, id); err != nil {
			return fmt.Errorf("更新用户失败: %w", err)
		}
	}

	return tx.Commit()
}

// DeleteUser 删除用户及其全部 refresh token。
//
// 删除最后一个可用管理员时返回 ErrLastAdmin。
func (s *Service) DeleteUser(ctx context.Context, id int64) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("开启事务失败: %w", err)
	}
	defer tx.Rollback()

	var role string
	var disabled int
	err = tx.QueryRowContext(ctx, `SELECT role, disabled FROM users WHERE id = ?`, id).Scan(&role, &disabled)
	if errors.Is(err, sql.ErrNoRows) {
		return ErrUserNotFound
	}
	if err != nil {
		return fmt.Errorf("读取用户失败: %w", err)
	}

	if role == RoleAdmin && disabled == 0 {
		var activeAdmins int
		err := tx.QueryRowContext(ctx,
			`SELECT COUNT(*) FROM users WHERE role = ? AND disabled = 0 AND id <> ?`,
			RoleAdmin, id).Scan(&activeAdmins)
		if err != nil {
			return fmt.Errorf("统计管理员数量失败: %w", err)
		}
		if activeAdmins == 0 {
			return ErrLastAdmin
		}
	}

	if _, err := tx.ExecContext(ctx, `DELETE FROM refresh_tokens WHERE user_id = ?`, id); err != nil {
		return fmt.Errorf("删除 refresh token 失败: %w", err)
	}
	if _, err := tx.ExecContext(ctx, `DELETE FROM users WHERE id = ?`, id); err != nil {
		return fmt.Errorf("删除用户失败: %w", err)
	}
	return tx.Commit()
}

// Login 校验用户名与密码并签发凭证。
//
// 用户不存在、密码不符或账号被禁用时一律返回 ErrInvalidCredentials，不区分具体原因。
func (s *Service) Login(ctx context.Context, username, password string) (*Tokens, *User, error) {
	var (
		u         User
		hash      string
		disabled  int
		mustChange int
		createdAt string
		lastLogin sql.NullString
	)
	err := s.db.QueryRowContext(ctx,
		`SELECT id, username, password_hash, role, disabled, must_change_password, token_version, created_at, last_login_at
		 FROM users WHERE username = ?`, username).
		Scan(&u.ID, &u.Username, &hash, &u.Role, &disabled, &mustChange, &u.TokenVersion, &createdAt, &lastLogin)
	if errors.Is(err, sql.ErrNoRows) {
		// 用户不存在时也做一次等成本哈希比较，避免用响应时间区分用户名是否存在。
		bcrypt.CompareHashAndPassword(s.dummyHash, []byte(password))
		return nil, nil, ErrInvalidCredentials
	}
	if err != nil {
		return nil, nil, fmt.Errorf("读取用户失败: %w", err)
	}

	if bcrypt.CompareHashAndPassword([]byte(hash), []byte(password)) != nil {
		return nil, nil, ErrInvalidCredentials
	}
	if disabled != 0 {
		return nil, nil, ErrInvalidCredentials
	}

	u.MustChangePassword = mustChange != 0

	if u.CreatedAt, err = model.ParseTime(createdAt); err != nil {
		return nil, nil, fmt.Errorf("解析 created_at 失败: %w", err)
	}

	tokens, err := s.issueTokens(&u)
	if err != nil {
		return nil, nil, err
	}
	if err := s.storeRefresh(ctx, u.ID, tokens.RefreshToken); err != nil {
		return nil, nil, err
	}

	now := s.now()
	if _, err := s.db.ExecContext(ctx,
		`UPDATE users SET last_login_at = ? WHERE id = ?`, model.FormatTime(now), u.ID); err != nil {
		return nil, nil, fmt.Errorf("更新最近登录时间失败: %w", err)
	}
	u.LastLoginAt = &now
	return tokens, &u, nil
}

// Refresh 用 refresh token 换新的 access token。
//
// refresh token 沿用原值不轮换，避免客户端并发续期时相互失效。
// token 不存在、已过期或所属用户已被禁用时返回 ErrRefreshInvalid，并清除该 token。
func (s *Service) Refresh(ctx context.Context, token string) (*Tokens, *User, error) {
	if token == "" {
		return nil, nil, ErrRefreshInvalid
	}
	tokenHash := hashToken(token)

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return nil, nil, fmt.Errorf("开启事务失败: %w", err)
	}
	defer tx.Rollback()

	var (
		userID    int64
		expiresAt string
		disabled  int
	)
	err = tx.QueryRowContext(ctx, `
		SELECT t.user_id, t.expires_at, u.disabled
		FROM refresh_tokens t
		JOIN users u ON u.id = t.user_id
		WHERE t.token_hash = ?`, tokenHash).Scan(&userID, &expiresAt, &disabled)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil, ErrRefreshInvalid
	}
	if err != nil {
		return nil, nil, fmt.Errorf("读取 refresh token 失败: %w", err)
	}

	expired, err := model.ParseTime(expiresAt)
	if err != nil {
		return nil, nil, fmt.Errorf("解析 expires_at 失败: %w", err)
	}
	if !expired.After(s.now()) || disabled != 0 {
		if _, err := tx.ExecContext(ctx,
			`DELETE FROM refresh_tokens WHERE token_hash = ?`, tokenHash); err != nil {
			return nil, nil, fmt.Errorf("删除失效 refresh token 失败: %w", err)
		}
		if err := tx.Commit(); err != nil {
			return nil, nil, fmt.Errorf("提交事务失败: %w", err)
		}
		return nil, nil, ErrRefreshInvalid
	}

	u, err := getUser(ctx, tx, userID)
	if err != nil {
		return nil, nil, err
	}

	tokens, err := s.issueTokens(u)
	if err != nil {
		return nil, nil, err
	}
	tokens.RefreshToken = token

	if err := tx.Commit(); err != nil {
		return nil, nil, fmt.Errorf("提交事务失败: %w", err)
	}
	return tokens, u, nil
}

// RevokeRefresh 删除指定的 refresh token，用于退出登录。
//
// 只删除归属于 userID 的令牌：拿到他人令牌明文的一方不能据此使其掉线。
func (s *Service) RevokeRefresh(ctx context.Context, token string, userID int64) error {
	if token == "" {
		return nil
	}
	if _, err := s.db.ExecContext(ctx,
		`DELETE FROM refresh_tokens WHERE token_hash = ? AND user_id = ?`,
		hashToken(token), userID); err != nil {
		return fmt.Errorf("删除 refresh token 失败: %w", err)
	}
	return nil
}

// RevokeAllRefresh 删除用户的全部 refresh token。
func (s *Service) RevokeAllRefresh(ctx context.Context, userID int64) error {
	if _, err := s.db.ExecContext(ctx,
		`DELETE FROM refresh_tokens WHERE user_id = ?`, userID); err != nil {
		return fmt.Errorf("删除 refresh token 失败: %w", err)
	}
	return nil
}

// ChangePassword 修改用户自己的密码（决策 16，普通用户也可调用）。
//
// 成功后清除待改密标记（决策 24），并在同一事务内吊销该用户的全部 refresh token：
// 被窃取的旧令牌不能继续续期。标记同时写入 access token 载荷，故客户端需重新登录
// 才能拿到不受限的 token。
func (s *Service) ChangePassword(ctx context.Context, userID int64, oldPassword, newPassword string) error {
	if err := validatePassword(newPassword); err != nil {
		return err
	}

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("开启事务失败: %w", err)
	}
	defer tx.Rollback()

	var hash string
	err = tx.QueryRowContext(ctx,
		`SELECT password_hash FROM users WHERE id = ?`, userID).Scan(&hash)
	if errors.Is(err, sql.ErrNoRows) {
		return ErrUserNotFound
	}
	if err != nil {
		return fmt.Errorf("读取密码哈希失败: %w", err)
	}

	if bcrypt.CompareHashAndPassword([]byte(hash), []byte(oldPassword)) != nil {
		return ErrOldPasswordMismatch
	}

	newHash, err := bcrypt.GenerateFromPassword([]byte(newPassword), s.bcryptCost)
	if err != nil {
		return fmt.Errorf("生成密码哈希失败: %w", err)
	}
	if _, err := tx.ExecContext(ctx,
		`UPDATE users SET password_hash = ?, must_change_password = 0, token_version = token_version + 1 WHERE id = ?`,
		string(newHash), userID); err != nil {
		return fmt.Errorf("更新密码失败: %w", err)
	}
	if _, err := tx.ExecContext(ctx,
		`DELETE FROM refresh_tokens WHERE user_id = ?`, userID); err != nil {
		return fmt.Errorf("删除 refresh token 失败: %w", err)
	}
	return tx.Commit()
}

// ResetPasswordByUsername 供本地应急恢复 CLI 使用：在同一事务内更新密码哈希、
// 递增 token_version、吊销全部 refresh token，并按需解除账号禁用与待改密标记。
func (s *Service) ResetPasswordByUsername(ctx context.Context, username, newPassword string, clearDisabled, mustChange bool) (*User, error) {
	username = strings.TrimSpace(username)
	if username == "" {
		return nil, fmt.Errorf("%w: 用户名不能为空", ErrInvalidInput)
	}
	if err := validatePassword(newPassword); err != nil {
		return nil, err
	}

	newHash, err := bcrypt.GenerateFromPassword([]byte(newPassword), s.bcryptCost)
	if err != nil {
		return nil, fmt.Errorf("生成密码哈希失败: %w", err)
	}

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return nil, fmt.Errorf("开启事务失败: %w", err)
	}
	defer tx.Rollback()

	var (
		uid      int64
		disabled int
	)
	err = tx.QueryRowContext(ctx, `SELECT id, disabled FROM users WHERE username = ?`, username).Scan(&uid, &disabled)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrUserNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("读取用户失败: %w", err)
	}

	if clearDisabled {
		disabled = 0
	}
	if _, err := tx.ExecContext(ctx,
		`UPDATE users SET password_hash = ?, disabled = ?, must_change_password = ?, token_version = token_version + 1 WHERE id = ?`,
		string(newHash), disabled, boolToInt(mustChange), uid); err != nil {
		return nil, fmt.Errorf("重置密码失败: %w", err)
	}
	if _, err := tx.ExecContext(ctx, `DELETE FROM refresh_tokens WHERE user_id = ?`, uid); err != nil {
		return nil, fmt.Errorf("删除 refresh token 失败: %w", err)
	}

	u, err := getUser(ctx, tx, uid)
	if err != nil {
		return nil, err
	}
	if err := tx.Commit(); err != nil {
		return nil, fmt.Errorf("提交事务失败: %w", err)
	}
	return u, nil
}

// ValidateAccessToken 核对 access token 对应用户的实时状态与 token_version（T7-2）。
// 账号不存在、被禁用或版本号不匹配时返回 ErrTokenInvalid。
func (s *Service) ValidateAccessToken(ctx context.Context, claims *Claims) error {
	var (
		disabled     int
		tokenVersion int
	)
	err := s.db.QueryRowContext(ctx,
		`SELECT disabled, token_version FROM users WHERE id = ?`, claims.UserID).
		Scan(&disabled, &tokenVersion)
	if errors.Is(err, sql.ErrNoRows) {
		return ErrTokenInvalid
	}
	if err != nil {
		return fmt.Errorf("校验用户会话版本失败: %w", err)
	}
	if disabled != 0 || tokenVersion != claims.TokenVersion {
		return ErrTokenInvalid
	}
	return nil
}

// storeRefresh 保存 refresh token 的哈希与有效期。
func (s *Service) storeRefresh(ctx context.Context, userID int64, token string) error {
	now := s.now()
	_, err := s.db.ExecContext(ctx,
		`INSERT INTO refresh_tokens (token_hash, user_id, created_at, expires_at) VALUES (?, ?, ?, ?)`,
		hashToken(token), userID, model.FormatTime(now), model.FormatTime(now.Add(s.refreshTTL)))
	if err != nil {
		return fmt.Errorf("保存 refresh token 失败: %w", err)
	}
	return nil
}

// rowQueryer 抽象 *sql.DB 与 *sql.Tx 的单行查询能力。
type rowQueryer interface {
	QueryRowContext(ctx context.Context, query string, args ...any) *sql.Row
}

func getUser(ctx context.Context, q rowQueryer, id int64) (*User, error) {
	row := q.QueryRowContext(ctx, `SELECT `+userColumns+` FROM users WHERE id = ?`, id)
	u, err := scanUser(row)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrUserNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("读取用户失败: %w", err)
	}
	return u, nil
}

// isUniqueViolation 判断错误是否为唯一约束冲突。
// 驱动未提供统一的错误码类型，这里按 SQLite 的固定错误文案识别。
func isUniqueViolation(err error) bool {
	return err != nil && strings.Contains(err.Error(), "UNIQUE constraint failed")
}

func boolToInt(b bool) int {
	if b {
		return 1
	}
	return 0
}
