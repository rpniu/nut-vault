<script setup>
import { onMounted, ref } from 'vue'
import { request } from '../api'
import { formatBytes, formatTime } from '../format'
import { notify, notifyError } from '../toast'

const items = ref([])
const totalSize = ref(0)
const thresholdExceeded = ref(false)
const loading = ref(false)
const error = ref('')

async function load() {
  loading.value = true
  error.value = ''
  try {
    const data = await request('/api/trash')
    items.value = data.items || []
    totalSize.value = data.total_size || 0
    thresholdExceeded.value = Boolean(data.threshold_exceeded)
  } catch (err) {
    error.value = err.message
    notifyError(err)
  } finally {
    loading.value = false
  }
}

onMounted(load)

async function restore(item) {
  if (!window.confirm(`还原「${item.name}」到 ${item.original_path}？`)) return

  try {
    await request(`/api/trash/${item.id}/restore`, { method: 'POST' })
    notify(`已还原 ${item.name}`, 'success')
    await load()
  } catch (err) {
    notifyError(err)
  }
}

async function purge(item) {
  if (!window.confirm(`彻底清除「${item.name}」？此操作不可恢复。`)) return

  try {
    await request(`/api/trash/${item.id}`, { method: 'DELETE' })
    notify(`已清除 ${item.name}`, 'success')
    await load()
  } catch (err) {
    notifyError(err)
  }
}

async function emptyTrash() {
  if (!items.value.length) return
  if (!window.confirm('清空回收站？所有条目将被彻底删除，不可恢复。')) return

  try {
    await request('/api/trash', { method: 'DELETE' })
    notify('回收站已清空', 'success')
    await load()
  } catch (err) {
    notifyError(err)
  }
}
</script>

<template>
  <div>
    <div class="row toolbar">
      <button :disabled="loading" @click="load">{{ loading ? '刷新中…' : '刷新' }}</button>
      <button class="danger" :disabled="!items.length" @click="emptyTrash">清空回收站</button>
      <div class="spacer"></div>
      <span class="muted tabular summary-text">
        共 {{ items.length }} 项，占用 {{ formatBytes(totalSize) }}
      </span>
    </div>

    <p v-if="thresholdExceeded" class="notice warning">
      回收站占用已超过告警阈值，建议及时清理（回收站不会自动清理）。
    </p>

    <p v-if="error" class="notice error">{{ error }}</p>

    <div class="card card-flush">
      <p v-if="!items.length && !loading" class="empty">回收站为空</p>

      <div v-else class="table-wrap">
        <table>
          <thead>
            <tr>
              <th>名称</th>
              <th>原路径</th>
              <th>类型</th>
              <th>大小</th>
              <th>删除时间</th>
              <th>删除者</th>
              <th class="actions">操作</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="item in items" :key="item.id">
              <td class="name-cell">{{ item.name }}</td>
              <td class="muted mono">{{ item.original_path }}</td>
              <td>
                <span class="tag neutral">{{ item.type === 'dir' ? '目录' : '文件' }}</span>
              </td>
              <td class="tabular muted">{{ formatBytes(item.size) }}</td>
              <td class="muted tabular nowrap">{{ formatTime(item.deleted_at) }}</td>
              <td>{{ item.deleted_by }}</td>
              <td class="actions">
                <button class="sm" @click="restore(item)">还原</button>
                <button class="sm danger" @click="purge(item)">彻底清除</button>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
  </div>
</template>

<style scoped>
.toolbar {
  margin-bottom: var(--space-4);
}

.summary-text {
  font-size: 13px;
}

.notice {
  margin-bottom: var(--space-4);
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
