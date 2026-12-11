package api

import (
	"sync"
	"time"
)

// 登录限流参数（docs/API.md「登录限流」）。
const (
	// loginMaxFailures 是触发锁定的连续失败次数。
	loginMaxFailures = 5
	// loginLockWindow 是锁定时长，同时也是失败计数的有效期：
	// 距上次失败超过该时长的记录视为过期，计数从 1 重新开始。
	loginLockWindow = 15 * time.Minute
	// maxTrackedAttempts 是跟踪的用户名上限，超过后清理过期条目，
	// 避免随机用户名把映射撑大。
	maxTrackedAttempts = 1024
)

// loginAttempt 是一个用户名的失败计数。
type loginAttempt struct {
	failures    int
	lastFailure time.Time
	lockedUntil time.Time
}

// loginLimiter 按用户名统计连续登录失败次数，达到上限后锁定一段时间。
//
// 计数只在进程内存中：服务端是单实例 SQLite 部署，重启后清零。按用户名而非来源 IP
// 计数，避免同一局域网出口 IP 下的正常用户被连带锁定；代价是攻击者可以锁定指定
// 用户名，因此锁定时长保持较短。不存在的用户名同样计数，避免借此探测账号是否存在。
type loginLimiter struct {
	mu       sync.Mutex
	attempts map[string]*loginAttempt
	now      func() time.Time
}

// newLoginLimiter 创建限流器，now 用于取当前时间，测试可注入。
func newLoginLimiter(now func() time.Time) *loginLimiter {
	return &loginLimiter{attempts: map[string]*loginAttempt{}, now: now}
}

// allowed 判断该用户名当前是否允许尝试登录；锁定期间返回 false 与剩余锁定时间。
func (l *loginLimiter) allowed(username string) (bool, time.Duration) {
	l.mu.Lock()
	defer l.mu.Unlock()

	a, ok := l.attempts[username]
	if !ok {
		return true, 0
	}
	if remain := a.lockedUntil.Sub(l.now()); remain > 0 {
		return false, remain
	}
	return true, 0
}

// fail 记录一次失败；达到上限时锁定该用户名。
func (l *loginLimiter) fail(username string) {
	l.mu.Lock()
	defer l.mu.Unlock()

	now := l.now()
	if len(l.attempts) >= maxTrackedAttempts {
		l.pruneLocked(now)
	}

	a, ok := l.attempts[username]
	if !ok {
		l.attempts[username] = &loginAttempt{failures: 1, lastFailure: now}
		return
	}
	// 距上次失败超过锁定时长时计数从 1 重新开始，避免零星失败长期累积。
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

// reset 登录成功后清零该用户名的计数。
func (l *loginLimiter) reset(username string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	delete(l.attempts, username)
}

// pruneLocked 清理已过期的条目，调用方需已持锁。
func (l *loginLimiter) pruneLocked(now time.Time) {
	for name, a := range l.attempts {
		if now.Sub(a.lastFailure) > loginLockWindow && !a.lockedUntil.After(now) {
			delete(l.attempts, name)
		}
	}
}
