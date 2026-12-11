// 登录态与接口请求的统一封装。
//
// access token 过期时用 refresh token 自动续期并重试一次；续期失败则清除登录态，
// 由路由守卫把用户送回登录页（决策 15、70）。
//
// 令牌以明文存 localStorage（TOKEN_KEY），这是既有设计，风险边界如下：
// - 任何能在本页执行脚本的代码都能读到令牌，所以管理页不引入第三方组件库与外链脚本，
//   模板只用文本插值，不使用 v-html / innerHTML / eval；新增渲染方式时必须保持这一约束。
// - 令牌泄漏后服务端仍能止损：refresh token 可随退出登录或禁用用户失效（决策 15），
//   access token 默认 900 秒后自然过期（docs/API.md 的 expires_in）。
// - 改用 HttpOnly Cookie 需要服务端配合并处理 CSRF，管理页单侧改不了，不在此处半途而废。

const TOKEN_KEY = 'nutvault.tokens'

/** 读取本地保存的登录态。 */
export function loadTokens() {
  try {
    return JSON.parse(localStorage.getItem(TOKEN_KEY) || 'null')
  } catch {
    return null
  }
}

/** 保存登录态。 */
export function saveTokens(tokens) {
  localStorage.setItem(TOKEN_KEY, JSON.stringify(tokens))
}

/** 清除登录态。 */
export function clearTokens() {
  localStorage.removeItem(TOKEN_KEY)
}

/** 当前登录用户，未登录时为 null。 */
export function currentUser() {
  return loadTokens()?.user || null
}

// 并发请求同时遇到 401 时只续期一次。
let refreshing = null

async function refreshAccessToken() {
  if (refreshing) return refreshing

  refreshing = (async () => {
    const tokens = loadTokens()
    if (!tokens?.refresh_token) throw new Error('未登录')

    const res = await fetch('/api/auth/refresh', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refresh_token: tokens.refresh_token }),
    })
    if (!res.ok) {
      clearTokens()
      throw new Error('登录已过期，请重新登录')
    }

    const data = await res.json()
    saveTokens({
      access_token: data.access_token,
      refresh_token: data.refresh_token,
      user: data.user,
    })
    return data.access_token
  })()

  try {
    return await refreshing
  } finally {
    refreshing = null
  }
}

/**
 * 发起带鉴权的 fetch，并在 access token 过期时续期重试一次。
 * JSON 与文件请求共用这一层，避免媒体预览绕过自动续期。
 */
async function fetchWithAuth(path, options = {}, retried = false) {
  const tokens = loadTokens()
  const headers = { ...(options.headers || {}) }

  let body = options.body
  if (body && typeof body !== 'string' && !(body instanceof FormData)) {
    body = JSON.stringify(body)
    headers['Content-Type'] = headers['Content-Type'] || 'application/json'
  }
  if (tokens?.access_token) {
    headers.Authorization = `Bearer ${tokens.access_token}`
  }

  const res = await fetch(path, { ...options, headers, body })
  if (res.status === 401 && !retried && tokens?.refresh_token) {
    try {
      await refreshAccessToken()
      return fetchWithAuth(path, options, true)
    } catch {
      // 续期失败按未登录处理，交由调用方与路由守卫处理。
    }
  }
  return res
}

/** 读取接口的 JSON 响应；非 JSON 错误体保留为 error 文案。 */
async function readPayload(res) {
  const text = await res.text()
  if (!text) return null
  try {
    return JSON.parse(text)
  } catch {
    return { error: text }
  }
}

function responseError(res, payload) {
  const err = new Error(payload?.error || `请求失败（${res.status}）`)
  err.status = res.status
  err.payload = payload
  return err
}

/**
 * 发起 JSON 接口请求。
 *
 * @param {string} path 接口路径，如 /api/resources
 * @param {object} options fetch 选项，body 为对象时自动序列化
 */
export async function request(path, options = {}) {
  const res = await fetchWithAuth(path, options)
  if (res.status === 204) return null

  const payload = await readPayload(res)
  if (!res.ok) throw responseError(res, payload)
  return payload
}

/**
 * 读取文件内容。浏览器媒体标签不能携带 Bearer 头，需先取 Blob 再生成同源对象 URL。
 */
export async function requestBlob(path, options = {}) {
  const res = await fetchWithAuth(path, options)
  if (!res.ok) throw responseError(res, await readPayload(res))
  return res.blob()
}

/** 登录并保存登录态，返回用户信息。 */
export async function login(username, password) {
  const data = await request('/api/auth/login', {
    method: 'POST',
    body: { username, password },
  })
  saveTokens({
    access_token: data.access_token,
    refresh_token: data.refresh_token,
    user: data.user,
  })
  return data.user
}

/** 退出登录：通知服务端撤销 refresh token 并清除本地登录态。 */
export async function logout() {
  const tokens = loadTokens()
  try {
    await request('/api/auth/logout', {
      method: 'POST',
      body: tokens?.refresh_token ? { refresh_token: tokens.refresh_token } : undefined,
    })
  } catch {
    // 退出失败也要清本地状态。
  } finally {
    clearTokens()
  }
}

/** 修改自己的密码。成功后服务端清除待改密标记，需重新登录换取不受限的 token。 */
export async function changePassword(oldPassword, newPassword) {
  await request('/api/auth/password', {
    method: 'PATCH',
    body: { old_password: oldPassword, new_password: newPassword },
  })
}

/** 当前账号是否待改密（决策 24）。未登录时为 false。 */
export function mustChangePassword() {
  return loadTokens()?.user?.must_change_password === true
}
