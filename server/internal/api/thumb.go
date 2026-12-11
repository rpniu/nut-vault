package api

import (
	"errors"
	"fmt"
	"log"
	"net/http"
	"os"
	"strconv"

	"nutvault/internal/model"
	"nutvault/internal/store"
	"nutvault/internal/thumb"
)

// handleResourceThumb 按需生成并输出缩略图（决策 28）。
//
// 宽度收敛到 32~1024，只缩小不放大；缓存命中时直接输出，不再解码源图。
func (s *Server) handleResourceThumb(w http.ResponseWriter, r *http.Request) {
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
	if !thumb.Supported(res.Name) {
		writeError(w, http.StatusNotFound, "该资源不支持缩略图")
		return
	}

	width := thumb.DefaultWidth
	if raw := r.URL.Query().Get("w"); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil {
			writeError(w, http.StatusBadRequest, "w 必须为整数")
			return
		}
		width = thumb.ClampWidth(n)
	}

	cachePath := s.thumbs.Path(res.ID, width)
	if _, err := os.Stat(cachePath); err != nil {
		// 不支持标记命中时直接返回，不再重复解码同一张坏图或抽取同一个坏视频。
		if _, err := os.Stat(s.thumbs.UnsupportedPath(res.ID, width)); err == nil {
			writeError(w, http.StatusNotFound, "该资源不支持缩略图")
			return
		}
		if err := s.thumbs.GenerateContext(r.Context(), res.ID, s.absPath(res.Path), width); err != nil {
			switch {
			case errors.Is(err, thumb.ErrUnsupported), errors.Is(err, thumb.ErrTooLarge):
				// 尺寸超限、解码或抽帧失败都按不支持处理，客户端回退为类型图标。
				writeError(w, http.StatusNotFound, "该资源不支持缩略图")
			case errors.Is(err, os.ErrNotExist):
				writeError(w, http.StatusNotFound, "资源文件不存在")
			default:
				log.Printf("生成缩略图失败: %v", err)
				writeError(w, http.StatusInternalServerError, msgInternal)
			}
			return
		}
	}

	file, err := os.Open(cachePath)
	if err != nil {
		log.Printf("打开缩略图缓存失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	defer file.Close()

	info, err := file.Stat()
	if err != nil {
		log.Printf("读取缩略图信息失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	w.Header().Set("Content-Type", "image/jpeg")
	w.Header().Set("Cache-Control", immutableCache)
	setUserContentSecurityHeaders(w)
	// 缩略图内容由资源与宽度决定，资源更新后 ETag 随之变化。
	w.Header().Set("ETag", fmt.Sprintf(`"%s-%d-%d"`, res.ID, width, info.Size()))

	http.ServeContent(w, r, "thumb.jpg", info.ModTime(), file)
}

// removeThumbs 删除资源及其子孙的缩略图缓存，失败时仅记录日志（决策 50）。
func (s *Server) removeThumbs(resources ...*model.Resource) {
	for _, res := range resources {
		if err := s.thumbs.Remove(res.ID); err != nil {
			log.Printf("清理缩略图失败 %s: %v", res.ID, err)
		}
	}
}
