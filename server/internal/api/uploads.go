package api

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"

	"nutvault/internal/config"
	"nutvault/internal/model"
	"nutvault/internal/store"
)

// 上传相关常量。
const (
	// uploadIDPrefix 是上传会话 ID 的前缀。
	uploadIDPrefix = "u-"
	// uploadTTL 是会话有效期，超时后由清理任务回收（决策 73）。
	uploadTTL = 24 * time.Hour
	// maxIndexedContentBytes 是写入内容索引的文本上限，避免大文件撑爆索引。
	maxIndexedContentBytes = 1 << 20
	// maxRenameAttempts 是自动改名时尝试的最大序号。
	maxRenameAttempts = 1000
)

// 同名冲突处理方式（决策 11）。
const (
	conflictReject = "reject"
	conflictRename = "rename"
)

// 完成上传后的状态。
const (
	statusActive  = "active"
	statusPending = "pending"
)

// hashPattern 校验客户端提交的内容哈希格式。
var hashPattern = regexp.MustCompile(`^sha256:[0-9a-f]{64}$`)

type createUploadRequest struct {
	Filename   string `json:"filename"`
	Size       int64  `json:"size"`
	Path       string `json:"path"`
	OnConflict string `json:"on_conflict"`
	Hash       string `json:"hash"`
}

type createUploadResponse struct {
	UploadID       string `json:"upload_id"`
	ChunkSize      int64  `json:"chunk_size"`
	TotalChunks    int    `json:"total_chunks"`
	UploadedChunks []int  `json:"uploaded_chunks"`
	ExpiresAt      string `json:"expires_at"`
}

type uploadStatusResponse struct {
	UploadID       string `json:"upload_id"`
	UploadedChunks []int  `json:"uploaded_chunks"`
	TotalChunks    int    `json:"total_chunks"`
	ExpiresAt      string `json:"expires_at"`
}

type chunkResponse struct {
	Index    int   `json:"index"`
	Received int64 `json:"received"`
}

// resourceRef 是上传完成响应中的资源摘要。
type resourceRef struct {
	ID   string `json:"id"`
	Path string `json:"path"`
}

type completeUploadResponse struct {
	Resource resourceRef `json:"resource"`
	Status   string      `json:"status"`
}

// duplicateResponse 是内容重复时的响应体（决策 9）。
type duplicateResponse struct {
	Error    string      `json:"error"`
	Existing resourceRef `json:"existing"`
}

// handleCreateUpload 创建分片上传会话。
func (s *Server) handleCreateUpload(w http.ResponseWriter, r *http.Request) {
	id, ok := identityFrom(r.Context())
	if !ok {
		writeError(w, http.StatusUnauthorized, msgUnauthorized)
		return
	}

	var req createUploadRequest
	if err := decodeJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "请求体格式错误")
		return
	}

	filename, err := sanitizeFilename(req.Filename)
	if err != nil {
		writeError(w, http.StatusBadRequest, "文件名不合法："+err.Error())
		return
	}
	if req.Size <= 0 {
		writeError(w, http.StatusBadRequest, "文件大小必须大于 0")
		return
	}
	if req.Size > s.cfg.MaxUploadBytes {
		writeError(w, http.StatusRequestEntityTooLarge,
			"上传体积超过上限 "+formatBytes(s.cfg.MaxUploadBytes))
		return
	}

	targetPath, err := model.CleanPath(req.Path)
	if err != nil {
		writeError(w, http.StatusBadRequest, "目标目录不合法："+err.Error())
		return
	}
	if err := s.requireDirectory(r.Context(), targetPath); err != nil {
		writeAPIError(w, err)
		return
	}

	onConflict := req.OnConflict
	if onConflict == "" {
		onConflict = conflictReject
	}
	if onConflict != conflictReject && onConflict != conflictRename {
		writeError(w, http.StatusBadRequest, "on_conflict 只能为 reject 或 rename")
		return
	}

	if req.Hash != "" && !hashPattern.MatchString(req.Hash) {
		writeError(w, http.StatusBadRequest, "hash 格式应为 sha256:<64 位十六进制>")
		return
	}
	if req.Hash != "" {
		existing, err := s.store.FindByHash(r.Context(), req.Hash)
		switch {
		case err == nil:
			writeJSON(w, http.StatusConflict, duplicateResponse{
				Error:    "该内容已存在",
				Existing: resourceRef{ID: existing.ID, Path: existing.Path},
			})
			return
		case errors.Is(err, store.ErrNotFound):
		default:
			log.Printf("重复检测失败: %v", err)
			writeError(w, http.StatusInternalServerError, msgInternal)
			return
		}
	}

	if err := s.checkDiskSpace(targetPath, req.Size); err != nil {
		writeAPIError(w, err)
		return
	}

	uploadID := uploadIDPrefix + randomHex(12)
	if err := os.MkdirAll(s.uploadDir(uploadID), 0o755); err != nil {
		log.Printf("创建上传目录失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	now := s.now()
	sess := &store.UploadSession{
		UploadID:    uploadID,
		Filename:    filename,
		TargetPath:  targetPath,
		Size:        req.Size,
		TotalChunks: totalChunks(req.Size),
		OnConflict:  onConflict,
		Hash:        req.Hash,
		UserID:      id.UserID,
		Username:    id.Username,
		CreatedAt:   now,
		ExpiresAt:   now.Add(uploadTTL),
	}
	if err := s.store.CreateUploadSession(r.Context(), sess); err != nil {
		os.RemoveAll(s.uploadDir(uploadID))
		log.Printf("保存上传会话失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	writeJSON(w, http.StatusCreated, createUploadResponse{
		UploadID:       uploadID,
		ChunkSize:      config.ChunkSize,
		TotalChunks:    sess.TotalChunks,
		UploadedChunks: []int{},
		ExpiresAt:      model.FormatTime(sess.ExpiresAt),
	})
}

// handleUploadChunk 接收一个分片，可乱序上传与重传（幂等）。
func (s *Server) handleUploadChunk(w http.ResponseWriter, r *http.Request) {
	sess, err := s.ownedSession(r.Context(), r.PathValue("upload_id"))
	if err != nil {
		writeAPIError(w, err)
		return
	}

	index, err := strconv.Atoi(r.PathValue("index"))
	if err != nil || index < 0 || index >= sess.TotalChunks {
		writeError(w, http.StatusBadRequest, "分片序号越界")
		return
	}

	expected := expectedChunkSize(sess, index)
	dir := s.uploadDir(sess.UploadID)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		log.Printf("创建上传目录失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	tmpPath := filepath.Join(dir, fmt.Sprintf("%d.part", index))
	finalPath := filepath.Join(dir, fmt.Sprintf("%d.chunk", index))

	file, err := os.Create(tmpPath)
	if err != nil {
		log.Printf("创建分片文件失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	// 多读一个字节用于识别超出期望大小的请求体。
	received, copyErr := io.Copy(file, io.LimitReader(r.Body, expected+1))
	closeErr := file.Close()

	if copyErr != nil {
		os.Remove(tmpPath)
		if isDiskFull(copyErr) {
			writeError(w, http.StatusInsufficientStorage, "磁盘空间不足")
			return
		}
		log.Printf("写入分片失败: %v", copyErr)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	if closeErr != nil {
		os.Remove(tmpPath)
		if isDiskFull(closeErr) {
			writeError(w, http.StatusInsufficientStorage, "磁盘空间不足")
			return
		}
		log.Printf("关闭分片文件失败: %v", closeErr)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	if received != expected {
		os.Remove(tmpPath)
		writeError(w, http.StatusBadRequest, "分片大小不符")
		return
	}

	// 原子改名，重传时覆盖旧分片。
	if err := os.Rename(tmpPath, finalPath); err != nil {
		os.Remove(tmpPath)
		log.Printf("保存分片失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	writeJSON(w, http.StatusOK, chunkResponse{Index: index, Received: received})
}

// handleUploadStatus 返回会话状态与已传分片，用于断点续传。
func (s *Server) handleUploadStatus(w http.ResponseWriter, r *http.Request) {
	sess, err := s.ownedSession(r.Context(), r.PathValue("upload_id"))
	if err != nil {
		writeAPIError(w, err)
		return
	}

	uploaded, err := s.uploadedChunks(sess)
	if err != nil {
		log.Printf("读取已传分片失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	writeJSON(w, http.StatusOK, uploadStatusResponse{
		UploadID:       sess.UploadID,
		UploadedChunks: uploaded,
		TotalChunks:    sess.TotalChunks,
		ExpiresAt:      model.FormatTime(sess.ExpiresAt),
	})
}

// handleCompleteUpload 合并分片、校验哈希并原子落盘。
func (s *Server) handleCompleteUpload(w http.ResponseWriter, r *http.Request) {
	id, ok := identityFrom(r.Context())
	if !ok {
		writeError(w, http.StatusUnauthorized, msgUnauthorized)
		return
	}

	sess, err := s.ownedSession(r.Context(), r.PathValue("upload_id"))
	if err != nil {
		writeAPIError(w, err)
		return
	}

	if err := s.verifyChunksComplete(sess); err != nil {
		writeAPIError(w, err)
		return
	}

	mergedPath := filepath.Join(s.uploadDir(sess.UploadID), "merged.tmp")
	hash, err := s.mergeChunks(sess, mergedPath)
	if err != nil {
		writeAPIError(w, err)
		return
	}

	if sess.Hash != "" && sess.Hash != hash {
		os.Remove(mergedPath)
		writeError(w, http.StatusConflict, "哈希校验失败")
		return
	}

	existing, err := s.store.FindByHash(r.Context(), hash)
	if err == nil {
		os.Remove(mergedPath)
		writeJSON(w, http.StatusConflict, duplicateResponse{
			Error:    "该内容已存在",
			Existing: resourceRef{ID: existing.ID, Path: existing.Path},
		})
		return
	}
	if !errors.Is(err, store.ErrNotFound) {
		os.Remove(mergedPath)
		log.Printf("重复检测失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	if id.IsAdmin() {
		s.completeAsActive(w, r.Context(), sess, mergedPath, hash, id)
		return
	}
	s.completeAsPending(w, r.Context(), sess, mergedPath, hash, id)
}

// completeAsActive 管理员上传：直接落盘到正式目录并入库。
func (s *Server) completeAsActive(w http.ResponseWriter, ctx context.Context, sess *store.UploadSession, mergedPath, hash string, id identity) {
	targetPath, err := s.resolveTargetPath(ctx, sess)
	if err != nil {
		os.Remove(mergedPath)
		s.auditError(ctx, id, store.ActionResourceCreate, sess.TargetPath+"/"+sess.Filename, err.Error())
		writeAPIError(w, err)
		return
	}

	absTarget := s.absPath(targetPath)
	if err := os.MkdirAll(filepath.Dir(absTarget), 0o755); err != nil {
		os.Remove(mergedPath)
		log.Printf("创建目标目录失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	if err := os.Rename(mergedPath, absTarget); err != nil {
		os.Remove(mergedPath)
		if isDiskFull(err) {
			writeError(w, http.StatusInsufficientStorage, "磁盘空间不足")
			return
		}
		log.Printf("落盘失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	resource, err := s.registerFile(ctx, targetPath, hash)
	if err != nil {
		// 入库失败时删除刚落盘的文件，避免磁盘与记录不一致。
		os.Remove(absTarget)
		s.auditError(ctx, id, store.ActionResourceCreate, targetPath, err.Error())
		writeAPIError(w, err)
		return
	}
	s.indexContent(ctx, resource, absTarget)
	s.discardSession(ctx, sess)
	s.auditOK(ctx, id, store.ActionResourceCreate, resource.Path, "")

	writeJSON(w, http.StatusCreated, completeUploadResponse{
		Resource: resourceRef{ID: resource.ID, Path: resource.Path},
		Status:   statusActive,
	})
}

// completeAsPending 普通用户上传：落盘到暂存区等待审核（决策 56、74）。
func (s *Server) completeAsPending(w http.ResponseWriter, ctx context.Context, sess *store.UploadSession, mergedPath, hash string, id identity) {
	pendingID, err := model.NewID()
	if err != nil {
		os.Remove(mergedPath)
		log.Printf("生成待审核 ID 失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	absPending := filepath.Join(s.cfg.DataDir, config.PendingDirName, pendingID)
	if err := os.MkdirAll(filepath.Dir(absPending), 0o755); err != nil {
		os.Remove(mergedPath)
		log.Printf("创建暂存目录失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	if err := os.Rename(mergedPath, absPending); err != nil {
		os.Remove(mergedPath)
		if isDiskFull(err) {
			writeError(w, http.StatusInsufficientStorage, "磁盘空间不足")
			return
		}
		log.Printf("落盘到暂存区失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	item := &store.PendingItem{
		ID:          pendingID,
		Name:        sess.Filename,
		TargetPath:  sess.TargetPath,
		Size:        sess.Size,
		Kind:        string(model.KindOf(sess.Filename)),
		MIME:        model.MIMEOf(sess.Filename),
		Hash:        hash,
		StorageName: pendingID,
		UploaderID:  id.UserID,
		Uploader:    id.Username,
		UploadedAt:  s.now(),
	}
	if err := s.store.CreatePending(ctx, item); err != nil {
		os.Remove(absPending)
		log.Printf("保存待审核记录失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	s.discardSession(ctx, sess)

	targetPath, err := model.JoinPath(sess.TargetPath, sess.Filename)
	if err != nil {
		targetPath = sess.TargetPath
	}
	writeJSON(w, http.StatusCreated, completeUploadResponse{
		Resource: resourceRef{ID: pendingID, Path: targetPath},
		Status:   statusPending,
	})
}

// handleCancelUpload 取消上传并清理已传分片。
func (s *Server) handleCancelUpload(w http.ResponseWriter, r *http.Request) {
	sess, err := s.ownedSession(r.Context(), r.PathValue("upload_id"))
	if err != nil {
		writeAPIError(w, err)
		return
	}
	s.discardSession(r.Context(), sess)
	writeNoContent(w)
}

// CleanupExpiredUploads 清理过期会话的分片目录与记录，返回清理数量。
//
// 由入口在启动时调用一次，并按固定间隔在后台重复执行。
func (s *Server) CleanupExpiredUploads(ctx context.Context) (int, error) {
	ids, err := s.store.ListExpiredUploadSessions(ctx, s.now())
	if err != nil {
		return 0, err
	}

	cleaned := 0
	for _, uploadID := range ids {
		if err := os.RemoveAll(s.uploadDir(uploadID)); err != nil {
			log.Printf("清理过期上传目录失败 %s: %v", uploadID, err)
			continue
		}
		if err := s.store.DeleteUploadSession(ctx, uploadID); err != nil {
			log.Printf("删除过期上传会话失败 %s: %v", uploadID, err)
			continue
		}
		cleaned++
	}
	return cleaned, nil
}

// ownedSession 读取未过期的会话，并校验操作者权限。
//
// 会话只能由创建者或管理员操作。
func (s *Server) ownedSession(ctx context.Context, uploadID string) (*store.UploadSession, error) {
	id, ok := identityFrom(ctx)
	if !ok {
		return nil, &apiError{code: http.StatusUnauthorized, msg: msgUnauthorized}
	}

	sess, err := s.store.GetUploadSession(ctx, uploadID)
	if errors.Is(err, store.ErrNotFound) {
		return nil, notFound("上传会话不存在")
	}
	if err != nil {
		return nil, err
	}
	if sess.UserID != id.UserID && !id.IsAdmin() {
		return nil, &apiError{code: http.StatusForbidden, msg: "无权操作该上传会话"}
	}
	if !sess.ExpiresAt.After(s.now()) {
		return nil, &apiError{code: http.StatusGone, msg: "上传会话已过期"}
	}
	return sess, nil
}

// verifyChunksComplete 校验全部分片已上传且大小正确。
func (s *Server) verifyChunksComplete(sess *store.UploadSession) error {
	for i := 0; i < sess.TotalChunks; i++ {
		info, err := os.Stat(s.chunkPath(sess.UploadID, i))
		if err != nil {
			return badRequest("分片不完整")
		}
		if info.Size() != expectedChunkSize(sess, i) {
			return badRequest("分片不完整")
		}
	}
	return nil
}

// mergeChunks 把分片按序合并到目标文件，同时计算内容哈希。
func (s *Server) mergeChunks(sess *store.UploadSession, dest string) (string, error) {
	out, err := os.Create(dest)
	if err != nil {
		log.Printf("创建合并文件失败: %v", err)
		return "", internalError("合并分片失败")
	}

	hasher := sha256.New()
	writer := io.MultiWriter(out, hasher)

	for i := 0; i < sess.TotalChunks; i++ {
		chunk, err := os.Open(s.chunkPath(sess.UploadID, i))
		if err != nil {
			out.Close()
			os.Remove(dest)
			return "", badRequest("分片不完整")
		}
		_, err = io.Copy(writer, chunk)
		chunk.Close()
		if err != nil {
			out.Close()
			os.Remove(dest)
			if isDiskFull(err) {
				return "", &apiError{code: http.StatusInsufficientStorage, msg: "磁盘空间不足"}
			}
			log.Printf("合并分片失败: %v", err)
			return "", internalError("合并分片失败")
		}
	}

	if err := out.Sync(); err != nil {
		out.Close()
		os.Remove(dest)
		log.Printf("刷盘失败: %v", err)
		return "", internalError("合并分片失败")
	}
	if err := out.Close(); err != nil {
		os.Remove(dest)
		if isDiskFull(err) {
			return "", &apiError{code: http.StatusInsufficientStorage, msg: "磁盘空间不足"}
		}
		log.Printf("关闭合并文件失败: %v", err)
		return "", internalError("合并分片失败")
	}

	return model.HashPrefix + hex.EncodeToString(hasher.Sum(nil)), nil
}

// resolveTargetPath 按冲突策略确定最终落盘路径。
func (s *Server) resolveTargetPath(ctx context.Context, sess *store.UploadSession) (string, error) {
	candidate, err := model.JoinPath(sess.TargetPath, sess.Filename)
	if err != nil {
		return "", badRequest("目标路径不合法：" + err.Error())
	}

	taken, err := s.pathTaken(ctx, candidate)
	if err != nil {
		return "", err
	}
	if !taken {
		return candidate, nil
	}
	if sess.OnConflict == conflictReject {
		return "", conflict("目标位置已有同名资源")
	}

	// rename 策略：在扩展名前插入序号，如 logo (1).png。
	ext := path.Ext(sess.Filename)
	stem := strings.TrimSuffix(sess.Filename, ext)
	for i := 1; i <= maxRenameAttempts; i++ {
		candidate, err = model.JoinPath(sess.TargetPath, fmt.Sprintf("%s (%d)%s", stem, i, ext))
		if err != nil {
			return "", badRequest("目标路径不合法：" + err.Error())
		}
		taken, err := s.pathTaken(ctx, candidate)
		if err != nil {
			return "", err
		}
		if !taken {
			return candidate, nil
		}
	}
	return "", conflict("无法生成不冲突的文件名")
}

// pathTaken 判断路径是否已被库中记录或磁盘文件占用。
func (s *Server) pathTaken(ctx context.Context, relPath string) (bool, error) {
	exists, err := s.store.PathExists(ctx, relPath)
	if err != nil {
		return false, err
	}
	if exists {
		return true, nil
	}
	if _, err := os.Lstat(s.absPath(relPath)); err == nil {
		return true, nil
	} else if !errors.Is(err, os.ErrNotExist) {
		return false, err
	}
	return false, nil
}

// registerFile 为已落盘的文件创建资源记录。
func (s *Server) registerFile(ctx context.Context, relPath, hash string) (*model.Resource, error) {
	id, err := model.NewID()
	if err != nil {
		return nil, err
	}

	info, err := os.Stat(s.absPath(relPath))
	if err != nil {
		log.Printf("读取落盘文件信息失败: %v", err)
		return nil, internalError("读取落盘文件失败")
	}

	now := s.now()
	resource := &model.Resource{
		ID:         id,
		Type:       model.TypeFile,
		Name:       model.BaseName(relPath),
		Path:       relPath,
		ParentPath: model.ParentPath(relPath),
		Kind:       model.KindOf(relPath),
		MIME:       model.MIMEOf(relPath),
		Size:       info.Size(),
		Hash:       hash,
		Tags:       []string{},
		CreatedAt:  now,
		UpdatedAt:  now,
	}
	if err := s.store.Create(ctx, resource); err != nil {
		return nil, mapStoreError(err)
	}
	return resource, nil
}

// indexContent 为纯文本文件写入内容索引，失败时仅记录日志。
func (s *Server) indexContent(ctx context.Context, resource *model.Resource, absPath string) {
	if !model.IsText(resource.Name) {
		return
	}

	file, err := os.Open(absPath)
	if err != nil {
		log.Printf("打开文件写入内容索引失败: %v", err)
		return
	}
	defer file.Close()

	data, err := io.ReadAll(io.LimitReader(file, maxIndexedContentBytes))
	if err != nil {
		log.Printf("读取文件内容失败: %v", err)
		return
	}
	if err := s.store.SetContent(ctx, resource.ID, string(data)); err != nil {
		log.Printf("写入内容索引失败: %v", err)
	}
}

// discardSession 删除会话的分片目录与记录。
func (s *Server) discardSession(ctx context.Context, sess *store.UploadSession) {
	if err := os.RemoveAll(s.uploadDir(sess.UploadID)); err != nil {
		log.Printf("清理上传目录失败 %s: %v", sess.UploadID, err)
	}
	if err := s.store.DeleteUploadSession(ctx, sess.UploadID); err != nil {
		log.Printf("删除上传会话失败 %s: %v", sess.UploadID, err)
	}
}

// uploadedChunks 返回已上传的分片序号，升序。
func (s *Server) uploadedChunks(sess *store.UploadSession) ([]int, error) {
	entries, err := os.ReadDir(s.uploadDir(sess.UploadID))
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return []int{}, nil
		}
		return nil, err
	}

	indexes := []int{}
	for _, entry := range entries {
		name := entry.Name()
		if !strings.HasSuffix(name, ".chunk") {
			continue
		}
		index, err := strconv.Atoi(strings.TrimSuffix(name, ".chunk"))
		if err != nil || index < 0 || index >= sess.TotalChunks {
			continue
		}
		indexes = append(indexes, index)
	}
	sort.Ints(indexes)
	return indexes, nil
}

// requireDirectory 校验目标目录存在且为目录，根目录恒成立。
func (s *Server) requireDirectory(ctx context.Context, relPath string) error {
	if relPath == model.RootPath {
		return nil
	}
	dir, err := s.store.GetByPath(ctx, relPath)
	if errors.Is(err, store.ErrNotFound) {
		return badRequest("目标目录不存在")
	}
	if err != nil {
		return err
	}
	if !dir.IsDir() {
		return badRequest("目标路径不是目录")
	}
	return nil
}

// checkDiskSpace 预检剩余空间是否足够，不足时返回 507（决策 46）。
func (s *Server) checkDiskSpace(relPath string, need int64) error {
	free, err := s.freeSpace(s.absPath(relPath))
	if err != nil {
		// 无法查询剩余空间时跳过预检，由写入阶段的错误兜底。
		if !errors.Is(err, errDiskUnsupported) {
			log.Printf("查询磁盘空间失败: %v", err)
		}
		return nil
	}
	if uint64(need) > free {
		return &apiError{code: http.StatusInsufficientStorage, msg: "磁盘空间不足"}
	}
	return nil
}

// uploadDir 返回会话的分片目录。
func (s *Server) uploadDir(uploadID string) string {
	return filepath.Join(s.cfg.DataDir, config.UploadsDirName, uploadID)
}

// chunkPath 返回指定分片的文件路径。
func (s *Server) chunkPath(uploadID string, index int) string {
	return filepath.Join(s.uploadDir(uploadID), fmt.Sprintf("%d.chunk", index))
}

// expectedChunkSize 返回分片的期望字节数：非末片为固定分片大小，末片为余量。
func expectedChunkSize(sess *store.UploadSession, index int) int64 {
	if index < sess.TotalChunks-1 {
		return config.ChunkSize
	}
	return sess.Size - int64(sess.TotalChunks-1)*config.ChunkSize
}

// totalChunks 返回文件需要的分片数。
func totalChunks(size int64) int {
	return int((size + config.ChunkSize - 1) / config.ChunkSize)
}

// sanitizeFilename 剥离客户端提交的文件名中的路径部分并校验。
func sanitizeFilename(name string) (string, error) {
	cleaned := path.Base(strings.ReplaceAll(strings.TrimSpace(name), `\`, "/"))
	if cleaned == "." || cleaned == "/" || cleaned == ".." {
		return "", errors.New("文件名不能为空")
	}
	if err := model.ValidName(cleaned); err != nil {
		return "", err
	}
	return cleaned, nil
}

// randomHex 返回指定字节数的十六进制随机串。
func randomHex(n int) string {
	buf := make([]byte, n)
	if _, err := rand.Read(buf); err != nil {
		// 随机源不可用时无法生成唯一会话 ID，属于无法继续的故障。
		panic(fmt.Sprintf("生成随机串失败: %v", err))
	}
	return hex.EncodeToString(buf)
}
