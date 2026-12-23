<script setup>
import { onMounted, ref } from 'vue'
import { request } from '../api'
import { formatBytes, formatTime } from '../format'
import { notify, notifyError } from '../toast'

const diffs = ref([])
const scannedAt = ref('')
const loading = ref(false)
const error = ref('')

// 差异类型与可选动作的中文说明。
const typeLabels = {
  disk_only: '磁盘有、库无',
  db_only: '库有、磁盘无',
  path_mismatch: '路径不一致',
}

const typeClasses = {
  disk_only: 'warning',
  db_only: 'danger',
  path_mismatch: '',
}

const actionLabels = {
  register: '登记入库',
  ignore: '忽略',
  delete_file: '删除磁盘文件',
  delete_record: '删除记录',
  mark_lost: '标记丢失',
  use_disk: '采用磁盘路径',
  use_db: '采用库路径',
}

async function scan() {
  loading.value = true
  error.value = ''
  try {
    const data = await request('/api/consistency/diff')
    diffs.value = data.diffs || []
    scannedAt.value = data.scanned_at || ''
  } catch (err) {
    error.value = err.message
    notifyError(err)
  } finally {
    loading.value = false
  }
}

onMounted(scan)

async function resolve(diff, action) {
  const label = actionLabels[action] || action
  if (!window.confirm(`对「${diff.path || diff.db_path}」执行「${label}」？`)) return

  try {
    const result = await request('/api/consistency/resolve', {
      method: 'POST',
      body: { diff_id: diff.id, action },
    })
    notify(`${label}成功，剩余 ${result.remaining} 处差异`, 'success')
    await scan()
  } catch (err) {
    notifyError(err)
  }
}

function diffPath(diff) {
  if (diff.type === 'path_mismatch') {
    return `${diff.db_path} → ${diff.disk_path}`
  }
  return diff.path
}
</script>

<template>
  <div>
    <div class="row toolbar">
      <button :disabled="loading" @click="scan">{{ loading ? '扫描中…' : '重新扫描' }}</button>
      <div class="spacer"></div>
      <span class="muted tabular summary-text">
        共 {{ diffs.length }} 处差异
        <template v-if="scannedAt">· 扫描于 {{ formatTime(scannedAt) }}</template>
      </span>
    </div>

    <p v-if="error" class="notice error">{{ error }}</p>

    <div class="card card-flush">
      <p v-if="!diffs.length && !loading" class="empty">没有发现差异，数据库与磁盘保持一致</p>

      <div v-else class="table-wrap">
        <table>
          <thead>
            <tr>
              <th>类型</th>
              <th>路径</th>
              <th>大小</th>
              <th class="actions">处理方式</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="diff in diffs" :key="diff.id">
              <td>
                <span class="tag" :class="typeClasses[diff.type] || 'neutral'">
                  {{ typeLabels[diff.type] || diff.type }}
                </span>
              </td>
              <td class="mono">{{ diffPath(diff) }}</td>
              <td class="tabular muted">{{ diff.size ? formatBytes(diff.size) : '—' }}</td>
              <td class="actions">
                <button
                  v-for="action in diff.actions"
                  :key="action"
                  class="sm"
                  :class="{ danger: action === 'delete_file' || action === 'delete_record' }"
                  @click="resolve(diff, action)"
                >
                  {{ actionLabels[action] || action }}
                </button>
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

.actions {
  width: 1%;
  white-space: nowrap;
}

.actions button + button {
  margin-left: 6px;
}
</style>
