package thumb

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func TestCheckDimensions(t *testing.T) {
	cases := []struct {
		name    string
		w, h    int
		wantErr error
	}{
		{"常规尺寸", 1920, 1080, nil},
		{"单边正好等于上限", maxSourceDimension, maxSourceDimension, nil},
		{"单边超限", maxSourceDimension + 1, 100, ErrTooLarge},
		{"两维都超限", 30000, 30000, ErrTooLarge},
		{"尺寸为空", 0, 100, ErrUnsupported},
		{"负数尺寸", -1, -1, ErrUnsupported},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			err := checkDimensions(tc.w, tc.h)
			if tc.wantErr == nil {
				if err != nil {
					t.Fatalf("错误 = %v, 期望 nil", err)
				}
				return
			}
			if !errors.Is(err, tc.wantErr) {
				t.Errorf("错误 = %v, 期望 %v", err, tc.wantErr)
			}
		})
	}
}

// TestGenerateMarksUnsupported 解码失败的源图应写入不支持标记，标记随 Remove 清理。
func TestGenerateMarksUnsupported(t *testing.T) {
	dir := t.TempDir()
	g := New(filepath.Join(dir, "thumbs"))

	src := filepath.Join(dir, "broken.png")
	if err := os.WriteFile(src, []byte("not a png"), 0o644); err != nil {
		t.Fatalf("写入源文件失败: %v", err)
	}

	if err := g.Generate("id", src, DefaultWidth); !errors.Is(err, ErrUnsupported) {
		t.Fatalf("错误 = %v, 期望 ErrUnsupported", err)
	}
	if _, err := os.Stat(g.UnsupportedPath("id", DefaultWidth)); err != nil {
		t.Errorf("未写入不支持标记: %v", err)
	}

	if err := g.Remove("id"); err != nil {
		t.Fatalf("清理缓存失败: %v", err)
	}
	if _, err := os.Stat(g.UnsupportedPath("id", DefaultWidth)); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("不支持标记未被清理: %v", err)
	}
}
