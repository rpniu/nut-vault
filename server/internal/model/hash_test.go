package model

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

const (
	emptySHA256 = "sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
	abcSHA256   = "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
)

func TestHashReader(t *testing.T) {
	cases := map[string]string{
		"":    emptySHA256,
		"abc": abcSHA256,
	}
	for in, want := range cases {
		got, err := HashReader(strings.NewReader(in))
		if err != nil {
			t.Errorf("HashReader(%q) 返回错误: %v", in, err)
			continue
		}
		if got != want {
			t.Errorf("HashReader(%q) = %q, 期望 %q", in, got, want)
		}
	}
}

func TestHashFile(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "sample.txt")
	if err := os.WriteFile(path, []byte("abc"), 0o644); err != nil {
		t.Fatalf("写入测试文件失败: %v", err)
	}

	got, err := HashFile(path)
	if err != nil {
		t.Fatalf("HashFile 返回错误: %v", err)
	}
	if got != abcSHA256 {
		t.Errorf("HashFile = %q, 期望 %q", got, abcSHA256)
	}
}

func TestHashFileMissing(t *testing.T) {
	if got, err := HashFile(filepath.Join(t.TempDir(), "absent")); err == nil {
		t.Errorf("HashFile = %q, 期望返回错误", got)
	}
}

func TestNewID(t *testing.T) {
	hexPattern := regexp.MustCompile(`^[0-9a-f]{32}$`)

	seen := make(map[string]struct{}, 1000)
	for i := 0; i < 1000; i++ {
		id, err := NewID()
		if err != nil {
			t.Fatalf("NewID 返回错误: %v", err)
		}
		if !hexPattern.MatchString(id) {
			t.Fatalf("ID %q 不是 32 位小写十六进制", id)
		}
		if _, dup := seen[id]; dup {
			t.Fatalf("ID %q 重复出现", id)
		}
		seen[id] = struct{}{}
	}
}
