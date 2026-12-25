package api

import (
	"context"
	"errors"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"nutvault/internal/config"
	"nutvault/internal/model"
	"nutvault/internal/store"
)

// fileDTO 是文件资源的对外对象，字段与 docs/API.md「资源对象」一致。
type fileDTO struct {
	ID         string   `json:"id"`
	Type       string   `json:"type"`
	Name       string   `json:"name"`
	Path       string   `json:"path"`
	ParentPath string   `json:"parent_path"`
	Kind       string   `json:"kind"`
	MIME       string   `json:"mime"`
	Size       int64    `json:"size"`
	Hash       string   `json:"hash"`
	Tags       []string `json:"tags"`
	Encrypted  bool     `json:"encrypted"`
	CreatedAt  string   `json:"created_at"`
	UpdatedAt  string   `json:"updated_at"`
}

// dirDTO 是目录资源的对外对象。目录没有类别、大小、哈希与标签。
type dirDTO struct {
	ID         string `json:"id"`
	Type       string `json:"type"`
	Name       string `json:"name"`
	Path       string `json:"path"`
	ParentPath string `json:"parent_path"`
	ItemCount  int    `json:"item_count"`
	CreatedAt  string `json:"created_at"`
	UpdatedAt  string `json:"updated_at"`
}

// toResourceDTO 把资源记录转换为对外对象。
func toResourceDTO(r *model.Resource) any {
	if r.IsDir() {
		count := 0
		if r.ItemCount != nil {
			count = *r.ItemCount
		}
		return dirDTO{
			ID:         r.ID,
			Type:       string(r.Type),
			Name:       r.Name,
			Path:       r.Path,
			ParentPath: r.ParentPath,
			ItemCount:  count,
			CreatedAt:  model.FormatTime(r.CreatedAt),
			UpdatedAt:  model.FormatTime(r.UpdatedAt),
		}
	}

	tags := r.Tags
	if tags == nil {
		tags = []string{}
	}
	return fileDTO{
		ID:         r.ID,
		Type:       string(r.Type),
		Name:       r.Name,
		Path:       r.Path,
		ParentPath: r.ParentPath,
		Kind:       string(r.Kind),
		MIME:       r.MIME,
		Size:       r.Size,
		Hash:       r.Hash,
		Tags:       tags,
		Encrypted:  r.Encrypted,
		CreatedAt:  model.FormatTime(r.CreatedAt),
		UpdatedAt:  model.FormatTime(r.UpdatedAt),
	}
}

type listResponse struct {
	Items      []any   `json:"items"`
	NextCursor *string `json:"next_cursor"`
	HasMore    bool    `json:"has_more"`
	Total      int     `json:"total"`
}

type updateResourceRequest struct {
	Name *string   `json:"name"`
	Tags *[]string `json:"tags"`
	Path *string   `json:"path"`
}

type batchRequest struct {
	Action     string   `json:"action"`
	IDs        []string `json:"ids"`
	TargetPath string   `json:"target_path"`
	Tags       []string `json:"tags"`
}

type batchResult struct {
	ID    string `json:"id"`
	OK    bool   `json:"ok"`
	Error string `json:"error,omitempty"`
}

type batchResponse struct {
	Results   []batchResult `json:"results"`
	Succeeded int           `json:"succeeded"`
	Failed    int           `json:"failed"`
}

// handleListResources 列出目录内容或执行全库搜索。
func (s *Server) handleListResources(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()

	limit := 0
	if raw := q.Get("limit"); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil {
			writeError(w, http.StatusBadRequest, "limit 必须为整数")
			return
		}
		limit = n
	}

	query, err := store.ParseQuery(q.Get("q"))
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}

	res, err := s.store.List(r.Context(), store.ListParams{
		Path:   q.Get("path"),
		Cursor: q.Get("cursor"),
		Limit:  limit,
		Sort:   q.Get("sort"),
		Order:  q.Get("order"),
		Query:  query,
	})
	if err != nil {
		switch {
		case errors.Is(err, store.ErrInvalidParam):
			writeError(w, http.StatusBadRequest, err.Error())
		case errors.Is(err, store.ErrInvalidCursor):
			writeError(w, http.StatusBadRequest, "游标无效")
		default:
			log.Printf("列表查询失败: %v", err)
			writeError(w, http.StatusInternalServerError, msgInternal)
		}
		return
	}

	items := make([]any, len(res.Items))
	for i, item := range res.Items {
		items[i] = toResourceDTO(item)
	}

	var nextCursor *string
	if res.NextCursor != "" {
		c := res.NextCursor
		nextCursor = &c
	}

	writeJSON(w, http.StatusOK, listResponse{
		Items:      items,
		NextCursor: nextCursor,
		HasMore:    res.HasMore,
		Total:      res.Total,
	})
}

// handleGetResource 返回单个资源。
func (s *Server) handleGetResource(w http.ResponseWriter, r *http.Request) {
	res, err := s.loadResource(r.Context(), r.PathValue("id"))
	if err != nil {
		writeAPIError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, toResourceDTO(res))
}

// handleUpdateResource 局部更新资源：重命名、移动、打标签。管理员专用。
func (s *Server) handleUpdateResource(w http.ResponseWriter, r *http.Request) {
	id, ok := identityFrom(r.Context())
	if !ok {
		writeError(w, http.StatusUnauthorized, msgUnauthorized)
		return
	}

	var req updateResourceRequest
	if err := decodeJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "请求体格式错误")
		return
	}
	if req.Name == nil && req.Tags == nil && req.Path == nil {
		writeError(w, http.StatusBadRequest, "没有需要更新的字段")
		return
	}

	cur, err := s.store.GetByID(r.Context(), r.PathValue("id"))
	if err != nil {
		writeAPIError(w, mapStoreError(err))
		return
	}
	originalPath := cur.Path

	updated, err := s.updateResource(r.Context(), cur, req)
	if err != nil {
		s.auditError(r.Context(), id, updateAction(req), originalPath, err.Error())
		writeAPIError(w, err)
		return
	}

	// 按实际发生的变化分别记录：标签变更与位置或名称变更各记一条。
	if req.Tags != nil {
		s.auditOK(r.Context(), id, store.ActionResourceTag, updated.Path, "")
	}
	if req.Path != nil || req.Name != nil {
		s.auditOK(r.Context(), id, updateAction(req), updated.Path, "原路径 "+originalPath)
	}
	writeJSON(w, http.StatusOK, toResourceDTO(updated))
}

// updateAction 返回更新请求对应的操作日志动作。
func updateAction(req updateResourceRequest) string {
	switch {
	case req.Path != nil:
		return store.ActionResourceMove
	case req.Name != nil:
		return store.ActionResourceUpdate
	default:
		return store.ActionResourceTag
	}
}

// handleDeleteResource 软删除资源，物理文件整树移入回收站。管理员专用。
func (s *Server) handleDeleteResource(w http.ResponseWriter, r *http.Request) {
	id, ok := identityFrom(r.Context())
	if !ok {
		writeError(w, http.StatusUnauthorized, msgUnauthorized)
		return
	}

	cur, err := s.store.GetByID(r.Context(), r.PathValue("id"))
	if err != nil {
		writeAPIError(w, mapStoreError(err))
		return
	}
	if err := s.trashResource(r.Context(), cur, id.Username); err != nil {
		s.auditError(r.Context(), id, store.ActionResourceDelete, cur.Path, err.Error())
		writeAPIError(w, err)
		return
	}
	s.auditOK(r.Context(), id, store.ActionResourceDelete, cur.Path, "")
	writeNoContent(w)
}

// handleBatchResources 批量操作，逐项独立处理，失败项不影响其他项（决策 34）。
func (s *Server) handleBatchResources(w http.ResponseWriter, r *http.Request) {
	id, ok := identityFrom(r.Context())
	if !ok {
		writeError(w, http.StatusUnauthorized, msgUnauthorized)
		return
	}

	var req batchRequest
	if err := decodeJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "请求体格式错误")
		return
	}
	if len(req.IDs) == 0 {
		writeError(w, http.StatusBadRequest, "ids 不能为空")
		return
	}

	switch req.Action {
	case "delete":
	case "move":
		if req.TargetPath == "" {
			writeError(w, http.StatusBadRequest, "move 操作需要 target_path")
			return
		}
	case "tag":
		if len(req.Tags) == 0 {
			writeError(w, http.StatusBadRequest, "tag 操作需要 tags")
			return
		}
	default:
		writeError(w, http.StatusBadRequest, "未知操作 "+req.Action)
		return
	}

	action := batchAction(req.Action)
	results := make([]batchResult, 0, len(req.IDs))
	succeeded, failed := 0, 0
	for _, resourceID := range req.IDs {
		if err := s.applyBatch(r.Context(), req, resourceID, id.Username); err != nil {
			msg := msgInternal
			var ae *apiError
			if errors.As(err, &ae) {
				msg = ae.Msg
			} else {
				log.Printf("批量操作 %s 失败: %v", resourceID, err)
			}
			s.auditError(r.Context(), id, action, resourceID, msg)
			results = append(results, batchResult{ID: resourceID, OK: false, Error: msg})
			failed++
			continue
		}
		s.auditOK(r.Context(), id, action, resourceID, "")
		results = append(results, batchResult{ID: resourceID, OK: true})
		succeeded++
	}

	writeJSON(w, http.StatusOK, batchResponse{Results: results, Succeeded: succeeded, Failed: failed})
}

// batchAction 返回批量操作对应的操作日志动作。
func batchAction(action string) string {
	switch action {
	case "delete":
		return store.ActionResourceDelete
	case "move":
		return store.ActionResourceMove
	default:
		return store.ActionResourceTag
	}
}

// applyBatch 对单个资源执行批量操作。
func (s *Server) applyBatch(ctx context.Context, req batchRequest, id, username string) error {
	cur, err := s.store.GetByID(ctx, id)
	if err != nil {
		return mapStoreError(err)
	}

	switch req.Action {
	case "delete":
		return s.trashResource(ctx, cur, username)
	case "move":
		target := req.TargetPath
		_, err := s.updateResource(ctx, cur, updateResourceRequest{Path: &target})
		return err
	case "tag":
		// 批量打标签为追加语义，规范化时自动去重。
		tags := append(append([]string{}, cur.Tags...), req.Tags...)
		_, err := s.updateResource(ctx, cur, updateResourceRequest{Tags: &tags})
		return err
	}
	return badRequest("未知操作 " + req.Action)
}

// loadResource 读取资源并补齐目录的子项数量。
func (s *Server) loadResource(ctx context.Context, id string) (*model.Resource, error) {
	r, err := s.store.GetByID(ctx, id)
	if err != nil {
		return nil, mapStoreError(err)
	}
	if r.IsDir() {
		count, err := s.store.CountChildren(ctx, r.Path)
		if err != nil {
			return nil, err
		}
		r.ItemCount = &count
	}
	return r, nil
}

// updateResource 应用局部更新：必要时物理移动文件并同步记录。
//
// 物理文件是唯一真相（决策 1），因此先移动文件再改记录；记录更新失败时把文件
// 移回原位，尽量不留下一致性差异。
func (s *Server) updateResource(ctx context.Context, cur *model.Resource, req updateResourceRequest) (*model.Resource, error) {
	now := model.Now()
	oldPath := cur.Path
	targetDir := cur.ParentPath
	name := cur.Name

	if req.Path != nil {
		cleaned, err := model.CleanPath(*req.Path)
		if err != nil {
			return nil, badRequest("目标目录不合法：" + err.Error())
		}
		targetDir = cleaned
	}
	if req.Name != nil {
		if err := model.ValidName(*req.Name); err != nil {
			return nil, badRequest("名称不合法：" + err.Error())
		}
		name = *req.Name
	}
	if req.Tags != nil {
		cur.Tags = model.NormalizeTags(*req.Tags)
	}

	if targetDir == cur.ParentPath && name == cur.Name {
		// 位置与名称未变，只需更新标签。
		cur.UpdatedAt = now
		if err := s.store.Update(ctx, cur); err != nil {
			return nil, mapStoreError(err)
		}
		return s.loadResource(ctx, cur.ID)
	}

	newPath, err := model.JoinPath(targetDir, name)
	if err != nil {
		return nil, badRequest("目标路径不合法：" + err.Error())
	}

	if err := s.relocate(ctx, cur, newPath); err != nil {
		return nil, err
	}

	cur.Path = newPath
	cur.ParentPath = targetDir
	cur.Name = name
	cur.UpdatedAt = now

	// 父记录与子树路径必须在同一事务内改写：分开提交时若子树改写失败，父记录指向
	// 新路径而子孙仍指向旧路径，物理目录又已移走，整树成为 db_only 差异。任一失败
	// 在此回滚记录，并把物理文件移回原位，保持「记录失败则把文件移回」（决策 1、5）。
	if _, err := s.store.MoveTree(ctx, cur, oldPath, now); err != nil {
		log.Printf("更新移动记录失败: %v", err)
		s.rollbackMove(oldPath, newPath)
		return nil, mapStoreError(err)
	}

	return s.loadResource(ctx, cur.ID)
}

// relocate 校验目标位置并物理移动文件或目录。
func (s *Server) relocate(ctx context.Context, cur *model.Resource, newPath string) error {
	parent := model.ParentPath(newPath)
	// 根目录没有对应记录，恒视为存在的目录。
	if parent != cur.ParentPath && parent != model.RootPath {
		dir, err := s.store.GetByPath(ctx, parent)
		if errors.Is(err, store.ErrNotFound) {
			return badRequest("目标目录不存在")
		}
		if err != nil {
			return err
		}
		if !dir.IsDir() {
			return badRequest("目标路径不是目录")
		}
	}

	// 目录不能移入自身或自身的子孙，否则会形成循环。
	if cur.IsDir() && (newPath == cur.Path || strings.HasPrefix(newPath, cur.Path+"/")) {
		return badRequest("不能把目录移动到其自身或子目录中")
	}

	taken, err := s.store.PathExists(ctx, newPath)
	if err != nil {
		return err
	}
	if taken {
		return conflict("目标位置已有同名资源")
	}

	newAbs := s.absPath(newPath)
	if _, err := os.Lstat(newAbs); err == nil {
		return conflict("目标位置已有同名资源")
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	}

	oldAbs := s.absPath(cur.Path)
	if err := os.Rename(oldAbs, newAbs); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return notFound("资源文件不存在")
		}
		log.Printf("移动文件失败 %s → %s: %v", cur.Path, newPath, err)
		return internalError("移动文件失败")
	}
	return nil
}

// trashResource 把资源整树移入回收站并标记删除（决策 7、8）。
func (s *Server) trashResource(ctx context.Context, cur *model.Resource, username string) error {
	if cur.Path == model.RootPath {
		return badRequest("不能删除根目录")
	}

	// 子孙在标记删除前取出，用于随后清理它们的缩略图。
	descendants, err := s.store.ListDescendants(ctx, cur.Path)
	if err != nil {
		return err
	}

	trashAbs := s.absRuntimePath(filepath.Join(config.TrashDirName, cur.ID))
	if err := os.MkdirAll(filepath.Dir(trashAbs), 0o750); err != nil {
		log.Printf("创建回收站目录失败: %v", err)
		return internalError("创建回收站目录失败")
	}

	oldAbs := s.absPath(cur.Path)
	if err := os.Rename(oldAbs, trashAbs); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return notFound("资源文件不存在")
		}
		log.Printf("移入回收站失败 %s: %v", cur.Path, err)
		return internalError("移入回收站失败")
	}

	// 回收站路径以正斜杠记录，还原时据此定位物理文件。
	trashPath := config.TrashDirName + "/" + cur.ID
	if _, err := s.store.SoftDeleteTree(ctx, cur.ID, username, trashPath, model.Now()); err != nil {
		s.rollbackRuntimeMove(cur.Path, trashPath)
		return mapStoreError(err)
	}

	// 缩略图随资源生命周期同步清理（决策 50），还原后按需重新生成。
	s.removeThumbs(append([]*model.Resource{cur}, descendants...)...)
	return nil
}

// rollbackMove 把已移动的物理文件移回原位，失败时仅记录日志。
func (s *Server) rollbackMove(oldPath, newPath string) {
	if err := os.Rename(s.absPath(newPath), s.absPath(oldPath)); err != nil {
		log.Printf("回滚文件移动失败 %s → %s: %v", newPath, oldPath, err)
	}
}

// rollbackRuntimeMove 把已移入运行时目录的文件移回资源树，失败时仅记录日志。
func (s *Server) rollbackRuntimeMove(libraryPath, runtimePath string) {
	if err := os.Rename(s.absRuntimePath(runtimePath), s.absPath(libraryPath)); err != nil {
		log.Printf("回滚文件移动失败 %s → %s: %v", runtimePath, libraryPath, err)
	}
}

// absPath 返回资源相对路径对应的磁盘绝对路径，基准是资源树根目录。
func (s *Server) absPath(rel string) string {
	return filepath.Join(s.cfg.LibraryRoot(), filepath.FromSlash(rel))
}

// absRuntimePath 返回运行时目录内相对路径的磁盘绝对路径（回收站、待审核、上传会话）。
func (s *Server) absRuntimePath(rel string) string {
	return filepath.Join(s.cfg.RuntimeRoot(), filepath.FromSlash(rel))
}

// mapStoreError 把存储层错误映射为接口错误。
func mapStoreError(err error) error {
	switch {
	case errors.Is(err, store.ErrNotFound):
		return notFound("资源不存在")
	case errors.Is(err, store.ErrConflict):
		return conflict("目标位置已有同名资源")
	case errors.Is(err, store.ErrInvalidParam):
		return badRequest(err.Error())
	default:
		return err
	}
}
