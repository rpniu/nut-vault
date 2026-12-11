<script setup>
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { requestBlob } from '../api'
import { formatBytes, kindLabel } from '../format'
import { notify } from '../toast'
import { saveBlob } from '../preview'
import ArchivePreview from './ArchivePreview.vue'

const props = defineProps({
  resource: { type: Object, required: true },
  siblings: { type: Array, default: () => [] },
})
const emit = defineEmits(['close', 'select'])

const loading = ref(false)
const downloading = ref(false)
const error = ref('')
const text = ref('')
const contentUrl = ref('')
const contentBlob = ref(null)
const scale = ref(1)
const closeButton = ref(null)

let contentController = null
let downloadController = null
let objectUrl = ''
let contentVersion = 0
let previousBodyOverflow = ''

const siblingIndex = computed(() =>
  props.siblings.findIndex((item) => item.id === props.resource.id),
)
const hasPrevious = computed(() => siblingIndex.value > 0)
const hasNext = computed(
  () => siblingIndex.value >= 0 && siblingIndex.value < props.siblings.length - 1,
)
const mediaKind = computed(() => ['image', 'video'].includes(props.resource.kind))
const zoomPercent = computed(() => Math.round(scale.value * 100))

function revokeContentUrl() {
  if (objectUrl) URL.revokeObjectURL(objectUrl)
  objectUrl = ''
}

function clearContent() {
  contentVersion += 1
  contentController?.abort()
  downloadController?.abort()
  revokeContentUrl()
  loading.value = false
  downloading.value = false
  error.value = ''
  text.value = ''
  contentUrl.value = ''
  contentBlob.value = null
  scale.value = 1
}

async function loadContent() {
  clearContent()
  if (props.resource.kind === 'archive' || props.resource.kind === 'other') return

  const version = ++contentVersion
  const controller = new AbortController()
  contentController = controller
  loading.value = true

  try {
    const blob = await requestBlob(`/api/resources/${props.resource.id}/file`, {
      signal: controller.signal,
    })
    if (version !== contentVersion) return

    contentBlob.value = blob
    if (props.resource.kind === 'text') {
      text.value = await blob.text()
    } else {
      objectUrl = URL.createObjectURL(blob)
      contentUrl.value = objectUrl
    }
  } catch (err) {
    if (err.name !== 'AbortError' && version === contentVersion) error.value = err.message
  } finally {
    if (version === contentVersion) loading.value = false
  }
}

function selectSibling(index) {
  const item = props.siblings[index]
  if (item) emit('select', item)
}

function previous() {
  if (hasPrevious.value) selectSibling(siblingIndex.value - 1)
}

function next() {
  if (hasNext.value) selectSibling(siblingIndex.value + 1)
}

function zoom(delta) {
  scale.value = Math.min(5, Math.max(0.25, scale.value + delta))
}

async function download() {
  if (downloading.value) return
  downloading.value = true
  error.value = ''
  downloadController?.abort()
  const controller = new AbortController()
  downloadController = controller

  try {
    const blob = contentBlob.value || await requestBlob(
      `/api/resources/${props.resource.id}/file?download=1`,
      { signal: controller.signal },
    )
    saveBlob(blob, props.resource.name)
  } catch (err) {
    if (err.name !== 'AbortError') error.value = `下载失败：${err.message}`
  } finally {
    if (downloadController === controller) downloading.value = false
  }
}

async function copyText() {
  try {
    await navigator.clipboard.writeText(text.value)
    notify('已复制文本', 'success')
  } catch {
    notify('复制失败，请手动选择文本复制', 'error')
  }
}

function handleKeydown(event) {
  if (event.key === 'Escape') {
    event.preventDefault()
    emit('close')
    return
  }
  const target = event.target
  if (target instanceof HTMLElement && target.closest('input, textarea, select, video, audio, [contenteditable="true"]')) return
  if (event.key === 'ArrowLeft') previous()
  if (event.key === 'ArrowRight') next()
}

watch(() => props.resource.id, loadContent, { immediate: true })

onMounted(() => {
  window.addEventListener('keydown', handleKeydown)
  previousBodyOverflow = document.body.style.overflow
  document.body.style.overflow = 'hidden'
  nextTick(() => closeButton.value?.focus())
})

onBeforeUnmount(() => {
  contentController?.abort()
  downloadController?.abort()
  revokeContentUrl()
  window.removeEventListener('keydown', handleKeydown)
  document.body.style.overflow = previousBodyOverflow
})
</script>

<template>
  <Teleport to="body">
    <div class="preview-backdrop" @mousedown.self="emit('close')">
      <section class="preview-dialog" role="dialog" aria-modal="true" :aria-label="`预览 ${resource.name}`">
        <header class="preview-header">
          <div class="file-heading">
            <h2 :title="resource.name">{{ resource.name }}</h2>
            <span class="muted" :title="resource.path">{{ resource.path }}</span>
          </div>

          <div class="preview-actions">
            <button :disabled="!hasPrevious" title="上一项（左方向键）" @click="previous">← 上一项</button>
            <button :disabled="!hasNext" title="下一项（右方向键）" @click="next">下一项 →</button>
            <button :disabled="downloading" @click="download">{{ downloading ? '下载中…' : '下载' }}</button>
            <button ref="closeButton" class="close-button" aria-label="关闭预览" title="关闭（Esc）" @click="emit('close')">×</button>
          </div>
        </header>

        <div class="preview-meta muted">
          <span>{{ kindLabel(resource.kind) }} · {{ formatBytes(resource.size) }}</span>
          <span v-if="siblingIndex >= 0">本页 {{ siblingIndex + 1 }} / {{ siblings.length }}</span>
          <span v-if="resource.encrypted && resource.kind === 'archive'">加密压缩包</span>
          <div class="spacer"></div>
          <template v-if="resource.kind === 'image' && contentUrl">
            <button :disabled="scale <= 0.25" @click="zoom(-0.25)">缩小</button>
            <span class="zoom-value">{{ zoomPercent }}%</span>
            <button :disabled="scale >= 5" @click="zoom(0.25)">放大</button>
            <button @click="scale = 1">适应窗口</button>
          </template>
          <button v-if="resource.kind === 'text' && text" @click="copyText">复制文本</button>
        </div>

        <main class="preview-body" :class="{ dark: mediaKind }">
          <ArchivePreview v-if="resource.kind === 'archive'" :resource="resource" />
          <div v-else-if="loading" class="preview-center muted">
            <span v-if="['video', 'audio'].includes(resource.kind)">正在加载完整文件，大文件可能需要一些时间…</span>
            <span v-else>正在加载预览…</span>
          </div>
          <div v-else-if="error" class="preview-center error-panel">
            <p class="error">{{ error }}</p>
            <button @click="loadContent">重试</button>
          </div>

          <div v-else-if="resource.kind === 'image' && contentUrl" class="image-stage">
            <img
              :src="contentUrl"
              :alt="resource.name"
              :style="{ transform: `scale(${scale})` }"
              @error="error = '图片无法显示，可下载后查看'"
            />
          </div>
          <video
            v-else-if="resource.kind === 'video' && contentUrl"
            class="video-view"
            :src="contentUrl"
            controls
            @error="error = '浏览器无法播放此视频格式，可下载后查看'"
          ></video>
          <div v-else-if="resource.kind === 'audio' && contentUrl" class="preview-center audio-view">
            <div>
              <div class="audio-icon">♪</div>
              <audio :src="contentUrl" controls @error="error = '浏览器无法播放此音频格式，可下载后查看'"></audio>
              <p class="muted">音频由浏览器直接播放</p>
            </div>
          </div>
          <pre v-else-if="resource.kind === 'text'" class="text-view">{{ text }}</pre>
          <div v-else-if="resource.kind === 'pdf' && contentUrl" class="pdf-wrap">
            <iframe class="pdf-view" :src="contentUrl" type="application/pdf" :title="resource.name"></iframe>
            <span class="pdf-fallback muted">无法显示时可下载后使用本地 PDF 阅读器打开</span>
          </div>
          <div v-else class="preview-center unsupported">
            <div class="unsupported-icon">▧</div>
            <p>该类型暂不支持在线预览</p>
            <span class="muted">可下载后使用本地应用打开</span>
            <button class="primary" :disabled="downloading" @click="download">下载文件</button>
          </div>
        </main>
      </section>
    </div>
  </Teleport>
</template>

<style scoped>
.preview-backdrop {
  position: fixed;
  z-index: 1000;
  inset: 0;
  display: flex;
  align-items: center;
  justify-content: center;
  padding: var(--space-5);
  background: rgb(15 23 42 / 62%);
}

.preview-dialog {
  display: flex;
  width: min(1400px, 100%);
  height: min(920px, 100%);
  min-width: 0;
  min-height: 0;
  flex-direction: column;
  overflow: hidden;
  border-radius: var(--radius);
  background: var(--color-surface);
  box-shadow: 0 24px 80px rgb(0 0 0 / 28%);
}

.preview-header {
  display: flex;
  align-items: center;
  gap: var(--space-4);
  padding: var(--space-3) var(--space-4);
  border-bottom: 1px solid var(--color-border);
}

.file-heading {
  min-width: 0;
  flex: 1;
}

.file-heading h2,
.file-heading span {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.file-heading h2 {
  font-size: 16px;
}

.file-heading span {
  display: block;
  font-size: 12px;
}

.preview-actions {
  display: flex;
  align-items: center;
  gap: var(--space-2);
}

.close-button {
  padding: 4px 11px;
  font-size: 22px;
  line-height: 1.3;
}

.preview-meta {
  display: flex;
  min-height: 49px;
  align-items: center;
  gap: var(--space-3);
  flex-wrap: wrap;
  padding: var(--space-2) var(--space-4);
  border-bottom: 1px solid var(--color-border);
  font-size: 12px;
}

.preview-meta button {
  padding: 3px 9px;
  font-size: 12px;
}

.zoom-value {
  min-width: 42px;
  text-align: center;
}

.preview-body {
  position: relative;
  flex: 1;
  min-width: 0;
  min-height: 0;
  overflow: auto;
}

.preview-body.dark {
  background: #111827;
}

.preview-center {
  display: flex;
  height: 100%;
  min-height: 200px;
  align-items: center;
  justify-content: center;
  padding: var(--space-5);
  text-align: center;
}

.dark .preview-center {
  color: #d1d5db;
}

.error-panel,
.unsupported {
  flex-direction: column;
  gap: var(--space-3);
}

.error-panel p,
.unsupported p {
  margin: 0;
}

.image-stage {
  display: flex;
  width: 100%;
  height: 100%;
  align-items: center;
  justify-content: center;
  overflow: auto;
  padding: var(--space-4);
}

.image-stage img {
  max-width: 100%;
  max-height: 100%;
  object-fit: contain;
  transition: transform 0.12s ease;
}

.video-view {
  display: block;
  width: 100%;
  height: 100%;
  background: #000;
}

.audio-view > div {
  width: min(100%, 560px);
}

.audio-view audio {
  width: 100%;
}

.audio-icon,
.unsupported-icon {
  margin-bottom: var(--space-4);
  font-size: 48px;
  text-align: center;
}

.text-view {
  min-width: 100%;
  min-height: 100%;
  margin: 0;
  padding: var(--space-5);
  color: var(--color-text);
  font: 13px/1.65 Consolas, 'Courier New', monospace;
  tab-size: 4;
  white-space: pre;
  user-select: text;
}

.pdf-wrap {
  position: relative;
  width: 100%;
  height: 100%;
}

.pdf-view {
  width: 100%;
  height: 100%;
  border: 0;
}

.pdf-fallback {
  position: absolute;
  right: var(--space-3);
  bottom: var(--space-2);
  padding: 2px 6px;
  border-radius: 4px;
  background: rgb(255 255 255 / 85%);
  font-size: 11px;
  pointer-events: none;
}

@media (max-width: 800px) {
  .preview-backdrop {
    padding: 0;
  }

  .preview-dialog {
    width: 100%;
    height: 100%;
    border-radius: 0;
  }

  .preview-header {
    align-items: flex-start;
    flex-direction: column;
    gap: var(--space-2);
  }

  .preview-actions {
    width: 100%;
    flex-wrap: wrap;
  }

  .preview-actions .close-button {
    margin-left: auto;
  }
}
</style>
