package api

import (
	"errors"
	"fmt"
	"log"
	"net/http"
	"os"
	"strings"

	"nutvault/internal/store"
)

// immutableCache 是文件内容与缩略图的缓存策略（契约「文件内容」一节）。
const immutableCache = "private, max-age=604800, immutable"

// handleResourceFile 输出资源文件内容，预览与下载共用（决策 26、27）。
//
// Range、ETag 条件请求与 416 由 http.ServeContent 处理，响应头在此提前设置。
func (s *Server) handleResourceFile(w http.ResponseWriter, r *http.Request) {
	res, err := s.store.GetByID(r.Context(), r.PathValue("id"))
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "资源不存在")
		return
	}
	if err != nil {
		log.Printf("读取资源失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	if res.IsDir() {
		writeError(w, http.StatusBadRequest, "目录没有文件内容")
		return
	}

	file, err := os.Open(s.absPath(res.Path))
	if errors.Is(err, os.ErrNotExist) {
		writeError(w, http.StatusNotFound, "资源文件不存在")
		return
	}
	if err != nil {
		log.Printf("打开资源文件失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	defer file.Close()

	info, err := file.Stat()
	if err != nil {
		log.Printf("读取文件信息失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	// 强 ETag 由资源 ID 与大小组成，内容不变则 ETag 不变。
	w.Header().Set("ETag", fmt.Sprintf(`"%s-%d"`, res.ID, info.Size()))
	w.Header().Set("Cache-Control", immutableCache)
	setUserContentSecurityHeaders(w)
	if r.URL.Query().Get("download") == "1" {
		w.Header().Set("Content-Disposition", contentDisposition(res.Name))
	}

	http.ServeContent(w, r, res.Name, info.ModTime(), file)
}

// contentDisposition 构造附件响应头，同时给出 ASCII 兜底名与 UTF-8 名（RFC 6266、RFC 5987）。
func contentDisposition(name string) string {
	return fmt.Sprintf(`attachment; filename="%s"; filename*=UTF-8''%s`,
		asciiFallback(name), encodeRFC5987(name))
}

// asciiFallback 把名称中的非 ASCII 字符与引号、反斜杠替换为下划线，作为兜底文件名。
func asciiFallback(name string) string {
	var b strings.Builder
	for _, r := range name {
		switch {
		case r < 0x20 || r > 0x7e:
			b.WriteByte('_')
		case r == '"' || r == '\\':
			b.WriteByte('_')
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

// encodeRFC5987 按 RFC 5987 的 attr-char 规则对文件名做百分号编码。
func encodeRFC5987(name string) string {
	var b strings.Builder
	for i := 0; i < len(name); i++ {
		c := name[i]
		if isAttrChar(c) {
			b.WriteByte(c)
			continue
		}
		fmt.Fprintf(&b, "%%%02X", c)
	}
	return b.String()
}

// isAttrChar 判断字节是否属于 RFC 5987 的 attr-char 集合。
func isAttrChar(c byte) bool {
	switch {
	case c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z', c >= '0' && c <= '9':
		return true
	}
	switch c {
	case '!', '#', '$', '&', '+', '-', '.', '^', '_', '`', '|', '~':
		return true
	}
	return false
}
