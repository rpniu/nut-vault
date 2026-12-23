<script setup>
import { computed, onBeforeUnmount, reactive, ref, watch } from 'vue'
import { request, requestBlob } from '../api'
import { formatBytes, formatTime, kindLabel } from '../format'
import { buildArchiveTree, kindOfName, saveBlob } from '../preview'
import { notify } from '../toast'

const props = defineProps({
  resource: { type: Object, required: true },
})

const archive = ref(null)
const loading = ref(false)
const loadError = ref('')
const needsPassword = ref(false)
const passwordInput = ref('')
const password = ref('')
const entryFilter = ref('')
const expandedPaths = ref(new Set())
const selected = ref(null)

const entryState = reactive({
  loading: false,
  downloading: false,
  error: '',
  kind: 'other',
  text: '',
  url: '',
  blob: null,
})

let listController = null
let entryController = null
let downloadController = null
let entryObjectUrl = ''
let entryVersion = 0

const archiveTree = computed(() => buildArchiveTree(archive.value?.entries || []))
const visibleNodes = computed(() => {
  const query = entryFilter.value.trim().toLowerCase()
  if (query) {
    return (archive.value?.entries || [])
      .filter((entry) => !entry.is_dir && entry.name.toLowerCase().includes(query))
      .map((entry) => ({
        key: `file:${entry.name}`,
        name: entry.name.split('/').pop(),
        path: entry.name,
        isDir: false,
        entry,
        depth: 0,
        filtered: true,
      }))
  }

  const result = []
  function walk(nodes, depth) {
    for (const node of nodes) {
      result.push({ ...node, depth })
      if (node.isDir && expandedPaths.value.has(node.path)) walk(node.children, depth + 1)
    }
  }
  walk(archiveTree.value, 0)
  return result
})

function passwordHeaders(value = password.value) {
  return value ? { 'X-Archive-Password': value } : {}
}

function revokeEntryUrl() {
  if (entryObjectUrl) URL.revokeObjectURL(entryObjectUrl)
  entryObjectUrl = ''
}

function clearEntryContent() {
  entryVersion += 1
  entryController?.abort()
  revokeEntryUrl()
  Object.assign(entryState, {
    loading: false,
    error: '',
    kind: 'other',
    text: '',
    url: '',
    blob: null,
  })
}

function resetArchive() {
  listController?.abort()
  downloadController?.abort()
  clearEntryContent()
  archive.value = null
  selected.value = null
  loading.value = false
  loadError.value = ''
  needsPassword.value = false
  passwordInput.value = ''
  password.value = ''
  entryFilter.value = ''
  expandedPaths.value = new Set()
}

async function loadArchive(attempt = password.value) {
  listController?.abort()
  const controller = new AbortController()
  listController = controller
  loading.value = true
  loadError.value = ''
  needsPassword.value = false

  try {
    const data = await request(`/api/resources/${props.resource.id}/archive`, {
      headers: passwordHeaders(attempt),
      signal: controller.signal,
    })
    if (controller.signal.aborted) return
    archive.value = data
    password.value = attempt
    passwordInput.value = attempt
    selected.value = null
    clearEntryContent()
    expandedPaths.value = new Set()
  } catch (err) {
    if (err.name === 'AbortError') return
    loadError.value = err.message
    needsPassword.value = err.status === 400 || err.status === 403
  } finally {
    if (listController === controller) loading.value = false
  }
}

function submitPassword() {
  loadArchive(passwordInput.value)
}

function changePassword() {
  clearEntryContent()
  selected.value = null
  password.value = ''
  passwordInput.value = ''
  needsPassword.value = true
  loadError.value = ''
}

function toggleDirectory(path) {
  const next = new Set(expandedPaths.value)
  if (next.has(path)) next.delete(path)
  else next.add(path)
  expandedPaths.value = next
}

async function selectEntry(entry) {
  selected.value = entry
  clearEntryContent()
  const kind = kindOfName(entry.name)
  entryState.kind = kind
  if (kind === 'other') return

  const version = ++entryVersion
  const controller = new AbortController()
  entryController = controller
  entryState.loading = true

  try {
    const params = new URLSearchParams({ path: entry.sourceName || entry.name })
    const blob = await requestBlob(
      `/api/resources/${props.resource.id}/archive/entry?${params}`,
      { headers: passwordHeaders(), signal: controller.signal },
    )
    if (version !== entryVersion) return

    entryState.blob = blob
    if (kind === 'text') {
      entryState.text = await blob.text()
    } else {
      entryObjectUrl = URL.createObjectURL(blob)
      entryState.url = entryObjectUrl
    }
  } catch (err) {
    if (err.name !== 'AbortError' && version === entryVersion) entryState.error = err.message
  } finally {
    if (version === entryVersion) entryState.loading = false
  }
}

async function downloadEntry() {
  if (!selected.value || entryState.downloading) return
  entryState.downloading = true
  entryState.error = ''
  downloadController?.abort()
  const controller = new AbortController()
  downloadController = controller

  try {
    let blob = entryState.blob
    if (!blob) {
      const params = new URLSearchParams({ path: selected.value.sourceName || selected.value.name })
      blob = await requestBlob(
        `/api/resources/${props.resource.id}/archive/entry?${params}`,
        { headers: passwordHeaders(), signal: controller.signal },
      )
    }
    saveBlob(blob, selected.value.name.split('/').pop())
  } catch (err) {
    if (err.name !== 'AbortError') entryState.error = `下载失败：${err.message}`
  } finally {
    if (downloadController === controller) entryState.downloading = false
  }
}

async function copyEntryText() {
  try {
    await navigator.clipboard.writeText(entryState.text)
    notify('已复制文本', 'success')
  } catch {
    notify('复制失败，请手动选择文本复制', 'error')
  }
}

watch(
  () => props.resource.id,
  () => {
    resetArchive()
    loadArchive()
  },
  { immediate: true },
)

onBeforeUnmount(() => {
  listController?.abort()
  entryController?.abort()
  downloadController?.abort()
  revokeEntryUrl()
})
</script>

<template>
  <div class="archive-preview">
    <div v-if="loading" class="center muted">正在读取压缩包…</div>

    <div v-else-if="needsPassword" class="center password-panel">
      <form class="password-form" @submit.prevent="submitPassword">
        <div class="lock-badge" aria-hidden="true">
          <svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">
            <rect x="4" y="11" width="16" height="10" rx="2" />
            <path d="M8 11V7a4 4 0 0 1 8 0v4" />
          </svg>
        </div>
        <h3>压缩包已加密</h3>
        <p v-if="loadError" class="error">{{ loadError }}</p>
        <p v-else class="muted">请输入密码后查看目录与文件内容</p>
        <input
          v-model="passwordInput"
          type="password"
          autocomplete="off"
          placeholder="压缩包密码"
          autofocus
        />
        <button class="primary" type="submit">打开压缩包</button>
        <p class="muted hint">密码仅通过请求头发送，不会写入 URL</p>
      </form>
    </div>

    <div v-else-if="loadError" class="center error-panel">
      <p class="error">{{ loadError }}</p>
      <button @click="loadArchive()">重试</button>
    </div>

    <div v-else-if="archive" class="archive-layout">
      <aside class="entry-browser">
        <div class="archive-meta">
          <span class="tag neutral">{{ archive.format.toUpperCase() }}</span>
          <span class="muted tabular">{{ archive.total_entries }} 项 · {{ formatBytes(archive.uncompressed_size) }}</span>
          <button v-if="archive.encrypted" class="link-button" @click="changePassword">更换密码</button>
        </div>
        <div class="filter-wrap">
          <input v-model="entryFilter" class="entry-filter" placeholder="搜索包内文件" />
        </div>

        <div class="entry-list">
          <p v-if="!visibleNodes.length" class="empty">没有匹配的文件</p>
          <div
            v-for="node in visibleNodes"
            :key="node.key"
            class="entry-row"
            :class="{ selected: !node.isDir && selected?.name === node.path }"
          >
            <button
              v-if="node.isDir"
              class="entry-button"
              :style="{ paddingLeft: `${10 + node.depth * 14}px` }"
              @click="toggleDirectory(node.path)"
            >
              <svg
                class="chevron"
                :class="{ open: expandedPaths.has(node.path) }"
                width="14"
                height="14"
                viewBox="0 0 24 24"
                fill="none"
                stroke="currentColor"
                stroke-width="2"
                stroke-linecap="round"
                stroke-linejoin="round"
                aria-hidden="true"
              >
                <path d="m9 18 6-6-6-6" />
              </svg>
              <span class="entry-name dir">{{ node.name }}</span>
            </button>
            <button
              v-else
              class="entry-button file"
              :style="{ paddingLeft: `${10 + node.depth * 14}px` }"
              @click="selectEntry(node.entry)"
            >
              <svg class="file-mark" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
                <path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z" />
                <path d="M14 2v6h6" />
              </svg>
              <span class="entry-name" :title="node.path">{{ node.filtered ? node.path : node.name }}</span>
              <span class="entry-size muted tabular">{{ formatBytes(node.entry.size) }}</span>
            </button>
          </div>
        </div>
      </aside>

      <section class="entry-preview">
        <div v-if="!selected" class="center muted">选择左侧文件进行预览</div>
        <template v-else>
          <header class="entry-header">
            <div class="entry-title">
              <strong :title="selected.name">{{ selected.name.split('/').pop() }}</strong>
              <span class="muted tabular">
                {{ kindLabel(entryState.kind) }} · {{ formatBytes(selected.size) }}
                <template v-if="selected.modified_at"> · {{ formatTime(selected.modified_at) }}</template>
              </span>
            </div>
            <button v-if="entryState.kind === 'text' && entryState.text" class="sm" @click="copyEntryText">复制</button>
            <button class="sm" :disabled="entryState.downloading" @click="downloadEntry">
              {{ entryState.downloading ? '下载中…' : '下载条目' }}
            </button>
          </header>

          <div class="entry-content">
            <div v-if="entryState.loading" class="center muted">正在解压并读取文件…</div>
            <div v-else-if="entryState.error" class="center error-panel">
              <p class="error">{{ entryState.error }}</p>
              <button @click="selectEntry(selected)">重试</button>
            </div>
            <div v-else-if="entryState.kind === 'image' && entryState.url" class="image-wrap">
              <img :src="entryState.url" :alt="selected.name" @error="entryState.error = '图片无法显示'" />
            </div>
            <video
              v-else-if="entryState.kind === 'video' && entryState.url"
              class="media"
              :src="entryState.url"
              controls
              @error="entryState.error = '浏览器无法播放此视频格式，可下载后查看'"
            ></video>
            <div v-else-if="entryState.kind === 'audio' && entryState.url" class="center audio-wrap">
              <audio :src="entryState.url" controls @error="entryState.error = '浏览器无法播放此音频格式'"></audio>
            </div>
            <pre v-else-if="entryState.kind === 'text'" class="text-view">{{ entryState.text }}</pre>
            <iframe
              v-else-if="entryState.kind === 'pdf' && entryState.url"
              class="pdf-view"
              :src="entryState.url"
              :title="selected.name"
            ></iframe>
            <div v-else class="center muted unsupported">
              <p>该类型暂不支持包内预览</p>
              <span>可下载条目后使用本地应用打开</span>
            </div>
          </div>
        </template>
      </section>
    </div>
  </div>
</template>

<style scoped>
.archive-preview,
.archive-layout {
  height: 100%;
  min-height: 0;
}

.center {
  display: flex;
  height: 100%;
  min-height: 160px;
  align-items: center;
  justify-content: center;
}

.archive-layout {
  display: grid;
  grid-template-columns: minmax(250px, 32%) 1fr;
}

.entry-browser {
  display: flex;
  min-width: 0;
  min-height: 0;
  flex-direction: column;
  border-right: 1px solid var(--color-border);
  background: var(--color-surface-subtle);
}

.archive-meta {
  display: flex;
  align-items: center;
  gap: var(--space-2);
  flex-wrap: wrap;
  padding: var(--space-3) var(--space-3) var(--space-2);
  font-size: 12px;
}

.link-button {
  min-height: auto;
  padding: 0;
  border: 0;
  background: transparent;
  color: var(--color-primary-text);
  font-size: 12px;
}

.link-button:hover:not(:disabled) {
  background: transparent;
  text-decoration: underline;
}

.filter-wrap {
  padding: 0 var(--space-3) var(--space-3);
}

.entry-filter {
  padding: 7px 12px;
  border-radius: 999px;
  background: var(--color-surface);
  font-size: 12.5px;
}

.entry-list {
  flex: 1;
  min-height: 0;
  overflow: auto;
  padding: var(--space-2);
  border-top: 1px solid var(--color-border);
}

.entry-row {
  margin-bottom: 2px;
  border-radius: var(--radius-sm);
  overflow: hidden;
}

.entry-row.selected {
  background: var(--color-primary-soft);
}

.entry-row.selected .entry-button {
  color: var(--color-primary-text);
  font-weight: 500;
}

.entry-row.selected .file-mark {
  color: var(--color-primary-text);
}

.entry-button {
  display: flex;
  width: 100%;
  min-width: 0;
  min-height: 32px;
  padding: 6px 10px;
  border: 0;
  border-radius: var(--radius-sm);
  background: transparent;
  font-size: 13px;
  font-weight: 400;
  text-align: left;
  justify-content: flex-start;
}

.entry-button:hover:not(:disabled) {
  background: var(--color-surface-hover);
  border-color: transparent;
  color: var(--color-text);
}

.entry-row.selected .entry-button:hover:not(:disabled) {
  background: var(--color-primary-soft);
  color: var(--color-primary-text);
}

.entry-name {
  min-width: 0;
  flex: 1;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.entry-name.dir {
  font-weight: 500;
}

.chevron,
.file-mark {
  flex-shrink: 0;
  color: var(--color-text-muted);
  transition: transform 0.15s var(--ease);
}

.chevron.open {
  transform: rotate(90deg);
}

.entry-size {
  margin-left: var(--space-2);
  font-size: 11.5px;
  white-space: nowrap;
}

.entry-preview {
  display: flex;
  min-width: 0;
  min-height: 0;
  flex-direction: column;
  background: var(--color-surface);
}

.entry-header {
  display: flex;
  align-items: center;
  gap: var(--space-2);
  padding: var(--space-3) var(--space-4);
  border-bottom: 1px solid var(--color-border);
  background: var(--color-surface-subtle);
}

.entry-title {
  display: flex;
  min-width: 0;
  flex: 1;
  flex-direction: column;
}

.entry-title strong,
.entry-title span {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.entry-title strong {
  font-size: 13.5px;
}

.entry-title span {
  font-size: 12px;
}

.entry-content {
  position: relative;
  flex: 1;
  min-height: 0;
  overflow: auto;
}

.image-wrap {
  display: flex;
  min-height: 100%;
  align-items: center;
  justify-content: center;
  padding: var(--space-4);
  background: #0a0a0c;
}

.image-wrap img {
  max-width: 100%;
  max-height: 100%;
  border-radius: 4px;
  object-fit: contain;
}

.media {
  width: 100%;
  height: 100%;
  background: #000;
}

.audio-wrap audio {
  width: min(90%, 560px);
}

.text-view {
  min-width: 100%;
  min-height: 100%;
  margin: 0;
  padding: var(--space-4);
  color: var(--color-text);
  font: 13px/1.65 ui-monospace, 'SF Mono', Menlo, Consolas, monospace;
  tab-size: 4;
  white-space: pre;
  user-select: text;
}

.pdf-view {
  width: 100%;
  height: 100%;
  border: 0;
}

.password-panel,
.error-panel,
.unsupported {
  flex-direction: column;
  gap: var(--space-3);
  padding: var(--space-5);
  text-align: center;
}

.password-form {
  display: flex;
  width: min(100%, 340px);
  flex-direction: column;
  gap: var(--space-3);
  padding: var(--space-5);
  border: 1px solid var(--color-border);
  border-radius: var(--radius-xl);
  background: var(--color-surface);
  box-shadow: var(--shadow);
}

.password-form p {
  margin: 0;
}

.lock-badge {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 52px;
  height: 52px;
  margin: 0 auto;
  border-radius: 15px;
  background: var(--color-warning-soft);
  color: var(--color-warning);
}

.hint,
.unsupported p {
  margin: 0;
  font-size: 12px;
}

@media (max-width: 720px) {
  .archive-layout {
    grid-template-rows: minmax(180px, 38%) 1fr;
    grid-template-columns: 1fr;
  }

  .entry-browser {
    border-right: 0;
    border-bottom: 1px solid var(--color-border);
  }
}
</style>
