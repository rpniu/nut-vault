package thumb

import (
	"context"
	"errors"
	"image"
	"image/color"
	"image/gif"
	"image/jpeg"
	"image/png"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// writeImage 在临时目录写入指定格式的测试图片，返回路径。
func writeImage(t *testing.T, dir, name string, w, h int) string {
	t.Helper()

	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			img.Set(x, y, color.RGBA{R: uint8(x % 256), G: uint8(y % 256), B: 128, A: 255})
		}
	}

	path := filepath.Join(dir, name)
	file, err := os.Create(path)
	if err != nil {
		t.Fatalf("创建测试图片失败: %v", err)
	}
	defer file.Close()

	switch filepath.Ext(name) {
	case ".png":
		err = png.Encode(file, img)
	case ".jpg", ".jpeg":
		err = jpeg.Encode(file, img, nil)
	case ".gif":
		err = gif.Encode(file, img, nil)
	default:
		t.Fatalf("不支持的测试图片格式: %s", name)
	}
	if err != nil {
		t.Fatalf("编码测试图片失败: %v", err)
	}
	return path
}

// decodeSize 读取 JPEG 的尺寸。
func decodeSize(t *testing.T, path string) (int, int) {
	t.Helper()
	file, err := os.Open(path)
	if err != nil {
		t.Fatalf("打开缩略图失败: %v", err)
	}
	defer file.Close()

	cfg, err := jpeg.DecodeConfig(file)
	if err != nil {
		t.Fatalf("解码缩略图失败: %v", err)
	}
	return cfg.Width, cfg.Height
}

func TestSupported(t *testing.T) {
	supported := []string{
		"a.jpg", "a.JPEG", "a.png", "a.PNG", "a.gif", "a.webp", "a.WebP",
		"a.mp4", "a.MKV", "a.avi", "a.mov", "a.wmv", "a.flv", "a.webm", "a.m4v", "a.mpg", "a.mpeg", "a.ts",
	}
	for _, name := range supported {
		if !Supported(name) {
			t.Errorf("Supported(%q) = false, 期望 true", name)
		}
	}

	unsupported := []string{"a.svg", "a.pdf", "a.zip", "a.txt", "noext", ""}
	for _, name := range unsupported {
		if Supported(name) {
			t.Errorf("Supported(%q) = true, 期望 false", name)
		}
	}
}

func TestClampWidth(t *testing.T) {
	cases := map[int]int{
		0:     DefaultWidth,
		-5:    DefaultWidth,
		1:     MinWidth,
		31:    MinWidth,
		32:    32,
		256:   256,
		1024:  1024,
		1025:  MaxWidth,
		10000: MaxWidth,
	}
	for in, want := range cases {
		if got := ClampWidth(in); got != want {
			t.Errorf("ClampWidth(%d) = %d, 期望 %d", in, got, want)
		}
	}
}

func TestGenerate(t *testing.T) {
	dir := t.TempDir()
	gen := New(filepath.Join(dir, "thumbs"))

	for _, name := range []string{"a.png", "b.jpg", "c.gif"} {
		src := writeImage(t, dir, name, 800, 400)

		if err := gen.Generate("id-"+name, src, 200); err != nil {
			t.Fatalf("生成 %s 缩略图失败: %v", name, err)
		}
		w, h := decodeSize(t, gen.Path("id-"+name, 200))
		if w != 200 || h != 100 {
			t.Errorf("%s 缩略图尺寸 = %dx%d, 期望 200x100", name, w, h)
		}
	}
}

// TestGenerateNoUpscale 覆盖只缩小不放大。
func TestGenerateNoUpscale(t *testing.T) {
	dir := t.TempDir()
	gen := New(filepath.Join(dir, "thumbs"))
	src := writeImage(t, dir, "small.png", 100, 50)

	if err := gen.Generate("small", src, 512); err != nil {
		t.Fatalf("生成缩略图失败: %v", err)
	}
	w, h := decodeSize(t, gen.Path("small", 512))
	if w != 100 || h != 50 {
		t.Errorf("尺寸 = %dx%d, 期望保持 100x50", w, h)
	}
}

// useFakeFFmpeg 把外部抽帧进程替换为当前测试二进制的辅助进程，避免测试依赖本机 FFmpeg。
func useFakeFFmpeg(t *testing.T) {
	t.Helper()
	original := commandContext
	commandContext = func(ctx context.Context, name string, args ...string) *exec.Cmd {
		helperArgs := []string{"-test.run=^TestFFmpegHelperProcess$", "--", name}
		helperArgs = append(helperArgs, args...)
		cmd := exec.CommandContext(ctx, os.Args[0], helperArgs...)
		cmd.Env = append(os.Environ(), "NUTVAULT_FFMPEG_HELPER=1")
		return cmd
	}
	t.Cleanup(func() { commandContext = original })
}

// TestFFmpegHelperProcess 在子进程中模拟 FFmpeg；正常测试进程执行时直接返回。
func TestFFmpegHelperProcess(t *testing.T) {
	if os.Getenv("NUTVAULT_FFMPEG_HELPER") != "1" {
		return
	}
	if capture := os.Getenv("NUTVAULT_FFMPEG_ARGS"); capture != "" {
		if err := os.WriteFile(capture, []byte(strings.Join(os.Args, "\n")), 0o600); err != nil {
			os.Exit(2)
		}
	}
	if os.Getenv("NUTVAULT_FFMPEG_FAIL") == "1" {
		os.Exit(1)
	}

	output := os.Args[len(os.Args)-1]
	file, err := os.Create(output)
	if err != nil {
		os.Exit(2)
	}
	img := image.NewRGBA(image.Rect(0, 0, 200, 100))
	if err := jpeg.Encode(file, img, nil); err != nil {
		_ = file.Close()
		os.Exit(2)
	}
	if err := file.Close(); err != nil {
		os.Exit(2)
	}
	os.Exit(0)
}

func TestGenerateVideo(t *testing.T) {
	dir := t.TempDir()
	src := filepath.Join(dir, "clip.MP4")
	if err := os.WriteFile(src, []byte("fake video"), 0o600); err != nil {
		t.Fatalf("写入测试视频失败: %v", err)
	}
	useFakeFFmpeg(t)
	capture := filepath.Join(dir, "ffmpeg-args.txt")
	t.Setenv("NUTVAULT_FFMPEG_ARGS", capture)

	gen := New(filepath.Join(dir, "thumbs"), "fake-ffmpeg")
	if err := gen.Generate("video", src, 200); err != nil {
		t.Fatalf("生成视频缩略图失败: %v", err)
	}
	w, h := decodeSize(t, gen.Path("video", 200))
	if w != 200 || h != 100 {
		t.Errorf("视频缩略图尺寸 = %dx%d, 期望 200x100", w, h)
	}

	data, err := os.ReadFile(capture)
	if err != nil {
		t.Fatalf("读取 FFmpeg 参数失败: %v", err)
	}
	args := string(data)
	for _, want := range []string{
		"fake-ffmpeg",
		"-i\n" + src,
		"-map\n0:v:0",
		"-frames:v\n1",
		"scale=w='min(iw,200)':h=-2",
		"-c:v\nmjpeg",
	} {
		if !strings.Contains(args, want) {
			t.Errorf("FFmpeg 参数缺少 %q，实际参数：\n%s", want, args)
		}
	}
}

func TestGenerateVideoFailure(t *testing.T) {
	dir := t.TempDir()
	src := filepath.Join(dir, "broken.mp4")
	if err := os.WriteFile(src, []byte("not a video"), 0o600); err != nil {
		t.Fatalf("写入损坏视频失败: %v", err)
	}
	useFakeFFmpeg(t)
	t.Setenv("NUTVAULT_FFMPEG_FAIL", "1")

	gen := New(filepath.Join(dir, "thumbs"), "fake-ffmpeg")
	if err := gen.Generate("broken", src, 256); !errors.Is(err, ErrUnsupported) {
		t.Fatalf("损坏视频错误 = %v, 期望 ErrUnsupported", err)
	}
	if _, err := os.Stat(gen.UnsupportedPath("broken", 256)); err != nil {
		t.Errorf("损坏视频未写入不支持标记: %v", err)
	}
}

func TestGenerateVideoUnavailable(t *testing.T) {
	dir := t.TempDir()
	src := filepath.Join(dir, "clip.mp4")
	if err := os.WriteFile(src, []byte("fake video"), 0o600); err != nil {
		t.Fatalf("写入测试视频失败: %v", err)
	}

	gen := New(filepath.Join(dir, "thumbs"), filepath.Join(dir, "missing-ffmpeg"))
	if err := gen.Generate("video", src, 256); err == nil || errors.Is(err, ErrUnsupported) {
		t.Fatalf("FFmpeg 缺失错误 = %v, 期望可重试的环境错误", err)
	}
	if _, err := os.Stat(gen.UnsupportedPath("video", 256)); !os.IsNotExist(err) {
		t.Errorf("FFmpeg 缺失不应写入不支持标记, err = %v", err)
	}
}

func TestGenerateUnsupported(t *testing.T) {
	dir := t.TempDir()
	gen := New(filepath.Join(dir, "thumbs"))

	// 扩展名不支持。
	svg := filepath.Join(dir, "a.svg")
	if err := os.WriteFile(svg, []byte("<svg></svg>"), 0o644); err != nil {
		t.Fatalf("写入测试文件失败: %v", err)
	}
	if err := gen.Generate("svg", svg, 256); !errors.Is(err, ErrUnsupported) {
		t.Errorf("SVG 错误 = %v, 期望 ErrUnsupported", err)
	}

	// 扩展名支持但内容损坏。
	broken := filepath.Join(dir, "broken.png")
	if err := os.WriteFile(broken, []byte("not a png"), 0o644); err != nil {
		t.Fatalf("写入测试文件失败: %v", err)
	}
	if err := gen.Generate("broken", broken, 256); !errors.Is(err, ErrUnsupported) {
		t.Errorf("损坏图片错误 = %v, 期望 ErrUnsupported", err)
	}

	// 源文件不存在。
	if err := gen.Generate("missing", filepath.Join(dir, "absent.png"), 256); err == nil {
		t.Error("源文件不存在时应返回错误")
	}
}

func TestGenerateAtomic(t *testing.T) {
	dir := t.TempDir()
	gen := New(filepath.Join(dir, "thumbs"))
	src := writeImage(t, dir, "a.png", 400, 200)

	if err := gen.Generate("a", src, 100); err != nil {
		t.Fatalf("生成缩略图失败: %v", err)
	}
	// 缓存目录中不应残留临时文件。
	entries, err := os.ReadDir(gen.Dir())
	if err != nil {
		t.Fatalf("读取缓存目录失败: %v", err)
	}
	for _, entry := range entries {
		if filepath.Ext(entry.Name()) == ".tmp" {
			t.Errorf("残留临时文件 %s", entry.Name())
		}
	}
}

func TestRemove(t *testing.T) {
	dir := t.TempDir()
	gen := New(filepath.Join(dir, "thumbs"))
	src := writeImage(t, dir, "a.png", 400, 200)

	for _, width := range []int{64, 128, 256} {
		if err := gen.Generate("target", src, width); err != nil {
			t.Fatalf("生成缩略图失败: %v", err)
		}
	}
	if err := gen.Generate("other", src, 128); err != nil {
		t.Fatalf("生成缩略图失败: %v", err)
	}

	if err := gen.Remove("target"); err != nil {
		t.Fatalf("删除缩略图失败: %v", err)
	}

	entries, err := os.ReadDir(gen.Dir())
	if err != nil {
		t.Fatalf("读取缓存目录失败: %v", err)
	}
	if len(entries) != 1 || entries[0].Name() != "other-128.jpg" {
		names := make([]string, len(entries))
		for i, e := range entries {
			names[i] = e.Name()
		}
		t.Errorf("剩余文件 = %v, 期望仅 other-128.jpg", names)
	}

	// 重复删除与目录不存在都不报错。
	if err := gen.Remove("target"); err != nil {
		t.Errorf("重复删除失败: %v", err)
	}
	if err := New(filepath.Join(dir, "absent")).Remove("x"); err != nil {
		t.Errorf("目录不存在时删除失败: %v", err)
	}
}

func TestPath(t *testing.T) {
	gen := New("/data/.thumbs")
	if got := gen.Path("abc", 256); got != filepath.Join("/data/.thumbs", "abc-256.jpg") {
		t.Errorf("Path = %q", got)
	}
	if got := gen.Dir(); got != "/data/.thumbs" {
		t.Errorf("Dir = %q", got)
	}
}
