<script setup>
import { onMounted, ref } from 'vue'
import { request } from '../api'
import { formatBytes, formatTime, kindLabel } from '../format'
import { notify, notifyError } from '../toast'

const items = ref([])
const totalSize = ref(0)
const loading = ref(false)
const error = ref('')

async function load() {
  loading.value = true
  error.value = ''
  try {
    const data = await request('/api/pending')
    items.value = data.items || []
    totalSize.value = data.total_size || 0
  } catch (err) {
    error.value = err.message
    notifyError(err)
  } finally {
    loading.value = false
  }
}

onMounted(load)

async function approve(item) {
  try {
    await request(`/api/pending/${item.id}/approve`, { method: 'POST' })
    notify(`已通过 ${item.name}`, 'success')
    await load()
  } catch (err) {
    notifyError(err)
  }
}

async function reject(item) {
  const reason = window.prompt(`驳回「${item.name}」的原因（可留空）`, '')
  if (reason === null) return

  try {
    await request(`/api/pending/${item.id}/reject`, {
      method: 'POST',
      body: reason ? { reason } : {},
    })
    notify(`已驳回 ${item.name}`, 'success')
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
      <div class="spacer"></div>
      <span class="muted tabular summary-text">
        共 {{ items.length }} 项，占用 {{ formatBytes(totalSize) }}
      </span>
    </div>

    <p v-if="error" class="notice error">{{ error }}</p>

    <div class="card card-flush">
      <p v-if="!items.length && !loading" class="empty">暂无待审核文件</p>

      <div v-else class="table-wrap">
        <table>
          <thead>
            <tr>
              <th>文件名</th>
              <th>目标目录</th>
              <th>类型</th>
              <th>大小</th>
              <th>上传者</th>
              <th>上传时间</th>
              <th class="actions">操作</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="item in items" :key="item.id">
              <td class="name-cell">{{ item.name }}</td>
              <td class="muted mono">{{ item.target_path }}</td>
              <td><span class="tag neutral">{{ kindLabel(item.kind) }}</span></td>
              <td class="tabular muted">{{ formatBytes(item.size) }}</td>
              <td>{{ item.uploader }}</td>
              <td class="muted tabular nowrap">{{ formatTime(item.uploaded_at) }}</td>
              <td class="actions">
                <button class="sm primary" @click="approve(item)">通过</button>
                <button class="sm danger" @click="reject(item)">驳回</button>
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
