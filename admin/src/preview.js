// 预览相关的纯展示工具；资源本身已有 kind，扩展名归类主要用于压缩包条目。

const kindByExtension = new Map()
const extensionGroups = {
  image: ['jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'svg', 'ico', 'tif', 'tiff', 'heic', 'avif'],
  video: ['mp4', 'mkv', 'avi', 'mov', 'wmv', 'flv', 'webm', 'm4v', 'mpg', 'mpeg', 'ts'],
  audio: ['mp3', 'wav', 'flac', 'aac', 'ogg', 'm4a', 'wma', 'opus'],
  text: ['txt', 'md', 'markdown', 'json', 'csv', 'log', 'yaml', 'yml', 'xml', 'html', 'htm', 'css', 'js', 'go', 'py', 'java', 'c', 'cpp', 'h', 'hpp', 'rs', 'sh', 'ini', 'conf', 'toml', 'sql'],
  pdf: ['pdf'],
}

for (const [kind, extensions] of Object.entries(extensionGroups)) {
  for (const extension of extensions) kindByExtension.set(extension, kind)
}

/** 按最后一个扩展名判断压缩包条目的预览类别。 */
export function kindOfName(name) {
  const base = String(name || '').split('/').pop() || ''
  const dot = base.lastIndexOf('.')
  if (dot < 0 || dot === base.length - 1) return 'other'
  return kindByExtension.get(base.slice(dot + 1).toLowerCase()) || 'other'
}

/**
 * 把压缩包的平铺条目转为目录树。
 * 部分压缩包没有显式目录条目，因此文件路径中的父目录也必须补齐。
 */
export function buildArchiveTree(entries) {
  const roots = []
  const directories = new Map()

  function ensureDirectory(path) {
    if (!path) return null
    if (directories.has(path)) return directories.get(path)

    const segments = path.split('/')
    const name = segments[segments.length - 1]
    const parentPath = segments.slice(0, -1).join('/')
    const parent = ensureDirectory(parentPath)
    const node = {
      key: `dir:${path}`,
      name,
      path,
      isDir: true,
      children: [],
    }
    directories.set(path, node)
    const siblings = parent ? parent.children : roots
    siblings.push(node)
    return node
  }

  for (const entry of entries || []) {
    const path = String(entry.name || '').replace(/\\/g, '/').replace(/^\/+|\/+$/g, '')
    if (!path) continue

    if (entry.is_dir) {
      ensureDirectory(path)
      continue
    }

    const segments = path.split('/')
    const parent = ensureDirectory(segments.slice(0, -1).join('/'))
    const siblings = parent ? parent.children : roots
    // sourceName 保留接口识别的原始路径；归一化后的 name 只用于树展示与选中状态。
    siblings.push({
      key: `file:${path}`,
      name: segments[segments.length - 1],
      path,
      isDir: false,
      entry: { ...entry, name: path, sourceName: entry.name },
    })
  }

  function sortNodes(nodes) {
    nodes.sort((a, b) => {
      if (a.isDir !== b.isDir) return a.isDir ? -1 : 1
      return a.name.localeCompare(b.name, 'zh-CN', { numeric: true, sensitivity: 'base' })
    })
    for (const node of nodes) {
      if (node.isDir) sortNodes(node.children)
    }
  }
  sortNodes(roots)
  return roots
}

/** 通过临时链接触发浏览器保存，下载名来自资源而非存储路径。 */
export function saveBlob(blob, name) {
  const url = URL.createObjectURL(blob)
  const anchor = document.createElement('a')
  anchor.href = url
  anchor.download = name || 'download'
  anchor.style.display = 'none'
  document.body.appendChild(anchor)
  anchor.click()
  anchor.remove()
  window.setTimeout(() => URL.revokeObjectURL(url), 1000)
}
