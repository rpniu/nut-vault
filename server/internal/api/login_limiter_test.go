package api

import (
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"nutvault/internal/store"
)

func TestLoginLimiterPersistenceAndIPDimension(t *testing.T) {
	st, err := store.OpenMemory("login_limiter_persist")
	if err != nil {
		t.Fatalf("打开内存库失败: %v", err)
	}
	defer st.Close()

	now := time.Date(2026, 12, 23, 12, 0, 0, 0, time.UTC)
	clock := func() time.Time { return now }

	limiter1 := newPersistentLoginLimiter(st, clock)
	reqA := httptest.NewRequest(http.MethodPost, "/api/auth/login", nil)
	reqA.RemoteAddr = "10.0.0.1:1234"
	reqB := httptest.NewRequest(http.MethodPost, "/api/auth/login", nil)
	reqB.RemoteAddr = "10.0.0.2:5678"

	keyA := loginAttemptKey("alice", reqA)
	keyB := loginAttemptKey("alice", reqB)

	for i := 0; i < loginMaxFailures; i++ {
		limiter1.fail(keyA)
	}

	// 新建实例模拟服务重启：同一 username + IP 仍保持锁定。
	limiter2 := newPersistentLoginLimiter(st, clock)
	if ok, _ := limiter2.allowed(keyA); ok {
		t.Fatal("重启后同一用户名+IP 应仍处于锁定状态")
	}
	// 不同来源 IP 不受牵连。
	if ok, _ := limiter2.allowed(keyB); !ok {
		t.Fatal("不同来源 IP 不应被同一用户名连带锁定")
	}

	// 超过锁定窗口后恢复。
	now = now.Add(loginLockWindow + time.Minute)
	if ok, _ := limiter2.allowed(keyA); !ok {
		t.Fatal("锁定窗口结束后应恢复允许登录")
	}
}
