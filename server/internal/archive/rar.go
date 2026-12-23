package archive

import (
	"errors"
	"fmt"
	"io"

	"github.com/nwaples/rardecode/v2"
)

// rarArchive 是 rar 压缩包的只读视图。
type rarArchive struct {
	path      string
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
		return nil, rarError(err, password)
	}

	a := &rarArchive{
		path:     path,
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
	if err := checkLimits(a.entries); err != nil {
		return nil, err
	}
	return a, nil
}

// rarError 把 rardecode 的错误映射为对外错误。
//
// 库只在部分场景返回 ErrBadPassword：头部加密时密码错误会表现为头部结构异常
// （如 unexpected EOF），数据解密失败会表现为校验和不符。因此按「签名是否有效」
// 与「是否提供了密码」来区分损坏、需要密码与密码错误。
func rarError(err error, password string) error {
	if errors.Is(err, rardecode.ErrNoSig) {
		return fmt.Errorf("%w: %v", ErrCorrupt, err)
	}
	if errors.Is(err, rardecode.ErrBadPassword) || isEncryptedHint(err) {
		if password == "" {
			return ErrPasswordRequired
		}
		return ErrWrongPassword
	}
	// 其余错误：提供了密码时按密码错误处理，未提供密码时按损坏处理。
	if password != "" {
		return ErrWrongPassword
	}
	return fmt.Errorf("%w: %v", ErrCorrupt, err)
}

func (a *rarArchive) Format() string   { return FormatRar }
func (a *rarArchive) Encrypted() bool  { return a.encrypted }
func (a *rarArchive) Entries() []Entry { return a.entries }

// Close 无需释放资源：条目在列目录树时已解析完毕，读取时按需重新打开。
func (a *rarArchive) Close() error { return nil }

// Open 返回指定条目的内容流。
//
// 加密条目在未提供密码时返回 ErrPasswordRequired，密码不正确时返回 ErrWrongPassword。
// solid 条目依赖前序文件解码结果，rardecode 的 File.Open 不支持随机读取，
// 因此改走 OpenReader + Next 顺序解码（见 docs/rar-encryption-verification.md 第 6 节）。
func (a *rarArchive) Open(name string) (io.ReadCloser, error) {
	target := normalizeName(name)
	f, ok := a.files[target]
	if !ok || f.IsDir {
		return nil, ErrEntryNotFound
	}
	if f.Encrypted && a.password == "" {
		return nil, ErrPasswordRequired
	}

	if f.Solid {
		return a.openSolid(target)
	}

	rc, err := f.Open()
	if err != nil {
		return nil, rarError(err, a.password)
	}
	// 数据加密的包在读取阶段才会发现密码错误，因此读取错误也要映射。
	return &rarEntryReader{rc: rc, password: a.password}, nil
}

// openSolid 通过顺序解码定位 solid rar 中的目标条目。
func (a *rarArchive) openSolid(target string) (io.ReadCloser, error) {
	opts := []rardecode.Option{}
	if a.password != "" {
		opts = append(opts, rardecode.Password(a.password))
	}
	rc, err := rardecode.OpenReader(a.path, opts...)
	if err != nil {
		return nil, rarError(err, a.password)
	}

	for {
		hdr, err := rc.Next()
		if err != nil {
			_ = rc.Close()
			if errors.Is(err, io.EOF) {
				return nil, ErrEntryNotFound
			}
			return nil, rarError(err, a.password)
		}
		if hdr.IsDir {
			continue
		}
		if normalizeName(hdr.Name) == target {
			return &rarEntryReader{rc: rc, password: a.password}, nil
		}
		// solid 归档必须消费前序条目数据才能维持后续解压字典一致。
		if _, err := io.Copy(io.Discard, rc); err != nil {
			_ = rc.Close()
			return nil, rarError(err, a.password)
		}
	}
}

// rarEntryReader 把读取阶段的错误映射为对外错误。
type rarEntryReader struct {
	rc       io.ReadCloser
	password string
}

func (r *rarEntryReader) Read(p []byte) (int, error) {
	n, err := r.rc.Read(p)
	if err != nil && err != io.EOF {
		return n, rarError(err, r.password)
	}
	return n, err
}

func (r *rarEntryReader) Close() error {
	return r.rc.Close()
}
