package auth

import (
	"context"
	"errors"
	"strings"
	"sync"
	"testing"
	"time"

	"golang.org/x/crypto/bcrypt"

	"nutvault/internal/model"
	"nutvault/internal/store"
)

// fakeClock 是可推进的测试时钟。
type fakeClock struct {
	mu  sync.Mutex
	now time.Time
}

func newFakeClock() *fakeClock {
	return &fakeClock{now: time.Date(2026, 12, 6, 10, 0, 0, 0, time.UTC)}
}

func (c *fakeClock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.now
}

func (c *fakeClock) Advance(d time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.now = c.now.Add(d)
}

const testSecret = "test-secret-key"

// newTestService 创建使用内存库与测试时钟的鉴权服务。
func newTestService(t *testing.T) (*Service, *fakeClock) {
	t.Helper()
	st, err := store.OpenMemory("auth-" + strings.ReplaceAll(t.Name(), "/", "-"))
	if err != nil {
		t.Fatalf("打开内存库失败: %v", err)
	}
	t.Cleanup(func() { st.Close() })

	clock := newFakeClock()
	svc, err := NewService(st.DB(), Options{
		Secret:     testSecret,
		BcryptCost: bcrypt.MinCost,
		Now:        clock.Now,
	})
	if err != nil {
		t.Fatalf("创建鉴权服务失败: %v", err)
	}
	return svc, clock
}

func TestEnsureAdmin(t *testing.T) {
	svc, _ := newTestService(t)
	ctx := context.Background()

	password, created, err := svc.EnsureAdmin(ctx)
	if err != nil {
		t.Fatalf("EnsureAdmin 失败: %v", err)
	}
	if !created || password == "" {
		t.Fatalf("created = %v, password = %q, 期望创建并返回密码", created, password)
	}

	tokens, user, err := svc.Login(ctx, AdminUsername, password)
	if err != nil {
		t.Fatalf("使用初始密码登录失败: %v", err)
	}
	if user.Role != RoleAdmin || tokens.AccessToken == "" {
		t.Errorf("登录结果不符: user = %+v", user)
	}

	// 用户表非空时不再创建。
	if _, created, err := svc.EnsureAdmin(ctx); err != nil || created {
		t.Errorf("再次调用 created = %v, err = %v, 期望 false", created, err)
	}
	users, err := svc.ListUsers(ctx)
	if err != nil || len(users) != 1 {
		t.Errorf("用户数 = %d, err = %v, 期望 1", len(users), err)
	}
}

func TestLoginFlow(t *testing.T) {
	svc, clock := newTestService(t)
	ctx := context.Background()

	created, err := svc.CreateUser(ctx, "alice", "secret123", RoleUser)
	if err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	if created.ID == 0 || created.LastLoginAt != nil {
		t.Errorf("新建用户 = %+v", created)
	}

	tokens, user, err := svc.Login(ctx, "alice", "secret123")
	if err != nil {
		t.Fatalf("登录失败: %v", err)
	}
	if user.ID != created.ID || user.Username != "alice" || user.Role != RoleUser {
		t.Errorf("登录用户 = %+v", user)
	}
	if user.LastLoginAt == nil || !user.LastLoginAt.Equal(clock.Now()) {
		t.Errorf("最近登录时间 = %v, 期望 %v", user.LastLoginAt, clock.Now())
	}
	if tokens.AccessToken == "" || tokens.RefreshToken == "" {
		t.Fatal("登录未返回完整凭证")
	}
	if tokens.ExpiresIn != int64(DefaultAccessTTL/time.Second) {
		t.Errorf("expires_in = %d, 期望 %d", tokens.ExpiresIn, int64(DefaultAccessTTL/time.Second))
	}

	claims, err := svc.Verify(tokens.AccessToken)
	if err != nil {
		t.Fatalf("验证 access token 失败: %v", err)
	}
	if claims.UserID != created.ID || claims.Username != "alice" || claims.Role != RoleUser {
		t.Errorf("载荷 = %+v", claims)
	}

	// 库中只保存 refresh token 的哈希。
	var stored string
	if err := svc.db.QueryRowContext(ctx,
		`SELECT token_hash FROM refresh_tokens WHERE user_id = ?`, created.ID).Scan(&stored); err != nil {
		t.Fatalf("读取 refresh token 失败: %v", err)
	}
	if stored == tokens.RefreshToken {
		t.Error("库中不应保存 refresh token 明文")
	}
	if stored != hashToken(tokens.RefreshToken) {
		t.Error("库中保存的不是 refresh token 的哈希")
	}
}

func TestLoginInvalid(t *testing.T) {
	svc, _ := newTestService(t)
	ctx := context.Background()

	if _, err := svc.CreateUser(ctx, "alice", "secret123", RoleUser); err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	disabled := true
	if err := svc.UpdateUser(ctx, 1, UserPatch{Disabled: &disabled}); err != nil {
		t.Fatalf("禁用用户失败: %v", err)
	}

	cases := []struct {
		name     string
		username string
		password string
	}{
		{"密码错误", "alice", "wrong"},
		{"用户不存在", "bob", "secret123"},
		{"用户名为空", "", "secret123"},
		{"账号被禁用", "alice", "secret123"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if _, _, err := svc.Login(ctx, tc.username, tc.password); !errors.Is(err, ErrInvalidCredentials) {
				t.Errorf("错误 = %v, 期望 ErrInvalidCredentials", err)
			}
		})
	}
}

func TestAccessTokenExpiry(t *testing.T) {
	svc, clock := newTestService(t)
	ctx := context.Background()

	if _, err := svc.CreateUser(ctx, "alice", "secret123", RoleUser); err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	tokens, _, err := svc.Login(ctx, "alice", "secret123")
	if err != nil {
		t.Fatalf("登录失败: %v", err)
	}

	clock.Advance(DefaultAccessTTL - time.Second)
	if _, err := svc.Verify(tokens.AccessToken); err != nil {
		t.Errorf("未过期时验证失败: %v", err)
	}

	clock.Advance(2 * time.Second)
	if _, err := svc.Verify(tokens.AccessToken); !errors.Is(err, ErrTokenExpired) {
		t.Errorf("过期后错误 = %v, 期望 ErrTokenExpired", err)
	}
}

func TestAccessTokenInvalid(t *testing.T) {
	svc, _ := newTestService(t)
	ctx := context.Background()

	if _, err := svc.CreateUser(ctx, "alice", "secret123", RoleUser); err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	tokens, _, err := svc.Login(ctx, "alice", "secret123")
	if err != nil {
		t.Fatalf("登录失败: %v", err)
	}

	// 篡改签名。
	tampered := tokens.AccessToken[:len(tokens.AccessToken)-4] + "AAAA"
	if _, err := svc.Verify(tampered); !errors.Is(err, ErrTokenInvalid) {
		t.Errorf("篡改签名错误 = %v, 期望 ErrTokenInvalid", err)
	}

	for _, token := range []string{"", "not-a-token", "a.b.c"} {
		if _, err := svc.Verify(token); !errors.Is(err, ErrTokenInvalid) {
			t.Errorf("Verify(%q) 错误 = %v, 期望 ErrTokenInvalid", token, err)
		}
	}

	// 使用其他密钥签发的 token 不被接受。
	other, err := NewService(svc.db, Options{Secret: "another-secret", BcryptCost: bcrypt.MinCost})
	if err != nil {
		t.Fatalf("创建第二个服务失败: %v", err)
	}
	if _, err := other.Verify(tokens.AccessToken); !errors.Is(err, ErrTokenInvalid) {
		t.Errorf("跨密钥验证错误 = %v, 期望 ErrTokenInvalid", err)
	}
}

func TestRefreshFlow(t *testing.T) {
	svc, clock := newTestService(t)
	ctx := context.Background()

	if _, err := svc.CreateUser(ctx, "alice", "secret123", RoleUser); err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	login, _, err := svc.Login(ctx, "alice", "secret123")
	if err != nil {
		t.Fatalf("登录失败: %v", err)
	}

	clock.Advance(time.Minute)
	refreshed, user, err := svc.Refresh(ctx, login.RefreshToken)
	if err != nil {
		t.Fatalf("续期失败: %v", err)
	}
	if user.Username != "alice" {
		t.Errorf("续期用户 = %+v", user)
	}
	if refreshed.RefreshToken != login.RefreshToken {
		t.Error("续期应沿用原 refresh token，不做轮换")
	}
	if refreshed.AccessToken == login.AccessToken {
		t.Error("续期应签发新的 access token")
	}
	if _, err := svc.Verify(refreshed.AccessToken); err != nil {
		t.Errorf("续期后的 access token 无法验证: %v", err)
	}

	// 不存在的 token。
	if _, _, err := svc.Refresh(ctx, "deadbeef"); !errors.Is(err, ErrRefreshInvalid) {
		t.Errorf("无效 token 错误 = %v, 期望 ErrRefreshInvalid", err)
	}
	if _, _, err := svc.Refresh(ctx, ""); !errors.Is(err, ErrRefreshInvalid) {
		t.Errorf("空 token 错误 = %v, 期望 ErrRefreshInvalid", err)
	}
}

func TestRefreshExpired(t *testing.T) {
	svc, clock := newTestService(t)
	ctx := context.Background()

	if _, err := svc.CreateUser(ctx, "alice", "secret123", RoleUser); err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	tokens, _, err := svc.Login(ctx, "alice", "secret123")
	if err != nil {
		t.Fatalf("登录失败: %v", err)
	}

	clock.Advance(DefaultRefreshTTL + time.Second)
	if _, _, err := svc.Refresh(ctx, tokens.RefreshToken); !errors.Is(err, ErrRefreshInvalid) {
		t.Errorf("过期 token 错误 = %v, 期望 ErrRefreshInvalid", err)
	}

	// 过期后 token 被清除。
	var count int
	if err := svc.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM refresh_tokens`).Scan(&count); err != nil {
		t.Fatalf("统计 refresh token 失败: %v", err)
	}
	if count != 0 {
		t.Errorf("过期 token 未被清除, 剩余 %d 条", count)
	}
}

// TestRefreshAfterDisable 覆盖禁用用户后 refresh token 立即失效（决策 15）。
func TestRefreshAfterDisable(t *testing.T) {
	svc, _ := newTestService(t)
	ctx := context.Background()

	admin, err := svc.CreateUser(ctx, "admin", "adminpass", RoleAdmin)
	if err != nil {
		t.Fatalf("创建管理员失败: %v", err)
	}
	alice, err := svc.CreateUser(ctx, "alice", "secret123", RoleUser)
	if err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	tokens, _, err := svc.Login(ctx, "alice", "secret123")
	if err != nil {
		t.Fatalf("登录失败: %v", err)
	}
	if _, _, err := svc.Refresh(ctx, tokens.RefreshToken); err != nil {
		t.Fatalf("禁用前续期应成功: %v", err)
	}

	disabled := true
	if err := svc.UpdateUser(ctx, alice.ID, UserPatch{Disabled: &disabled}); err != nil {
		t.Fatalf("禁用用户失败: %v", err)
	}

	if _, _, err := svc.Refresh(ctx, tokens.RefreshToken); !errors.Is(err, ErrRefreshInvalid) {
		t.Errorf("禁用后续期错误 = %v, 期望 ErrRefreshInvalid", err)
	}

	var count int
	if err := svc.db.QueryRowContext(ctx,
		`SELECT COUNT(*) FROM refresh_tokens WHERE user_id = ?`, alice.ID).Scan(&count); err != nil {
		t.Fatalf("统计 refresh token 失败: %v", err)
	}
	if count != 0 {
		t.Errorf("禁用后仍残留 %d 条 refresh token", count)
	}

	// 管理员的 token 不受影响。
	if _, _, err := svc.Login(ctx, "admin", "adminpass"); err != nil {
		t.Errorf("管理员登录失败: %v", err)
	}
	if admin.ID == alice.ID {
		t.Error("测试数据异常：管理员与普通用户 ID 相同")
	}
}

func TestRevokeRefresh(t *testing.T) {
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

	// 带不匹配的 user_id 时不删除令牌：拿到他人令牌明文的一方不能使其掉线。
	if err := svc.RevokeRefresh(ctx, tokens.RefreshToken, user.ID+1); err != nil {
		t.Fatalf("撤销他人令牌失败: %v", err)
	}
	if _, _, err := svc.Refresh(ctx, tokens.RefreshToken); err != nil {
		t.Fatalf("撤销他人令牌后本令牌应仍有效: %v", err)
	}

	if err := svc.RevokeRefresh(ctx, tokens.RefreshToken, user.ID); err != nil {
		t.Fatalf("退出登录失败: %v", err)
	}
	if _, _, err := svc.Refresh(ctx, tokens.RefreshToken); !errors.Is(err, ErrRefreshInvalid) {
		t.Errorf("退出后续期错误 = %v, 期望 ErrRefreshInvalid", err)
	}
	// 重复撤销不报错。
	if err := svc.RevokeRefresh(ctx, tokens.RefreshToken, user.ID); err != nil {
		t.Errorf("重复撤销失败: %v", err)
	}
	if err := svc.RevokeRefresh(ctx, "", user.ID); err != nil {
		t.Errorf("空 token 撤销失败: %v", err)
	}
}

func TestRevokeAllRefresh(t *testing.T) {
	svc, _ := newTestService(t)
	ctx := context.Background()

	user, err := svc.CreateUser(ctx, "alice", "secret123", RoleUser)
	if err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	first, _, err := svc.Login(ctx, "alice", "secret123")
	if err != nil {
		t.Fatalf("首次登录失败: %v", err)
	}
	second, _, err := svc.Login(ctx, "alice", "secret123")
	if err != nil {
		t.Fatalf("再次登录失败: %v", err)
	}

	if err := svc.RevokeAllRefresh(ctx, user.ID); err != nil {
		t.Fatalf("撤销全部 token 失败: %v", err)
	}
	for _, token := range []string{first.RefreshToken, second.RefreshToken} {
		if _, _, err := svc.Refresh(ctx, token); !errors.Is(err, ErrRefreshInvalid) {
			t.Errorf("撤销后续期错误 = %v, 期望 ErrRefreshInvalid", err)
		}
	}
}

func TestChangePassword(t *testing.T) {
	svc, _ := newTestService(t)
	ctx := context.Background()

	user, err := svc.CreateUser(ctx, "alice", "secret123", RoleUser)
	if err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}

	if err := svc.ChangePassword(ctx, user.ID, "wrong", "newpass123"); !errors.Is(err, ErrOldPasswordMismatch) {
		t.Errorf("旧密码错误 = %v, 期望 ErrOldPasswordMismatch", err)
	}
	if err := svc.ChangePassword(ctx, user.ID, "secret123", ""); !errors.Is(err, ErrInvalidInput) {
		t.Errorf("空新密码错误 = %v, 期望 ErrInvalidInput", err)
	}
	if err := svc.ChangePassword(ctx, 9999, "secret123", "newpass123"); !errors.Is(err, ErrUserNotFound) {
		t.Errorf("用户不存在错误 = %v, 期望 ErrUserNotFound", err)
	}

	if err := svc.ChangePassword(ctx, user.ID, "secret123", "newpass123"); err != nil {
		t.Fatalf("修改密码失败: %v", err)
	}
	if _, _, err := svc.Login(ctx, "alice", "secret123"); !errors.Is(err, ErrInvalidCredentials) {
		t.Errorf("旧密码仍可登录, err = %v", err)
	}
	if _, _, err := svc.Login(ctx, "alice", "newpass123"); err != nil {
		t.Errorf("新密码登录失败: %v", err)
	}
}

func TestCreateUserValidation(t *testing.T) {
	svc, _ := newTestService(t)
	ctx := context.Background()

	if _, err := svc.CreateUser(ctx, "alice", "secret123", RoleUser); err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	if _, err := svc.CreateUser(ctx, "alice", "otherpass", RoleUser); !errors.Is(err, ErrUsernameTaken) {
		t.Errorf("重复用户名错误 = %v, 期望 ErrUsernameTaken", err)
	}

	invalid := []struct {
		name     string
		username string
		password string
		role     string
	}{
		{"用户名为空", "", "secret123", RoleUser},
		{"用户名为空白", "   ", "secret123", RoleUser},
		{"密码为空", "bob", "", RoleUser},
		{"密码过短", "bob", "short12", RoleUser},
		{"未知角色", "bob", "secret123", "superuser"},
		{"角色为空", "bob", "secret123", ""},
	}
	for _, tc := range invalid {
		t.Run(tc.name, func(t *testing.T) {
			if _, err := svc.CreateUser(ctx, tc.username, tc.password, tc.role); !errors.Is(err, ErrInvalidInput) {
				t.Errorf("错误 = %v, 期望 ErrInvalidInput", err)
			}
		})
	}

	// 用户名两端空白在创建时被去除。
	if _, err := svc.CreateUser(ctx, "  bob  ", "secret123", RoleUser); err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	if _, _, err := svc.Login(ctx, "bob", "secret123"); err != nil {
		t.Errorf("去除空白后的用户名登录失败: %v", err)
	}
}

func TestUpdateUser(t *testing.T) {
	svc, _ := newTestService(t)
	ctx := context.Background()

	admin, err := svc.CreateUser(ctx, "admin", "adminpass", RoleAdmin)
	if err != nil {
		t.Fatalf("创建管理员失败: %v", err)
	}
	alice, err := svc.CreateUser(ctx, "alice", "secret123", RoleUser)
	if err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}

	role := RoleAdmin
	if err := svc.UpdateUser(ctx, alice.ID, UserPatch{Role: &role}); err != nil {
		t.Fatalf("提升角色失败: %v", err)
	}
	got, err := svc.GetUser(ctx, alice.ID)
	if err != nil || got.Role != RoleAdmin {
		t.Errorf("角色 = %q, err = %v, 期望 admin", got.Role, err)
	}

	password := "resetpass"
	if err := svc.UpdateUser(ctx, alice.ID, UserPatch{Password: &password}); err != nil {
		t.Fatalf("重置密码失败: %v", err)
	}
	if _, _, err := svc.Login(ctx, "alice", "resetpass"); err != nil {
		t.Errorf("重置后的密码登录失败: %v", err)
	}

	badRole := "root"
	if err := svc.UpdateUser(ctx, alice.ID, UserPatch{Role: &badRole}); !errors.Is(err, ErrInvalidInput) {
		t.Errorf("非法角色错误 = %v, 期望 ErrInvalidInput", err)
	}
	emptyPassword := ""
	if err := svc.UpdateUser(ctx, alice.ID, UserPatch{Password: &emptyPassword}); !errors.Is(err, ErrInvalidInput) {
		t.Errorf("空密码错误 = %v, 期望 ErrInvalidInput", err)
	}
	if err := svc.UpdateUser(ctx, 9999, UserPatch{Role: &role}); !errors.Is(err, ErrUserNotFound) {
		t.Errorf("用户不存在错误 = %v, 期望 ErrUserNotFound", err)
	}
	_ = admin
}

func TestLastAdminProtection(t *testing.T) {
	svc, _ := newTestService(t)
	ctx := context.Background()

	admin, err := svc.CreateUser(ctx, "admin", "adminpass", RoleAdmin)
	if err != nil {
		t.Fatalf("创建管理员失败: %v", err)
	}

	if err := svc.DeleteUser(ctx, admin.ID); !errors.Is(err, ErrLastAdmin) {
		t.Errorf("删除唯一管理员错误 = %v, 期望 ErrLastAdmin", err)
	}
	disabled := true
	if err := svc.UpdateUser(ctx, admin.ID, UserPatch{Disabled: &disabled}); !errors.Is(err, ErrLastAdmin) {
		t.Errorf("禁用唯一管理员错误 = %v, 期望 ErrLastAdmin", err)
	}
	userRole := RoleUser
	if err := svc.UpdateUser(ctx, admin.ID, UserPatch{Role: &userRole}); !errors.Is(err, ErrLastAdmin) {
		t.Errorf("降级唯一管理员错误 = %v, 期望 ErrLastAdmin", err)
	}

	// 有第二个管理员后即可删除。
	second, err := svc.CreateUser(ctx, "admin2", "pass2pass", RoleAdmin)
	if err != nil {
		t.Fatalf("创建第二个管理员失败: %v", err)
	}
	if err := svc.DeleteUser(ctx, admin.ID); err != nil {
		t.Fatalf("删除管理员失败: %v", err)
	}
	if _, err := svc.GetUser(ctx, admin.ID); !errors.Is(err, ErrUserNotFound) {
		t.Errorf("删除后仍可读取, err = %v", err)
	}
	if _, err := svc.GetUser(ctx, second.ID); err != nil {
		t.Errorf("第二个管理员被误删: %v", err)
	}
}

func TestDeleteUserRemovesTokens(t *testing.T) {
	svc, _ := newTestService(t)
	ctx := context.Background()

	if _, err := svc.CreateUser(ctx, "admin", "adminpass", RoleAdmin); err != nil {
		t.Fatalf("创建管理员失败: %v", err)
	}
	alice, err := svc.CreateUser(ctx, "alice", "secret123", RoleUser)
	if err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	tokens, _, err := svc.Login(ctx, "alice", "secret123")
	if err != nil {
		t.Fatalf("登录失败: %v", err)
	}

	if err := svc.DeleteUser(ctx, alice.ID); err != nil {
		t.Fatalf("删除用户失败: %v", err)
	}
	if _, _, err := svc.Refresh(ctx, tokens.RefreshToken); !errors.Is(err, ErrRefreshInvalid) {
		t.Errorf("删除后续期错误 = %v, 期望 ErrRefreshInvalid", err)
	}
	if err := svc.DeleteUser(ctx, alice.ID); !errors.Is(err, ErrUserNotFound) {
		t.Errorf("重复删除错误 = %v, 期望 ErrUserNotFound", err)
	}
}

func TestCountUsers(t *testing.T) {
	svc, _ := newTestService(t)
	ctx := context.Background()

	if _, err := svc.CreateUser(ctx, "admin", "adminpass", RoleAdmin); err != nil {
		t.Fatalf("创建管理员失败: %v", err)
	}
	alice, err := svc.CreateUser(ctx, "alice", "secret123", RoleUser)
	if err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	disabled := true
	if err := svc.UpdateUser(ctx, alice.ID, UserPatch{Disabled: &disabled}); err != nil {
		t.Fatalf("禁用用户失败: %v", err)
	}

	total, disabledCount, err := svc.CountUsers(ctx)
	if err != nil {
		t.Fatalf("统计用户失败: %v", err)
	}
	if total != 2 || disabledCount != 1 {
		t.Errorf("total = %d, disabled = %d, 期望 2 与 1", total, disabledCount)
	}
}

func TestNewServiceRequiresSecret(t *testing.T) {
	st, err := store.OpenMemory("auth-empty-secret")
	if err != nil {
		t.Fatalf("打开内存库失败: %v", err)
	}
	defer st.Close()

	if _, err := NewService(st.DB(), Options{}); err == nil {
		t.Error("空密钥时应返回错误")
	}
}

func TestFormatTimeUsedForTimestamps(t *testing.T) {
	svc, clock := newTestService(t)
	ctx := context.Background()

	user, err := svc.CreateUser(ctx, "alice", "secret123", RoleUser)
	if err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	if !user.CreatedAt.Equal(clock.Now()) {
		t.Errorf("created_at = %v, 期望 %v", user.CreatedAt, clock.Now())
	}

	// 库中时间戳为固定宽度 UTC 字符串。
	var createdAt string
	if err := svc.db.QueryRowContext(ctx,
		`SELECT created_at FROM users WHERE id = ?`, user.ID).Scan(&createdAt); err != nil {
		t.Fatalf("读取 created_at 失败: %v", err)
	}
	if createdAt != model.FormatTime(clock.Now()) {
		t.Errorf("库中 created_at = %q, 期望 %q", createdAt, model.FormatTime(clock.Now()))
	}
}
