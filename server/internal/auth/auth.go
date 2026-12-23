// Package auth 提供多用户登录、密码哈希与双 token 登录态（决策 12~16）。
//
// access token 为 JWT，验证签名即可、不查库；refresh token 为随机串，只在库中
// 保存其哈希，退出登录或管理员禁用用户时删除以实现失效。
package auth

import (
	"database/sql"
	"errors"
	"fmt"
	"time"

	"golang.org/x/crypto/bcrypt"

	"nutvault/internal/model"
)

// 角色取值（决策 16）。
const (
	RoleAdmin = "admin"
	RoleUser  = "user"
)

// 默认有效期与密码哈希成本。
const (
	DefaultAccessTTL  = 15 * time.Minute
	DefaultRefreshTTL = 30 * 24 * time.Hour
)

// 对外错误。接口层据此映射为契约规定的状态码与文案。
var (
	// ErrInvalidCredentials 表示用户名或密码错误，含用户被禁用情形，不区分具体原因。
	ErrInvalidCredentials = errors.New("用户名或密码错误")
	// ErrTokenExpired 表示 access token 已过期。
	ErrTokenExpired = errors.New("登录已过期")
	// ErrTokenInvalid 表示 access token 无法解析或签名不符。
	ErrTokenInvalid = errors.New("登录凭证无效")
	// ErrRefreshInvalid 表示 refresh token 不存在、已过期或所属用户已被禁用。
	ErrRefreshInvalid = errors.New("refresh token 无效或已失效")
	// ErrUserNotFound 表示用户不存在。
	ErrUserNotFound = errors.New("用户不存在")
	// ErrUsernameTaken 表示用户名已被占用。
	ErrUsernameTaken = errors.New("用户名已存在")
	// ErrLastAdmin 表示操作会使系统失去最后一个管理员。
	ErrLastAdmin = errors.New("不能删除最后一个管理员")
	// ErrInvalidInput 表示参数非法。
	ErrInvalidInput = errors.New("参数非法")
)

// User 是用户记录，密码哈希不下发。
type User struct {
	ID                 int64
	Username           string
	Role               string
	Disabled           bool
	// MustChangePassword 标记账号待改密（决策 24）。登录后除改密与续期外的接口一律 403。
	MustChangePassword bool
	// TokenVersion 在禁用、删号、改角色、改密或重置密码时递增，使已签发 access token 立即失效（T7-2）。
	TokenVersion       int
	CreatedAt          time.Time
	LastLoginAt        *time.Time
}

// IsAdmin 返回用户是否为管理员。
func (u *User) IsAdmin() bool {
	return u.Role == RoleAdmin
}

// Options 是鉴权服务的可调参数，零值字段使用默认值。
type Options struct {
	// Secret 是 access token 的签名密钥。
	Secret string
	// AccessTTL 是 access token 有效期，默认 DefaultAccessTTL。
	AccessTTL time.Duration
	// RefreshTTL 是 refresh token 有效期，默认 DefaultRefreshTTL。
	RefreshTTL time.Duration
	// BcryptCost 是密码哈希成本，默认 bcrypt.DefaultCost。
	BcryptCost int
	// Now 返回当前时间，测试可注入。
	Now func() time.Time
}

// Service 提供登录、续期与用户管理能力。
type Service struct {
	db         *sql.DB
	secret     []byte
	accessTTL  time.Duration
	refreshTTL time.Duration
	bcryptCost int
	now        func() time.Time
	// dummyHash 用于登录时序对齐：用户不存在时也做一次等成本哈希比较。
	dummyHash []byte
}

// schema 是用户与 refresh token 的建表语句，重复执行不报错。
var schema = []string{
	`CREATE TABLE IF NOT EXISTS users (
		id                   INTEGER PRIMARY KEY AUTOINCREMENT,
		username             TEXT NOT NULL UNIQUE,
		password_hash        TEXT NOT NULL,
		role                 TEXT NOT NULL CHECK (role IN ('admin', 'user')),
		disabled             INTEGER NOT NULL DEFAULT 0,
		must_change_password INTEGER NOT NULL DEFAULT 0,
		token_version        INTEGER NOT NULL DEFAULT 0,
		created_at           TEXT NOT NULL,
		last_login_at        TEXT
	)`,
	`CREATE TABLE IF NOT EXISTS refresh_tokens (
		token_hash TEXT PRIMARY KEY,
		user_id    INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
		created_at TEXT NOT NULL,
		expires_at TEXT NOT NULL
	)`,
	`CREATE INDEX IF NOT EXISTS idx_refresh_tokens_user ON refresh_tokens(user_id)`,
}

// migrate 为已存在的 users 表补齐 must_change_password 列。
//
// 建表语句是 CREATE TABLE IF NOT EXISTS，对早于决策 24 的库不会加列，
// 故单独探测后补列。重复执行不报错：已存在该列时直接跳过。
func migrate(db *sql.DB) error {
	rows, err := db.Query(`PRAGMA table_info(users)`)
	if err != nil {
		return fmt.Errorf("读取 users 表结构失败: %w", err)
	}
	hasMustChange := false
	hasTokenVersion := false
	for rows.Next() {
		var (
			cid       int
			name      string
			ctype     string
			notNull   int
			dfltValue sql.NullString
			pk        int
		)
		if err := rows.Scan(&cid, &name, &ctype, &notNull, &dfltValue, &pk); err != nil {
			rows.Close()
			return fmt.Errorf("扫描 users 表结构失败: %w", err)
		}
		if name == "must_change_password" {
			hasMustChange = true
		}
		if name == "token_version" {
			hasTokenVersion = true
		}
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return fmt.Errorf("遍历 users 表结构失败: %w", err)
	}
	rows.Close()

	if !hasMustChange {
		if _, err := db.Exec(
			`ALTER TABLE users ADD COLUMN must_change_password INTEGER NOT NULL DEFAULT 0`,
		); err != nil {
			return fmt.Errorf("为 users 表补充 must_change_password 列失败: %w", err)
		}
	}
	if !hasTokenVersion {
		if _, err := db.Exec(
			`ALTER TABLE users ADD COLUMN token_version INTEGER NOT NULL DEFAULT 0`,
		); err != nil {
			return fmt.Errorf("为 users 表补充 token_version 列失败: %w", err)
		}
	}
	return nil
}

// NewService 创建鉴权服务并执行建表迁移。
func NewService(db *sql.DB, opts Options) (*Service, error) {
	if opts.Secret == "" {
		return nil, errors.New("JWT 密钥不能为空")
	}

	s := &Service{
		db:         db,
		secret:     []byte(opts.Secret),
		accessTTL:  opts.AccessTTL,
		refreshTTL: opts.RefreshTTL,
		bcryptCost: opts.BcryptCost,
		now:        opts.Now,
	}
	if s.accessTTL <= 0 {
		s.accessTTL = DefaultAccessTTL
	}
	if s.refreshTTL <= 0 {
		s.refreshTTL = DefaultRefreshTTL
	}
	if s.bcryptCost == 0 {
		s.bcryptCost = bcrypt.DefaultCost
	}
	if s.now == nil {
		s.now = model.Now
	}

	// 预生成一个与真实成本一致的假哈希：用户不存在时也走一遍比较，
	// 避免用响应时间区分用户名是否存在。
	dummy, err := bcrypt.GenerateFromPassword([]byte("nutvault-login-timing-guard"), s.bcryptCost)
	if err != nil {
		return nil, fmt.Errorf("生成登录时序对齐哈希失败: %w", err)
	}
	s.dummyHash = dummy

	for i, stmt := range schema {
		if _, err := db.Exec(stmt); err != nil {
			return nil, fmt.Errorf("执行鉴权建表语句 %d 失败: %w", i+1, err)
		}
	}
	if err := migrate(db); err != nil {
		return nil, err
	}
	return s, nil
}

// AccessTTL 返回 access token 有效期，用于登录响应中的 expires_in。
func (s *Service) AccessTTL() time.Duration {
	return s.accessTTL
}

// userColumns 是用户查询的固定列清单。
const userColumns = `id, username, role, disabled, must_change_password, token_version, created_at, last_login_at`

// scanUser 按 userColumns 的顺序扫描一行用户记录。
func scanUser(sc interface{ Scan(dest ...any) error }) (*User, error) {
	var (
		u           User
		disabled    int
		mustChange  int
		createdAt   string
		lastLoginAt sql.NullString
	)
	if err := sc.Scan(&u.ID, &u.Username, &u.Role, &disabled, &mustChange, &u.TokenVersion, &createdAt, &lastLoginAt); err != nil {
		return nil, err
	}

	u.Disabled = disabled != 0
	u.MustChangePassword = mustChange != 0
	var err error
	if u.CreatedAt, err = model.ParseTime(createdAt); err != nil {
		return nil, fmt.Errorf("解析 created_at 失败: %w", err)
	}
	if lastLoginAt.Valid {
		t, err := model.ParseTime(lastLoginAt.String)
		if err != nil {
			return nil, fmt.Errorf("解析 last_login_at 失败: %w", err)
		}
		u.LastLoginAt = &t
	}
	return &u, nil
}
