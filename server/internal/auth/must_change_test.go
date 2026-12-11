package auth

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"testing"

	_ "modernc.org/sqlite"
)

// mustChangeOf 读取用户当前的待改密标记，用于断言决策 24 的标记流转。
func mustChangeOf(t *testing.T, svc *Service, userID int64) bool {
	t.Helper()
	u, err := svc.GetUser(context.Background(), userID)
	if err != nil {
		t.Fatalf("读取用户失败: %v", err)
	}
	return u.MustChangePassword
}

// TestEnsureAdminMustChangePassword 验证自动创建的管理员带待改密标记（决策 24）。
func TestEnsureAdminMustChangePassword(t *testing.T) {
	svc, _ := newTestService(t)
	ctx := context.Background()

	password, created, err := svc.EnsureAdmin(ctx)
	if err != nil || !created {
		t.Fatalf("EnsureAdmin: created = %v, err = %v", created, err)
	}

	_, user, err := svc.Login(ctx, AdminUsername, password)
	if err != nil {
		t.Fatalf("初始密码登录失败: %v", err)
	}
	if !user.MustChangePassword {
		t.Error("自动创建的管理员应标记为待改密")
	}

	claims, err := svc.Verify(mustSignAccess(t, svc, user))
	if err != nil {
		t.Fatalf("校验 access token 失败: %v", err)
	}
	if !claims.MustChangePassword {
		t.Error("access token 载荷应带待改密标记，否则中间件无法免查库拦截")
	}
}

// TestCreateUserMustChangePassword 验证管理员创建的用户带待改密标记（决策 24）。
func TestCreateUserMustChangePassword(t *testing.T) {
	svc, _ := newTestService(t)
	ctx := context.Background()

	user, err := svc.CreateUser(ctx, "alice", "secret123", RoleUser)
	if err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	if !user.MustChangePassword {
		t.Error("新建账号应标记为待改密")
	}

	_, logged, err := svc.Login(ctx, "alice", "secret123")
	if err != nil {
		t.Fatalf("登录失败: %v", err)
	}
	if !logged.MustChangePassword {
		t.Error("登录返回的用户应带待改密标记")
	}
}

// TestChangePasswordClearsMustChange 验证改密成功即清除标记（决策 24）。
func TestChangePasswordClearsMustChange(t *testing.T) {
	svc, _ := newTestService(t)
	ctx := context.Background()

	user, err := svc.CreateUser(ctx, "alice", "secret123", RoleUser)
	if err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	if !mustChangeOf(t, svc, user.ID) {
		t.Fatal("前置条件：新建账号应待改密")
	}

	if err := svc.ChangePassword(ctx, user.ID, "secret123", "newpass123"); err != nil {
		t.Fatalf("修改密码失败: %v", err)
	}
	if mustChangeOf(t, svc, user.ID) {
		t.Error("改密成功后应清除待改密标记")
	}

	// 改密后重新登录拿到的 token 不再受拦截。
	tokens, logged, err := svc.Login(ctx, "alice", "newpass123")
	if err != nil {
		t.Fatalf("新密码登录失败: %v", err)
	}
	if logged.MustChangePassword {
		t.Error("改密后登录的用户不应再带标记")
	}
	claims, err := svc.Verify(tokens.AccessToken)
	if err != nil {
		t.Fatalf("校验 access token 失败: %v", err)
	}
	if claims.MustChangePassword {
		t.Error("改密后签发的 token 不应带标记")
	}
}

// TestChangePasswordKeepsMustChangeOnFailure 验证改密失败时标记保持不变，
// 避免旧密码错误反而让用户绕过强制改密。
func TestChangePasswordKeepsMustChangeOnFailure(t *testing.T) {
	svc, _ := newTestService(t)
	ctx := context.Background()

	user, err := svc.CreateUser(ctx, "alice", "secret123", RoleUser)
	if err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}

	if err := svc.ChangePassword(ctx, user.ID, "wrong", "newpass123"); !errors.Is(err, ErrOldPasswordMismatch) {
		t.Fatalf("旧密码错误 = %v, 期望 ErrOldPasswordMismatch", err)
	}
	if !mustChangeOf(t, svc, user.ID) {
		t.Error("改密失败后标记应保持不变")
	}
}

// TestUpdateUserPasswordSetsMustChange 验证管理员重置他人密码后重新标记（决策 24）。
func TestUpdateUserPasswordSetsMustChange(t *testing.T) {
	svc, _ := newTestService(t)
	ctx := context.Background()

	user, err := svc.CreateUser(ctx, "alice", "secret123", RoleUser)
	if err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	if err := svc.ChangePassword(ctx, user.ID, "secret123", "newpass123"); err != nil {
		t.Fatalf("首次改密失败: %v", err)
	}
	if mustChangeOf(t, svc, user.ID) {
		t.Fatal("前置条件：改密后应已清除标记")
	}

	// 只改角色不动密码时不应重新标记。
	role := RoleAdmin
	if err := svc.UpdateUser(ctx, user.ID, UserPatch{Role: &role}); err != nil {
		t.Fatalf("更新角色失败: %v", err)
	}
	if mustChangeOf(t, svc, user.ID) {
		t.Error("不带 password 的更新不应改动待改密标记")
	}

	// 重置密码后应重新标记。
	reset := "resetpass"
	if err := svc.UpdateUser(ctx, user.ID, UserPatch{Password: &reset}); err != nil {
		t.Fatalf("重置密码失败: %v", err)
	}
	if !mustChangeOf(t, svc, user.ID) {
		t.Error("管理员重置密码后应重新标记为待改密")
	}
}

// TestRefreshCarriesMustChange 验证续期签发的 token 仍带标记，
// 否则待改密用户可借 refresh 绕过拦截。
func TestRefreshCarriesMustChange(t *testing.T) {
	svc, _ := newTestService(t)
	ctx := context.Background()

	user, err := svc.CreateUser(ctx, "alice", "secret123", RoleUser)
	if err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	tokens, _, err := svc.Login(ctx, "alice", "secret123")
	if err != nil {
		t.Fatalf("登录失败: %v", err)
	}

	refreshed, logged, err := svc.Refresh(ctx, tokens.RefreshToken)
	if err != nil {
		t.Fatalf("续期失败: %v", err)
	}
	if !logged.MustChangePassword {
		t.Error("续期返回的用户应仍带待改密标记")
	}
	claims, err := svc.Verify(refreshed.AccessToken)
	if err != nil {
		t.Fatalf("校验续期 token 失败: %v", err)
	}
	if !claims.MustChangePassword {
		t.Error("续期签发的 token 应仍带标记，否则可绕过强制改密")
	}

	// 改密会吊销该用户的全部 refresh token：被窃取的旧令牌不能继续续期。
	if err := svc.ChangePassword(ctx, user.ID, "secret123", "newpass123"); err != nil {
		t.Fatalf("改密失败: %v", err)
	}
	if _, _, err := svc.Refresh(ctx, tokens.RefreshToken); !errors.Is(err, ErrRefreshInvalid) {
		t.Errorf("改密后续期错误 = %v, 期望 ErrRefreshInvalid", err)
	}

	// 重新登录签发的 token 不再带标记。
	fresh, _, err := svc.Login(ctx, "alice", "newpass123")
	if err != nil {
		t.Fatalf("改密后登录失败: %v", err)
	}
	claims, err = svc.Verify(fresh.AccessToken)
	if err != nil {
		t.Fatalf("校验改密后登录 token 失败: %v", err)
	}
	if claims.MustChangePassword {
		t.Error("改密后重新登录签发的 token 不应再带标记")
	}
}

// TestMigrateAddsColumn 验证迁移为旧库补列且重复执行不报错。
func TestMigrateAddsColumn(t *testing.T) {
	// 用裸连接建出决策 24 之前的 users 表（无 must_change_password 列），
	// store.OpenMemory 会先建新表，无法模拟旧库。
	db, err := sql.Open("sqlite", fmt.Sprintf("file:legacy-%s?mode=memory&cache=shared", t.Name()))
	if err != nil {
		t.Fatalf("打开内存库失败: %v", err)
	}
	db.SetMaxOpenConns(1)
	t.Cleanup(func() { db.Close() })

	if _, err := db.Exec(`CREATE TABLE users (
		id            INTEGER PRIMARY KEY AUTOINCREMENT,
		username      TEXT NOT NULL UNIQUE,
		password_hash TEXT NOT NULL,
		role          TEXT NOT NULL CHECK (role IN ('admin', 'user')),
		disabled      INTEGER NOT NULL DEFAULT 0,
		created_at    TEXT NOT NULL,
		last_login_at TEXT
	)`); err != nil {
		t.Fatalf("建旧表失败: %v", err)
	}
	if _, err := db.Exec(
		`INSERT INTO users (username, password_hash, role, disabled, created_at)
		 VALUES ('legacy', 'hash', 'user', 0, '2026-01-01T00:00:00.000000000Z')`,
	); err != nil {
		t.Fatalf("插入旧用户失败: %v", err)
	}

	// NewService 应补齐列并保留既有数据。
	svc, err := NewService(db, Options{Secret: testSecret, BcryptCost: 4})
	if err != nil {
		t.Fatalf("NewService 失败: %v", err)
	}
	users, err := svc.ListUsers(context.Background())
	if err != nil {
		t.Fatalf("列出用户失败: %v", err)
	}
	if len(users) != 1 || users[0].Username != "legacy" {
		t.Fatalf("旧用户应保留: %+v", users)
	}
	if users[0].MustChangePassword {
		t.Error("迁移前已存在的用户不应被自动标记为待改密")
	}

	// 再次执行建表与迁移不应报错。
	if _, err := NewService(db, Options{Secret: testSecret, BcryptCost: 4}); err != nil {
		t.Fatalf("重复迁移失败: %v", err)
	}
}

// mustSignAccess 为用户签发 access token，供测试校验载荷。
func mustSignAccess(t *testing.T, svc *Service, u *User) string {
	t.Helper()
	signed, err := svc.signAccess(u)
	if err != nil {
		t.Fatalf("签发 access token 失败: %v", err)
	}
	return signed
}
