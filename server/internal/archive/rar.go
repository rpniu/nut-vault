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
	// password 在读取加密条目时由 rardecode 使用。
	password string
}

// openRar 打开 rar 压缩包并列出条目。
//
// 头部加密的包必须提供密码才能列出条目；仅数据加密的包可以列出条目，
// 读取内容时才需要密码。
func openRar(path, password string) (Archive, error) {
	opts := []rardecode.Option{}
	if password != "" {
		opts = append(opts, rardecode.Password(password))
	}

	files, err := rardecode.List(path, opts...)
	if err != nil {
		if isRarEncrypted(err) {
			if password == "" {
				return nil, ErrPasswordRequired
			}
			return nil, ErrWrongPassword
		}
		return nil, fmt.Errorf("%w: %v", ErrCorrupt, err)
	}

	a := &rarArchive{
		files:    make(map[string]*rardecode.File, len(files)),
		password: password,
	}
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
// 加密条目在未提供密码时返回 ErrPasswordRequired，密码不正确时返回 ErrWrongPassword。
func (a *rarArchive) Open(name string) (io.ReadCloser, error) {
	f, ok := a.files[normalizeName(name)]
	if !ok || f.IsDir {
		return nil, ErrEntryNotFound
	}
	if f.Encrypted && a.password == "" {
		return nil, ErrPasswordRequired
	}

	rc, err := f.Open()
	if err != nil {
		if isRarEncrypted(err) {
			if a.password == "" {
				return nil, ErrPasswordRequired
			}
			return nil, ErrWrongPassword
		}
		return nil, fmt.Errorf("%w: %v", ErrCorrupt, err)
	}
	return rc, nil
}
