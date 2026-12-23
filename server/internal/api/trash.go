package api

import (
	"context"
	"errors"
	"log"
	"net/http"
	"os"
	"path/filepath"

	"nutvault/internal/model"
	"nutvault/internal/store"
)

// trashItemDTO 是回收站条目的对外对象。
type trashItemDTO struct {
	ID           string `json:"id"`
	Type         string `json:"type"`
	Name         string `json:"name"`
	OriginalPath string `json:"original_path"`
	Size         int64  `json:"size"`
	DeletedAt    string `json:"deleted_at"`
	DeletedBy    string `json:"deleted_by"`
}

type trashListResponse struct {
	Items             []trashItemDTO `json:"items"`
	Total             int            `json:"total"`
	TotalSize         int64          `json:"total_size"`
	ThresholdExceeded bool           `json:"threshold_exceeded"`
}

// handleListTrash 列出回收站中的顶层条目。管理员专用。
func (s *Server) handleListTrash(w http.ResponseWriter, r *http.Request) {
	items, totalSize, err := s.store.ListTrash(r.Context())
	if err != nil {
		log.Printf("列出回收站失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	dtos := make([]trashItemDTO, len(items))
	for i, item := range items {
		dtos[i] = trashItemDTO{
			ID:           item.ID,
			Type:         string(item.Type),
			Name:         item.Name,
			OriginalPath: item.OriginalPath,
			Size:         item.Size,
			DeletedAt:    model.FormatTime(item.DeletedAt),
			DeletedBy:    item.DeletedBy,
		}
	}

	writeJSON(w, http.StatusOK, trashListResponse{
		Items:             dtos,
		Total:             len(dtos),
		TotalSize:         totalSize,
		ThresholdExceeded: totalSize > s.cfg.TrashWarnBytes,
	})
}

// handleRestoreTrash 把资源还原到原路径。管理员专用。
func (s *Server) handleRestoreTrash(w http.ResponseWriter, r *http.Request) {
	id, ok := identityFrom(r.Context())
	if !ok {
		writeError(w, http.StatusUnauthorized, msgUnauthorized)
		return
	}

	cur, err := s.store.GetDeleted(r.Context(), r.PathValue("id"))
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "回收站中无此资源")
		return
	}
	if err != nil {
		log.Printf("读取回收站条目失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	if cur.TrashPath == "" {
		writeError(w, http.StatusBadRequest, "该资源无法还原")
		return
	}

	// 原路径已被占用时拒绝，由管理员决定改名或先移走现有文件（决策 35）。
	taken, err := s.pathTaken(r.Context(), cur.Path)
	if err != nil {
		writeAPIError(w, err)
		return
	}
	if taken {
		s.auditError(r.Context(), id, store.ActionTrashRestore, cur.Path, "原路径已被占用")
		writeError(w, http.StatusConflict, "原路径已被占用")
		return
	}

	trashAbs := s.absRuntimePath(cur.TrashPath)
	targetAbs := s.absPath(cur.Path)
	if err := os.MkdirAll(filepath.Dir(targetAbs), 0o750); err != nil {
		log.Printf("创建还原目录失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	if err := os.Rename(trashAbs, targetAbs); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			writeError(w, http.StatusNotFound, "回收站中的文件不存在")
			return
		}
		log.Printf("还原文件失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	if _, err := s.store.RestoreTree(r.Context(), cur.ID, s.now()); err != nil {
		// 记录还原失败时把文件移回回收站，保持可再次尝试。
		if moveErr := os.Rename(targetAbs, trashAbs); moveErr != nil {
			log.Printf("回滚还原失败: %v", moveErr)
		}
		s.auditError(r.Context(), id, store.ActionTrashRestore, cur.Path, err.Error())
		writeAPIError(w, mapStoreError(err))
		return
	}
	s.auditOK(r.Context(), id, store.ActionTrashRestore, cur.Path, "")

	restored, err := s.loadResource(r.Context(), cur.ID)
	if err != nil {
		writeAPIError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"resource": toResourceDTO(restored)})
}

// handlePurgeTrash 彻底清除回收站中的一个条目，物理文件随之删除。管理员专用。
func (s *Server) handlePurgeTrash(w http.ResponseWriter, r *http.Request) {
	id, ok := identityFrom(r.Context())
	if !ok {
		writeError(w, http.StatusUnauthorized, msgUnauthorized)
		return
	}

	cur, err := s.store.GetDeleted(r.Context(), r.PathValue("id"))
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "回收站中无此资源")
		return
	}
	if err != nil {
		log.Printf("读取回收站条目失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	if err := s.purgeTrashItem(r.Context(), cur); err != nil {
		s.auditError(r.Context(), id, store.ActionTrashPurge, cur.Path, err.Error())
		writeAPIError(w, err)
		return
	}
	s.auditOK(r.Context(), id, store.ActionTrashPurge, cur.Path, "")
	writeNoContent(w)
}

// handleEmptyTrash 清空回收站。管理员专用。
func (s *Server) handleEmptyTrash(w http.ResponseWriter, r *http.Request) {
	id, ok := identityFrom(r.Context())
	if !ok {
		writeError(w, http.StatusUnauthorized, msgUnauthorized)
		return
	}

	items, _, err := s.store.ListTrash(r.Context())
	if err != nil {
		log.Printf("列出回收站失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	for _, item := range items {
		cur, err := s.store.GetDeleted(r.Context(), item.ID)
		if err != nil {
			log.Printf("读取回收站条目 %s 失败: %v", item.ID, err)
			continue
		}
		if err := s.purgeTrashItem(r.Context(), cur); err != nil {
			// 逐项独立处理，单项失败不影响其余条目。
			log.Printf("清除回收站条目 %s 失败: %v", item.ID, err)
			s.auditError(r.Context(), id, store.ActionTrashPurge, cur.Path, err.Error())
			continue
		}
		s.auditOK(r.Context(), id, store.ActionTrashPurge, cur.Path, "")
	}
	writeNoContent(w)
}

// purgeTrashItem 删除物理文件、记录与缩略图缓存。
func (s *Server) purgeTrashItem(ctx context.Context, cur *model.Resource) error {
	tree, err := s.store.ListDeletedTree(ctx, cur.ID)
	if err != nil {
		return mapStoreError(err)
	}

	// 物理删除前重新确认原路径未被活跃记录占用（决策 35 同款冲突语义）：删除与
	// 冲突检查之间没有跨两者的锁，这是缩小窗口而非消除窗口；记录侧的兜底由
	// PurgeTree 的 deleted_at IS NOT NULL 过滤保证，活跃记录不会被删。
	taken, err := s.pathTaken(ctx, cur.Path)
	if err != nil {
		return err
	}
	if taken {
		return conflict("原路径已被占用，无法彻底清除")
	}

	if cur.TrashPath != "" {
		if err := os.RemoveAll(s.absRuntimePath(cur.TrashPath)); err != nil {
			log.Printf("删除回收站文件失败: %v", err)
			return internalError("删除回收站文件失败")
		}
	}

	if _, err := s.store.PurgeTree(ctx, cur.ID); err != nil {
		return mapStoreError(err)
	}

	// 缩略图随资源生命周期同步清理（决策 50）。
	s.removeThumbs(tree...)
	return nil
}

// PurgeExpiredTrash 按 TrashAutoPurgeDays 清理超期的回收站顶层条目。
// 配置为 0 或负数时视为关闭，直接返回 (0, nil)。
func (s *Server) PurgeExpiredTrash(ctx context.Context) (int, error) {
	days := s.cfg.TrashAutoPurgeDays
	if days <= 0 {
		return 0, nil
	}

	items, _, err := s.store.ListTrash(ctx)
	if err != nil {
		return 0, err
	}

	cutoff := s.now().AddDate(0, 0, -days)
	systemID := identity{Username: "system", Role: "admin"}
	purged := 0
	for _, item := range items {
		if item.DeletedAt.After(cutoff) {
			continue
		}
		cur, err := s.store.GetDeleted(ctx, item.ID)
		if err != nil {
			log.Printf("读取过期回收站条目 %s 失败: %v", item.ID, err)
			continue
		}
		if err := s.purgeTrashItem(ctx, cur); err != nil {
			log.Printf("自动清理过期回收站条目 %s 失败: %v", item.ID, err)
			s.auditError(ctx, systemID, store.ActionTrashPurge, cur.Path, "自动清理: "+err.Error())
			continue
		}
		s.auditOK(ctx, systemID, store.ActionTrashPurge, cur.Path, "超过保留期限自动清理")
		purged++
	}
	return purged, nil
}
