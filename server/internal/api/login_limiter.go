package api

import (
	"context"
	"net"
	"net/http"
	"sync"
	"time"

	"nutvault/internal/store"
)

// 登录限流参数（docs/API.md「登录限流」）。
const (
	// loginMaxFailures 是触发锁定的连续失败次数。
	loginMaxFailures = 5
	// loginLockWindow 是锁定时长，同时也是失败计数的有效期：
	// 距上次失败超过该时长的记录视为过期，计数从 1 重新开始。
	loginLockWindow = 15 * time.Minute
	// maxTrackedAttempts 是内存兜底模式的条目上限。
	maxTrackedAttempts = 1024
)

// loginAttempt 是一个 key（用户名 + 来源 IP）的失败计数。
type loginAttempt struct {
	failures    int
	lastFailure time.Time
	lockedUntil time.Time
}

// loginLimiter 按「用户名 + 来源 IP」统计连续登录失败次数，达到上限后锁定一段时间。
//
// 当注入 store 时计数持久化在 SQLite login_attempts 表中，重启后锁定依然生效；
// 双维度键避免单个恶意来源仅凭用户名就把其他 IP 的正常用户一并锁死。
// 不存在的用户名同样计数，避免借此探测账号是否存在。
type loginLimiter struct {
	mu       sync.Mutex
	store    *store.Store
	attempts map[string]*loginAttempt
	now      func() time.Time
}

// newLoginLimiter 创建仅内存模式的限流器（测试用）。
func newLoginLimiter(now func() time.Time) *loginLimiter {
	return &loginLimiter{attempts: map[string]*loginAttempt{}, now: now}
}

// newPersistentLoginLimiter 创建基于 SQLite 持久化的限流器。
func newPersistentLoginLimiter(st *store.Store, now func() time.Time) *loginLimiter {
	return &loginLimiter{store: st, attempts: map[string]*loginAttempt{}, now: now}
}

// loginAttemptKey 构造「用户名 + 来源 IP」限流键。
func loginAttemptKey(username string, r *http.Request) string {
	ip := r.RemoteAddr
	if host, _, err := net.SplitHostPort(r.RemoteAddr); err == nil {
		ip = host
	}
	return username + "\x00" + ip
}

// allowed 判断指定 key 当前是否允许尝试登录；锁定期间返回 false 与剩余锁定时间。
func (l *loginLimiter) allowed(key string) (bool, time.Duration) {
	l.mu.Lock()
	defer l.mu.Unlock()

	if l.store != nil {
		a, found, err := l.store.GetLoginAttempt(context.Background(), key)
		if err == nil && found {
			if remain := a.LockedUntil.Sub(l.now()); remain > 0 {
				return false, remain
			}
			return true, 0
		}
		return true, 0
	}

	a, ok := l.attempts[key]
	if !ok {
		return true, 0
	}
	if remain := a.lockedUntil.Sub(l.now()); remain > 0 {
		return false, remain
	}
	return true, 0
}

// fail 记录一次失败；达到上限时锁定该 key。
func (l *loginLimiter) fail(key string) {
	l.mu.Lock()
	defer l.mu.Unlock()

	now := l.now()
	if l.store != nil {
		ctx := context.Background()
		_ = l.store.PruneLoginAttempts(ctx, now.Add(-loginLockWindow), now)
		a, found, err := l.store.GetLoginAttempt(ctx, key)
		if err != nil {
			return
		}
		if !found || now.Sub(a.LastFailure) > loginLockWindow {
			a = store.LoginAttempt{}
		}
		a.Failures++
		a.LastFailure = now
		if a.Failures >= loginMaxFailures {
			a.LockedUntil = now.Add(loginLockWindow)
			a.Failures = 0
		}
		_ = l.store.UpsertLoginAttempt(ctx, key, a)
		return
	}

	if len(l.attempts) >= maxTrackedAttempts {
		l.pruneLocked(now)
	}
	a, ok := l.attempts[key]
	if !ok {
		l.attempts[key] = &loginAttempt{failures: 1, lastFailure: now}
		return
	}
	if now.Sub(a.lastFailure) > loginLockWindow {
		a.failures = 0
	}
	a.failures++
	a.lastFailure = now
	if a.failures >= loginMaxFailures {
		a.lockedUntil = now.Add(loginLockWindow)
		a.failures = 0
	}
}

// reset 登录成功后清零指定 key 的计数。
func (l *loginLimiter) reset(key string) {
	l.mu.Lock()
	defer l.mu.Unlock()

	if l.store != nil {
		_ = l.store.DeleteLoginAttempt(context.Background(), key)
		return
	}
	delete(l.attempts, key)
}

// pruneLocked 清理已过期的条目，调用方需已持锁。
func (l *loginLimiter) pruneLocked(now time.Time) {
	for name, a := range l.attempts {
		if now.Sub(a.lastFailure) > loginLockWindow && !a.lockedUntil.After(now) {
			delete(l.attempts, name)
		}
	}
}
