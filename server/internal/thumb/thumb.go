// Package thumb 按需生成缩略图并缓存到磁盘（决策 28）。
//
// 图片在进程内解码，视频通过 FFmpeg 抽取首帧，输出统一为 JPEG。
// PDF 与生成失败的媒体回退为类型图标。
package thumb

import (
	"context"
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
	"os/exec"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"golang.org/x/image/draw"
	"golang.org/x/image/webp"

	"nutvault/internal/model"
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

// videoTimeout 限制单次视频抽帧耗时，避免异常输入让外部进程长期占用资源。
const videoTimeout = 15 * time.Second

var (
	// ErrUnsupported 表示该资源不支持缩略图。
	ErrUnsupported = errors.New("该资源不支持缩略图")
	// ErrTooLarge 表示源图尺寸超出上限，不生成缩略图。
	ErrTooLarge = errors.New("图片尺寸超出上限")

	// commandContext 供测试替换为受控辅助进程，生产环境始终使用 exec.CommandContext。
	commandContext = exec.CommandContext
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
	dir        string
	ffmpegPath string
}

// New 创建缩略图生成器，dir 为缓存目录。
// ffmpegPath 省略或为空时从 PATH 查找 ffmpeg。
func New(dir string, ffmpegPath ...string) *Generator {
	executable := "ffmpeg"
	if len(ffmpegPath) > 0 && ffmpegPath[0] != "" {
		executable = ffmpegPath[0]
	}
	return &Generator{dir: dir, ffmpegPath: executable}
}

// Dir 返回缓存目录。
func (g *Generator) Dir() string {
	return g.dir
}

// Supported 判断文件名是否支持缩略图，扩展名大小写不敏感。
// 视频格式与 model.KindOf 共用同一份归类表，避免列表类别和缩略图能力不一致。
func Supported(name string) bool {
	return supportedExt[strings.ToLower(path.Ext(name))] || model.KindOf(name) == model.KindVideo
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
// 标记用于负缓存：坏图、超大图或无法抽帧的视频会被反复请求，命中后接口直接返回 404。
// 标记随 removeThumbs 一并清理；FFmpeg 不可用或超时不写标记，避免环境修复后仍被缓存拦截。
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

// Generate 生成缩略图并写入缓存，使用后台上下文。
func (g *Generator) Generate(id, srcPath string, width int) error {
	return g.GenerateContext(context.Background(), id, srcPath, width)
}

// GenerateContext 按资源类型选择图片解码或视频抽帧；请求取消会终止在途的 FFmpeg。
func (g *Generator) GenerateContext(ctx context.Context, id, srcPath string, width int) error {
	if model.KindOf(srcPath) == model.KindVideo {
		return g.generateVideo(ctx, id, srcPath, width)
	}
	return g.generateImage(id, srcPath, width)
}

// generateImage 在进程内解码图片。目标宽度不大于原图宽度时按原尺寸输出，只缩小不放大。
// 解码前先用头部信息预检尺寸，超限直接返回 ErrTooLarge 并写入不支持标记。
// 图片与视频都先写随机后缀的临时文件再改名，并发请求不会读到半截缓存。
func (g *Generator) generateImage(id, srcPath string, width int) error {
	if !supportedExt[strings.ToLower(path.Ext(srcPath))] {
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

// generateVideo 用 FFmpeg 抽取首个视频流的首帧，按指定宽度等比缩小且不放大。
// 进程退出表示输入无法抽帧，可以负缓存；启动失败与超时属于环境问题，必须允许后续重试。
func (g *Generator) generateVideo(ctx context.Context, id, srcPath string, width int) error {
	if _, err := os.Stat(srcPath); err != nil {
		return fmt.Errorf("打开源视频失败: %w", err)
	}
	if err := os.MkdirAll(g.dir, 0o750); err != nil {
		return fmt.Errorf("创建缓存目录失败: %w", err)
	}

	finalPath := g.Path(id, width)
	tmpPath := finalPath + "." + randomSuffix() + ".tmp"
	defer func() { _ = os.Remove(tmpPath) }()

	ctx, cancel := context.WithTimeout(ctx, videoTimeout)
	defer cancel()
	args := []string{
		"-hide_banner",
		"-loglevel", "error",
		"-nostdin",
		"-y",
		"-i", srcPath,
		"-map", "0:v:0",
		"-frames:v", "1",
		"-vf", fmt.Sprintf("scale=w='min(iw,%d)':h=-2", width),
		"-c:v", "mjpeg",
		"-q:v", "2",
		"-f", "image2",
		tmpPath,
	}
	_, err := commandContext(ctx, g.ffmpegPath, args...).Output()
	if err != nil {
		if ctxErr := ctx.Err(); ctxErr != nil {
			return fmt.Errorf("视频抽帧已取消: %w", ctxErr)
		}
		var exitErr *exec.ExitError
		if errors.As(err, &exitErr) {
			g.markUnsupported(id, width)
			detail := strings.TrimSpace(string(exitErr.Stderr))
			if detail == "" {
				return fmt.Errorf("%w: FFmpeg 未能抽取视频首帧", ErrUnsupported)
			}
			return fmt.Errorf("%w: FFmpeg 未能抽取视频首帧: %s", ErrUnsupported, detail)
		}
		return fmt.Errorf("启动 FFmpeg 失败: %w", err)
	}

	info, err := os.Stat(tmpPath)
	if err != nil {
		return fmt.Errorf("读取视频缩略图失败: %w", err)
	}
	if !info.Mode().IsRegular() || info.Size() == 0 {
		return fmt.Errorf("FFmpeg 未生成有效视频缩略图")
	}
	// 外部进程按自身 umask 建文件，落缓存前统一收紧到与图片缩略图相同的权限。
	if err := os.Chmod(tmpPath, 0o640); err != nil {
		return fmt.Errorf("设置视频缩略图权限失败: %w", err)
	}
	if err := os.Rename(tmpPath, finalPath); err != nil {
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
