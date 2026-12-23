package archive

import (
	"errors"
	"fmt"
	"io"

	"github.com/bodgit/sevenzip"
)

// sevenZipArchive 是 7z 压缩包的只读视图。
type sevenZipArchive struct {
	rc          *sevenzip.ReadCloser
	encrypted   bool
	hasPassword bool
	entries     []Entry
	files       map[string]*sevenzip.File
}

// openSevenZip 打开 7z 压缩包。
//
// 先按未加密打开：能列出条目时再试读首条目区分未加密与仅数据加密。
// 若为仅数据加密且调用方提供了密码，则用密码重新打开；头部加密时则直接用密码打开。
func openSevenZip(path, password string) (Archive, error) {
	rc, err := sevenzip.OpenReader(path)
	if err == nil {
		a, err := newSevenZipArchive(rc, false, false)
		if err != nil {
			return nil, err
		}
		if a.encrypted && password != "" {
			a.Close()
			rc, err = sevenzip.OpenReaderWithPassword(path, password)
			if err != nil {
				if isSevenZipEncrypted(err) {
					return nil, ErrWrongPassword
				}
				return nil, fmt.Errorf("%w: %v", ErrCorrupt, err)
			}
			return newSevenZipArchive(rc, true, true)
		}
		return a, nil
	}
	if !isSevenZipEncrypted(err) {
		return nil, fmt.Errorf("%w: %v", ErrCorrupt, err)
	}
	if password == "" {
		return nil, ErrPasswordRequired
	}

	rc, err = sevenzip.OpenReaderWithPassword(path, password)
	if err != nil {
		if isSevenZipEncrypted(err) {
			return nil, ErrWrongPassword
		}
		return nil, fmt.Errorf("%w: %v", ErrCorrupt, err)
	}
	return newSevenZipArchive(rc, true, true)
}

func newSevenZipArchive(rc *sevenzip.ReadCloser, encrypted, hasPassword bool) (*sevenZipArchive, error) {
	a := &sevenZipArchive{
		rc:          rc,
		encrypted:   encrypted,
		hasPassword: hasPassword,
		files:       make(map[string]*sevenzip.File, len(rc.File)),
	}
	for _, f := range rc.File {
		name := normalizeName(f.Name)
		a.files[name] = f
		a.entries = append(a.entries, Entry{
			Name:       name,
			Size:       int64(f.UncompressedSize),
			IsDir:      f.Mode().IsDir(),
			ModifiedAt: f.Modified,
		})
	}

	if err := checkLimits(a.entries); err != nil {
		rc.Close()
		return nil, err
	}

	// 仅加密数据而未加密头部的包在无密码时也能列出条目，需实际试读才能识别。
	if !encrypted {
		a.detectDataEncryption()
	}
	return a, nil
}

// detectDataEncryption 试读第一个文件条目，识别仅数据加密的包。
func (a *sevenZipArchive) detectDataEncryption() {
	for _, f := range a.rc.File {
		if f.Mode().IsDir() {
			continue
		}
		rc, err := f.Open()
		if err != nil {
			if isSevenZipEncrypted(err) {
				a.encrypted = true
			}
			return
		}
		buf := make([]byte, 1)
		_, err = rc.Read(buf)
		rc.Close()
		if err != nil && err != io.EOF && isSevenZipEncrypted(err) {
			a.encrypted = true
		}
		return
	}
}

// isSevenZipEncrypted 判断错误是否与加密有关。
func isSevenZipEncrypted(err error) bool {
	var readErr sevenzip.ReadError
	if errors.As(err, &readErr) && readErr.Encrypted {
		return true
	}
	return isEncryptedHint(err)
}

func (a *sevenZipArchive) Format() string   { return Format7z }
func (a *sevenZipArchive) Encrypted() bool  { return a.encrypted }
func (a *sevenZipArchive) Entries() []Entry { return a.entries }
func (a *sevenZipArchive) Close() error     { return a.rc.Close() }

// Open 返回指定条目的内容流。
func (a *sevenZipArchive) Open(name string) (io.ReadCloser, error) {
	f, ok := a.files[normalizeName(name)]
	if !ok || f.Mode().IsDir() {
		return nil, ErrEntryNotFound
	}

	rc, err := f.Open()
	if err != nil {
		if isSevenZipEncrypted(err) {
			if !a.hasPassword {
				return nil, ErrPasswordRequired
			}
			return nil, ErrWrongPassword
		}
		return nil, fmt.Errorf("%w: %v", ErrCorrupt, err)
	}
	return rc, nil
}
