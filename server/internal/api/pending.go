package api

import (
	"errors"
	"log"
	"net/http"
	"os"
	"path/filepath"

	"nutvault/internal/config"
	"nutvault/internal/model"
	"nutvault/internal/store"
)

// pendingDTO 是待审核项的对外对象。
type pendingDTO struct {
	ID         string `json:"id"`
	Name       string `json:"name"`
	TargetPath string `json:"target_path"`
	Size       int64  `json:"size"`
	Kind       string `json:"kind"`
	Uploader   string `json:"uploader"`
	UploadedAt string `json:"uploaded_at"`
}

type pendingListResponse struct {
	Items     []pendingDTO `json:"items"`
	Total     int          `json:"total"`
	TotalSize int64        `json:"total_size"`
}

type rejectRequest struct {
	Reason string `json:"reason"`
}

// handleListPending 列出待审核文件。管理员专用。
func (s *Server) handleListPending(w http.ResponseWriter, r *http.Request) {
	items, err := s.store.ListPending(r.Context())
	if err != nil {
		log.Printf("列出待审核失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	dtos := make([]pendingDTO, len(items))
	var totalSize int64
	for i, item := range items {
		totalSize += item.Size
		dtos[i] = pendingDTO{
			ID:         item.ID,
			Name:       item.Name,
			TargetPath: item.TargetPath,
			Size:       item.Size,
			Kind:       item.Kind,
			Uploader:   item.Uploader,
			UploadedAt: model.FormatTime(item.UploadedAt),
		}
	}

	writeJSON(w, http.StatusOK, pendingListResponse{
		Items:     dtos,
		Total:     len(dtos),
		TotalSize: totalSize,
	})
}

// handleApprovePending 审核通过：文件移入正式目录并入库。管理员专用。
func (s *Server) handleApprovePending(w http.ResponseWriter, r *http.Request) {
	id, ok := identityFrom(r.Context())
	if !ok {
		writeError(w, http.StatusUnauthorized, msgUnauthorized)
		return
	}

	item, err := s.store.GetPending(r.Context(), r.PathValue("id"))
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "待审核项不存在")
		return
	}
	if err != nil {
		log.Printf("读取待审核项失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	target := pendingTarget(item)

	targetPath, err := model.JoinPath(item.TargetPath, item.Name)
	if err != nil {
		writeError(w, http.StatusBadRequest, "目标路径不合法："+err.Error())
		return
	}
	taken, err := s.pathTaken(r.Context(), targetPath)
	if err != nil {
		writeAPIError(w, err)
		return
	}
	if taken {
		s.auditError(r.Context(), id, store.ActionPendingApprove, target, "目标位置已有同名资源")
		writeError(w, http.StatusConflict, "目标位置已有同名资源")
		return
	}

	src := s.pendingPath(item.StorageName)
	dst := s.absPath(targetPath)
	if err := os.MkdirAll(filepath.Dir(dst), 0o750); err != nil {
		log.Printf("创建目标目录失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	if err := os.Rename(src, dst); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			writeError(w, http.StatusNotFound, "待审核文件不存在")
			return
		}
		log.Printf("移入正式目录失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	resource, err := s.registerFile(r.Context(), targetPath, item.Hash)
	if err != nil {
		// 入库失败时把文件移回暂存区，保持可重新审核。
		if moveErr := os.Rename(dst, src); moveErr != nil {
			log.Printf("回滚待审核文件失败: %v", moveErr)
		}
		s.auditError(r.Context(), id, store.ActionPendingApprove, target, err.Error())
		writeAPIError(w, err)
		return
	}
	s.indexContent(r.Context(), resource, dst)

	if err := s.store.DeletePending(r.Context(), item.ID); err != nil {
		log.Printf("删除待审核记录失败: %v", err)
	}
	s.auditOK(r.Context(), id, store.ActionPendingApprove, target, "上传者 "+item.Uploader)

	writeJSON(w, http.StatusOK, map[string]any{"resource": toResourceDTO(resource)})
}

// handleRejectPending 驳回：删除暂存文件与记录。管理员专用（决策 56）。
//
// 驳回原因随操作日志记录，不单独持久化。
func (s *Server) handleRejectPending(w http.ResponseWriter, r *http.Request) {
	id, ok := identityFrom(r.Context())
	if !ok {
		writeError(w, http.StatusUnauthorized, msgUnauthorized)
		return
	}

	// 驳回原因可选；用 decodeOptionalJSON 判断有无请求体，chunked 编码下
	// ContentLength 为 -1，不能据此判定为空。
	var req rejectRequest
	if _, err := decodeOptionalJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "请求体格式错误")
		return
	}

	item, err := s.store.GetPending(r.Context(), r.PathValue("id"))
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "待审核项不存在")
		return
	}
	if err != nil {
		log.Printf("读取待审核项失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	if err := os.Remove(s.pendingPath(item.StorageName)); err != nil && !errors.Is(err, os.ErrNotExist) {
		log.Printf("删除待审核文件失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	if err := s.store.DeletePending(r.Context(), item.ID); err != nil {
		log.Printf("删除待审核记录失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	s.auditOK(r.Context(), id, store.ActionPendingReject, pendingTarget(item), req.Reason)
	writeNoContent(w)
}

// pendingTarget 返回待审核项通过后的目标路径。
func pendingTarget(item *store.PendingItem) string {
	target, err := model.JoinPath(item.TargetPath, item.Name)
	if err != nil {
		return item.TargetPath
	}
	return target
}

// pendingPath 返回暂存文件在磁盘上的路径。
func (s *Server) pendingPath(storageName string) string {
	return filepath.Join(s.cfg.RuntimeRoot(), config.PendingDirName, storageName)
}
