import assert from 'node:assert/strict'
import { beforeEach, describe, it } from 'node:test'
import {
  clearTokens,
  currentUser,
  loadTokens,
  login,
  logout,
  mustChangePassword,
  request,
  saveTokens,
} from '../src/api.js'

function createMemoryStorage() {
  const map = new Map()
  return {
    getItem: (key) => (map.has(key) ? map.get(key) : null),
    setItem: (key, value) => map.set(key, String(value)),
    removeItem: (key) => map.delete(key),
    clear: () => map.clear(),
  }
}

function jsonResponse(status, body) {
  return new Response(body === null ? null : JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

let calls = []

beforeEach(() => {
  globalThis.localStorage = createMemoryStorage()
  calls = []
  globalThis.fetch = async (url, options) => {
    calls.push({ url, options })
    return jsonResponse(200, { ok: true })
  }
})

describe('令牌存储 helpers', () => {
  it('保存、读取与清除登录态', () => {
    assert.equal(loadTokens(), null)
    assert.equal(currentUser(), null)
    assert.equal(mustChangePassword(), false)

    saveTokens({
      access_token: 'acc-1',
      refresh_token: 'ref-1',
      user: { username: 'admin', role: 'admin', must_change_password: true },
    })
    assert.equal(currentUser().username, 'admin')
    assert.equal(mustChangePassword(), true)

    clearTokens()
    assert.equal(loadTokens(), null)
  })

  it('损坏的 JSON 安全返回 null', () => {
    globalThis.localStorage.setItem('nutvault.tokens', '{bad-json')
    assert.equal(loadTokens(), null)
  })
})

describe('request', () => {
  it('携带 Bearer token 并序列化对象 body', async () => {
    saveTokens({ access_token: 'tok-a', refresh_token: 'ref-a', user: { username: 'admin' } })
    const res = await request('/api/test', { method: 'POST', body: { name: 'a' } })
    assert.deepEqual(res, { ok: true })
    assert.equal(calls[0].options.headers.Authorization, 'Bearer tok-a')
    assert.equal(calls[0].options.headers['Content-Type'], 'application/json')
    assert.equal(calls[0].options.body, JSON.stringify({ name: 'a' }))
  })

  it('204 响应返回 null', async () => {
    globalThis.fetch = async () => new Response(null, { status: 204 })
    const res = await request('/api/trash/1', { method: 'DELETE' })
    assert.equal(res, null)
  })

  it('非 JSON 错误体保留文本为 error.message', async () => {
    globalThis.fetch = async () => new Response('网关超时', { status: 502 })
    await assert.rejects(
      () => request('/api/fail'),
      (err) => err.status === 502 && err.message === '网关超时',
    )
  })

  it('401 触发一次 refresh 并重试原请求', async () => {
    saveTokens({ access_token: 'old-acc', refresh_token: 'old-ref', user: { username: 'admin' } })
    let step = 0
    globalThis.fetch = async (url, options) => {
      calls.push({ url, options })
      step += 1
      if (step === 1) return jsonResponse(401, { error: 'expired' })
      if (step === 2) {
        return jsonResponse(200, {
          access_token: 'new-acc',
          refresh_token: 'new-ref',
          user: { username: 'admin' },
        })
      }
      return jsonResponse(200, { items: [1, 2] })
    }

    const data = await request('/api/resources')
    assert.deepEqual(data, { items: [1, 2] })
    assert.equal(calls[1].url, '/api/auth/refresh')
    assert.equal(calls[2].options.headers.Authorization, 'Bearer new-acc')
    assert.equal(loadTokens().access_token, 'new-acc')
  })

  it('refresh 失败时清除本地登录态并抛出 401 错误', async () => {
    saveTokens({ access_token: 'old-acc', refresh_token: 'bad-ref', user: { username: 'admin' } })
    globalThis.fetch = async (url) => {
      if (url === '/api/auth/refresh') return jsonResponse(401, { error: 'invalid' })
      return jsonResponse(401, { error: 'expired' })
    }

    await assert.rejects(
      () => request('/api/resources'),
      (err) => err.status === 401,
    )
    assert.equal(loadTokens(), null)
  })
})

describe('login / logout', () => {
  it('login 保存令牌并返回用户，logout 始终清空本地状态', async () => {
    globalThis.fetch = async (url) => {
      calls.push({ url })
      if (url === '/api/auth/login') {
        return jsonResponse(200, {
          access_token: 'a1',
          refresh_token: 'r1',
          user: { username: 'admin', role: 'admin' },
        })
      }
      return jsonResponse(500, { error: 'boom' })
    }

    const user = await login('admin', 'pw')
    assert.equal(user.username, 'admin')
    assert.equal(loadTokens().access_token, 'a1')

    await logout()
    assert.equal(loadTokens(), null)
  })
})
