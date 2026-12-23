// Package store 提供基于 SQLite 的元数据存储。
//
// 物理文件是唯一真相，本包只负责索引记录（决策 1）。筛选、排序、分页与统计
// 全部下推 SQL，避免把整库读进内存。
package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"path/filepath"

	_ "modernc.org/sqlite"

	"nutvault/internal/model"
)

// 存储层对外错误。接口层据此映射为契约规定的状态码与文案。
var (
	// ErrNotFound 表示资源不存在或已被删除。
	ErrNotFound = errors.New("资源不存在")
	// ErrConflict 表示目标位置已有同名资源。
	ErrConflict = errors.New("目标位置已有同名资源")
	// ErrInvalidCursor 表示游标无法解析，或与当前排序条件不一致。
	ErrInvalidCursor = errors.New("游标无效")
	// ErrInvalidQuery 表示搜索语法非法。
	ErrInvalidQuery = errors.New("搜索语法错误")
	// ErrInvalidParam 表示列表或查询参数取值非法。
	ErrInvalidParam = errors.New("参数非法")
)

// Store 是元数据存储句柄，并发安全。
type Store struct {
	db *sql.DB
}

// schema 是建表语句，按依赖顺序执行，重复执行不报错。
var schema = []string{
	// 资源记录。path 的唯一性只约束未删除项，因此回收站中的资源不占用原路径，
	// 还原时才可能出现「原路径已被占用」（决策 35）。
	`CREATE TABLE IF NOT EXISTS resources (
		id          TEXT PRIMARY KEY,
		type        TEXT NOT NULL CHECK (type IN ('file', 'dir')),
		name        TEXT NOT NULL,
		path        TEXT NOT NULL,
		parent_path TEXT NOT NULL,
		kind        TEXT NOT NULL DEFAULT '',
		mime        TEXT NOT NULL DEFAULT '',
		size        INTEGER NOT NULL DEFAULT 0,
		hash        TEXT NOT NULL DEFAULT '',
		encrypted   INTEGER NOT NULL DEFAULT 0,
		created_at  TEXT NOT NULL,
		updated_at  TEXT NOT NULL,
		deleted_at  TEXT,
		deleted_by  TEXT,
		trash_path  TEXT
	)`,
	`CREATE UNIQUE INDEX IF NOT EXISTS idx_resources_active_path
		ON resources(path) WHERE deleted_at IS NULL`,
	`CREATE INDEX IF NOT EXISTS idx_resources_parent
		ON resources(parent_path) WHERE deleted_at IS NULL`,
	`CREATE INDEX IF NOT EXISTS idx_resources_hash
		ON resources(hash) WHERE hash <> '' AND deleted_at IS NULL`,
	`CREATE INDEX IF NOT EXISTS idx_resources_deleted ON resources(deleted_at)`,
	// 回收站列表需要按父目录判断条目是否为顶层项。
	`CREATE INDEX IF NOT EXISTS idx_resources_deleted_parent
		ON resources(parent_path) WHERE deleted_at IS NOT NULL`,

	// 标签。规范化在写入前完成（决策 42），库中不出现仅大小写或空格不同的标签。
	`CREATE TABLE IF NOT EXISTS resource_tags (
		resource_id TEXT NOT NULL REFERENCES resources(id) ON DELETE CASCADE,
		tag         TEXT NOT NULL,
		PRIMARY KEY (resource_id, tag)
	) WITHOUT ROWID`,
	`CREATE INDEX IF NOT EXISTS idx_resource_tags_tag ON resource_tags(tag)`,

	// 全文索引，只覆盖纯文本内容（决策 29、31）。
	// 文件名与标签分别由 LIKE 与精确匹配处理，不进入全文索引。
	// trigram 分词器按 3 字符滑动窗口建索引，中英文内容都能做子串匹配。
	`CREATE VIRTUAL TABLE IF NOT EXISTS resource_fts USING fts5(
		resource_id UNINDEXED,
		content,
		tokenize = 'trigram'
	)`,

	// 密码托管（决策 21、67）。服务端只保存客户端加密后的密文，
	// 解密所需的密钥由客户端用登录密码派生，服务端不持有。
	`CREATE TABLE IF NOT EXISTS resource_secrets (
		resource_id TEXT PRIMARY KEY REFERENCES resources(id) ON DELETE CASCADE,
		cipher      TEXT NOT NULL,
		kdf         TEXT NOT NULL,
		iterations  INTEGER NOT NULL,
		salt        TEXT NOT NULL,
		nonce       TEXT NOT NULL,
		ciphertext  TEXT NOT NULL,
		updated_at  TEXT NOT NULL
	)`,

	// 操作日志（决策 37）。只记录写操作与校准动作，读操作不记录。
	`CREATE TABLE IF NOT EXISTS audit_logs (
		id       INTEGER PRIMARY KEY AUTOINCREMENT,
		user_id  INTEGER NOT NULL,
		username TEXT NOT NULL,
		action   TEXT NOT NULL,
		target   TEXT NOT NULL DEFAULT '',
		result   TEXT NOT NULL,
		detail   TEXT,
		at       TEXT NOT NULL
	)`,
	`CREATE INDEX IF NOT EXISTS idx_audit_logs_user ON audit_logs(user_id)`,
	`CREATE INDEX IF NOT EXISTS idx_audit_logs_action ON audit_logs(action)`,
	`CREATE INDEX IF NOT EXISTS idx_audit_logs_at ON audit_logs(at)`,

	// 分片上传会话（决策 44、73）。分片文件存放在运行时目录的 .uploads/<upload_id>/ 下，
	// 本表只保存会话元数据。
	`CREATE TABLE IF NOT EXISTS upload_sessions (
		upload_id    TEXT PRIMARY KEY,
		filename     TEXT NOT NULL,
		target_path  TEXT NOT NULL,
		size         INTEGER NOT NULL,
		total_chunks INTEGER NOT NULL,
		on_conflict  TEXT NOT NULL,
		hash         TEXT NOT NULL DEFAULT '',
		user_id      INTEGER NOT NULL,
		username     TEXT NOT NULL,
		created_at   TEXT NOT NULL,
		expires_at   TEXT NOT NULL
	)`,
	`CREATE INDEX IF NOT EXISTS idx_upload_sessions_expires ON upload_sessions(expires_at)`,

	// 待审核文件（决策 56、74）。普通用户上传的文件完整落盘到 .pending/，
	// 审核通过后移入正式目录并入库。
	`CREATE TABLE IF NOT EXISTS pending_items (
		id          TEXT PRIMARY KEY,
		name        TEXT NOT NULL,
		target_path TEXT NOT NULL,
		size        INTEGER NOT NULL,
		kind        TEXT NOT NULL,
		mime        TEXT NOT NULL,
		hash        TEXT NOT NULL,
		storage_name TEXT NOT NULL,
		uploader_id INTEGER NOT NULL,
		uploader    TEXT NOT NULL,
		uploaded_at TEXT NOT NULL
	)`,
	`CREATE INDEX IF NOT EXISTS idx_pending_items_uploaded ON pending_items(uploaded_at)`,

	// 一致性扫描忽略路径（T6-4）：重启后仍保留管理员显式忽略的「磁盘有库无」条目。
	`CREATE TABLE IF NOT EXISTS consistency_ignored (
		path       TEXT PRIMARY KEY,
		ignored_by TEXT NOT NULL DEFAULT '',
		ignored_at TEXT NOT NULL
	)`,

	// 登录限流计数（T7-1）：按「用户名 + 来源 IP」持久化，重启后锁定依然生效。
	`CREATE TABLE IF NOT EXISTS login_attempts (
		attempt_key  TEXT PRIMARY KEY,
		failures     INTEGER NOT NULL DEFAULT 0,
		last_failure TEXT NOT NULL,
		locked_until TEXT NOT NULL DEFAULT ''
	)`,
}

// Open 打开或创建元数据库，并执行建表迁移。
func Open(path string) (*Store, error) {
	dsn := fmt.Sprintf(
		"file:%s?_pragma=busy_timeout(5000)&_pragma=journal_mode(WAL)&_pragma=synchronous(NORMAL)&_pragma=foreign_keys(1)",
		filepath.ToSlash(path),
	)
	return open(dsn)
}

// OpenMemory 打开内存数据库，供测试使用。name 用于隔离同一进程内的多个内存库。
//
// cache=shared 保证连接池内多个连接看到同一份数据；内存库限制为单连接，
// 避免连接关闭时数据被回收。
func OpenMemory(name string) (*Store, error) {
	s, err := open(fmt.Sprintf("file:%s?mode=memory&cache=shared&_pragma=foreign_keys(1)", name))
	if err != nil {
		return nil, err
	}
	s.db.SetMaxOpenConns(1)
	return s, nil
}

func open(dsn string) (*Store, error) {
	db, err := sql.Open("sqlite", dsn)
	if err != nil {
		return nil, fmt.Errorf("打开数据库失败: %w", err)
	}

	s := &Store{db: db}
	if err := s.migrate(); err != nil {
		db.Close()
		return nil, err
	}
	return s, nil
}

func (s *Store) migrate() error {
	for i, stmt := range schema {
		if _, err := s.db.Exec(stmt); err != nil {
			return fmt.Errorf("执行建表语句 %d 失败: %w", i+1, err)
		}
	}
	return nil
}

// DB 返回底层连接，供其他包（如 auth）在同一数据库上建表。
func (s *Store) DB() *sql.DB {
	return s.db
}

// Close 关闭数据库连接。
func (s *Store) Close() error {
	return s.db.Close()
}

// Ping 验证数据库连接可用。
func (s *Store) Ping(ctx context.Context) error {
	return s.db.PingContext(ctx)
}

// resourceColumns 是资源查询的固定列清单，扫描顺序与 scanResource 一致。
const resourceColumns = `r.id, r.type, r.name, r.path, r.parent_path, r.kind, r.mime,
	r.size, r.hash, r.encrypted, r.created_at, r.updated_at`

// scanner 抽象 *sql.Row 与 *sql.Rows 的共同扫描能力。
type scanner interface {
	Scan(dest ...any) error
}

// execer 抽象 *sql.DB 与 *sql.Tx 的执行能力。
type execer interface {
	ExecContext(ctx context.Context, query string, args ...any) (sql.Result, error)
}

// scanResource 按 resourceColumns 的顺序扫描一行资源记录。
func scanResource(sc scanner) (*model.Resource, error) {
	var (
		r         model.Resource
		typeStr   string
		kindStr   string
		encrypted int
		createdAt string
		updatedAt string
	)

	if err := sc.Scan(
		&r.ID, &typeStr, &r.Name, &r.Path, &r.ParentPath, &kindStr, &r.MIME,
		&r.Size, &r.Hash, &encrypted, &createdAt, &updatedAt,
	); err != nil {
		return nil, err
	}

	r.Type = model.Type(typeStr)
	r.Kind = model.Kind(kindStr)
	r.Encrypted = encrypted != 0
	r.Tags = []string{}

	var err error
	if r.CreatedAt, err = model.ParseTime(createdAt); err != nil {
		return nil, fmt.Errorf("解析 created_at 失败: %w", err)
	}
	if r.UpdatedAt, err = model.ParseTime(updatedAt); err != nil {
		return nil, fmt.Errorf("解析 updated_at 失败: %w", err)
	}
	return &r, nil
}
