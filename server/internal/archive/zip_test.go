package archive

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"encoding/base64"
	"errors"
	"io"
	"os"
	"path/filepath"
	"testing"
)

// newTestBlock 返回一个用于验证 CTR 实现的 AES 分组。
func newTestBlock(t *testing.T) cipher.Block {
	t.Helper()
	block, err := aes.NewCipher(make([]byte, 16))
	if err != nil {
		t.Fatalf("创建 AES 分组失败: %v", err)
	}
	return block
}

// writeSample 把 base64 编码的样本写入临时目录，返回路径。
func writeSample(t *testing.T, name, b64 string) string {
	t.Helper()

	raw, err := base64.StdEncoding.DecodeString(b64)
	if err != nil {
		t.Fatalf("解码样本 %s 失败: %v", name, err)
	}
	path := filepath.Join(t.TempDir(), name)
	if err := os.WriteFile(path, raw, 0o644); err != nil {
		t.Fatalf("写入样本失败: %v", err)
	}
	return path
}

// readEntry 读取压缩包内指定条目的全部内容。
func readEntry(t *testing.T, a Archive, name string) string {
	t.Helper()

	rc, err := a.Open(name)
	if err != nil {
		t.Fatalf("打开条目 %s 失败: %v", name, err)
	}
	defer rc.Close()

	data, err := io.ReadAll(rc)
	if err != nil {
		t.Fatalf("读取条目 %s 失败: %v", name, err)
	}
	return string(data)
}

// findEntry 按名称查找条目。
func findEntry(entries []Entry, name string) (Entry, bool) {
	for _, e := range entries {
		if e.Name == name {
			return e, true
		}
	}
	return Entry{}, false
}

func TestFormatOf(t *testing.T) {
	cases := map[string]string{
		"a.zip": FormatZip,
		"a.ZIP": FormatZip,
		"a.7z":  Format7z,
		"a.7Z":  Format7z,
		"a.rar": FormatRar,
		"a.RAR": FormatRar,
		"a.tar": "",
		"a.gz":  "",
		"a.txt": "",
		"noext": "",
	}
	for name, want := range cases {
		if got := FormatOf(name); got != want {
			t.Errorf("FormatOf(%q) = %q, 期望 %q", name, got, want)
		}
	}
}

func TestOpenUnsupportedFormat(t *testing.T) {
	path := writeSample(t, "a.tar", plainZipB64)
	if _, err := Open(path, ""); !errors.Is(err, ErrUnsupportedFormat) {
		t.Errorf("错误 = %v, 期望 ErrUnsupportedFormat", err)
	}
}

func TestOpenZipPlain(t *testing.T) {
	path := writeSample(t, "plain.zip", plainZipB64)

	a, err := Open(path, "")
	if err != nil {
		t.Fatalf("打开失败: %v", err)
	}
	defer a.Close()

	if a.Format() != FormatZip || a.Encrypted() {
		t.Errorf("格式 = %q, 加密 = %v", a.Format(), a.Encrypted())
	}

	entries := a.Entries()
	if len(entries) != 3 {
		t.Fatalf("条目数 = %d, 期望 3", len(entries))
	}
	dir, ok := findEntry(entries, "docs/")
	if !ok || !dir.IsDir || dir.Size != 0 {
		t.Errorf("目录条目 = %+v", dir)
	}
	file, ok := findEntry(entries, "docs/readme.md")
	if !ok || file.IsDir || file.Size != int64(len("hello nutvault\n")) {
		t.Errorf("文件条目 = %+v", file)
	}
	if file.ModifiedAt.IsZero() {
		t.Error("条目缺少修改时间")
	}

	if got := readEntry(t, a, "docs/readme.md"); got != "hello nutvault\n" {
		t.Errorf("readme 内容 = %q", got)
	}
	if got := readEntry(t, a, "a.txt"); got != "plain text file\n" {
		t.Errorf("a.txt 内容 = %q", got)
	}

	// 不存在的条目与目录条目都不可读取。
	if _, err := a.Open("missing.txt"); !errors.Is(err, ErrEntryNotFound) {
		t.Errorf("不存在条目错误 = %v, 期望 ErrEntryNotFound", err)
	}
	if _, err := a.Open("docs/"); !errors.Is(err, ErrEntryNotFound) {
		t.Errorf("目录条目错误 = %v, 期望 ErrEntryNotFound", err)
	}
	// 路径写法不同也能命中。
	if got := readEntry(t, a, "/a.txt"); got != "plain text file\n" {
		t.Errorf("带前导斜杠的路径读取失败: %q", got)
	}
}

func TestOpenZipCrypto(t *testing.T) {
	path := writeSample(t, "crypto.zip", zipCryptoZipB64)

	// 未提供密码。
	if _, err := Open(path, ""); !errors.Is(err, ErrPasswordRequired) {
		t.Errorf("无密码错误 = %v, 期望 ErrPasswordRequired", err)
	}
	// 密码错误。
	if _, err := Open(path, "wrong"); !errors.Is(err, ErrWrongPassword) {
		t.Errorf("错误密码 = %v, 期望 ErrWrongPassword", err)
	}

	a, err := Open(path, samplePassword)
	if err != nil {
		t.Fatalf("打开失败: %v", err)
	}
	defer a.Close()

	if !a.Encrypted() {
		t.Error("加密包应标记为已加密")
	}
	if got := readEntry(t, a, "docs/readme.md"); got != "hello nutvault\n" {
		t.Errorf("readme 内容 = %q", got)
	}
	if got := readEntry(t, a, "a.txt"); got != "plain text file\n" {
		t.Errorf("a.txt 内容 = %q", got)
	}
}

func TestOpenZipAES(t *testing.T) {
	path := writeSample(t, "aes.zip", aesZipB64)

	if _, err := Open(path, ""); !errors.Is(err, ErrPasswordRequired) {
		t.Errorf("无密码错误 = %v, 期望 ErrPasswordRequired", err)
	}
	if _, err := Open(path, "wrong"); !errors.Is(err, ErrWrongPassword) {
		t.Errorf("错误密码 = %v, 期望 ErrWrongPassword", err)
	}

	a, err := Open(path, samplePassword)
	if err != nil {
		t.Fatalf("打开失败: %v", err)
	}
	defer a.Close()

	if !a.Encrypted() {
		t.Error("加密包应标记为已加密")
	}
	if got := readEntry(t, a, "docs/readme.md"); got != "hello nutvault\n" {
		t.Errorf("readme 内容 = %q", got)
	}
	if got := readEntry(t, a, "a.txt"); got != "plain text file\n" {
		t.Errorf("a.txt 内容 = %q", got)
	}
}

func TestOpenZipCorrupt(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "broken.zip")
	if err := os.WriteFile(path, []byte("not a zip file"), 0o644); err != nil {
		t.Fatalf("写入文件失败: %v", err)
	}

	if _, err := Open(path, ""); !errors.Is(err, ErrCorrupt) {
		t.Errorf("错误 = %v, 期望 ErrCorrupt", err)
	}
	if _, err := Open(filepath.Join(dir, "absent.zip"), ""); err == nil {
		t.Error("文件不存在时应返回错误")
	}
}

// TestZipCRCVerification 覆盖解密后 CRC 不匹配时报告损坏。
func TestZipCRCVerification(t *testing.T) {
	raw, err := base64.StdEncoding.DecodeString(plainZipB64)
	if err != nil {
		t.Fatalf("解码样本失败: %v", err)
	}

	// 样本中 a.txt 以 stored 方法明文存放，篡改其内容会破坏 CRC 而不破坏结构。
	idx := bytes.Index(raw, []byte("plain text file"))
	if idx < 0 {
		t.Fatal("样本中未找到 a.txt 的内容")
	}
	tampered := append([]byte(nil), raw...)
	tampered[idx+1] ^= 0xff

	path := filepath.Join(t.TempDir(), "tampered.zip")
	if err := os.WriteFile(path, tampered, 0o644); err != nil {
		t.Fatalf("写入文件失败: %v", err)
	}

	a, err := Open(path, "")
	if err != nil {
		t.Fatalf("打开失败: %v", err)
	}
	defer a.Close()

	rc, err := a.Open("a.txt")
	if err != nil {
		t.Fatalf("打开条目失败: %v", err)
	}
	defer rc.Close()

	_, err = io.ReadAll(rc)
	if err == nil {
		t.Error("CRC 不匹配时应返回错误")
	}
}

func TestNormalizeName(t *testing.T) {
	cases := map[string]string{
		"a.txt":       "a.txt",
		"/a.txt":      "a.txt",
		`dir\a.txt`:   "dir/a.txt",
		"docs/":       "docs/",
		"/docs/a.txt": "docs/a.txt",
	}
	for in, want := range cases {
		if got := normalizeName(in); got != want {
			t.Errorf("normalizeName(%q) = %q, 期望 %q", in, got, want)
		}
	}
}

func TestParseAESExtra(t *testing.T) {
	// 0x9901 扩展字段：版本 1、厂商 AE、强度 3、实际方法 8（deflate）。
	extra := []byte{
		0x01, 0x99, 0x07, 0x00, // 标识与长度
		0x01, 0x00, // 版本
		'A', 'E', // 厂商
		0x03,       // 强度
		0x08, 0x00, // 实际方法
	}
	got, ok := parseAESExtra(extra)
	if !ok {
		t.Fatal("解析失败")
	}
	if got.Version != 1 || got.Strength != 3 || got.Method != 8 {
		t.Errorf("解析结果 = %+v", got)
	}

	// 前置其他扩展字段时仍能解析。
	withPrefix := append([]byte{0x55, 0x54, 0x05, 0x00, 0x01, 0x02, 0x03, 0x04, 0x05}, extra...)
	if _, ok := parseAESExtra(withPrefix); !ok {
		t.Error("前置其他扩展字段时解析失败")
	}

	// 缺失或截断。
	if _, ok := parseAESExtra(nil); ok {
		t.Error("空扩展字段不应解析成功")
	}
	if _, ok := parseAESExtra(extra[:6]); ok {
		t.Error("截断的扩展字段不应解析成功")
	}
}

func TestAESParams(t *testing.T) {
	cases := map[byte][3]int{
		1: {16, 8, 10},
		2: {24, 12, 12},
		3: {32, 16, 14},
	}
	for strength, want := range cases {
		keyLen, saltLen, macLen, ok := aesParams(strength)
		if !ok || keyLen != want[0] || saltLen != want[1] || macLen != want[2] {
			t.Errorf("aesParams(%d) = %d/%d/%d ok=%v", strength, keyLen, saltLen, macLen, ok)
		}
	}
	if _, _, _, ok := aesParams(9); ok {
		t.Error("未知强度不应返回 ok")
	}
}

func TestWinZipCTR(t *testing.T) {
	// CTR 的密钥流应与逐块加密计数器一致：16 字节小端计数器从 1 开始。
	block := newTestBlock(t)
	ctr := newWinZipCTR(block)

	src := bytes.Repeat([]byte{0}, 40)
	dst := make([]byte, len(src))
	ctr.XORKeyStream(dst, src)

	for i := 0; i < len(dst); i++ {
		blockIndex := i / 16
		counter := make([]byte, 16)
		counter[0] = byte(blockIndex + 1)
		keystream := make([]byte, 16)
		block.Encrypt(keystream, counter)
		if dst[i] != keystream[i%16] {
			t.Fatalf("第 %d 字节密钥流不符", i)
		}
	}
}
