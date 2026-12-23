package api

import (
	"context"
	"errors"
	"io/fs"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"sync"

	"nutvault/internal/config"
	"nutvault/internal/model"
	"nutvault/internal/store"
)

// 差异类型与可选处理方式（契约「一致性」一节、决策 36）。
const (
	diffDiskOnly     = "disk_only"
	diffDBOnly       = "db_only"
	diffPathMismatch = "path_mismatch"

	actionRegister     = "register"
	actionIgnore       = "ignore"
	actionDeleteFile   = "delete_file"
	actionDeleteRecord = "delete_record"
	actionMarkLost     = "mark_lost"
	actionUseDisk      = "use_disk"
	actionUseDB        = "use_db"
)

// consistencyDiff 是一条一致性差异。
type consistencyDiff struct {
	ID         int      `json:"id"`
	Type       string   `json:"type"`
	Path       string   `json:"path,omitempty"`
	Size       int64    `json:"size,omitempty"`
	ResourceID string   `json:"resource_id,omitempty"`
	DBPath     string   `json:"db_path,omitempty"`
	DiskPath   string   `json:"disk_path,omitempty"`
	Actions    []string `json:"actions"`
}

type consistencyResponse struct {
	ScannedAt string            `json:"scanned_at"`
	Diffs     []consistencyDiff `json:"diffs"`
	Total     int               `json:"total"`
}

// consistencyState 缓存最近一次扫描结果；忽略路径持久化在 SQLite consistency_ignored 表中。
type consistencyState struct {
	mu        sync.Mutex
	scannedAt string
	diffs     []consistencyDiff
	nextID    int
}

// diskEntry 是磁盘上的一个条目。
type diskEntry struct {
	path  string
	size  int64
	isDir bool
}

// handleConsistencyDiff 触发扫描并返回差异清单。管理员专用（决策 5、6）。
//
// 扫描只列出差异，不改动任何东西；处理方式由管理员逐条选择。
func (s *Server) handleConsistencyDiff(w http.ResponseWriter, r *http.Request) {
	diffs, err := s.scanConsistency(r.Context())
	if err != nil {
		log.Printf("一致性扫描失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	writeJSON(w, http.StatusOK, consistencyResponse{
		ScannedAt: model.FormatTime(s.now()),
		Diffs:     diffs,
		Total:     len(diffs),
	})
}

// handleConsistencyResolve 逐条处理差异。管理员专用（决策 6、36）。
func (s *Server) handleConsistencyResolve(w http.ResponseWriter, r *http.Request) {
	id, ok := identityFrom(r.Context())
	if !ok {
		writeError(w, http.StatusUnauthorized, msgUnauthorized)
		return
	}

	var req struct {
		DiffID int    `json:"diff_id"`
		Action string `json:"action"`
	}
	if err := decodeJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "请求体格式错误")
		return
	}

	s.consistency.mu.Lock()
	defer s.consistency.mu.Unlock()

	index := -1
	for i, diff := range s.consistency.diffs {
		if diff.ID == req.DiffID {
			index = i
			break
		}
	}
	if index == -1 {
		writeError(w, http.StatusNotFound, "差异不存在或已处理")
		return
	}
	diff := s.consistency.diffs[index]

	if !containsString(diff.Actions, req.Action) {
		writeError(w, http.StatusBadRequest, "该差异不支持操作 "+req.Action)
		return
	}

	target := diff.Path
	if diff.Type == diffPathMismatch {
		target = diff.DBPath + " → " + diff.DiskPath
	}

	// 处理前复核差异是否仍然成立：差异 ID 每次扫描重新编号，扫描之后磁盘或库可能已变化
	// （他人上传、删除或还原），按旧 ID 提交的操作可能作用到另一个对象上。
	if err := s.verifyDiff(r.Context(), diff); err != nil {
		writeAPIError(w, err)
		return
	}

	if err := s.applyResolution(r.Context(), diff, req.Action, id.Username); err != nil {
		s.auditError(r.Context(), id, store.ActionConsistencyResolve, target, req.Action+": "+err.Error())
		writeAPIError(w, err)
		return
	}
	s.auditOK(r.Context(), id, store.ActionConsistencyResolve, target, diff.Type+" / "+req.Action)

	// 忽略操作先落库再从缓存移除，确保服务重启后仍保持忽略状态。
	if diff.Type == diffDiskOnly && req.Action == actionIgnore {
		if err := s.store.IgnoreConsistencyPath(r.Context(), diff.Path, id.Username, s.now()); err != nil {
			log.Printf("持久化一致性忽略路径失败: %v", err)
			writeError(w, http.StatusInternalServerError, msgInternal)
			return
		}
	}
	s.consistency.diffs = append(s.consistency.diffs[:index], s.consistency.diffs[index+1:]...)

	writeJSON(w, http.StatusOK, map[string]any{
		"ok":        true,
		"remaining": len(s.consistency.diffs),
	})
}

// ScanConsistency 执行一次扫描并缓存结果，返回差异数量。入口在启动时调用（决策 5）。
func (s *Server) ScanConsistency(ctx context.Context) (int, error) {
	diffs, err := s.scanConsistency(ctx)
	if err != nil {
		return 0, err
	}
	return len(diffs), nil
}

// scanConsistency 扫描磁盘与库，返回差异清单并写入缓存。
func (s *Server) scanConsistency(ctx context.Context) ([]consistencyDiff, error) {
	disk, err := s.walkDisk()
	if err != nil {
		return nil, err
	}

	active, err := s.store.ListAllActive(ctx)
	if err != nil {
		return nil, err
	}
	ignored, err := s.store.ListIgnoredConsistencyPaths(ctx)
	if err != nil {
		return nil, err
	}

	byPath := make(map[string]*model.Resource, len(active))
	for _, res := range active {
		byPath[res.Path] = res
	}

	s.consistency.mu.Lock()
	defer s.consistency.mu.Unlock()

	var diskOnly []diskEntry
	for path, entry := range disk {
		if _, ok := byPath[path]; ok {
			continue
		}
		if _, skip := ignored[path]; skip {
			continue
		}
		diskOnly = append(diskOnly, entry)
	}

	var dbOnly []*model.Resource
	for path, res := range byPath {
		if _, ok := disk[path]; !ok {
			dbOnly = append(dbOnly, res)
		}
	}

	// 只保留顶层差异：父目录同样缺失的子项由父目录的处理方式一并覆盖，
	// 登记、删除记录与标记丢失都按整树处理。
	diskOnly = topLevelDiskEntries(diskOnly)
	dbOnly = topLevelResources(dbOnly)

	diffs := s.pairMismatches(dbOnly, &diskOnly)

	// 稳定排序，便于管理页展示与逐条处理。
	sort.Slice(diffs, func(i, j int) bool {
		if diffs[i].Type != diffs[j].Type {
			return diffs[i].Type < diffs[j].Type
		}
		return diffs[i].sortKey() < diffs[j].sortKey()
	})

	s.consistency.nextID = 0
	for i := range diffs {
		s.consistency.nextID++
		diffs[i].ID = s.consistency.nextID
	}
	s.consistency.scannedAt = model.FormatTime(s.now())
	s.consistency.diffs = diffs

	// 返回副本，避免调用方在锁外修改缓存。
	out := make([]consistencyDiff, len(diffs))
	copy(out, diffs)
	return out, nil
}

// sortKey 返回差异的展示排序键。
func (d consistencyDiff) sortKey() string {
	switch d.Type {
	case diffPathMismatch:
		return d.DBPath + "\x00" + d.DiskPath
	default:
		return d.Path
	}
}

// topLevelDiskEntries 过滤掉父目录同样缺失的磁盘条目。
func topLevelDiskEntries(entries []diskEntry) []diskEntry {
	missing := make(map[string]struct{}, len(entries))
	for _, e := range entries {
		missing[e.path] = struct{}{}
	}

	out := make([]diskEntry, 0, len(entries))
	for _, e := range entries {
		if _, ok := missing[model.ParentPath(e.path)]; ok {
			continue
		}
		out = append(out, e)
	}
	return out
}

// topLevelResources 过滤掉父目录同样缺失的记录。
func topLevelResources(list []*model.Resource) []*model.Resource {
	missing := make(map[string]struct{}, len(list))
	for _, res := range list {
		missing[res.Path] = struct{}{}
	}

	out := make([]*model.Resource, 0, len(list))
	for _, res := range list {
		if _, ok := missing[res.ParentPath]; ok {
			continue
		}
		out = append(out, res)
	}
	return out
}

// pairMismatches 把同名同类型的「库有磁盘无」与「磁盘有库无」配对为路径不一致，
// 未配对的保持原类型。文件额外要求大小相同，避免把替换过的不同文件误判为移动。
func (s *Server) pairMismatches(dbOnly []*model.Resource, diskOnly *[]diskEntry) []consistencyDiff {
	type key struct {
		name  string
		isDir bool
	}

	dbByKey := map[key][]*model.Resource{}
	for _, res := range dbOnly {
		k := key{name: res.Name, isDir: res.IsDir()}
		dbByKey[k] = append(dbByKey[k], res)
	}
	diskByKey := map[key][]diskEntry{}
	for _, entry := range *diskOnly {
		k := key{name: model.BaseName(entry.path), isDir: entry.isDir}
		diskByKey[k] = append(diskByKey[k], entry)
	}

	diffs := []consistencyDiff{}
	usedDisk := map[string]struct{}{}

	for k, resources := range dbByKey {
		entries := diskByKey[k]
		for _, res := range resources {
			paired := false
			for _, entry := range entries {
				if _, used := usedDisk[entry.path]; used {
					continue
				}
				if !entry.isDir && entry.size != res.Size {
					continue
				}
				usedDisk[entry.path] = struct{}{}
				diffs = append(diffs, consistencyDiff{
					Type:       diffPathMismatch,
					DBPath:     res.Path,
					DiskPath:   entry.path,
					ResourceID: res.ID,
					Actions:    []string{actionUseDisk, actionUseDB},
				})
				paired = true
				break
			}
			if !paired {
				diffs = append(diffs, consistencyDiff{
					Type:       diffDBOnly,
					Path:       res.Path,
					ResourceID: res.ID,
					Actions:    []string{actionDeleteRecord, actionMarkLost},
				})
			}
		}
	}

	for _, entry := range *diskOnly {
		if _, used := usedDisk[entry.path]; used {
			continue
		}
		diffs = append(diffs, consistencyDiff{
			Type:    diffDiskOnly,
			Path:    entry.path,
			Size:    entry.size,
			Actions: []string{actionRegister, actionIgnore, actionDeleteFile},
		})
	}
	return diffs
}

// walkDisk 遍历资源树根目录，收集除固定子目录与数据库文件之外的条目。
func (s *Server) walkDisk() (map[string]diskEntry, error) {
	root := s.cfg.LibraryRoot()
	reserved := map[string]struct{}{
		config.ThumbsDirName:  {},
		config.PendingDirName: {},
		config.UploadsDirName: {},
		config.TrashDirName:   {},
	}

	// 数据库及其 WAL、SHM 文件不属于资源。
	dbFiles := map[string]struct{}{}
	dbPath := filepath.Clean(s.cfg.DBPath)
	for _, suffix := range []string{"", "-wal", "-shm"} {
		dbFiles[dbPath+suffix] = struct{}{}
	}

	result := map[string]diskEntry{}
	err := filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, relErr := filepath.Rel(root, path)
		if relErr != nil {
			return relErr
		}
		rel = filepath.ToSlash(rel)
		if rel == "." {
			return nil
		}
		if d.IsDir() {
			if _, ok := reserved[rel]; ok {
				return fs.SkipDir
			}
		}
		if _, ok := dbFiles[filepath.Clean(path)]; ok {
			return nil
		}

		info, infoErr := d.Info()
		if infoErr != nil {
			return infoErr
		}
		result["/"+rel] = diskEntry{path: "/" + rel, size: info.Size(), isDir: d.IsDir()}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return result, nil
}

// verifyDiff 复核差异在扫描之后是否仍然成立。
//
// 差异 ID 每次扫描从 1 重新编号，扫描之后磁盘或库可能已经变化：例如管理员列出差异后
// 有人上传了同名文件，此时按旧 ID 提交 delete_file 会删掉刚登记的新文件。按差异类型
// 重新核对前提，不成立时返回 409，要求重新扫描。
func (s *Server) verifyDiff(ctx context.Context, diff consistencyDiff) error {
	switch diff.Type {
	case diffDiskOnly:
		exists, err := s.store.PathExists(ctx, diff.Path)
		if err != nil {
			return err
		}
		if exists {
			return conflict("该路径已有资源记录，请重新扫描后再处理")
		}
		return s.requireOnDisk(diff.Path)

	case diffDBOnly:
		if _, err := s.store.GetByID(ctx, diff.ResourceID); err != nil {
			return mapStoreError(err)
		}
		if _, err := os.Lstat(s.absPath(diff.Path)); err == nil {
			return conflict("磁盘上已出现该路径，请重新扫描后再处理")
		} else if !errors.Is(err, os.ErrNotExist) {
			log.Printf("复核磁盘路径失败: %v", err)
			return internalError("读取磁盘状态失败")
		}
		return nil

	case diffPathMismatch:
		res, err := s.store.GetByID(ctx, diff.ResourceID)
		if err != nil {
			return mapStoreError(err)
		}
		if res.Path != diff.DBPath {
			return conflict("资源路径已变化，请重新扫描后再处理")
		}
		return s.requireOnDisk(diff.DiskPath)
	}
	return nil
}

// requireOnDisk 确认路径仍在磁盘上，不存在时按差异已变化处理。
func (s *Server) requireOnDisk(relPath string) error {
	if _, err := os.Lstat(s.absPath(relPath)); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return conflict("磁盘上已无此路径，请重新扫描后再处理")
		}
		log.Printf("复核磁盘路径失败: %v", err)
		return internalError("读取磁盘状态失败")
	}
	return nil
}

// applyResolution 按所选方式处理一条差异。
func (s *Server) applyResolution(ctx context.Context, diff consistencyDiff, action, username string) error {
	switch diff.Type {
	case diffDiskOnly:
		switch action {
		case actionRegister:
			return s.registerDiskPath(ctx, diff.Path)
		case actionIgnore:
			return nil
		case actionDeleteFile:
			if err := os.RemoveAll(s.absPath(diff.Path)); err != nil {
				log.Printf("删除磁盘文件失败: %v", err)
				return internalError("删除磁盘文件失败")
			}
			return nil
		}

	case diffDBOnly:
		res, err := s.store.GetByID(ctx, diff.ResourceID)
		if err != nil {
			return mapStoreError(err)
		}
		tree, err := s.deletedTreeOrSelf(ctx, res)
		if err != nil {
			return err
		}
		switch action {
		case actionDeleteRecord:
			if _, err := s.store.DeleteActiveTree(ctx, res.ID); err != nil {
				return mapStoreError(err)
			}
			s.removeThumbs(tree...)
			return nil
		case actionMarkLost:
			// 标记丢失：记录退出活跃集，回收站路径留空，因此无法还原。
			if _, err := s.store.SoftDeleteTree(ctx, res.ID, username, "", s.now()); err != nil {
				return mapStoreError(err)
			}
			s.removeThumbs(tree...)
			return nil
		}

	case diffPathMismatch:
		res, err := s.store.GetByID(ctx, diff.ResourceID)
		if err != nil {
			return mapStoreError(err)
		}
		switch action {
		case actionUseDisk:
			return s.adoptDiskPath(ctx, res, diff.DiskPath)
		case actionUseDB:
			return s.moveDiskToDBPath(ctx, res, diff.DiskPath)
		}
	}

	return badRequest("该差异不支持操作 " + action)
}

// deletedTreeOrSelf 返回资源及其子孙，用于清理缩略图。
func (s *Server) deletedTreeOrSelf(ctx context.Context, res *model.Resource) ([]*model.Resource, error) {
	if !res.IsDir() {
		return []*model.Resource{res}, nil
	}
	descendants, err := s.store.ListDescendants(ctx, res.Path)
	if err != nil {
		return nil, err
	}
	return append([]*model.Resource{res}, descendants...), nil
}

// registerDiskPath 把磁盘上的路径登记入库，目录连同子孙一并登记。
//
// 父目录记录缺失时先登记父目录，保证登记后的资源能在列表中按层级看到。
func (s *Server) registerDiskPath(ctx context.Context, relPath string) error {
	parent := model.ParentPath(relPath)
	if parent != model.RootPath {
		if _, err := s.store.GetByPath(ctx, parent); errors.Is(err, store.ErrNotFound) {
			if err := s.registerDiskPath(ctx, parent); err != nil {
				return err
			}
		} else if err != nil {
			return err
		}
	}

	abs := s.absPath(relPath)
	info, err := os.Stat(abs)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return notFound("磁盘上已无此文件")
		}
		return err
	}

	if _, err := s.store.GetByPath(ctx, relPath); err == nil {
		// 已登记则跳过，保证重复处理幂等。
		return nil
	} else if !errors.Is(err, store.ErrNotFound) {
		return err
	}

	now := s.now()
	id, err := model.NewID()
	if err != nil {
		return err
	}
	res := &model.Resource{
		ID:         id,
		Name:       model.BaseName(relPath),
		Path:       relPath,
		ParentPath: parent,
		CreatedAt:  now,
		UpdatedAt:  now,
		Tags:       []string{},
	}
	if info.IsDir() {
		res.Type = model.TypeDir
	} else {
		res.Type = model.TypeFile
		res.Kind = model.KindOf(relPath)
		res.MIME = model.MIMEOf(relPath)
		res.Size = info.Size()
		res.Encrypted = res.Kind == model.KindPDF && isPDFEncrypted(abs)
		if res.Hash, err = model.HashFile(abs); err != nil {
			return err
		}
	}

	if err := s.store.Create(ctx, res); err != nil {
		if errors.Is(err, store.ErrConflict) {
			return nil
		}
		return mapStoreError(err)
	}
	if !res.IsDir() {
		s.indexContent(ctx, res, abs)
	}

	if info.IsDir() {
		entries, err := os.ReadDir(abs)
		if err != nil {
			return err
		}
		for _, entry := range entries {
			child := relPath + "/" + entry.Name()
			if relPath == model.RootPath {
				child = "/" + entry.Name()
			}
			if err := s.registerDiskPath(ctx, child); err != nil {
				return err
			}
		}
	}
	return nil
}

// adoptDiskPath 采用磁盘路径：把记录改到磁盘上实际所在的位置。
func (s *Server) adoptDiskPath(ctx context.Context, res *model.Resource, diskPath string) error {
	oldPath := res.Path
	newParent := model.ParentPath(diskPath)

	if _, err := s.store.GetByPath(ctx, newParent); errors.Is(err, store.ErrNotFound) {
		if err := s.registerDiskPath(ctx, newParent); err != nil {
			return err
		}
	} else if err != nil {
		return err
	}

	// 磁盘上的文件正是本次要采用的对象，因此只检查库中是否有其他记录占用该路径。
	if err := s.requirePathFree(ctx, diskPath, res.ID); err != nil {
		return err
	}

	res.Path = diskPath
	res.ParentPath = newParent
	res.Name = model.BaseName(diskPath)
	res.UpdatedAt = s.now()
	if err := s.store.Update(ctx, res); err != nil {
		return mapStoreError(err)
	}
	if res.IsDir() {
		if _, err := s.store.UpdateSubtreePaths(ctx, oldPath, diskPath, s.now()); err != nil {
			return err
		}
	}
	return nil
}

// moveDiskToDBPath 采用库路径：把磁盘上的文件移回记录所在的位置。
func (s *Server) moveDiskToDBPath(ctx context.Context, res *model.Resource, diskPath string) error {
	// 库路径被其他记录占用，或磁盘上已有同名文件时拒绝。
	if err := s.requirePathFree(ctx, res.Path, res.ID); err != nil {
		return err
	}
	if _, err := os.Lstat(s.absPath(res.Path)); err == nil {
		return conflict("目标位置已有同名资源")
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	}

	src := s.absPath(diskPath)
	dst := s.absPath(res.Path)
	if err := os.MkdirAll(filepath.Dir(dst), 0o750); err != nil {
		log.Printf("创建目标目录失败: %v", err)
		return internalError("创建目标目录失败")
	}
	if err := os.Rename(src, dst); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return notFound("磁盘上已无此文件")
		}
		log.Printf("移动磁盘文件失败: %v", err)
		return internalError("移动磁盘文件失败")
	}
	return nil
}

// requirePathFree 确认库中没有其他记录占用该路径，excludeID 为允许占用的记录。
func (s *Server) requirePathFree(ctx context.Context, relPath, excludeID string) error {
	existing, err := s.store.GetByPath(ctx, relPath)
	if errors.Is(err, store.ErrNotFound) {
		return nil
	}
	if err != nil {
		return err
	}
	if existing.ID != excludeID {
		return conflict("目标位置已有同名资源")
	}
	return nil
}

// containsString 判断切片是否包含指定值。
func containsString(list []string, want string) bool {
	for _, v := range list {
		if v == want {
			return true
		}
	}
	return false
}
