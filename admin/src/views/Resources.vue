<script setup>
import { computed, onMounted, reactive, ref } from 'vue'
import { request } from '../api'
import { breadcrumbs, formatBytes, formatTime, kindLabel } from '../format'
import { notify, notifyError } from '../toast'
import ResourcePreview from '../components/ResourcePreview.vue'

const state = reactive({
  path: '/',
  query: '',
  sort: 'name',
  order: 'asc',
})

const items = ref([])
const total = ref(0)
const nextCursor = ref(null)
const hasMore = ref(false)
const loading = ref(false)
const error = ref('')
const selectedIds = ref([])
const previewItem = ref(null)

// 游标分页需要记录历史，才能回到上一页。
const cursorStack = ref([])

const searching = computed(() => state.query.trim() !== '')
const crumbs = computed(() => breadcrumbs(state.path))
const allSelected = computed(
  () => items.value.length > 0 && selectedIds.value.length === items.value.length,
)
const previewFiles = computed(() => items.value.filter((item) => item.type !== 'dir'))

function buildQuery(cursor) {
  const params = new URLSearchParams()
  params.set('limit', '50')
  params.set('sort', state.sort)
  params.set('order', state.order)
  if (searching.value) {
    params.set('q', state.query.trim())
  } else {
    params.set('path', state.path)
  }
  if (cursor) params.set('cursor', cursor)
  return params.toString()
}

async function load(cursor = '') {
  loading.value = true
  error.value = ''
  try {
    const data = await request(`/api/resources?${buildQuery(cursor)}`)
    items.value = data.items || []
    total.value = data.total || 0
    nextCursor.value = data.next_cursor || null
    hasMore.value = Boolean(data.has_more)
    selectedIds.value = []
  } catch (err) {
    error.value = err.message
    notifyError(err)
  } finally {
    loading.value = false
  }
}

/** 重新从第一页加载，用于操作完成后刷新。 */
function reload() {
  cursorStack.value = []
  load()
}

function enterDir(item) {
  state.query = ''
  state.path = item.path
  reload()
}

function goTo(crumb) {
  state.query = ''
  state.path = crumb.path
  reload()
}

function search() {
  cursorStack.value = []
  load()
}

function clearSearch() {
  state.query = ''
  reload()
}

function changeSort() {
  reload()
}

function toggleOrder() {
  state.order = state.order === 'asc' ? 'desc' : 'asc'
  reload()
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

function toggleSelect(id) {
  const index = selectedIds.value.indexOf(id)
  if (index >= 0) selectedIds.value.splice(index, 1)
  else selectedIds.value.push(id)
}

function toggleSelectAll() {
  selectedIds.value = allSelected.value ? [] : items.value.map((item) => item.id)
}

function openPreview(item) {
  previewItem.value = item
}

async function rename(item) {
  const name = window.prompt(`把「${item.name}」重命名为`, item.name)
  if (name === null || name === item.name) return

  try {
    await request(`/api/resources/${item.id}`, { method: 'PATCH', body: { name } })
    notify('已重命名', 'success')
    reload()
  } catch (err) {
    notifyError(err)
  }
}

async function move(item) {
  const target = window.prompt(`把「${item.name}」移动到目录（绝对路径，如 /归档）`, '/')
  if (target === null) return

  try {
    await request(`/api/resources/${item.id}`, { method: 'PATCH', body: { path: target } })
    notify('已移动', 'success')
    reload()
  } catch (err) {
    notifyError(err)
  }
}

async function editTags(item) {
  const current = (item.tags || []).join(', ')
  const input = window.prompt(`「${item.name}」的标签（逗号分隔，留空表示清空）`, current)
  if (input === null) return

  const tags = input
    .split(',')
    .map((tag) => tag.trim())
    .filter(Boolean)

  try {
    await request(`/api/resources/${item.id}`, { method: 'PATCH', body: { tags } })
    notify('已更新标签', 'success')
    reload()
  } catch (err) {
    notifyError(err)
  }
}

async function remove(item) {
  if (!window.confirm(`把「${item.name}」移入回收站？`)) return

  try {
    await request(`/api/resources/${item.id}`, { method: 'DELETE' })
    notify('已移入回收站', 'success')
    reload()
  } catch (err) {
    notifyError(err)
  }
}

async function batch(action, extra = {}) {
  if (!selectedIds.value.length) return

  try {
    const result = await request('/api/resources/batch', {
      method: 'POST',
      body: { action, ids: selectedIds.value, ...extra },
    })
    notify(`成功 ${result.succeeded} 项，失败 ${result.failed} 项`, result.failed ? 'error' : 'success')
    reload()
  } catch (err) {
    notifyError(err)
  }
}

function batchDelete() {
  if (!window.confirm(`把选中的 ${selectedIds.value.length} 项移入回收站？`)) return
  batch('delete')
}

function batchMove() {
  const target = window.prompt('把选中的项移动到目录（绝对路径，如 /归档）', '/')
  if (target === null) return
  batch('move', { target_path: target })
}

function batchTag() {
  const input = window.prompt('为选中的项追加标签（逗号分隔）', '')
  if (input === null) return

  const tags = input
    .split(',')
    .map((tag) => tag.trim())
    .filter(Boolean)
  if (!tags.length) {
    notify('请输入至少一个标签', 'error')
    return
  }
  batch('tag', { tags })
}

onMounted(() => load())
</script>

<template>
  <div>
    <div class="card toolbar">
      <div class="row">
        <input
          v-model="state.query"
          class="search"
          placeholder="搜索：名称 / #标签 / :类型 / &quot;内容&quot;"
          @keyup.enter="search"
        />
        <button class="primary" :disabled="loading" @click="search">搜索</button>
        <button v-if="searching" :disabled="loading" @click="clearSearch">返回目录</button>

        <div class="spacer"></div>

        <select v-model="state.sort" class="sort-select" @change="changeSort">
          <option value="name">按名称</option>
          <option value="modified">按修改时间</option>
          <option value="size">按大小</option>
        </select>
        <button @click="toggleOrder">{{ state.order === 'asc' ? '升序 ↑' : '降序 ↓' }}</button>
        <button :disabled="loading" @click="reload">{{ loading ? '刷新中…' : '刷新' }}</button>
      </div>

      <div v-if="!searching" class="crumbs">
        <template v-for="(crumb, index) in crumbs" :key="crumb.path">
          <span v-if="index > 0" class="sep">/</span>
          <a href="#" class="crumb-link" @click.prevent="goTo(crumb)">{{ crumb.label }}</a>
        </template>
      </div>
      <div v-else class="crumbs muted tabular">搜索结果（共 {{ total }} 项）</div>

      <div v-if="selectedIds.length" class="row batch">
        <span class="batch-count tabular">已选 {{ selectedIds.length }} 项</span>
        <button class="sm" @click="batchMove">批量移动</button>
        <button class="sm" @click="batchTag">批量打标签</button>
        <button class="sm danger" @click="batchDelete">批量删除</button>
      </div>
    </div>

    <p v-if="error" class="notice error">{{ error }}</p>

    <div class="card card-flush">
      <p v-if="!items.length && !loading" class="empty">
        {{ searching ? '没有匹配的资源' : '该目录为空' }}
      </p>

      <div v-else class="table-wrap">
        <table>
          <thead>
            <tr>
              <th class="check">
                <input type="checkbox" :checked="allSelected" aria-label="全选" @change="toggleSelectAll" />
              </th>
              <th>名称</th>
              <th>类型</th>
              <th>大小</th>
              <th>标签</th>
              <th>修改时间</th>
              <th class="actions">操作</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="item in items" :key="item.id">
              <td class="check">
                <input
                  type="checkbox"
                  :checked="selectedIds.includes(item.id)"
                  :aria-label="`选择 ${item.name}`"
                  @change="toggleSelect(item.id)"
                />
              </td>
              <td>
                <a v-if="item.type === 'dir'" href="#" class="name-link" @click.prevent="enterDir(item)">
                  {{ item.name }}/
                </a>
                <a v-else href="#" class="name-link" @click.prevent="openPreview(item)">{{ item.name }}</a>
                <span v-if="item.type === 'dir'" class="muted tabular item-count">{{ item.item_count }} 项</span>
              </td>
              <td>
                <span class="tag" :class="item.type === 'dir' ? '' : 'neutral'">
                  {{ item.type === 'dir' ? '目录' : kindLabel(item.kind) }}
                </span>
                <span v-if="item.encrypted" class="tag warning">加密</span>
              </td>
              <td class="tabular muted">{{ item.type === 'dir' ? '—' : formatBytes(item.size) }}</td>
              <td>
                <span v-for="tag in item.tags || []" :key="tag" class="tag">{{ tag }}</span>
                <span v-if="!(item.tags || []).length" class="muted">—</span>
              </td>
              <td class="muted tabular nowrap">{{ formatTime(item.updated_at) }}</td>
              <td class="actions">
                <button v-if="item.type !== 'dir'" class="sm" @click="openPreview(item)">预览</button>
                <button class="sm" @click="rename(item)">重命名</button>
                <button class="sm" @click="move(item)">移动</button>
                <button v-if="item.type !== 'dir'" class="sm" @click="editTags(item)">标签</button>
                <button class="sm danger" @click="remove(item)">删除</button>
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <div v-if="items.length" class="row pager">
        <button class="sm" :disabled="!cursorStack.length || loading" @click="prevPage">上一页</button>
        <button class="sm" :disabled="!hasMore || loading" @click="nextPage">下一页</button>
        <span class="muted tabular pager-info">共 {{ total }} 项，每页 50 条</span>
      </div>
    </div>

    <ResourcePreview
      v-if="previewItem"
      :resource="previewItem"
      :siblings="previewFiles"
      @close="previewItem = null"
      @select="previewItem = $event"
    />
  </div>
</template>

<style scoped>
.toolbar {
  padding: 16px 20px;
  margin-bottom: var(--space-4);
}

.search {
  flex: 1;
  min-width: 220px;
  border-radius: 999px;
  padding-left: 16px;
  padding-right: 16px;
}

.sort-select {
  width: auto;
  min-width: 112px;
}

.crumbs {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 2px;
  margin-top: var(--space-3);
  font-size: 13px;
}

.crumb-link {
  padding: 2px 6px;
  border-radius: 6px;
  font-weight: 500;
}

.crumb-link:hover {
  background: var(--color-surface-hover);
}

.crumbs .sep {
  color: var(--color-text-muted);
  opacity: 0.6;
}

.batch {
  margin-top: var(--space-3);
  padding: 10px 14px;
  border-radius: var(--radius);
  background: var(--color-primary-soft);
}

.batch-count {
  font-size: 13px;
  font-weight: 600;
  color: var(--color-primary-text);
  margin-right: 4px;
}

.check {
  width: 44px;
  text-align: center;
}

.name-link {
  color: var(--color-text);
  font-weight: 500;
}

.name-link:hover {
  color: var(--color-primary-text);
}

.item-count {
  margin-left: 8px;
  font-size: 12px;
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

.pager {
  padding: 12px 16px;
  border-top: 1px solid var(--color-border);
  background: var(--color-surface-subtle);
}

.pager-info {
  font-size: 12.5px;
}
</style>
