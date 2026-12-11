package archive

import (
	"archive/zip"
	"compress/flate"
	"fmt"
	"hash/crc32"
	"io"
)

// zip 格式相关常量。
const (
	// zipEncryptedFlag 表示条目内容已加密。
	zipEncryptedFlag = 0x1
	// zipDataDescriptorFlag 表示条目使用数据描述符，CRC 在数据之后。
	zipDataDescriptorFlag = 0x8
	// zipAESMethod 是 WinZip AES 加密条目使用的压缩方法编号。
	zipAESMethod = 99
	// zipAESExtraID 是 WinZip AES 扩展字段的标识。
	zipAESExtraID = 0x9901
)

// zipArchive 是 zip 压缩包的只读视图。
type zipArchive struct {
	rc        *zip.ReadCloser
	password  string
	encrypted bool
	entries   []Entry
	files     map[string]*zip.File
}

func openZip(path, password string) (Archive, error) {
	rc, err := zip.OpenReader(path)
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrCorrupt, err)
	}

	z := &zipArchive{
		rc:       rc,
		password: password,
		files:    make(map[string]*zip.File, len(rc.File)),
	}
	for _, f := range rc.File {
		if f.Flags&zipEncryptedFlag != 0 {
			z.encrypted = true
		}
		name := normalizeName(f.Name)
		z.files[name] = f
		z.entries = append(z.entries, Entry{
			Name:       name,
			Size:       int64(f.UncompressedSize64),
			IsDir:      f.FileInfo().IsDir(),
			ModifiedAt: f.Modified,
		})
	}

	if err := checkLimits(z.entries); err != nil {
		rc.Close()
		return nil, err
	}

	if z.encrypted {
		if password == "" {
			rc.Close()
			return nil, ErrPasswordRequired
		}
		if err := z.verifyPassword(); err != nil {
			rc.Close()
			return nil, err
		}
	}
	return z, nil
}

func (z *zipArchive) Format() string   { return FormatZip }
func (z *zipArchive) Encrypted() bool  { return z.encrypted }
func (z *zipArchive) Entries() []Entry { return z.entries }
func (z *zipArchive) Close() error     { return z.rc.Close() }

// Open 返回指定条目的内容流。
func (z *zipArchive) Open(name string) (io.ReadCloser, error) {
	f, ok := z.files[normalizeName(name)]
	if !ok || f.FileInfo().IsDir() {
		return nil, ErrEntryNotFound
	}
	if f.Flags&zipEncryptedFlag == 0 {
		return f.Open()
	}
	return z.openEncrypted(f)
}

// verifyPassword 用第一个加密条目的校验值验证密码，不解压数据。
func (z *zipArchive) verifyPassword() error {
	for _, f := range z.rc.File {
		if f.Flags&zipEncryptedFlag == 0 {
			continue
		}
		if f.Method == zipAESMethod {
			return verifyAESPassword(f, z.password)
		}
		return verifyZipCryptoPassword(f, z.password)
	}
	return nil
}

// openEncrypted 解密并解压一个加密条目。
//
// 解密后的字节流按条目的实际压缩方法解压：AES 条目的实际方法记录在扩展字段中。
func (z *zipArchive) openEncrypted(f *zip.File) (io.ReadCloser, error) {
	raw, err := f.OpenRaw()
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrCorrupt, err)
	}

	method := f.Method
	var decrypted io.Reader

	if f.Method == zipAESMethod {
		extra, ok := parseAESExtra(f.Extra)
		if !ok {
			return nil, fmt.Errorf("%w: 缺少 AES 扩展字段", ErrCorrupt)
		}
		method = extra.Method
		decrypted, err = newAESReader(raw, z.password, extra.Strength, f.CompressedSize64)
	} else {
		decrypted, err = newZipCryptoReader(raw, z.password, f.Flags, f.CRC32, f.ModifiedTime)
	}
	if err != nil {
		return nil, err
	}

	// 解密后校验 CRC32，与标准库对未加密条目的处理保持一致。
	verified := &crcReader{r: decrypted, want: f.CRC32}

	// OpenRaw 返回的原始数据流由 zip.ReadCloser 统一管理，无需单独关闭。
	switch method {
	case zip.Store:
		return &readCloser{Reader: verified}, nil
	case zip.Deflate:
		fr := flate.NewReader(verified)
		return &readCloser{Reader: fr, closers: []io.Closer{fr}}, nil
	default:
		return nil, fmt.Errorf("%w: 不支持的压缩方法 %d", ErrCorrupt, method)
	}
}

// crcReader 在读到末尾时校验 CRC32。
type crcReader struct {
	r    io.Reader
	want uint32
	sum  uint32
}

func (c *crcReader) Read(p []byte) (int, error) {
	n, err := c.r.Read(p)
	if n > 0 {
		c.sum = crc32.Update(c.sum, crc32.IEEETable, p[:n])
	}
	if err == io.EOF && c.sum != c.want {
		return n, fmt.Errorf("%w: CRC 校验失败", ErrCorrupt)
	}
	return n, err
}

// parseAESExtra 解析 WinZip AES 扩展字段。
//
// 字段布局：版本(2) + 厂商标识(2，固定为 AE) + 强度(1) + 实际压缩方法(2)。
func parseAESExtra(extra []byte) (aesExtra, bool) {
	for len(extra) >= 4 {
		id := uint16(extra[0]) | uint16(extra[1])<<8
		size := int(extra[2]) | int(extra[3])<<8
		if len(extra) < 4+size {
			return aesExtra{}, false
		}
		if id == zipAESExtraID && size >= 7 {
			data := extra[4 : 4+size]
			return aesExtra{
				Version:  uint16(data[0]) | uint16(data[1])<<8,
				Strength: data[4],
				Method:   uint16(data[5]) | uint16(data[6])<<8,
			}, true
		}
		extra = extra[4+size:]
	}
	return aesExtra{}, false
}

// aesExtra 是 WinZip AES 扩展字段的内容。
type aesExtra struct {
	Version uint16
	// Strength 取 1、2、3，分别对应 AES-128、AES-192、AES-256。
	Strength byte
	// Method 是加密前实际使用的压缩方法。
	Method uint16
}
