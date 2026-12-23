<script setup>
import { onMounted, reactive, ref } from 'vue'
import { request } from '../api'
import { formatTime } from '../format'
import { notifyError } from '../toast'

const actionOptions = [
  ['', '全部动作'],
  ['resource.create', '创建资源'],
  ['resource.update', '重命名'],
  ['resource.move', '移动'],
  ['resource.tag', '打标签'],
  ['resource.delete', '删除资源'],
  ['pending.approve', '审核通过'],
  ['pending.reject', '审核驳回'],
  ['trash.restore', '还原'],
  ['trash.purge', '彻底清除'],
  ['consistency.resolve', '差异校准'],
  ['auth.login', '登录'],
  ['user.create', '创建用户'],
  ['user.update', '更新用户'],
  ['user.delete', '删除用户'],
]

const filters = reactive({ action: '', userId: '', from: '', to: '' })
const items = ref([])
const nextCursor = ref(null)
const hasMore = ref(false)
const loading = ref(false)
const error = ref('')

// 游标分页需要记录历史，才能回到上一页。
const cursorStack = ref([])

function buildQuery(cursor) {
  const params = new URLSearchParams()
  params.set('limit', '50')
  if (filters.action) params.set('action', filters.action)
  if (filters.userId.trim()) params.set('user_id', filters.userId.trim())
  if (filters.from) params.set('from', new Date(filters.from).toISOString())
  if (filters.to) params.set('to', new Date(filters.to).toISOString())
  if (cursor) params.set('cursor', cursor)
  return params.toString()
}

async function load(cursor = '') {
  loading.value = true
  error.value = ''
  try {
    const data = await request(`/api/audit?${buildQuery(cursor)}`)
    items.value = data.items || []
    nextCursor.value = data.next_cursor || null
    hasMore.value = Boolean(data.has_more)
  } catch (err) {
    error.value = err.message
    notifyError(err)
  } finally {
    loading.value = false
  }
}

function search() {
  cursorStack.value = []
  load()
}

function nextPage() {
  if (!nextCursor.value) return
  cursorStack.value.push(nextCursor.value)
  load(nextCursor.value)
}

function prevPage() {
  cursorStack.value.pop()
  const cursor = cursorStack.value[cursorStack.value.length - 1] || ''
  load(cursor)
}

function reset() {
  filters.action = ''
  filters.userId = ''
  filters.from = ''
  filters.to = ''
  search()
}

onMounted(() => load())
</script>

<template>
  <div>
    <div class="card filters">
      <div class="field">
        <label for="action">动作</label>
        <select id="action" v-model="filters.action">
          <option v-for="[value, label] in actionOptions" :key="value" :value="value">
            {{ label }}
          </option>
        </select>
      </div>

      <div class="field">
        <label for="userId">操作人 ID</label>
        <input id="userId" v-model="filters.userId" placeholder="留空为全部" />
      </div>

      <div class="field">
        <label for="from">起始时间</label>
        <input id="from" v-model="filters.from" type="datetime-local" />
      </div>

      <div class="field">
        <label for="to">结束时间</label>
        <input id="to" v-model="filters.to" type="datetime-local" />
      </div>

      <div class="field actions">
        <button class="primary" :disabled="loading" @click="search">查询</button>
        <button :disabled="loading" @click="reset">重置</button>
      </div>
    </div>

    <p v-if="error" class="notice error">{{ error }}</p>

    <div class="card card-flush">
      <p v-if="!items.length && !loading" class="empty">没有符合条件的日志</p>

      <div v-else class="table-wrap">
        <table>
          <thead>
            <tr>
              <th>时间</th>
              <th>操作人</th>
              <th>动作</th>
              <th>目标</th>
              <th>结果</th>
              <th>详情</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="item in items" :key="item.id">
              <td class="muted tabular nowrap">{{ formatTime(item.at) }}</td>
              <td class="user-cell">{{ item.username }}</td>
              <td><span class="tag neutral">{{ item.action }}</span></td>
              <td class="mono">{{ item.target || '—' }}</td>
              <td>
                <span class="status-dot" :class="item.result === 'ok' ? 'ok' : 'error'">
                  {{ item.result === 'ok' ? '成功' : '失败' }}
                </span>
              </td>
              <td class="muted">{{ item.detail || '—' }}</td>
            </tr>
          </tbody>
        </table>
      </div>

      <div v-if="items.length" class="row pager">
        <button class="sm" :disabled="!cursorStack.length || loading" @click="prevPage">上一页</button>
        <button class="sm" :disabled="!hasMore || loading" @click="nextPage">下一页</button>
        <span class="muted tabular pager-info">每页 50 条</span>
      </div>
    </div>
  </div>
</template>

<style scoped>
.filters {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(170px, 1fr));
  gap: var(--space-3);
  align-items: end;
  padding: 16px 20px;
  margin-bottom: var(--space-4);
}

.filters .actions {
  display: flex;
  gap: var(--space-2);
}

.notice {
  margin-bottom: var(--space-4);
}

.user-cell {
  font-weight: 500;
}

.nowrap {
  white-space: nowrap;
}

.pager {
  padding: 12px 16px;
  border-top: 1px solid var(--color-border);
  background: var(--color-surface-subtle);
}

.pager-info {
  font-size: 12.5px;
}
</style>
