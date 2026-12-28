package api

import (
	"context"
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

	// 前 2 次失败无延迟，第 3 次失败后产生 1s 延迟，第 4 次 2s，第 5 次 4s。
	expected := []time.Duration{0, 0, 1 * time.Second, 2 * time.Second, 4 * time.Second}
	for i, want := range expected {
		limiter1.fail(keyA)
		if got := limiter1.waitDuration(keyA); got != want {
			t.Fatalf("第 %d 次失败后延迟 = %v, 期望 %v", i+1, got, want)
		}
	}

	// 新建实例模拟服务重启：同一 username + IP 仍保留渐进式延迟。
	limiter2 := newPersistentLoginLimiter(st, clock)
	if got := limiter2.waitDuration(keyA); got != 4*time.Second {
		t.Fatalf("重启后同一用户名+IP 延迟 = %v, 期望 4s", got)
	}
	// 不同来源 IP 不受牵连。
	if got := limiter2.waitDuration(keyB); got != 0 {
		t.Fatalf("不同来源 IP 不应被同一用户名连带延迟，实际 = %v", got)
	}

	// 超过衰减窗口后延迟消失。
	now = now.Add(loginDecayWindow + time.Minute)
	if got := limiter2.waitDuration(keyA); got != 0 {
		t.Fatalf("衰减窗口结束后延迟应归零，实际 = %v", got)
	}

	// 按用户名清除所有 IP 记录。
	now = time.Date(2026, 12, 23, 13, 0, 0, 0, time.UTC)
	for i := 0; i < 4; i++ {
		limiter2.fail(keyA)
	}
	if err := st.ClearLoginAttemptsForUser(t.Context(), "alice"); err != nil {
		t.Fatalf("清除用户限流记录失败: %v", err)
	}
	if got := limiter2.waitDuration(keyA); got != 0 {
		t.Fatalf("清除后延迟应归零，实际 = %v", got)
	}
}

func TestLoginLimiterLockKeyAndCanceledContext(t *testing.T) {
	st, err := store.OpenMemory("login_limiter_cancel")
	if err != nil {
		t.Fatalf("打开内存库失败: %v", err)
	}
	defer st.Close()

	now := time.Date(2026, 12, 28, 12, 0, 0, 0, time.UTC)
	limiter := newPersistentLoginLimiter(st, func() time.Time { return now })
	key := "bob\x0010.0.0.9"

	// 已取消的请求上下文仍应成功记录失败计数，防止断连绕过限流。
	canceledCtx, cancel := context.WithCancel(context.Background())
	cancel()
	for i := 0; i < 3; i++ {
		limiter.failWithContext(canceledCtx, key)
	}
	if got := limiter.waitDuration(key); got != 1*time.Second {
		t.Fatalf("断连上下文下第 3 次失败后延迟 = %v, 期望 1s", got)
	}

	// 同一 key 的 lockKey 应互斥，且等待方在 ctx 取消时能正确退出并释放引用。
	unlock1, err := limiter.lockKey(context.Background(), key)
	if err != nil {
		t.Fatalf("首次获取 lockKey 失败: %v", err)
	}
	waitCtx, cancelWait := context.WithTimeout(context.Background(), 30*time.Millisecond)
	defer cancelWait()
	if _, err := limiter.lockKey(waitCtx, key); err == nil {
		t.Fatal("并发获取同一 key 时等待超时应返回错误")
	}
	unlock1()

	// 释放后应可再次正常获取并清理 keyLocks 条目。
	unlock2, err := limiter.lockKey(context.Background(), key)
	if err != nil {
		t.Fatalf("释放后再次获取 lockKey 失败: %v", err)
	}
	unlock2()
	limiter.mu.Lock()
	left := len(limiter.keyLocks)
	limiter.mu.Unlock()
	if left != 0 {
		t.Fatalf("全部释放后 keyLocks 应为空，实际 = %d", left)
	}
}
