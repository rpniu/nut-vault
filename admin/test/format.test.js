import assert from 'node:assert/strict'
import { describe, it } from 'node:test'
import { breadcrumbs, formatBytes, formatTime, kindLabel } from '../src/format.js'

describe('formatBytes', () => {
  it('处理零、负数与无效输入', () => {
    assert.equal(formatBytes(0), '0 B')
    assert.equal(formatBytes(-10), '0 B')
    assert.equal(formatBytes(null), '0 B')
    assert.equal(formatBytes('abc'), '0 B')
  })

  it('按 1024 进制切换单位并控制小数位', () => {
    assert.equal(formatBytes(512), '512 B')
    assert.equal(formatBytes(1024), '1.0 KB')
    assert.equal(formatBytes(1536), '1.5 KB')
    assert.equal(formatBytes(150 * 1024), '150 KB')
    assert.equal(formatBytes(5 * 1024 * 1024), '5.0 MB')
    assert.equal(formatBytes(2 * 1024 * 1024 * 1024), '2.0 GB')
  })
})

describe('formatTime', () => {
  it('空值返回破折号，非法时间原样返回', () => {
    assert.equal(formatTime(''), '—')
    assert.equal(formatTime(null), '—')
    assert.equal(formatTime('not-a-date'), 'not-a-date')
  })

  it('合法 ISO 时间格式化为 YYYY-MM-DD HH:mm', () => {
    const out = formatTime('2026-05-01T08:05:00Z')
    assert.match(out, /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$/)
  })
})

describe('breadcrumbs', () => {
  it('根路径或空路径只包含根目录', () => {
    assert.deepEqual(breadcrumbs('/'), [{ label: '根目录', path: '/' }])
    assert.deepEqual(breadcrumbs(''), [{ label: '根目录', path: '/' }])
  })

  it('多级路径逐步累积', () => {
    assert.deepEqual(breadcrumbs('/素材/活动/海报.png'), [
      { label: '根目录', path: '/' },
      { label: '素材', path: '/素材' },
      { label: '活动', path: '/素材/活动' },
      { label: '海报.png', path: '/素材/活动/海报.png' },
    ])
  })
})

describe('kindLabel', () => {
  it('映射全部已知类型并兼容未知/空值', () => {
    assert.equal(kindLabel('image'), '图片')
    assert.equal(kindLabel('video'), '视频')
    assert.equal(kindLabel('audio'), '音频')
    assert.equal(kindLabel('text'), '文本')
    assert.equal(kindLabel('pdf'), 'PDF')
    assert.equal(kindLabel('archive'), '压缩包')
    assert.equal(kindLabel('other'), '其他')
    assert.equal(kindLabel('custom'), 'custom')
    assert.equal(kindLabel(''), '—')
  })
})
