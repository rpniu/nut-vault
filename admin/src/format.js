// 展示用的格式化工具。

/** 把字节数格式化为易读单位。 */
export function formatBytes(value) {
  const n = Number(value) || 0
  if (n <= 0) return '0 B'

  const units = ['B', 'KB', 'MB', 'GB', 'TB']
  let index = 0
  let size = n
  while (size >= 1024 && index < units.length - 1) {
    size /= 1024
    index += 1
  }
  const digits = index === 0 || size >= 100 ? 0 : 1
  return `${size.toFixed(digits)} ${units[index]}`
}

/** 把接口返回的 UTC 时间格式化为本地时间。 */
export function formatTime(iso) {
  if (!iso) return '—'
  const date = new Date(iso)
  if (Number.isNaN(date.getTime())) return iso

  const pad = (n) => String(n).padStart(2, '0')
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`
}

/** 把路径拆成面包屑，首项为根目录。 */
export function breadcrumbs(path) {
  if (!path || path === '/') return [{ label: '根目录', path: '/' }]

  const crumbs = [{ label: '根目录', path: '/' }]
  let current = ''
  for (const segment of path.split('/').filter(Boolean)) {
    current += `/${segment}`
    crumbs.push({ label: segment, path: current })
  }
  return crumbs
}

/** 资源类型的展示名。 */
export function kindLabel(kind) {
  return (
    {
      image: '图片',
      video: '视频',
      audio: '音频',
      text: '文本',
      pdf: 'PDF',
      archive: '压缩包',
      other: '其他',
    }[kind] || kind || '—'
  )
}
