package archive

import (
	"errors"
	"fmt"
	"io"

	"github.com/nwaples/rardecode/v2"
)

// rarArchive 是 rar 压缩包的只读视图。
type rarArchive struct {
	entries   []Entry
	files     map[string]*rardecode.File
	encrypted bool
}

// openRar 打开 rar 压缩包并列出条目。
//
// 头部加密的包连条目列表都读不到；决策 22 规定 rar 不支持解密，
// 因此这两种情形都返回 ErrUnsupportedDecrypt。
func openRar(path string) (Archive, error) {
	files, err := rardecode.List(path)
	if err != nil {
		if isRarEncrypted(err) {
			return nil, ErrUnsupportedDecrypt
		}
		return nil, fmt.Errorf("%w: %v", ErrCorrupt, err)
	}

	a := &rarArchive{files: make(map[string]*rardecode.File, len(files))}
	for _, f := range files {
		if f.Encrypted || f.HeaderEncrypted {
			a.encrypted = true
		}
		name := normalizeName(f.Name)
		a.files[name] = f
		a.entries = append(a.entries, Entry{
			Name:       name,
			Size:       f.UnPackedSize,
			IsDir:      f.IsDir,
			ModifiedAt: f.ModificationTime,
		})
	}
	return a, nil
}

// isRarEncrypted 判断错误是否与加密或密码有关。
func isRarEncrypted(err error) bool {
	if errors.Is(err, rardecode.ErrBadPassword) {
		return true
	}
	return isEncryptedHint(err)
}

func (a *rarArchive) Format() string   { return FormatRar }
func (a *rarArchive) Encrypted() bool  { return a.encrypted }
func (a *rarArchive) Entries() []Entry { return a.entries }

// Close 无需释放资源：条目在列目录树时已解析完毕，读取时按需重新打开。
func (a *rarArchive) Close() error { return nil }

// Open 返回指定条目的内容流。
//
// 决策 22 规定 rar 不支持解密，因此加密条目一律返回 ErrUnsupportedDecrypt。
// 注意：rardecode v2 已提供 Password 选项，该决策的技术前提已不成立，
// 是否开放 rar 解密需重新决策。
func (a *rarArchive) Open(name string) (io.ReadCloser, error) {
	f, ok := a.files[normalizeName(name)]
	if !ok || f.IsDir {
		return nil, ErrEntryNotFound
	}
	if f.Encrypted {
		return nil, ErrUnsupportedDecrypt
	}

	rc, err := f.Open()
	if err != nil {
		if isRarEncrypted(err) {
			return nil, ErrUnsupportedDecrypt
		}
		return nil, fmt.Errorf("%w: %v", ErrCorrupt, err)
	}
	return rc, nil
}
