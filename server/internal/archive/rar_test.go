package archive

import (
	"errors"
	"io"
	"path/filepath"
	"testing"
)

// 加密 rar 样本来自 libarchive 测试集（BSD-2-Clause）：
// https://github.com/libarchive/libarchive/tree/master/libarchive/test
// 三个样本的密码均为 12345678，与样本文件头注释一致。
//   - rar_encryption_data.rar：仅数据加密，头部未加密，可无密码列出条目；
//   - rar_encryption_header.rar：头部加密，无密码连条目都读不到；
//   - rar_encryption_partially.rar：部分条目加密。
const rarTestPassword = "12345678"

// openRarSample 打开 testdata 下的 rar 样本。
func openRarSample(t *testing.T, name, password string) (Archive, error) {
	t.Helper()
	return Open(filepath.Join("testdata", name), password)
}

// assertRarEntries 校验样本的两个条目及其内容。
func assertRarEntries(t *testing.T, a Archive) {
	t.Helper()

	entries := a.Entries()
	if len(entries) != 2 {
		t.Fatalf("条目数 = %d, 期望 2", len(entries))
	}
	want := map[string]string{
		"foo.txt": "data of foo.txt\n",
		"bar.txt": "data of bar.txt\n",
	}
	for _, entry := range entries {
		content, ok := want[entry.Name]
		if !ok {
			t.Errorf("意外条目 %q", entry.Name)
			continue
		}
		if entry.IsDir {
			t.Errorf("%q 不应是目录", entry.Name)
		}
		if entry.Size != int64(len(content)) {
			t.Errorf("%q 大小 = %d, 期望 %d", entry.Name, entry.Size, len(content))
		}
		if got := readEntry(t, a, entry.Name); got != content {
			t.Errorf("%q 内容 = %q, 期望 %q", entry.Name, got, content)
		}
	}
}

// TestRarEncryptionData 覆盖仅数据加密：可列出条目，读取内容需要密码。
func TestRarEncryptionData(t *testing.T) {
	const name = "rar_encryption_data.rar"

	a, err := openRarSample(t, name, "")
	if err != nil {
		t.Fatalf("无密码打开失败: %v", err)
	}
	if !a.Encrypted() {
		t.Error("应标记为已加密")
	}
	if len(a.Entries()) != 2 {
		t.Errorf("无密码时条目数 = %d, 期望 2", len(a.Entries()))
	}
	if _, err := a.Open("foo.txt"); !errors.Is(err, ErrPasswordRequired) {
		t.Errorf("无密码读取错误 = %v, 期望 ErrPasswordRequired", err)
	}
	a.Close()

	withPassword, err := openRarSample(t, name, rarTestPassword)
	if err != nil {
		t.Fatalf("带密码打开失败: %v", err)
	}
	defer withPassword.Close()
	assertRarEntries(t, withPassword)
}

// TestRarEncryptionHeader 覆盖头部加密：无密码连条目都读不到。
func TestRarEncryptionHeader(t *testing.T) {
	const name = "rar_encryption_header.rar"

	if _, err := openRarSample(t, name, ""); !errors.Is(err, ErrPasswordRequired) {
		t.Errorf("无密码打开错误 = %v, 期望 ErrPasswordRequired", err)
	}
	if _, err := openRarSample(t, name, "wrong-password"); !errors.Is(err, ErrWrongPassword) {
		t.Errorf("错误密码打开错误 = %v, 期望 ErrWrongPassword", err)
	}

	a, err := openRarSample(t, name, rarTestPassword)
	if err != nil {
		t.Fatalf("带密码打开失败: %v", err)
	}
	defer a.Close()

	if !a.Encrypted() {
		t.Error("应标记为已加密")
	}
	assertRarEntries(t, a)
}

// TestRarEncryptionPartially 覆盖部分条目加密。
func TestRarEncryptionPartially(t *testing.T) {
	const name = "rar_encryption_partially.rar"

	plain, err := openRarSample(t, name, "")
	if err != nil {
		t.Fatalf("无密码打开失败: %v", err)
	}
	if !plain.Encrypted() {
		t.Error("应标记为已加密")
	}
	if len(plain.Entries()) != 2 {
		t.Errorf("条目数 = %d, 期望 2", len(plain.Entries()))
	}
	plain.Close()

	a, err := openRarSample(t, name, rarTestPassword)
	if err != nil {
		t.Fatalf("带密码打开失败: %v", err)
	}
	defer a.Close()
	assertRarEntries(t, a)
}

// TestRarWrongPasswordOnData 覆盖仅数据加密时错误密码在读取阶段被发现。
func TestRarWrongPasswordOnData(t *testing.T) {
	a, err := openRarSample(t, "rar_encryption_data.rar", "wrong-password")
	if err != nil {
		t.Fatalf("打开失败: %v", err)
	}
	defer a.Close()

	rc, err := a.Open("foo.txt")
	if err != nil {
		// 库在打开条目时即发现密码错误也可接受。
		if !errors.Is(err, ErrWrongPassword) {
			t.Errorf("错误 = %v, 期望 ErrWrongPassword", err)
		}
		return
	}
	defer rc.Close()

	if _, err := io.ReadAll(rc); !errors.Is(err, ErrWrongPassword) {
		t.Errorf("读取错误 = %v, 期望 ErrWrongPassword", err)
	}
}

// TestRarEntryNotFound 覆盖条目查找失败。
func TestRarEntryNotFound(t *testing.T) {
	a, err := openRarSample(t, "rar_encryption_data.rar", rarTestPassword)
	if err != nil {
		t.Fatalf("打开失败: %v", err)
	}
	defer a.Close()

	if _, err := a.Open("missing.txt"); !errors.Is(err, ErrEntryNotFound) {
		t.Errorf("错误 = %v, 期望 ErrEntryNotFound", err)
	}
}
