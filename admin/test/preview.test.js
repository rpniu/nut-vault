import assert from 'node:assert/strict'
import { describe, it } from 'node:test'
import { buildArchiveTree, kindOfName } from '../src/preview.js'

describe('kindOfName', () => {
  it('按最后一个扩展名忽略大小写归类', () => {
    assert.equal(kindOfName('dir/PHOTO.JPG'), 'image')
    assert.equal(kindOfName('clip.mp4'), 'video')
    assert.equal(kindOfName('bgm.FLAC'), 'audio')
    assert.equal(kindOfName('docs/readme.md'), 'text')
    assert.equal(kindOfName('report.pdf'), 'pdf')
    assert.equal(kindOfName('file.tar.gz'), 'other')
    assert.equal(kindOfName('README'), 'other')
    assert.equal(kindOfName('dot.'), 'other')
    assert.equal(kindOfName(''), 'other')
  })
})

describe('buildArchiveTree', () => {
  it('自动补齐缺失的父目录，目录排在文件前，保留原始 sourceName', () => {
    const tree = buildArchiveTree([
      { name: 'b.txt', size: 10, is_dir: false },
      { name: 'docs\\sub\\a.md', size: 20, is_dir: false },
      { name: 'docs/empty/', size: 0, is_dir: true },
      { name: 'a.txt', size: 5, is_dir: false },
      { name: '/', size: 0, is_dir: true },
    ])

    assert.equal(tree.length, 3)
    assert.deepEqual(
      tree.map((n) => [n.name, n.isDir]),
      [
        ['docs', true],
        ['a.txt', false],
        ['b.txt', false],
      ],
    )

    const docs = tree[0]
    assert.deepEqual(
      docs.children.map((n) => [n.name, n.isDir]),
      [
        ['empty', true],
        ['sub', true],
      ],
    )

    const fileNode = docs.children[1].children[0]
    assert.equal(fileNode.path, 'docs/sub/a.md')
    assert.equal(fileNode.entry.name, 'docs/sub/a.md')
    assert.equal(fileNode.entry.sourceName, 'docs\\sub\\a.md')
  })

  it('空输入返回空数组', () => {
    assert.deepEqual(buildArchiveTree(null), [])
    assert.deepEqual(buildArchiveTree([]), [])
  })
})
