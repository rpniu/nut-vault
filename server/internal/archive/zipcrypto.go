package archive

import (
	"archive/zip"
	"fmt"
	"hash/crc32"
	"io"
)

// zipCryptoReader 解密传统 PKWARE ZipCrypto 加密的数据流。
type zipCryptoReader struct {
	r    io.Reader
	keys [3]uint32
}

// crc32Raw 是 PKWARE 传统加密使用的 CRC32 原始形式。
//
// 它与标准 CRC32 使用同一张表，但不做前后取反；标准库的 crc32.Update 会取反，
// 直接用于此处会产生错误的密钥流，导致真实加密 zip 解密失败。
func crc32Raw(crc uint32, b byte) uint32 {
	return (crc >> 8) ^ crc32.IEEETable[(crc^uint32(b))&0xff]
}

// initKeys 用密码初始化三个密钥。
func initKeys(password string) [3]uint32 {
	keys := [3]uint32{0x12345678, 0x23456789, 0x34567890}
	for i := 0; i < len(password); i++ {
		updateKeys(&keys, password[i])
	}
	return keys
}

// updateKeys 用一个明文字节推进密钥状态。
func updateKeys(keys *[3]uint32, c byte) {
	keys[0] = crc32Raw(keys[0], c)
	keys[1] = (keys[1]+(keys[0]&0xff))*134775813 + 1
	keys[2] = crc32Raw(keys[2], byte(keys[1]>>24))
}

// decryptByte 生成当前密钥状态下的密钥流字节。
func decryptByte(keys *[3]uint32) byte {
	temp := (keys[2] | 2) & 0xffff
	return byte((temp * (temp ^ 1)) >> 8)
}

// newZipCryptoReader 读取 12 字节加密头并校验密码，返回后续数据的解密流。
//
// 加密头末字节用于校验密码：条目使用数据描述符时取 DOS 时间的高字节，
// 否则取 CRC32 的高字节。
func newZipCryptoReader(r io.Reader, password string, flags uint16, crc uint32, dosTime uint16) (io.Reader, error) {
	z := &zipCryptoReader{r: r, keys: initKeys(password)}

	header := make([]byte, 12)
	if _, err := io.ReadFull(r, header); err != nil {
		return nil, fmt.Errorf("%w: %v", ErrCorrupt, err)
	}

	var last byte
	for _, b := range header {
		plain := b ^ decryptByte(&z.keys)
		updateKeys(&z.keys, plain)
		last = plain
	}

	expect := byte(crc >> 24)
	if flags&zipDataDescriptorFlag != 0 {
		expect = byte(dosTime >> 8)
	}
	if last != expect {
		return nil, ErrWrongPassword
	}
	return z, nil
}

func (z *zipCryptoReader) Read(p []byte) (int, error) {
	n, err := z.r.Read(p)
	for i := 0; i < n; i++ {
		plain := p[i] ^ decryptByte(&z.keys)
		updateKeys(&z.keys, plain)
		p[i] = plain
	}
	return n, err
}

// verifyZipCryptoPassword 只读加密头校验密码，不解压数据。
func verifyZipCryptoPassword(f *zip.File, password string) error {
	raw, err := f.OpenRaw()
	if err != nil {
		return fmt.Errorf("%w: %v", ErrCorrupt, err)
	}

	_, err = newZipCryptoReader(raw, password, f.Flags, f.CRC32, f.ModifiedTime)
	return err
}
