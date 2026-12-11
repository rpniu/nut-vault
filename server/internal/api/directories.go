package api

import (
	"context"
	"errors"
	"log"
	"net/http"
	"os"
	"strconv"
	"strings"

	"nutvault/internal/model"
	"nutvault/internal/store"
)

// createDirectoryRequest 是创建目录的请求体。
type createDirectoryRequest struct {
	Path string `json:"path"`
}

// createDirectoryResponse 返回目标目录与本次新建的层级。
type createDirectoryResponse struct {
	Resource any      `json:"resource"`
	Created  []string `json:"created"`
}

// handleCreateDirectory 逐级创建目录，缺失的父级一并创建。
//
// 上传接口要求目标目录已存在（见 requireDirectory），客户端按目录结构批量上传前
// 先用它补齐层级。目录立即入库，普通用户上传的文件仍进待审核（决策 56、74）。
func (s *Server) handleCreateDirectory(w http.ResponseWriter, r *http.Request) {
	id, ok := identityFrom(r.Context())
	if !ok {
		writeError(w, http.StatusUnauthorized, msgUnauthorized)
		return
	}

	var req createDirectoryRequest
	if err := decodeJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "请求体格式错误")
		return
	}

	target, err := model.CleanPath(req.Path)
	if err != nil {
		writeError(w, http.StatusBadRequest, "目录路径不合法："+err.Error())
		return
	}
	if target == model.RootPath {
		writeError(w, http.StatusBadRequest, "目录路径不能是根目录")
		return
	}

	ctx := r.Context()
	created := make([]string, 0, 4)
	var deepest *model.Resource
	current := model.RootPath

	for _, segment := range strings.Split(strings.TrimPrefix(target, "/"), "/") {
		next, err := model.JoinPath(current, segment)
		if err != nil {
			writeError(w, http.StatusBadRequest, "目录路径不合法："+err.Error())
			return
		}

		existing, err := s.store.GetByPath(ctx, next)
		switch {
		case err == nil:
			if !existing.IsDir() {
				writeError(w, http.StatusBadRequest, "目标路径不是目录")
				return
			}
			deepest = existing
		case errors.Is(err, store.ErrNotFound):
			dir, err := s.createDirectoryLevel(ctx, next)
			if err != nil {
				s.auditError(ctx, id, store.ActionResourceCreate, next, err.Error())
				writeAPIError(w, err)
				return
			}
			created = append(created, next)
			deepest = dir
		default:
			log.Printf("读取目录失败: %v", err)
			writeError(w, http.StatusInternalServerError, msgInternal)
			return
		}
		current = next
	}

	s.auditOK(ctx, id, store.ActionResourceCreate, target, "新建 "+strconv.Itoa(len(created))+" 级目录")
	writeJSON(w, http.StatusCreated, createDirectoryResponse{
		Resource: toResourceDTO(deepest),
		Created:  created,
	})
}

// createDirectoryLevel 在磁盘与库中同时创建一级目录。
//
// 物理目录先建、记录后写：物理文件是唯一真相（决策 1、2），入库失败时删掉本次新建的
// 空目录。并发请求同时创建同一目录时，记录写入会撞唯一约束，此时读回已存在的目录，
// 不会因为另一方已建好而报错。
func (s *Server) createDirectoryLevel(ctx context.Context, relPath string) (*model.Resource, error) {
	abs := s.absPath(relPath)
	_, statErr := os.Lstat(abs)
	existed := statErr == nil
	if err := os.MkdirAll(abs, 0o750); err != nil {
		log.Printf("创建目录失败: %v", err)
		return nil, internalError("创建目录失败")
	}

	id, err := model.NewID()
	if err != nil {
		if !existed {
			_ = os.Remove(abs)
		}
		return nil, internalError("创建目录失败")
	}

	now := s.now()
	dir := &model.Resource{
		ID:         id,
		Type:       model.TypeDir,
		Name:       model.BaseName(relPath),
		Path:       relPath,
		ParentPath: model.ParentPath(relPath),
		Tags:       []string{},
		CreatedAt:  now,
		UpdatedAt:  now,
	}
	if err := s.store.Create(ctx, dir); err != nil {
		if errors.Is(err, store.ErrConflict) {
			existing, getErr := s.store.GetByPath(ctx, relPath)
			if getErr == nil {
				if !existing.IsDir() {
					return nil, badRequest("目标路径不是目录")
				}
				return existing, nil
			}
		}
		// 只删本次新建的空目录；原先就存在的目录可能属于并发请求或历史数据。
		if !existed {
			if removeErr := os.Remove(abs); removeErr != nil {
				log.Printf("回滚新建目录失败 %s: %v", relPath, removeErr)
			}
		}
		log.Printf("写入目录记录失败: %v", err)
		return nil, mapStoreError(err)
	}
	return dir, nil
}
