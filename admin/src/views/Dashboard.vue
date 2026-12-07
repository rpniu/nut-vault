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
</script>

<template>
  <div>
    <div class="row toolbar">
      <button :disabled="loading" @click="load">{{ loading ? '刷新中…' : '刷新' }}</button>
      <div class="spacer"></div>
      <span v-if="stats" class="muted">
        磁盘可用 {{ formatBytes(stats.disk.free) }} / 共 {{ formatBytes(stats.disk.total) }}
      </span>
    </div>

    <p v-if="error" class="notice error">{{ error }}</p>

    <div v-if="stats" class="grid">
      <div class="card metric">
        <div class="metric-label">资源总数</div>
        <div class="metric-value">{{ stats.resources.total }}</div>
        <div class="muted">占用 {{ formatBytes(stats.resources.total_size) }}</div>
      </div>

      <div class="card metric">
        <div class="metric-label">待审核</div>
        <div class="metric-value">{{ stats.pending.total }}</div>
        <div class="muted">占用 {{ formatBytes(stats.pending.total_size) }}</div>
      </div>

      <div class="card metric" :class="{ warning: stats.trash.threshold_exceeded }">
        <div class="metric-label">回收站</div>
        <div class="metric-value">{{ stats.trash.total }}</div>
        <div class="muted">
          占用 {{ formatBytes(stats.trash.total_size) }}
          <span v-if="stats.trash.threshold_exceeded" class="error">· 已超过阈值</span>
        </div>
      </div>

      <div class="card metric">
        <div class="metric-label">用户</div>
        <div class="metric-value">{{ stats.users.total }}</div>
        <div class="muted">已禁用 {{ stats.users.disabled }}</div>
      </div>
    </div>

    <div v-if="stats" class="card">
      <h3>磁盘使用率</h3>
      <div class="progress">
        <div class="progress-bar" :style="{ width: diskPercent + '%' }"></div>
      </div>
      <div class="muted">{{ diskPercent.toFixed(1) }}%</div>
    </div>

    <div v-if="stats" class="card">
      <h3>类型分布</h3>
      <p v-if="!kinds.length" class="muted">暂无文件</p>
      <div v-for="item in kinds" :key="item.kind" class="kind-row">
        <span class="kind-name">{{ kindLabel(item.kind) }}</span>
        <div class="progress">
          <div
            class="progress-bar"
            :style="{ width: (totalKindCount ? (item.count / totalKindCount) * 100 : 0) + '%' }"
          ></div>
        </div>
        <span class="kind-count">{{ item.count }}</span>
      </div>
    </div>
  </div>
</template>

<style scoped>
.toolbar {
  margin-bottom: var(--space-4);
}

.grid {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(180px, 1fr));
  gap: var(--space-4);
  margin-bottom: var(--space-4);
}

.metric {
  padding: var(--space-4);
}

.metric.warning {
  border-color: var(--color-warning);
}

.metric-label {
  color: var(--color-text-muted);
  font-size: 13px;
}

.metric-value {
  margin: var(--space-1) 0;
  font-size: 26px;
  font-weight: 600;
}

.metric .muted {
  font-size: 12px;
}

h3 {
  margin-bottom: var(--space-3);
  font-size: 15px;
}

.progress {
  flex: 1;
  height: 8px;
  overflow: hidden;
  border-radius: 999px;
  background: var(--color-bg);
}

.progress-bar {
  height: 100%;
  border-radius: 999px;
  background: var(--color-primary);
}

.kind-row {
  display: flex;
  align-items: center;
  gap: var(--space-3);
  margin-bottom: var(--space-2);
}

.kind-name {
  width: 60px;
  flex-shrink: 0;
  font-size: 13px;
}

.kind-count {
  width: 40px;
  flex-shrink: 0;
  text-align: right;
  font-size: 13px;
}
</style>
