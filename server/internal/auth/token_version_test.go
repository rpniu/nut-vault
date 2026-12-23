package auth

import (
	"context"
	"database/sql"
	"testing"

	_ "modernc.org/sqlite"
)

func openAuthTestService(t *testing.T) *Service {
	t.Helper()
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatalf("打开内存库失败: %v", err)
	}
	t.Cleanup(func() { _ = db.Close() })
	svc, err := NewService(db, Options{Secret: "test-secret", BcryptCost: 4})
	if err != nil {
		t.Fatalf("创建 auth 服务失败: %v", err)
	}
	return svc
}

func TestAccessTokenRealTimeRevocation(t *testing.T) {
	ctx := context.Background()
	svc := openAuthTestService(t)

	// 准备两个管理员，以便测试删除与降权不被「最后管理员」拦截。
	if _, err := svc.CreateUser(ctx, "admin1", "password123", RoleAdmin); err != nil {
		t.Fatalf("创建 admin1 失败: %v", err)
	}
	admin2, err := svc.CreateUser(ctx, "admin2", "password123", RoleAdmin)
	if err != nil {
		t.Fatalf("创建 admin2 失败: %v", err)
	}

	// 1. 初始 token 有效。
	tokens, _, err := svc.Login(ctx, "admin2", "password123")
	if err != nil {
		t.Fatalf("登录失败: %v", err)
	}
	claims, err := svc.Verify(tokens.AccessToken)
	if err != nil {
		t.Fatalf("验证 token 失败: %v", err)
	}
	if err := svc.ValidateAccessToken(ctx, claims); err != nil {
		t.Fatalf("初始 token 应有效: %v", err)
	}

	// 2. 改角色（降权）后旧 access token 立即失效。
	userRole := RoleUser
	if err := svc.UpdateUser(ctx, admin2.ID, UserPatch{Role: &userRole}); err != nil {
		t.Fatalf("降权失败: %v", err)
	}
	if err := svc.ValidateAccessToken(ctx, claims); err == nil {
		t.Fatal("降权后旧 access token 应立即失效")
	}

	// 3. 重新登录后改密，旧 access token 立即失效。
	tokens, _, err = svc.Login(ctx, "admin2", "password123")
	if err != nil {
		t.Fatalf("重新登录失败: %v", err)
	}
	claims, err = svc.Verify(tokens.AccessToken)
	if err != nil {
		t.Fatalf("验证新 token 失败: %v", err)
	}
	if err := svc.ChangePassword(ctx, admin2.ID, "password123", "newpass12345"); err != nil {
		t.Fatalf("改密失败: %v", err)
	}
	if err := svc.ValidateAccessToken(ctx, claims); err == nil {
		t.Fatal("改密后旧 access token 应立即失效")
	}

	// 4. 禁用用户后旧 access token 立即失效。
	tokens, _, err = svc.Login(ctx, "admin2", "newpass12345")
	if err != nil {
		t.Fatalf("改密后登录失败: %v", err)
	}
	claims, err = svc.Verify(tokens.AccessToken)
	if err != nil {
		t.Fatalf("验证 token 失败: %v", err)
	}
	disabled := true
	if err := svc.UpdateUser(ctx, admin2.ID, UserPatch{Disabled: &disabled}); err != nil {
		t.Fatalf("禁用用户失败: %v", err)
	}
	if err := svc.ValidateAccessToken(ctx, claims); err == nil {
		t.Fatal("禁用后旧 access token 应立即失效")
	}

	// 5. 删除用户后旧 access token 立即失效。
	if err := svc.DeleteUser(ctx, admin2.ID); err != nil {
		t.Fatalf("删除用户失败: %v", err)
	}
	if err := svc.ValidateAccessToken(ctx, claims); err == nil {
		t.Fatal("删除后旧 access token 应立即失效")
	}
}
