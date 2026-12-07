package model

import (
	"path"
	"strings"
)

// Kind 是资源的预览类别，决定客户端使用哪种预览方式（决策 18）。
type Kind string

const (
	KindImage   Kind = "image"
	KindVideo   Kind = "video"
	KindAudio   Kind = "audio"
	KindText    Kind = "text"
	KindPDF     Kind = "pdf"
	KindArchive Kind = "archive"
	KindOther   Kind = "other"
)

// kindByExt 是扩展名到类别的归类表，键含前导点且全小写。
var kindByExt = map[string]Kind{
	// 图片
	".jpg": KindImage, ".jpeg": KindImage, ".png": KindImage, ".gif": KindImage,
	".webp": KindImage, ".bmp": KindImage, ".svg": KindImage, ".ico": KindImage,
	".tif": KindImage, ".tiff": KindImage, ".heic": KindImage, ".avif": KindImage,

	// 视频
	".mp4": KindVideo, ".mkv": KindVideo, ".avi": KindVideo, ".mov": KindVideo,
	".wmv": KindVideo, ".flv": KindVideo, ".webm": KindVideo, ".m4v": KindVideo,
	".mpg": KindVideo, ".mpeg": KindVideo, ".ts": KindVideo,

	// 音频（决策 23：预览为可提升项，第一期不做）
	".mp3": KindAudio, ".wav": KindAudio, ".flac": KindAudio, ".aac": KindAudio,
	".ogg": KindAudio, ".m4a": KindAudio, ".wma": KindAudio, ".opus": KindAudio,

	// 纯文本（决策 31：仅此类文件参与内容索引）
	// 注意：.ts 归为视频（MPEG-TS），TypeScript 源文件因此按 other 处理。
	".txt": KindText, ".md": KindText, ".markdown": KindText, ".json": KindText,
	".csv": KindText, ".log": KindText, ".yaml": KindText, ".yml": KindText,
	".xml": KindText, ".html": KindText, ".htm": KindText, ".css": KindText,
	".js": KindText, ".go": KindText, ".py": KindText,
	".java": KindText, ".c": KindText, ".cpp": KindText, ".h": KindText,
	".hpp": KindText, ".rs": KindText, ".sh": KindText, ".ini": KindText,
	".conf": KindText, ".toml": KindText, ".sql": KindText,

	// PDF
	".pdf": KindPDF,

	// 压缩包
	".zip": KindArchive, ".7z": KindArchive, ".rar": KindArchive, ".tar": KindArchive,
	".gz": KindArchive, ".tgz": KindArchive, ".bz2": KindArchive, ".xz": KindArchive,
}

// mimeByExt 是扩展名到 MIME 类型的映射。
// 不使用 mime.TypeByExtension，避免读取操作系统注册表导致跨平台结果不一致。
var mimeByExt = map[string]string{
	".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".png": "image/png",
	".gif": "image/gif", ".webp": "image/webp", ".bmp": "image/bmp",
	".svg": "image/svg+xml", ".ico": "image/vnd.microsoft.icon",
	".tif": "image/tiff", ".tiff": "image/tiff", ".heic": "image/heic",
	".avif": "image/avif",

	".mp4": "video/mp4", ".mkv": "video/x-matroska", ".avi": "video/x-msvideo",
	".mov": "video/quicktime", ".wmv": "video/x-ms-wmv", ".flv": "video/x-flv",
	".webm": "video/webm", ".m4v": "video/x-m4v", ".mpg": "video/mpeg",
	".mpeg": "video/mpeg", ".ts": "video/mp2t",

	".mp3": "audio/mpeg", ".wav": "audio/wav", ".flac": "audio/flac",
	".aac": "audio/aac", ".ogg": "audio/ogg", ".m4a": "audio/mp4",
	".wma": "audio/x-ms-wma", ".opus": "audio/opus",

	".txt": "text/plain; charset=utf-8", ".md": "text/markdown; charset=utf-8",
	".markdown": "text/markdown; charset=utf-8", ".json": "application/json",
	".csv": "text/csv; charset=utf-8", ".log": "text/plain; charset=utf-8",
	".yaml": "application/yaml", ".yml": "application/yaml",
	".xml": "application/xml", ".html": "text/html; charset=utf-8",
	".htm": "text/html; charset=utf-8", ".css": "text/css; charset=utf-8",
	".js": "text/javascript; charset=utf-8", ".go": "text/plain; charset=utf-8",
	".py":   "text/plain; charset=utf-8",
	".java": "text/plain; charset=utf-8", ".c": "text/plain; charset=utf-8",
	".cpp": "text/plain; charset=utf-8", ".h": "text/plain; charset=utf-8",
	".hpp": "text/plain; charset=utf-8", ".rs": "text/plain; charset=utf-8",
	".sh": "text/plain; charset=utf-8", ".ini": "text/plain; charset=utf-8",
	".conf": "text/plain; charset=utf-8", ".toml": "text/plain; charset=utf-8",
	".sql": "text/plain; charset=utf-8",

	".pdf": "application/pdf",

	".zip": "application/zip", ".7z": "application/x-7z-compressed",
	".rar": "application/vnd.rar", ".tar": "application/x-tar",
	".gz": "application/gzip", ".tgz": "application/gzip",
	".bz2": "application/x-bzip2", ".xz": "application/x-xz",
}

// DefaultMIME 是无法归类时使用的 MIME 类型。
const DefaultMIME = "application/octet-stream"

// extOf 取出名称的扩展名并转为小写。
func extOf(name string) string {
	return strings.ToLower(path.Ext(name))
}

// KindOf 按扩展名判定资源类别。扩展名大小写不敏感；
// 无扩展名或未归类时返回 KindOther。
func KindOf(name string) Kind {
	if k, ok := kindByExt[extOf(name)]; ok {
		return k
	}
	return KindOther
}

// MIMEOf 返回名称对应的 MIME 类型，未归类时返回 DefaultMIME。
func MIMEOf(name string) string {
	if m, ok := mimeByExt[extOf(name)]; ok {
		return m
	}
	return DefaultMIME
}

// IsText 判断是否为纯文本文件。内容索引只覆盖纯文本文件（决策 31）。
func IsText(name string) bool {
	return KindOf(name) == KindText
}

// ValidKind 判断字符串是否为合法类别值，用于校验搜索语法中的 :类型。
func ValidKind(s string) bool {
	switch Kind(s) {
	case KindImage, KindVideo, KindAudio, KindText, KindPDF, KindArchive, KindOther:
		return true
	}
	return false
}
