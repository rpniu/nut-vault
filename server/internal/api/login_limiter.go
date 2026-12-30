package api

import (
	"context"
	"net"
	"net/http"
	"sync"
	"time"

	"nutvault/internal/store"
)

// 登录限流参数（渐进式延迟，暂不启用人机验证）。
const (
	// loginDelayThreshold 是开始施加延迟前的免延迟连续失败次数。
	loginDelayThreshold = 2
	// loginBaseDelay 是超过阈值后的初始延迟，之后每次失败指数翻倍。
	loginBaseDelay = 1 * time.Second
	// loginMaxDelay 是单次延迟上限，避免长时间占用连接。
	loginMaxDelay = 15 * time.Second
	// loginDecayWindow 是失败计数衰减窗口：距上次失败超过该时长后计数归零。
	loginDecayWindow = 15 * time.Minute
	// loginPruneInterval 是 SQLite 过期记录清理最小间隔，避免每次失败都全表扫描。
	loginPruneInterval = 1 * time.Minute
	// maxTrackedAttempts 是内存兜底模式的条目上限。
	maxTrackedAttempts = 1024
)

// loginAttempt 是一个 key（用户名 + 来源 IP）的失败计数与下次免延迟时间。
type loginAttempt struct {
	failures    int
	lastFailure time.Time
	nextAllowed time.Time
}

// keyLock 用于串行化同一 key 的登录尝试，防止并发请求同时绕过渐进式延迟。
type keyLock struct {
	ch   chan struct{}
	refs int
}

// progressiveDelay 根据连续失败次数计算渐进式延迟：
// 1~2 次: 0s, 3 次: 1s, 4 次: 2s, 5 次: 4s, 6 次: 8s, 7 次及以上: 15s。
func progressiveDelay(failures int) time.Duration {
	if failures <= loginDelayThreshold {
		return 0
	}
	shift := failures - loginDelayThreshold - 1
	if shift > 10 {
		shift = 10
	}
	delay := loginBaseDelay << shift
	if delay > loginMaxDelay {
		return loginMaxDelay
	}
	return delay
}

// loginLimiter 按「用户名 + 来源 IP」统计连续登录失败次数，并施加渐进式延迟。
//
// 当注入 store 时计数持久化在 SQLite login_attempts 表中（复用 locked_until 存储 nextAllowed）；
// 双维度键避免单个恶意来源仅凭用户名就把其他 IP 的正常用户一并拖慢。
// 不会硬性禁用账号：输入正确密码后仍可登录并立即清零计数。
// 不存在的用户名同样计数，避免借此探测账号是否存在。
type loginLimiter struct {
	mu        sync.Mutex
	store     *store.Store
	attempts  map[string]*loginAttempt
	keyLocks  map[string]*keyLock
	lastPrune time.Time
	now       func() time.Time
	// waitFn 允许测试替换真实睡眠，默认使用 time.NewTimer 响应请求取消。
	waitFn func(context.Context, time.Duration) error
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

// waitDuration 返回指定 key 在本次登录校验前需要等待的时长；上限为 loginMaxDelay。
// 若数据库中残留超过 loginMaxDelay 的 locked_until 记录，也会被封顶避免长时间拒之门外。
func (l *loginLimiter) waitDuration(key string) time.Duration {
	l.mu.Lock()
	defer l.mu.Unlock()

	now := l.now()
	var nextAllowed time.Time
	if l.store != nil {
		a, found, err := l.store.GetLoginAttempt(context.Background(), key)
		if err != nil || !found {
			return 0
		}
		nextAllowed = a.LockedUntil
	} else {
		a, ok := l.attempts[key]
		if !ok {
			return 0
		}
		nextAllowed = a.nextAllowed
	}

	remain := nextAllowed.Sub(now)
	if remain <= 0 {
		return 0
	}
	if remain > loginMaxDelay {
		return loginMaxDelay
	}
	return remain
}

// wait 按指定时长休眠并响应 ctx 取消。
func (l *loginLimiter) wait(ctx context.Context, d time.Duration) error {
	if d <= 0 {
		return nil
	}
	if l.waitFn != nil {
		return l.waitFn(ctx, d)
	}
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-timer.C:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

// lockKey 串行化同一 key（用户名 + 来源 IP）的登录流程，防止并发爆破绕过延迟。
func (l *loginLimiter) lockKey(ctx context.Context, key string) (func(), error) {
	l.mu.Lock()
	if l.keyLocks == nil {
		l.keyLocks = map[string]*keyLock{}
	}
	kl, ok := l.keyLocks[key]
	if !ok {
		kl = &keyLock{ch: make(chan struct{}, 1)}
		l.keyLocks[key] = kl
	}
	kl.refs++
	l.mu.Unlock()

	select {
	case kl.ch <- struct{}{}:
		return func() {
			<-kl.ch
			l.mu.Lock()
			kl.refs--
			if kl.refs == 0 {
				delete(l.keyLocks, key)
			}
			l.mu.Unlock()
		}, nil
	case <-ctx.Done():
		l.mu.Lock()
		kl.refs--
		if kl.refs == 0 {
			delete(l.keyLocks, key)
		}
		l.mu.Unlock()
		return nil, ctx.Err()
	}
}

// fail 记录一次失败，并按连续失败次数更新下次允许无延迟尝试的时间。
func (l *loginLimiter) fail(key string) {
	l.failWithContext(context.Background(), key)
}

func (l *loginLimiter) failWithContext(ctx context.Context, key string) {
	l.mu.Lock()
	defer l.mu.Unlock()

	now := l.now()
	if l.store != nil {
		// 使用 WithoutCancel 防止攻击者发完错误密码后立刻断开连接绕过失败计数。
		writeCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 2*time.Second)
		defer cancel()
		if l.lastPrune.IsZero() || now.Sub(l.lastPrune) >= loginPruneInterval {
			if err := l.store.PruneLoginAttempts(writeCtx, now.Add(-loginDecayWindow), now); err == nil {
				l.lastPrune = now
			}
		}
		a, found, err := l.store.GetLoginAttempt(writeCtx, key)
		if err != nil {
			return
		}
		if !found || now.Sub(a.LastFailure) > loginDecayWindow {
			a = store.LoginAttempt{}
		}
		a.Failures++
		a.LastFailure = now
		if delay := progressiveDelay(a.Failures); delay > 0 {
			a.LockedUntil = now.Add(delay)
		} else {
			a.LockedUntil = time.Time{}
		}
		_ = l.store.UpsertLoginAttempt(writeCtx, key, a)
		return
	}

	if len(l.attempts) >= maxTrackedAttempts {
		l.pruneLocked(now)
	}
	a, ok := l.attempts[key]
	if !ok {
		a = &loginAttempt{}
		l.attempts[key] = a
	}
	if !a.lastFailure.IsZero() && now.Sub(a.lastFailure) > loginDecayWindow {
		a.failures = 0
	}
	a.failures++
	a.lastFailure = now
	if delay := progressiveDelay(a.failures); delay > 0 {
		a.nextAllowed = now.Add(delay)
	} else {
		a.nextAllowed = time.Time{}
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
		if now.Sub(a.lastFailure) > loginDecayWindow && !a.nextAllowed.After(now) {
			delete(l.attempts, name)
		}
	}
}
