package archive

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
)

// 本包没有 7z 与 rar 的写入能力，测试不覆盖真实样本的读取；
// 真实文件的三格式验证在端到端验收（T5-3）中完成。
// 这里覆盖格式识别与错误映射。

func TestOpenSevenZipCorrupt(t *testing.T) {
	// 用 zip 数据冒充 7z 文件。
	path := writeSample(t, "fake.7z", plainZipB64)

	_, err := Open(path, "")
	if !errors.Is(err, ErrCorrupt) {
		t.Errorf("错误 = %v, 期望 ErrCorrupt", err)
	}
}

func TestOpenSevenZipMissing(t *testing.T) {
	if _, err := Open(filepath.Join(t.TempDir(), "absent.7z"), ""); err == nil {
		t.Error("文件不存在时应返回错误")
	}
}

func TestOpenSevenZipEmpty(t *testing.T) {
	path := filepath.Join(t.TempDir(), "empty.7z")
	if err := os.WriteFile(path, nil, 0o644); err != nil {
		t.Fatalf("写入文件失败: %v", err)
	}
	if _, err := Open(path, ""); err == nil {
		t.Error("空文件时应返回错误")
	}
}

func TestOpenRarCorrupt(t *testing.T) {
	// 用 zip 数据冒充 rar 文件。
	path := writeSample(t, "fake.rar", plainZipB64)

	_, err := Open(path, "")
	if !errors.Is(err, ErrCorrupt) {
		t.Errorf("错误 = %v, 期望 ErrCorrupt", err)
	}
}

func TestOpenRarMissing(t *testing.T) {
	if _, err := Open(filepath.Join(t.TempDir(), "absent.rar"), ""); err == nil {
		t.Error("文件不存在时应返回错误")
	}
}

func TestOpenRarEmpty(t *testing.T) {
	path := filepath.Join(t.TempDir(), "empty.rar")
	if err := os.WriteFile(path, nil, 0o644); err != nil {
		t.Fatalf("写入文件失败: %v", err)
	}
	if _, err := Open(path, ""); err == nil {
		t.Error("空文件时应返回错误")
	}
}

// TestRarPasswordOnCorruptFile 覆盖损坏文件不会因提供了密码而被误判为密码错误。
func TestRarPasswordOnCorruptFile(t *testing.T) {
	path := writeSample(t, "fake.rar", plainZipB64)

	if _, err := Open(path, samplePassword); !errors.Is(err, ErrCorrupt) {
		t.Errorf("错误 = %v, 期望 ErrCorrupt", err)
	}
}

func TestIsEncryptedHint(t *testing.T) {
	if isEncryptedHint(nil) {
		t.Error("nil 不应判定为加密相关")
	}
	cases := map[string]bool{
		"sevenzip: incorrect password": true,
		"archive is encrypted":         true,
		"unexpected EOF":               false,
		"invalid header":               false,
	}
	for msg, want := range cases {
		if got := isEncryptedHint(errors.New(msg)); got != want {
			t.Errorf("isEncryptedHint(%q) = %v, 期望 %v", msg, got, want)
		}
	}
}
