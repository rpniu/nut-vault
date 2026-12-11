// Package thumb 按需生成缩略图并缓存到磁盘（决策 28）。
//
// 缩略图在进程内生成，只依赖标准库与 golang.org/x/image，输出统一为 JPEG。
// 视频与 PDF 无法生成缩略图，列表回退为类型图标。
package thumb

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"image"
	"image/gif"
	"image/jpeg"
	"image/png"
	"io"
	"os"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"golang.org/x/image/draw"
	"golang.org/x/image/webp"
)

// 宽度约束（契约「缩略图」一节）。
const (
	MinWidth     = 32
	MaxWidth     = 1024
	DefaultWidth = 256
)

// 源图约束：解码缓冲区按像素分配，必须在整图解码前用头部信息预检，
// 否则几十 KB 的超大图会一次性申请数 GB 内存。
const (
	// maxSourceDimension 是源图单边像素上限。
	maxSourceDimension = 8192
	// maxSourcePixels 是源图总像素上限（64 MP）。
	maxSourcePixels = 64 << 20
	// maxSourceBytes 是读取源图的字节上限，超出即视为异常文件。
	maxSourceBytes = 256 << 20
)

// jpegQuality 是输出 JPEG 的质量。
const jpegQuality = 85

var (
	// ErrUnsupported 表示该资源不支持缩略图。
	ErrUnsupported = errors.New("该资源不支持缩略图")
	// ErrTooLarge 表示源图尺寸超出上限，不生成缩略图。
	ErrTooLarge = errors.New("图片尺寸超出上限")
)

// supportedExt 是支持缩略图的扩展名，SVG 需要渲染引擎故不在其中。
var supportedExt = map[string]bool{
	".jpg":  true,
	".jpeg": true,
	".png":  true,
	".gif":  true,
	".webp": true,
}

// Generator 负责生成与缓存缩略图。
type Generator struct {
	dir string
}

// New 创建缩略图生成器，dir 为缓存目录。
func New(dir string) *Generator {
	return &Generator{dir: dir}
}

// Dir 返回缓存目录。
func (g *Generator) Dir() string {
	return g.dir
}

// Supported 判断文件名是否支持缩略图，扩展名大小写不敏感。
func Supported(name string) bool {
	return supportedExt[strings.ToLower(path.Ext(name))]
}

// ClampWidth 把请求宽度收敛到 MinWidth~MaxWidth；非正数返回 DefaultWidth。
func ClampWidth(w int) int {
	switch {
	case w <= 0:
		return DefaultWidth
	case w < MinWidth:
		return MinWidth
	case w > MaxWidth:
		return MaxWidth
	default:
		return w
	}
}

// Path 返回指定宽度的缓存文件路径。
func (g *Generator) Path(id string, width int) string {
	return filepath.Join(g.dir, id+"-"+strconv.Itoa(width)+".jpg")
}

// UnsupportedPath 返回指定宽度的不支持标记路径。
//
// 标记用于负缓存：解码失败或尺寸超限的源图会被反复请求，每次都重新整图解码，
// 标记命中后接口直接返回 404。标记随 removeThumbs 一并清理。
func (g *Generator) UnsupportedPath(id string, width int) string {
	return g.Path(id, width) + ".unsupported"
}

// markUnsupported 写入不支持标记，失败时静默忽略（只是失去负缓存）。
func (g *Generator) markUnsupported(id string, width int) {
	if err := os.MkdirAll(g.dir, 0o750); err != nil {
		return
	}
	_ = os.WriteFile(g.UnsupportedPath(id, width), nil, 0o640)
}

// Generate 生成缩略图并写入缓存。
//
// 目标宽度不大于原图宽度时按原尺寸输出，只缩小不放大。解码前先用头部信息预检尺寸，
// 超限直接返回 ErrTooLarge 并写入不支持标记。写入先落临时文件再改名，并发请求不会
// 读到半截文件；临时文件名带随机后缀，两个并发请求也不会互相截断。
func (g *Generator) Generate(id, srcPath string, width int) error {
	if !Supported(srcPath) {
		return ErrUnsupported
	}

	src, err := os.Open(srcPath)
	if err != nil {
		return fmt.Errorf("打开源图失败: %w", err)
	}
	defer src.Close()

	ext := strings.ToLower(path.Ext(srcPath))

	cfg, err := decodeConfig(ext, io.LimitReader(src, maxSourceBytes))
	if err != nil {
		g.markUnsupported(id, width)
		return fmt.Errorf("%w: %v", ErrUnsupported, err)
	}
	if err := checkDimensions(cfg.Width, cfg.Height); err != nil {
		g.markUnsupported(id, width)
		return err
	}
	if _, err := src.Seek(0, io.SeekStart); err != nil {
		return fmt.Errorf("重置源图读取位置失败: %w", err)
	}

	img, err := decode(ext, io.LimitReader(src, maxSourceBytes))
	if err != nil {
		g.markUnsupported(id, width)
		return fmt.Errorf("%w: %v", ErrUnsupported, err)
	}

	bounds := img.Bounds()
	srcW, srcH := bounds.Dx(), bounds.Dy()

	targetW := width
	if srcW <= width {
		targetW = srcW
	}
	targetH := srcH * targetW / srcW
	if targetH < 1 {
		targetH = 1
	}

	dst := image.NewRGBA(image.Rect(0, 0, targetW, targetH))
	draw.CatmullRom.Scale(dst, dst.Bounds(), img, bounds, draw.Over, nil)

	if err := os.MkdirAll(g.dir, 0o750); err != nil {
		return fmt.Errorf("创建缓存目录失败: %w", err)
	}

	finalPath := g.Path(id, width)
	tmpPath := finalPath + "." + randomSuffix() + ".tmp"
	// 缓存文件收紧到 0640：缩略图由源文件派生，不应被同主机其他用户读取。
	out, err := os.OpenFile(tmpPath, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o640)
	if err != nil {
		return fmt.Errorf("创建缓存文件失败: %w", err)
	}
	if err := jpeg.Encode(out, dst, &jpeg.Options{Quality: jpegQuality}); err != nil {
		out.Close()
		os.Remove(tmpPath)
		return fmt.Errorf("编码缩略图失败: %w", err)
	}
	if err := out.Close(); err != nil {
		os.Remove(tmpPath)
		return fmt.Errorf("关闭缓存文件失败: %w", err)
	}
	if err := os.Rename(tmpPath, finalPath); err != nil {
		os.Remove(tmpPath)
		return fmt.Errorf("保存缩略图失败: %w", err)
	}
	return nil
}

// Remove 删除该资源的全部缓存缩略图，随资源生命周期同步清理（决策 50）。
func (g *Generator) Remove(id string) error {
	entries, err := os.ReadDir(g.dir)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil
		}
		return fmt.Errorf("读取缓存目录失败: %w", err)
	}

	prefix := id + "-"
	for _, entry := range entries {
		name := entry.Name()
		if !strings.HasPrefix(name, prefix) {
			continue
		}
		if !strings.HasSuffix(name, ".jpg") && !strings.HasSuffix(name, ".unsupported") {
			continue
		}
		if err := os.Remove(filepath.Join(g.dir, name)); err != nil && !errors.Is(err, os.ErrNotExist) {
			return fmt.Errorf("删除缩略图失败: %w", err)
		}
	}
	return nil
}

// decode 按扩展名选择解码器。
func decode(ext string, r io.Reader) (image.Image, error) {
	switch ext {
	case ".jpg", ".jpeg":
		return jpeg.Decode(r)
	case ".png":
		return png.Decode(r)
	case ".gif":
		return gif.Decode(r)
	case ".webp":
		return webp.Decode(r)
	}
	return nil, ErrUnsupported
}

// decodeConfig 按扩展名只读取图片头信息，不解码像素数据。
func decodeConfig(ext string, r io.Reader) (image.Config, error) {
	switch ext {
	case ".jpg", ".jpeg":
		return jpeg.DecodeConfig(r)
	case ".png":
		return png.DecodeConfig(r)
	case ".gif":
		return gif.DecodeConfig(r)
	case ".webp":
		return webp.DecodeConfig(r)
	}
	return image.Config{}, ErrUnsupported
}

// checkDimensions 校验源图尺寸是否在上限内。
func checkDimensions(w, h int) error {
	if w <= 0 || h <= 0 {
		return fmt.Errorf("%w: 图片尺寸为空", ErrUnsupported)
	}
	if w > maxSourceDimension || h > maxSourceDimension {
		return fmt.Errorf("%w: %dx%d 超出单边上限 %d", ErrTooLarge, w, h, maxSourceDimension)
	}
	if w*h > maxSourcePixels {
		return fmt.Errorf("%w: %dx%d 超出总像素上限 %d", ErrTooLarge, w, h, maxSourcePixels)
	}
	return nil
}

// randomSuffix 生成临时文件名用的随机后缀，避免并发生成同一缩略图时互相截断。
func randomSuffix() string {
	var buf [8]byte
	if _, err := rand.Read(buf[:]); err != nil {
		// 随机源不可用时退回时间戳，仍能避免两个请求写同一个临时文件。
		return strconv.FormatInt(time.Now().UnixNano(), 16)
	}
	return hex.EncodeToString(buf[:])
}
