<script setup>
import { onMounted, reactive, ref } from 'vue'
import { request } from '../api'
import { formatTime } from '../format'
import { notify, notifyError } from '../toast'

const users = ref([])
const loading = ref(false)
const error = ref('')

const form = reactive({ username: '', password: '', role: 'user' })
const creating = ref(false)

async function load() {
  loading.value = true
  error.value = ''
  try {
    const data = await request('/api/users')
    users.value = data.items || []
  } catch (err) {
    error.value = err.message
    notifyError(err)
  } finally {
    loading.value = false
  }
}

onMounted(load)

async function create() {
  if (!form.username.trim() || !form.password) {
    notify('用户名与密码不能为空', 'error')
    return
  }

  creating.value = true
  try {
    await request('/api/users', {
      method: 'POST',
      body: {
        username: form.username.trim(),
        password: form.password,
        role: form.role,
      },
    })
    notify(`已创建用户 ${form.username.trim()}`, 'success')
    form.username = ''
    form.password = ''
    form.role = 'user'
    await load()
  } catch (err) {
    notifyError(err)
  } finally {
    creating.value = false
  }
}

async function patch(user, body, message) {
  try {
    await request(`/api/users/${user.id}`, { method: 'PATCH', body })
    notify(message, 'success')
    await load()
  } catch (err) {
    notifyError(err)
  }
}

function toggleDisabled(user) {
  const next = !user.disabled
  const verb = next ? '禁用' : '启用'
  if (!window.confirm(`确定${verb}用户「${user.username}」？`)) return
  patch(user, { disabled: next }, `已${verb} ${user.username}`)
}

function changeRole(user) {
  const next = user.role === 'admin' ? 'user' : 'admin'
  const label = next === 'admin' ? '管理员' : '普通用户'
  if (!window.confirm(`把「${user.username}」改为${label}？`)) return
  patch(user, { role: next }, `已把 ${user.username} 改为${label}`)
}

function resetPassword(user) {
  const password = window.prompt(`为「${user.username}」设置新密码`, '')
  if (password === null) return
  if (!password) {
    notify('新密码不能为空', 'error')
    return
  }
  patch(user, { password }, `已重置 ${user.username} 的密码`)
}

async function remove(user) {
  if (!window.confirm(`删除用户「${user.username}」？该用户的登录状态会立即失效。`)) return

  try {
    await request(`/api/users/${user.id}`, { method: 'DELETE' })
    notify(`已删除 ${user.username}`, 'success')
    await load()
  } catch (err) {
    notifyError(err)
  }
}
</script>

<template>
  <div>
    <div class="card create">
      <div class="field">
        <label for="new-username">用户名</label>
        <input id="new-username" v-model="form.username" placeholder="登录名" />
      </div>
      <div class="field">
        <label for="new-password">初始密码</label>
        <input id="new-password" v-model="form.password" type="password" placeholder="登录密码" />
      </div>
      <div class="field">
        <label for="new-role">角色</label>
        <select id="new-role" v-model="form.role">
          <option value="user">普通用户</option>
          <option value="admin">管理员</option>
        </select>
      </div>
      <div class="field actions">
        <button class="primary" :disabled="creating" @click="create">
          {{ creating ? '创建中…' : '创建用户' }}
        </button>
      </div>
    </div>

    <p v-if="error" class="notice error">{{ error }}</p>

    <div class="card card-flush">
      <div class="row toolbar">
        <button class="sm" :disabled="loading" @click="load">{{ loading ? '刷新中…' : '刷新' }}</button>
        <div class="spacer"></div>
        <span class="muted tabular summary-text">共 {{ users.length }} 个用户</span>
      </div>

      <p v-if="!users.length && !loading" class="empty">暂无用户</p>

      <div v-else class="table-wrap">
        <table>
          <thead>
            <tr>
              <th>用户名</th>
              <th>角色</th>
              <th>状态</th>
              <th>创建时间</th>
              <th>最近登录</th>
              <th class="actions">操作</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="user in users" :key="user.id">
              <td class="name-cell">{{ user.username }}</td>
              <td>
                <span class="tag" :class="user.role === 'admin' ? '' : 'neutral'">
                  {{ user.role === 'admin' ? '管理员' : '普通用户' }}
                </span>
              </td>
              <td>
                <span class="status-dot" :class="user.disabled ? 'error' : 'ok'">
                  {{ user.disabled ? '已禁用' : '正常' }}
                </span>
              </td>
              <td class="muted tabular nowrap">{{ formatTime(user.created_at) }}</td>
              <td class="muted tabular nowrap">{{ formatTime(user.last_login_at) }}</td>
              <td class="actions">
                <button class="sm" @click="toggleDisabled(user)">{{ user.disabled ? '启用' : '禁用' }}</button>
                <button class="sm" @click="changeRole(user)">
                  {{ user.role === 'admin' ? '设为普通用户' : '设为管理员' }}
                </button>
                <button class="sm" @click="resetPassword(user)">重置密码</button>
                <button class="sm danger" @click="remove(user)">删除</button>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
  </div>
</template>

<style scoped>
.create {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(170px, 1fr));
  gap: var(--space-3);
  align-items: end;
  padding: 16px 20px;
  margin-bottom: var(--space-4);
}

.create .actions {
  display: flex;
}

.toolbar {
  padding: 12px 16px;
  border-bottom: 1px solid var(--color-border);
  background: var(--color-surface-subtle);
}

.summary-text {
  font-size: 12.5px;
}

.name-cell {
  font-weight: 500;
}

.nowrap {
  white-space: nowrap;
}

.actions {
  width: 1%;
  white-space: nowrap;
}

.actions button + button {
  margin-left: 6px;
}
</style>
