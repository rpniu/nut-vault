package api

import (
	"bytes"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"

	"nutvault/internal/thumb"
)

// writeTestImage 在资源路径上写入一张 PNG 测试图片。
func writeTestImage(t *testing.T, srv *Server, relPath string, w, h int) {
	t.Helper()

	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			img.Set(x, y, color.RGBA{R: uint8(x % 256), G: uint8(y % 256), B: 200, A: 255})
		}
	}

	abs := srv.absPath(relPath)
	if err := os.MkdirAll(filepath.Dir(abs), 0o755); err != nil {
		t.Fatalf("创建目录失败: %v", err)
	}
	file, err := os.Create(abs)
	if err != nil {
		t.Fatalf("创建图片失败: %v", err)
	}
	defer file.Close()
	if err := png.Encode(file, img); err != nil {
		t.Fatalf("编码图片失败: %v", err)
	}
}

// jpegSize 读取响应体的 JPEG 尺寸。
func jpegSize(t *testing.T, rec *httptest.ResponseRecorder) (int, int) {
	t.Helper()
	cfg, err := jpeg.DecodeConfig(bytes.NewReader(rec.Body.Bytes()))
	if err != nil {
		t.Fatalf("解码缩略图失败: %v", err)
	}
	return cfg.Width, cfg.Height
}

func TestResourceThumb(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	file := seedFile(t, srv, "/logo.png", "placeholder")
	writeTestImage(t, srv, "/logo.png", 800, 400)

	rec := getFile(t, srv, "/api/resources/"+file.ID+"/thumb", access, nil)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200, 响应: %s", rec.Code, rec.Body.String())
	}
	if got := rec.Header().Get("Content-Type"); got != "image/jpeg" {
		t.Errorf("Content-Type = %q, 期望 image/jpeg", got)
	}
	if got := rec.Header().Get("Cache-Control"); got != immutableCache {
		t.Errorf("Cache-Control = %q", got)
	}
	if rec.Header().Get("ETag") == "" {
		t.Error("响应缺少 ETag")
	}

	w, h := jpegSize(t, rec)
	if w != thumb.DefaultWidth || h != 128 {
		t.Errorf("默认缩略图尺寸 = %dx%d, 期望 256x128", w, h)
	}
}

// TestResourceVideoThumb 覆盖视频缓存输出；真实外部进程抽帧由 internal/thumb 的辅助进程测试覆盖。
func TestResourceVideoThumb(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	file := seedFile(t, srv, "/clip.mp4", "fake video")
	cachePath := srv.thumbs.Path(file.ID, thumb.DefaultWidth)
	if err := os.MkdirAll(filepath.Dir(cachePath), 0o750); err != nil {
		t.Fatalf("创建缩略图缓存目录失败: %v", err)
	}
	cache, err := os.Create(cachePath)
	if err != nil {
		t.Fatalf("创建视频缩略图缓存失败: %v", err)
	}
	img := image.NewRGBA(image.Rect(0, 0, thumb.DefaultWidth, 128))
	img.Set(0, 0, color.RGBA{R: 20, G: 40, B: 60, A: 255})
	if err := jpeg.Encode(cache, img, nil); err != nil {
		_ = cache.Close()
		t.Fatalf("编码视频缩略图缓存失败: %v", err)
	}
	if err := cache.Close(); err != nil {
		t.Fatalf("关闭视频缩略图缓存失败: %v", err)
	}

	rec := getFile(t, srv, "/api/resources/"+file.ID+"/thumb", access, nil)
	if rec.Code != http.StatusOK {
		t.Fatalf("视频缩略图状态码 = %d, 期望 200, 响应: %s", rec.Code, rec.Body.String())
	}
	if got := rec.Header().Get("Content-Type"); got != "image/jpeg" {
		t.Errorf("Content-Type = %q, 期望 image/jpeg", got)
	}
	w, h := jpegSize(t, rec)
	if w != thumb.DefaultWidth || h != 128 {
		t.Errorf("视频缩略图尺寸 = %dx%d, 期望 256x128", w, h)
	}
}

func TestResourceThumbWidthClamp(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	file := seedFile(t, srv, "/big.png", "placeholder")
	writeTestImage(t, srv, "/big.png", 2000, 1000)

	cases := map[string]int{
		"?w=1":    thumb.MinWidth,
		"?w=64":   64,
		"?w=500":  500,
		"?w=5000": thumb.MaxWidth,
		"":        thumb.DefaultWidth,
		"?w=0":    thumb.DefaultWidth,
		"?w=-100": thumb.DefaultWidth,
	}
	for query, wantWidth := range cases {
		rec := getFile(t, srv, "/api/resources/"+file.ID+"/thumb"+query, access, nil)
		if rec.Code != http.StatusOK {
			t.Errorf("%s 状态码 = %d", query, rec.Code)
			continue
		}
		w, _ := jpegSize(t, rec)
		if w != wantWidth {
			t.Errorf("%s 宽度 = %d, 期望 %d", query, w, wantWidth)
		}
	}

	// 非整数宽度返回 400。
	if rec := getFile(t, srv, "/api/resources/"+file.ID+"/thumb?w=abc", access, nil); rec.Code != http.StatusBadRequest {
		t.Errorf("非整数宽度状态码 = %d, 期望 400", rec.Code)
	}
}

// TestResourceThumbNoUpscale 覆盖只缩小不放大。
func TestResourceThumbNoUpscale(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	file := seedFile(t, srv, "/small.png", "placeholder")
	writeTestImage(t, srv, "/small.png", 100, 50)

	rec := getFile(t, srv, "/api/resources/"+file.ID+"/thumb?w=512", access, nil)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d", rec.Code)
	}
	w, h := jpegSize(t, rec)
	if w != 100 || h != 50 {
		t.Errorf("尺寸 = %dx%d, 期望保持 100x50", w, h)
	}
}

// TestResourceThumbCacheHit 覆盖缓存命中：源文件缺失时仍可返回缓存。
func TestResourceThumbCacheHit(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	file := seedFile(t, srv, "/logo.png", "placeholder")
	writeTestImage(t, srv, "/logo.png", 400, 200)

	first := getFile(t, srv, "/api/resources/"+file.ID+"/thumb", access, nil)
	if first.Code != http.StatusOK {
		t.Fatalf("首次状态码 = %d", first.Code)
	}
	if _, err := os.Stat(srv.thumbs.Path(file.ID, thumb.DefaultWidth)); err != nil {
		t.Fatalf("缓存文件未生成: %v", err)
	}

	// 删除源文件后仍可从缓存输出。
	if err := os.Remove(srv.absPath(file.Path)); err != nil {
		t.Fatalf("删除源文件失败: %v", err)
	}
	second := getFile(t, srv, "/api/resources/"+file.ID+"/thumb", access, nil)
	if second.Code != http.StatusOK {
		t.Errorf("缓存命中状态码 = %d, 期望 200", second.Code)
	}
}

func TestResourceThumbUnsupported(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	text := seedFile(t, srv, "/notes.txt", "x")
	svg := seedFile(t, srv, "/icon.svg", "<svg></svg>")
	pdf := seedFile(t, srv, "/doc.pdf", "x")
	dir := seedDir(t, srv, "/素材")

	for _, id := range []string{text.ID, svg.ID, pdf.ID, dir.ID} {
		rec := getFile(t, srv, "/api/resources/"+id+"/thumb", access, nil)
		if rec.Code != http.StatusNotFound {
			t.Errorf("资源 %s 状态码 = %d, 期望 404", id, rec.Code)
			continue
		}
		if got := decodeBody(t, rec)["error"]; got != "该资源不支持缩略图" {
			t.Errorf("资源 %s 错误文案 = %v", id, got)
		}
	}

	// 扩展名支持但内容损坏。
	broken := seedFile(t, srv, "/broken.png", "not a png")
	rec := getFile(t, srv, "/api/resources/"+broken.ID+"/thumb", access, nil)
	if rec.Code != http.StatusNotFound {
		t.Errorf("损坏图片状态码 = %d, 期望 404", rec.Code)
	}
	if got := decodeBody(t, rec)["error"]; got != "该资源不支持缩略图" {
		t.Errorf("错误文案 = %v", got)
	}

	// 资源不存在。
	if rec := getFile(t, srv, "/api/resources/deadbeef/thumb", access, nil); rec.Code != http.StatusNotFound {
		t.Errorf("资源不存在状态码 = %d, 期望 404", rec.Code)
	}
	// 未登录。
	if rec := getFile(t, srv, "/api/resources/"+text.ID+"/thumb", "", nil); rec.Code != http.StatusUnauthorized {
		t.Errorf("未登录状态码 = %d, 期望 401", rec.Code)
	}
}

// TestThumbRemovedOnDelete 覆盖软删除时清理缩略图缓存（决策 50）。
func TestThumbRemovedOnDelete(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	dir := seedDir(t, srv, "/素材")
	seedDir(t, srv, "/素材/活动")
	file := seedFile(t, srv, "/素材/活动/海报.png", "placeholder")
	writeTestImage(t, srv, "/素材/活动/海报.png", 400, 200)

	if rec := getFile(t, srv, "/api/resources/"+file.ID+"/thumb", admin, nil); rec.Code != http.StatusOK {
		t.Fatalf("生成缩略图状态码 = %d", rec.Code)
	}
	cachePath := srv.thumbs.Path(file.ID, thumb.DefaultWidth)
	if _, err := os.Stat(cachePath); err != nil {
		t.Fatalf("缓存文件未生成: %v", err)
	}

	if rec := request(t, srv, http.MethodDelete, "/api/resources/"+dir.ID, nil, admin); rec.Code != http.StatusNoContent {
		t.Fatalf("删除状态码 = %d", rec.Code)
	}
	if _, err := os.Stat(cachePath); !os.IsNotExist(err) {
		t.Errorf("删除后缩略图缓存仍存在, err = %v", err)
	}
}
