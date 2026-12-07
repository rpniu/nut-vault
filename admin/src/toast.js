import { reactive } from 'vue'

// 轻量的全局提示，避免为几条消息引入组件库。
export const toastState = reactive({ items: [] })

let sequence = 0

/** 显示一条提示，3 秒后自动消失。 */
export function notify(message, type = 'info') {
  const id = ++sequence
  toastState.items.push({ id, message, type })

  setTimeout(() => {
    const index = toastState.items.findIndex((item) => item.id === id)
    if (index >= 0) toastState.items.splice(index, 1)
  }, 3200)
}

/** 以提示的形式展示接口错误。 */
export function notifyError(err) {
  notify(err?.message || '操作失败', 'error')
}
