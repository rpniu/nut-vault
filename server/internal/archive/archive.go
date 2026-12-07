// Package archive 提供压缩包的只读访问：列目录树与流式读取内部文件（决策 19、22）。
//
// 支持 zip、7z 与 rar 三种格式。zip 与 7z 支持密码解密；rar 按决策 22 不解密，
// 加密包返回 ErrUnsupportedDecrypt。读取全程不落盘。
package archive

import (
	"errors"
	"io"
	"path"
	"strings"
	"time"
)

// 支持的格式标识。
const (
	FormatZip = "zip"
	Format7z  = "7z"
	FormatRar = "rar"
)

// 对外错误。接口层据此映射为契约规定的状态码与文案。
var (
	// ErrPasswordRequired 表示压缩包已加密但未提供密码。
	ErrPasswordRequired = errors.New("需要密码")
	// ErrWrongPassword 表示提供的密码不正确。
	ErrWrongPassword = errors.New("密码错误")
	// ErrUnsupportedDecrypt 表示该格式不支持解密（决策 22）。
	ErrUnsupportedDecrypt = errors.New("rar 格式不支持解密")
	// ErrEntryNotFound 表示压缩包内没有该路径。
	ErrEntryNotFound = errors.New("压缩包内无此路径")
	// ErrUnsupportedFormat 表示扩展名不是受支持的压缩包格式。
	ErrUnsupportedFormat = errors.New("不支持的压缩包格式")
	// ErrCorrupt 表示压缩包结构损坏或使用了不支持的压缩方法。
	ErrCorrupt = errors.New("压缩包已损坏")
)

// Entry 是压缩包内的一个条目。
type Entry struct {
	// Name 是条目路径，统一使用正斜杠且不含前导斜杠。
	Name       string
	Size       int64
	IsDir      bool
	ModifiedAt time.Time
}

// Archive 是压缩包的只读视图。
type Archive interface {
	// Format 返回格式标识。
	Format() string
	// Encrypted 返回压缩包是否含加密内容。
	Encrypted() bool
	// Entries 返回全部条目。
	Entries() []Entry
	// Open 返回指定条目内容的读取流，条目不存在时返回 ErrEntryNotFound。
	Open(name string) (io.ReadCloser, error)
	// Close 释放底层文件句柄。
	Close() error
}

// FormatOf 按扩展名返回压缩包格式，不支持的扩展名返回空串。
func FormatOf(name string) string {
	switch strings.ToLower(path.Ext(name)) {
	case ".zip":
		return FormatZip
	case ".7z":
		return Format7z
	case ".rar":
		return FormatRar
	}
	return ""
}

// Open 打开压缩包。password 为空表示未提供密码。
func Open(path, password string) (Archive, error) {
	switch FormatOf(path) {
	case FormatZip:
		return openZip(path, password)
	case Format7z:
		return openSevenZip(path, password)
	case FormatRar:
		return openRar(path)
	}
	return nil, ErrUnsupportedFormat
}

// normalizeName 统一条目路径：反斜杠转正斜杠并去掉前导斜杠。
func normalizeName(name string) string {
	return strings.TrimPrefix(strings.ReplaceAll(name, `\`, "/"), "/")
}

// isEncryptedHint 判断错误是否与加密或密码有关。
func isEncryptedHint(err error) bool {
	if err == nil {
		return false
	}
	msg := strings.ToLower(err.Error())
	return strings.Contains(msg, "password") || strings.Contains(msg, "encrypt")
}

// readCloser 把读取流与底层关闭器组合成 io.ReadCloser。
type readCloser struct {
	io.Reader
	closers []io.Closer
}

func (r *readCloser) Close() error {
	var firstErr error
	for _, c := range r.closers {
		if err := c.Close(); err != nil && firstErr == nil {
			firstErr = err
		}
	}
	return firstErr
}
