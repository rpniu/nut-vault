package archive

import (
	"archive/zip"
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/sha1"
	"fmt"
	"hash"
	"io"

	"golang.org/x/crypto/pbkdf2"
)

// aesPBKDF2Iterations 是 WinZip AES 规定的密钥派生迭代次数。
const aesPBKDF2Iterations = 1000

// aesParams 返回指定强度对应的密钥、盐与认证码长度。
func aesParams(strength byte) (keyLen, saltLen, macLen int, ok bool) {
	switch strength {
	case 1:
		return 16, 8, 10, true
	case 2:
		return 24, 12, 12, true
	case 3:
		return 32, 16, 14, true
	}
	return 0, 0, 0, false
}

// newAESReader 构造 WinZip AES 解密流。
//
// 数据布局依次为：盐、2 字节密码校验值、加密数据、HMAC-SHA1 认证码。
// 密码校验值在构造时比对，认证码在数据读完后比对。
func newAESReader(r io.Reader, password string, strength byte, compressedSize uint64) (io.Reader, error) {
	keyLen, saltLen, macLen, ok := aesParams(strength)
	if !ok {
		return nil, fmt.Errorf("%w: 未知 AES 强度 %d", ErrCorrupt, strength)
	}

	salt := make([]byte, saltLen)
	if _, err := io.ReadFull(r, salt); err != nil {
		return nil, fmt.Errorf("%w: %v", ErrCorrupt, err)
	}

	derived := pbkdf2.Key([]byte(password), salt, aesPBKDF2Iterations, keyLen+macLen+2, sha1.New)
	aesKey := derived[:keyLen]
	macKey := derived[keyLen : keyLen+macLen]
	pv := derived[keyLen+macLen:]

	pvRead := make([]byte, 2)
	if _, err := io.ReadFull(r, pvRead); err != nil {
		return nil, fmt.Errorf("%w: %v", ErrCorrupt, err)
	}
	if !bytes.Equal(pv, pvRead) {
		return nil, ErrWrongPassword
	}

	block, err := aes.NewCipher(aesKey)
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrCorrupt, err)
	}

	dataLen := int64(compressedSize) - int64(saltLen) - 2 - int64(macLen)
	if dataLen < 0 {
		return nil, fmt.Errorf("%w: AES 数据长度非法", ErrCorrupt)
	}

	// 认证码覆盖加密数据，因此用 TeeReader 在解密前把密文同时喂给 HMAC。
	hasher := hmac.New(sha1.New, macKey)
	encData := io.TeeReader(io.LimitReader(r, dataLen), hasher)
	decrypted := &cipher.StreamReader{S: newWinZipCTR(block), R: encData}

	return &aesReader{
		decrypted: decrypted,
		hasher:    hasher,
		mac:       io.LimitReader(r, int64(macLen)),
		macLen:    macLen,
	}, nil
}

// aesReader 在数据读完后校验 HMAC 认证码。
type aesReader struct {
	decrypted io.Reader
	hasher    hash.Hash
	mac       io.Reader
	macLen    int
	verified  bool
}

func (a *aesReader) Read(p []byte) (int, error) {
	n, err := a.decrypted.Read(p)
	if err == io.EOF && !a.verified {
		a.verified = true

		want := make([]byte, a.macLen)
		if _, macErr := io.ReadFull(a.mac, want); macErr != nil {
			return n, fmt.Errorf("%w: %v", ErrCorrupt, macErr)
		}
		if !hmac.Equal(a.hasher.Sum(nil)[:a.macLen], want) {
			return n, fmt.Errorf("%w: 认证码校验失败", ErrCorrupt)
		}
	}
	return n, err
}

// verifyAESPassword 只比对密码校验值，不读取加密数据。
func verifyAESPassword(f *zip.File, password string) error {
	extra, ok := parseAESExtra(f.Extra)
	if !ok {
		return fmt.Errorf("%w: 缺少 AES 扩展字段", ErrCorrupt)
	}

	raw, err := f.OpenRaw()
	if err != nil {
		return fmt.Errorf("%w: %v", ErrCorrupt, err)
	}

	_, err = newAESReader(raw, password, extra.Strength, f.CompressedSize64)
	return err
}

// winZipCTR 是 WinZip AES 使用的 CTR 模式：16 字节小端计数器从 1 开始递增。
//
// 标准库的 CTR 采用大端计数，与该格式不兼容，因此单独实现。
type winZipCTR struct {
	block     cipher.Block
	counter   [16]byte
	keystream [16]byte
	pos       int
}

func newWinZipCTR(block cipher.Block) *winZipCTR {
	c := &winZipCTR{block: block}
	c.counter[0] = 1
	// 初始位置置为密钥流末尾，使首次读取时生成第一块密钥流。
	c.pos = len(c.keystream)
	return c
}

func (c *winZipCTR) XORKeyStream(dst, src []byte) {
	for i := range src {
		if c.pos >= len(c.keystream) {
			c.block.Encrypt(c.keystream[:], c.counter[:])
			for j := 0; j < len(c.counter); j++ {
				c.counter[j]++
				if c.counter[j] != 0 {
					break
				}
			}
			c.pos = 0
		}
		dst[i] = src[i] ^ c.keystream[c.pos]
		c.pos++
	}
}
