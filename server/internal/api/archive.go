package api

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"strconv"
	"strings"

	"nutvault/internal/archive"
	"nutvault/internal/model"
	"nutvault/internal/store"
)

// archiveEntrySem 限制同时解压的条目数。
//
// 解压是 CPU 密集操作，并发读取同一个大条目会把 CPU 打满；排队优于直接拒绝，
// 因此取信号量时不带超时。
var archiveEntrySem = make(chan struct{}, 4)

// archivePassword 读取压缩包密码：优先请求头，其次查询参数。
//
// 密码走查询串会进访问日志与浏览器历史，请求头避免这一点；查询参数保留是为了不破坏
// 既有客户端与已分享的链接。
func archivePassword(r *http.Request) string {
	if p := r.Header.Get("X-Archive-Password"); p != "" {
		return p
	}
	return r.URL.Query().Get("password")
}

type archiveEntryDTO struct {
	Name       string `json:"name"`
	Size       int64  `json:"size"`
	IsDir      bool   `json:"is_dir"`
	ModifiedAt string `json:"modified_at,omitempty"`
}

type archiveListResponse struct {
	Format           string            `json:"format"`
	Encrypted        bool              `json:"encrypted"`
	Entries          []archiveEntryDTO `json:"entries"`
	TotalEntries     int               `json:"total_entries"`
	UncompressedSize int64             `json:"uncompressed_size"`
}

// handleArchiveList 列出压缩包内的目录树（决策 19、22）。
func (s *Server) handleArchiveList(w http.ResponseWriter, r *http.Request) {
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
	if archive.FormatOf(res.Name) == "" {
		writeError(w, http.StatusBadRequest, "该资源不是压缩包")
		return
	}

	arch, err := archive.Open(s.absPath(res.Path), archivePassword(r))
	if err != nil {
		writeArchiveError(w, err)
		return
	}
	defer arch.Close()

	// 识别出的加密状态回写记录，列表接口可直接下发 encrypted 字段。
	if res.Encrypted != arch.Encrypted() {
		if err := s.store.SetEncrypted(r.Context(), res.ID, arch.Encrypted()); err != nil {
			log.Printf("回写加密标记失败: %v", err)
		}
	}

	entries := arch.Entries()
	dtos := make([]archiveEntryDTO, len(entries))
	var uncompressed int64
	for i, e := range entries {
		uncompressed += e.Size
		dtos[i] = archiveEntryDTO{Name: e.Name, Size: e.Size, IsDir: e.IsDir}
		if !e.IsDir && !e.ModifiedAt.IsZero() {
			dtos[i].ModifiedAt = model.FormatTime(e.ModifiedAt)
		}
	}

	writeJSON(w, http.StatusOK, archiveListResponse{
		Format:           arch.Format(),
		Encrypted:        arch.Encrypted(),
		Entries:          dtos,
		TotalEntries:     len(dtos),
		UncompressedSize: uncompressed,
	})
}

// handleArchiveEntry 流式读取压缩包内的某个文件，不落盘（决策 19）。
func (s *Server) handleArchiveEntry(w http.ResponseWriter, r *http.Request) {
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
	if archive.FormatOf(res.Name) == "" {
		writeError(w, http.StatusBadRequest, "该资源不是压缩包")
		return
	}

	query := r.URL.Query()
	entryPath := strings.TrimPrefix(query.Get("path"), "/")
	if entryPath == "" {
		writeError(w, http.StatusBadRequest, "缺少 path 参数")
		return
	}

	arch, err := archive.Open(s.absPath(res.Path), archivePassword(r))
	if err != nil {
		writeArchiveError(w, err)
		return
	}
	defer arch.Close()

	var entry archive.Entry
	found := false
	for _, e := range arch.Entries() {
		if e.Name == entryPath {
			entry = e
			found = true
			break
		}
	}
	if !found || entry.IsDir {
		writeError(w, http.StatusNotFound, "压缩包内无此路径")
		return
	}

	// ETag 由资源、条目路径与大小决定，压缩包内容不变则 ETag 不变。
	sum := sha256.Sum256([]byte(entry.Name + ":" + fmt.Sprint(entry.Size)))
	etag := fmt.Sprintf(`"%s-%s"`, res.ID, hex.EncodeToString(sum[:8]))

	// 解压是 CPU 密集操作：限制同时读取的条目数，超出的请求排队。
	archiveEntrySem <- struct{}{}
	defer func() { <-archiveEntrySem }()

	serveEntryContent(w, r, etag, model.MIMEOf(entry.Name), entry.Size, func() (io.ReadCloser, error) {
		return arch.Open(entry.Name)
	})
}

// serveEntryContent 输出压缩包内条目的内容，支持单段 Range 与条件请求。
//
// 压缩包条目只能顺序读取，因此不使用 http.ServeContent（它会先定位到末尾再回到
// 开头，导致解压两遍）。这里按需丢弃前置数据，只顺序读一遍。
func serveEntryContent(w http.ResponseWriter, r *http.Request, etag, contentType string, size int64, open func() (io.ReadCloser, error)) {
	setUserContentSecurityHeaders(w)

	if matchesETag(r.Header.Get("If-None-Match"), etag) {
		w.WriteHeader(http.StatusNotModified)
		return
	}

	w.Header().Set("ETag", etag)
	w.Header().Set("Cache-Control", immutableCache)
	w.Header().Set("Accept-Ranges", "bytes")
	w.Header().Set("Content-Type", contentType)

	start, end, partial, satisfiable := parseRange(r.Header.Get("Range"), size)
	if !satisfiable {
		w.Header().Set("Content-Range", fmt.Sprintf("bytes */%d", size))
		writeError(w, http.StatusRequestedRangeNotSatisfiable, "请求的区间超出文件范围")
		return
	}

	rc, err := open()
	if err != nil {
		writeArchiveError(w, err)
		return
	}
	defer rc.Close()

	if start > 0 {
		if _, err := io.CopyN(io.Discard, rc, start); err != nil {
			writeArchiveError(w, err)
			return
		}
	}

	// 先读一个字节：加密条目的密码错误、压缩包损坏都要在响应头发出前暴露，
	// 否则客户端只会看到 200 加一个空响应体。
	probe := make([]byte, 1)
	probeN, probeErr := rc.Read(probe)
	if probeErr != nil && !errors.Is(probeErr, io.EOF) {
		writeArchiveError(w, probeErr)
		return
	}

	length := end - start + 1
	w.Header().Set("Content-Length", strconv.FormatInt(length, 10))
	if partial {
		w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, size))
		w.WriteHeader(http.StatusPartialContent)
	} else {
		w.WriteHeader(http.StatusOK)
	}

	if probeN > 0 {
		if _, err := w.Write(probe[:probeN]); err != nil {
			log.Printf("输出压缩包条目失败: %v", err)
			return
		}
	}
	remaining := length - int64(probeN)
	if remaining > 0 {
		if _, err := io.CopyN(w, rc, remaining); err != nil {
			// 响应头已发出，此处只能记录日志。
			log.Printf("输出压缩包条目失败: %v", err)
		}
	}
}

// parseRange 解析单段 Range 请求头。
//
// 返回起始与结束偏移、是否为分段响应，以及区间是否可满足。多段 Range 不支持，
// 按整段内容响应。Range 为空时返回整段内容。
func parseRange(header string, size int64) (start, end int64, partial, satisfiable bool) {
	if header == "" || size <= 0 {
		return 0, size - 1, false, true
	}

	const prefix = "bytes="
	if !strings.HasPrefix(header, prefix) {
		return 0, size - 1, false, true
	}
	spec := strings.TrimSpace(strings.TrimPrefix(header, prefix))
	if strings.Contains(spec, ",") {
		return 0, size - 1, false, true
	}

	first, last, hasLast := strings.Cut(spec, "-")
	first, last = strings.TrimSpace(first), strings.TrimSpace(last)

	switch {
	case first == "" && last == "":
		return 0, size - 1, false, true

	case first == "":
		// 后缀区间：最后 n 个字节。
		n, err := strconv.ParseInt(last, 10, 64)
		if err != nil || n <= 0 {
			return 0, 0, false, false
		}
		if n > size {
			n = size
		}
		return size - n, size - 1, true, true

	default:
		start, err := strconv.ParseInt(first, 10, 64)
		if err != nil || start < 0 || start >= size {
			return 0, 0, false, false
		}
		end := size - 1
		if hasLast && last != "" {
			end, err = strconv.ParseInt(last, 10, 64)
			if err != nil || end < start {
				return 0, 0, false, false
			}
			if end > size-1 {
				end = size - 1
			}
		}
		return start, end, true, true
	}
}

// matchesETag 判断 If-None-Match 是否命中当前 ETag，支持 * 与逗号分隔的列表。
func matchesETag(header, etag string) bool {
	if header == "" || etag == "" {
		return false
	}
	for _, candidate := range strings.Split(header, ",") {
		candidate = strings.TrimSpace(candidate)
		if candidate == "*" || candidate == etag || strings.TrimPrefix(candidate, "W/") == etag {
			return true
		}
	}
	return false
}

// writeArchiveError 把压缩包错误映射为契约规定的状态码与文案。
func writeArchiveError(w http.ResponseWriter, err error) {
	switch {
	case errors.Is(err, archive.ErrPasswordRequired):
		writeError(w, http.StatusBadRequest, "需要密码")
	case errors.Is(err, archive.ErrWrongPassword):
		writeError(w, http.StatusForbidden, "密码错误")
	case errors.Is(err, archive.ErrEntryNotFound):
		writeError(w, http.StatusNotFound, "压缩包内无此路径")
	case errors.Is(err, archive.ErrUnsupportedFormat):
		writeError(w, http.StatusBadRequest, "不支持的压缩包格式")
	case errors.Is(err, archive.ErrCorrupt):
		writeError(w, http.StatusBadRequest, "压缩包已损坏")
	case errors.Is(err, archive.ErrTooLarge):
		writeError(w, http.StatusRequestEntityTooLarge, "压缩包体量超出上限")
	case errors.Is(err, os.ErrNotExist):
		writeError(w, http.StatusNotFound, "资源文件不存在")
	default:
		log.Printf("压缩包操作失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
	}
}
