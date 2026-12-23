<script setup>
import { computed, onMounted, ref } from 'vue'
import { request } from '../api'
import { formatBytes, kindLabel } from '../format'
import { notifyError } from '../toast'

const stats = ref(null)
const loading = ref(false)
const error = ref('')

async function load() {
  loading.value = true
  error.value = ''
  try {
    stats.value = await request('/api/stats')
  } catch (err) {
    error.value = err.message
    notifyError(err)
  } finally {
    loading.value = false
  }
}

onMounted(load)

// 类型分布按数量降序，便于阅读。
const kinds = computed(() => {
  const byKind = stats.value?.by_kind || {}
  return Object.entries(byKind)
    .map(([kind, count]) => ({ kind, count }))
    .sort((a, b) => b.count - a.count)
})

const totalKindCount = computed(() => kinds.value.reduce((sum, item) => sum + item.count, 0))

const diskPercent = computed(() => {
  const percent = stats.value?.disk?.used_percent || 0
  return Math.min(100, Math.max(0, percent))
})

const diskLevel = computed(() => {
  if (diskPercent.value >= 90) return 'danger'
  if (diskPercent.value >= 75) return 'warning'
  return 'normal'
})

function kindColor(kind) {
  switch (kind) {
    case 'image':
      return 'var(--tint-image)'
    case 'video':
      return 'var(--tint-video)'
    case 'pdf':
      return 'var(--tint-pdf)'
    case 'text':
      return 'var(--tint-text)'
    case 'archive':
      return 'var(--tint-archive)'
    default:
      return 'var(--tint-other)'
  }
}
</script>

<template>
  <div>
    <div class="row toolbar">
      <button :disabled="loading" @click="load">{{ loading ? '刷新中…' : '刷新' }}</button>
      <div class="spacer"></div>
      <span v-if="stats" class="muted tabular summary-text">
        磁盘可用 {{ formatBytes(stats.disk.free) }} / 共 {{ formatBytes(stats.disk.total) }}
      </span>
    </div>

    <p v-if="error" class="notice error">{{ error }}</p>

    <div v-if="stats" class="grid">
      <div class="card metric">
        <div class="metric-head">
          <span class="metric-label">资源总数</span>
          <span class="tag neutral">库</span>
        </div>
        <div class="metric-value tabular">{{ stats.resources.total }}</div>
        <div class="muted tabular metric-foot">占用 {{ formatBytes(stats.resources.total_size) }}</div>
      </div>

      <div class="card metric" :class="{ highlight: stats.pending.total > 0 }">
        <div class="metric-head">
          <span class="metric-label">待审核</span>
          <span v-if="stats.pending.total > 0" class="tag warning">待处理</span>
        </div>
        <div class="metric-value tabular">{{ stats.pending.total }}</div>
        <div class="muted tabular metric-foot">占用 {{ formatBytes(stats.pending.total_size) }}</div>
      </div>

      <div class="card metric" :class="{ warning: stats.trash.threshold_exceeded }">
        <div class="metric-head">
          <span class="metric-label">回收站</span>
          <span v-if="stats.trash.threshold_exceeded" class="tag danger">超阈值</span>
        </div>
        <div class="metric-value tabular">{{ stats.trash.total }}</div>
        <div class="muted tabular metric-foot">
          占用 {{ formatBytes(stats.trash.total_size) }}
        </div>
      </div>

      <div class="card metric">
        <div class="metric-head">
          <span class="metric-label">用户</span>
        </div>
        <div class="metric-value tabular">{{ stats.users.total }}</div>
        <div class="muted tabular metric-foot">已禁用 {{ stats.users.disabled }}</div>
      </div>
    </div>

    <div v-if="stats" class="detail-grid">
      <div class="card">
        <div class="card-head">
          <h3>磁盘使用率</h3>
          <span class="tag tabular" :class="diskLevel === 'normal' ? 'success' : diskLevel">
            {{ diskPercent.toFixed(1) }}%
          </span>
        </div>
        <div class="progress progress-lg">
          <div
            class="progress-bar"
            :class="diskLevel"
            :style="{ width: diskPercent + '%' }"
          ></div>
        </div>
        <div class="row disk-meta tabular muted">
          <span>已用 {{ formatBytes(stats.disk.total - stats.disk.free) }}</span>
          <div class="spacer"></div>
          <span>可用 {{ formatBytes(stats.disk.free) }}</span>
        </div>
      </div>

      <div class="card">
        <div class="card-head">
          <h3>类型分布</h3>
          <span class="muted tabular meta-count">共 {{ totalKindCount }} 个文件</span>
        </div>
        <p v-if="!kinds.length" class="muted empty-inline">暂无文件</p>
        <div v-for="item in kinds" :key="item.kind" class="kind-row">
          <span class="kind-name">
            <span class="kind-dot" :style="{ background: kindColor(item.kind) }"></span>
            {{ kindLabel(item.kind) }}
          </span>
          <div class="progress">
            <div
              class="progress-bar"
              :style="{
                width: (totalKindCount ? (item.count / totalKindCount) * 100 : 0) + '%',
                background: kindColor(item.kind),
              }"
            ></div>
          </div>
          <span class="kind-count tabular">{{ item.count }}</span>
        </div>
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

.grid {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(200px, 1fr));
  gap: var(--space-4);
  margin-bottom: var(--space-4);
}

.detail-grid {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(300px, 1fr));
  gap: var(--space-4);
}

.detail-grid .card + .card {
  margin-top: 0;
}

.metric {
  padding: 18px 20px;
}

.metric.warning {
  border-color: var(--color-danger);
}

.metric.highlight {
  border-color: var(--color-warning);
}

.metric-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  min-height: 20px;
}

.metric-label {
  color: var(--color-text-muted);
  font-size: 12.5px;
  font-weight: 500;
}

.metric-value {
  margin: 6px 0 4px;
  font-size: 30px;
  font-weight: 700;
  line-height: 1.15;
  letter-spacing: -0.03em;
}

.metric-foot {
  font-size: 12.5px;
}

.card-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  margin-bottom: var(--space-4);
}

.card-head h3 {
  font-size: 15px;
}

.meta-count {
  font-size: 12px;
}

.progress {
  flex: 1;
  height: 7px;
  overflow: hidden;
  border-radius: 999px;
  background: var(--color-input-bg);
}

.progress-lg {
  height: 10px;
}

.progress-bar {
  height: 100%;
  border-radius: 999px;
  background: var(--color-primary);
  transition: width 0.35s var(--ease);
}

.progress-bar.warning {
  background: var(--color-warning);
}

.progress-bar.danger {
  background: var(--color-danger);
}

.disk-meta {
  margin-top: 10px;
  font-size: 12px;
}

.empty-inline {
  margin: 0;
  font-size: 13px;
}

.kind-row {
  display: flex;
  align-items: center;
  gap: var(--space-3);
  margin-bottom: 10px;
}

.kind-row:last-child {
  margin-bottom: 0;
}

.kind-name {
  display: inline-flex;
  align-items: center;
  gap: 8px;
  width: 78px;
  flex-shrink: 0;
  font-size: 13px;
  font-weight: 500;
}

.kind-dot {
  width: 8px;
  height: 8px;
  border-radius: 999px;
  flex-shrink: 0;
}

.kind-count {
  width: 42px;
  flex-shrink: 0;
  color: var(--color-text-muted);
  text-align: right;
  font-size: 13px;
  font-weight: 500;
}
</style>
