// Package thumb 按需生成缩略图并缓存到磁盘（决策 28）。
//
// 缩略图在进程内生成，只依赖标准库与 golang.org/x/image，输出统一为 JPEG。
// 视频与 PDF 无法生成缩略图，列表回退为类型图标。
package thumb

import (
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

	"golang.org/x/image/draw"
	"golang.org/x/image/webp"
)

// 宽度约束（契约「缩略图」一节）。
const (
	MinWidth     = 32
	MaxWidth     = 1024
	DefaultWidth = 256
)

// jpegQuality 是输出 JPEG 的质量。
const jpegQuality = 85

// ErrUnsupported 表示该资源不支持缩略图。
var ErrUnsupported = errors.New("该资源不支持缩略图")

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

// Generate 生成缩略图并写入缓存。
//
// 目标宽度不大于原图宽度时按原尺寸输出，只缩小不放大。写入先落临时文件再改名，
// 并发请求不会读到半截文件。
func (g *Generator) Generate(id, srcPath string, width int) error {
	if !Supported(srcPath) {
		return ErrUnsupported
	}

	src, err := os.Open(srcPath)
	if err != nil {
		return fmt.Errorf("打开源图失败: %w", err)
	}
	defer src.Close()

	img, err := decode(strings.ToLower(path.Ext(srcPath)), src)
	if err != nil {
		return fmt.Errorf("%w: %v", ErrUnsupported, err)
	}

	bounds := img.Bounds()
	srcW, srcH := bounds.Dx(), bounds.Dy()
	if srcW <= 0 || srcH <= 0 {
		return fmt.Errorf("%w: 图片尺寸为空", ErrUnsupported)
	}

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

	if err := os.MkdirAll(g.dir, 0o755); err != nil {
		return fmt.Errorf("创建缓存目录失败: %w", err)
	}

	finalPath := g.Path(id, width)
	tmpPath := finalPath + ".tmp"
	out, err := os.Create(tmpPath)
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
		if !strings.HasPrefix(name, prefix) || !strings.HasSuffix(name, ".jpg") {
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
