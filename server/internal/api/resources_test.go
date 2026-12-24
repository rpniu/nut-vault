package api

import (
	"context"
	"errors"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"syscall"
	"testing"

	"nutvault/internal/config"
	"nutvault/internal/model"
)

// urlEncode 对查询参数取值做转义。
func urlEncode(s string) string {
	return url.QueryEscape(s)
}

// seedFile 在磁盘与库中同时创建文件资源。
func seedFile(t *testing.T, srv *Server, relPath, content string, tags ...string) *model.Resource {
	t.Helper()
	ctx := context.Background()

	abs := srv.absPath(relPath)
	if err := os.MkdirAll(filepath.Dir(abs), 0o755); err != nil {
		t.Fatalf("创建父目录失败: %v", err)
	}
	if err := os.WriteFile(abs, []byte(content), 0o644); err != nil {
		t.Fatalf("写入文件失败: %v", err)
	}

	id, err := model.NewID()
	if err != nil {
		t.Fatalf("生成 ID 失败: %v", err)
	}
	hash, err := model.HashFile(abs)
	if err != nil {
		t.Fatalf("计算哈希失败: %v", err)
	}

	now := model.Now()
	r := &model.Resource{
		ID:         id,
		Type:       model.TypeFile,
		Name:       model.BaseName(relPath),
		Path:       relPath,
		ParentPath: model.ParentPath(relPath),
		Kind:       model.KindOf(relPath),
		MIME:       model.MIMEOf(relPath),
		Size:       int64(len(content)),
		Hash:       hash,
		Tags:       model.NormalizeTags(tags),
		CreatedAt:  now,
		UpdatedAt:  now,
	}
	if err := srv.store.Create(ctx, r); err != nil {
		t.Fatalf("写入资源记录失败: %v", err)
	}
	// 纯文本文件建立内容索引，与上传完成时的处理一致。
	if model.IsText(relPath) {
		if err := srv.store.SetContent(ctx, r.ID, content); err != nil {
			t.Fatalf("写入内容索引失败: %v", err)
		}
	}
	return r
}

// seedDir 在磁盘与库中同时创建目录资源。
func seedDir(t *testing.T, srv *Server, relPath string) *model.Resource {
	t.Helper()
	ctx := context.Background()

	if err := os.MkdirAll(srv.absPath(relPath), 0o755); err != nil {
		t.Fatalf("创建目录失败: %v", err)
	}

	id, err := model.NewID()
	if err != nil {
		t.Fatalf("生成 ID 失败: %v", err)
	}
	now := model.Now()
	r := &model.Resource{
		ID:         id,
		Type:       model.TypeDir,
		Name:       model.BaseName(relPath),
		Path:       relPath,
		ParentPath: model.ParentPath(relPath),
		CreatedAt:  now,
		UpdatedAt:  now,
		Tags:       []string{},
	}
	if err := srv.store.Create(ctx, r); err != nil {
		t.Fatalf("写入目录记录失败: %v", err)
	}
	return r
}

func mustExist(t *testing.T, path string) {
	t.Helper()
	if _, err := os.Stat(path); err != nil {
		t.Errorf("路径 %s 应存在: %v", path, err)
	}
}

func mustNotExist(t *testing.T, path string) {
	t.Helper()
	_, err := os.Stat(path)
	if err == nil {
		t.Errorf("路径 %s 不应存在", path)
		return
	}
	// Linux 下父级是普通文件时 os.Stat 返回 ENOTDIR 而非 ENOENT，同样说明目标路径不存在。
	if !errors.Is(err, os.ErrNotExist) && !errors.Is(err, syscall.ENOTDIR) {
		t.Errorf("路径 %s 不应存在, err = %v", path, err)
	}
}

// itemsOf 取出列表响应中的 items。
func itemsOf(t *testing.T, body map[string]any) []map[string]any {
	t.Helper()
	raw, ok := body["items"].([]any)
	if !ok {
		t.Fatalf("响应缺少 items: %v", body)
	}
	out := make([]map[string]any, len(raw))
	for i, item := range raw {
		m, ok := item.(map[string]any)
		if !ok {
			t.Fatalf("items[%d] 不是对象", i)
		}
		out[i] = m
	}
	return out
}

func TestListResources(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	dir := seedDir(t, srv, "/素材")
	file := seedFile(t, srv, "/素材/logo.png", "png-bytes", "素材")

	rec := request(t, srv, http.MethodGet, "/api/resources?path=/素材", nil, access)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200, 响应: %s", rec.Code, rec.Body.String())
	}

	body := decodeBody(t, rec)
	if body["total"] != float64(1) || body["has_more"] != false || body["next_cursor"] != nil {
		t.Errorf("分页字段 = %v / %v / %v", body["total"], body["has_more"], body["next_cursor"])
	}

	items := itemsOf(t, body)
	if len(items) != 1 {
		t.Fatalf("items 数量 = %d, 期望 1", len(items))
	}
	item := items[0]
	for field, want := range map[string]any{
		"id": file.ID, "type": "file", "name": "logo.png",
		"path": "/素材/logo.png", "parent_path": "/素材",
		"kind": "image", "mime": "image/png", "size": float64(9),
		"encrypted": false,
	} {
		if item[field] != want {
			t.Errorf("%s = %v, 期望 %v", field, item[field], want)
		}
	}
	if item["hash"] != file.Hash {
		t.Errorf("hash = %v, 期望 %v", item["hash"], file.Hash)
	}
	tags, ok := item["tags"].([]any)
	if !ok || len(tags) != 1 || tags[0] != "素材" {
		t.Errorf("tags = %v", item["tags"])
	}
	if _, ok := item["created_at"].(string); !ok {
		t.Errorf("created_at = %v", item["created_at"])
	}
	if _, ok := item["item_count"]; ok {
		t.Error("文件不应带 item_count")
	}

	// 根目录列出目录对象，目录带 item_count 且没有文件专有字段。
	root := request(t, srv, http.MethodGet, "/api/resources", nil, access)
	if root.Code != http.StatusOK {
		t.Fatalf("根目录状态码 = %d", root.Code)
	}
	rootItems := itemsOf(t, decodeBody(t, root))
	if len(rootItems) != 1 || rootItems[0]["id"] != dir.ID || rootItems[0]["type"] != "dir" {
		t.Fatalf("根目录列表 = %v", rootItems)
	}
	if rootItems[0]["item_count"] != float64(1) {
		t.Errorf("item_count = %v, 期望 1", rootItems[0]["item_count"])
	}
	for _, field := range []string{"kind", "mime", "size", "hash", "tags", "encrypted"} {
		if _, ok := rootItems[0][field]; ok {
			t.Errorf("目录不应带 %s 字段", field)
		}
	}
}

func TestListResourcesEmptyTags(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")
	seedFile(t, srv, "/a.png", "x")

	rec := request(t, srv, http.MethodGet, "/api/resources", nil, access)
	items := itemsOf(t, decodeBody(t, rec))
	tags, ok := items[0]["tags"].([]any)
	if !ok || len(tags) != 0 {
		t.Errorf("无标签时应为 [], 实际 %v", items[0]["tags"])
	}
}

func TestListResourcesPaging(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")
	for _, name := range []string{"a", "b", "c"} {
		seedFile(t, srv, "/"+name+".txt", "x")
	}

	first := request(t, srv, http.MethodGet, "/api/resources?limit=2", nil, access)
	body := decodeBody(t, first)
	if body["has_more"] != true || body["total"] != float64(3) {
		t.Errorf("首页分页字段 = %v / %v", body["has_more"], body["total"])
	}
	cursor, ok := body["next_cursor"].(string)
	if !ok || cursor == "" {
		t.Fatalf("首页缺少 next_cursor: %v", body["next_cursor"])
	}

	second := request(t, srv, http.MethodGet, "/api/resources?limit=2&cursor="+cursor, nil, access)
	body = decodeBody(t, second)
	if body["has_more"] != false || body["next_cursor"] != nil {
		t.Errorf("末页分页字段 = %v / %v", body["has_more"], body["next_cursor"])
	}
	if len(itemsOf(t, body)) != 1 {
		t.Errorf("末页条数 = %d, 期望 1", len(itemsOf(t, body)))
	}
}

func TestListResourcesSearch(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	seedFile(t, srv, "/logo.png", "brand guideline", "素材")
	seedFile(t, srv, "/report.pdf", "pdf bytes")
	seedFile(t, srv, "/notes.txt", "hello world")

	// 文件名、标签、类型、内容四类语法。
	cases := map[string]float64{
		"logo":      1,
		"#素材":       1,
		":pdf":      1,
		`"hello"`:   1,
		`"world"`:   1,
		"logo #素材":  1,
		"logo :pdf": 0,
		"missing":   0,
	}
	for q, want := range cases {
		rec := request(t, srv, http.MethodGet, "/api/resources?q="+urlEncode(q), nil, access)
		if rec.Code != http.StatusOK {
			t.Errorf("搜索 %q 状态码 = %d", q, rec.Code)
			continue
		}
		if got := decodeBody(t, rec)["total"]; got != want {
			t.Errorf("搜索 %q 命中 %v, 期望 %v", q, got, want)
		}
	}

	// 搜索忽略 path 参数。
	rec := request(t, srv, http.MethodGet, "/api/resources?path=/不存在&q=logo", nil, access)
	if got := decodeBody(t, rec)["total"]; got != float64(1) {
		t.Errorf("搜索时未忽略 path, 命中 %v", got)
	}

	// 非法搜索语法。
	if rec := request(t, srv, http.MethodGet, "/api/resources?q=:foo", nil, access); rec.Code != http.StatusBadRequest {
		t.Errorf("非法类型状态码 = %d, 期望 400", rec.Code)
	}
	if rec := request(t, srv, http.MethodGet, "/api/resources?q=%22unclosed", nil, access); rec.Code != http.StatusBadRequest {
		t.Errorf("未闭合引号状态码 = %d, 期望 400", rec.Code)
	}
}

func TestListResourcesInvalidParams(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	cases := []string{
		"limit=abc",
		"limit=201",
		"limit=-1",
		"sort=foo",
		"order=up",
		"cursor=not-base64!!",
		"path=/a/../b",
	}
	for _, query := range cases {
		rec := request(t, srv, http.MethodGet, "/api/resources?"+query, nil, access)
		if rec.Code != http.StatusBadRequest {
			t.Errorf("%s 状态码 = %d, 期望 400", query, rec.Code)
		}
		if _, ok := decodeBody(t, rec)["error"].(string); !ok {
			t.Errorf("%s 响应缺少 error 字段", query)
		}
	}
}

func TestGetResource(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	file := seedFile(t, srv, "/a.png", "x")
	dir := seedDir(t, srv, "/d")
	seedFile(t, srv, "/d/inner.png", "y")

	rec := request(t, srv, http.MethodGet, "/api/resources/"+file.ID, nil, access)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200", rec.Code)
	}
	if decodeBody(t, rec)["path"] != "/a.png" {
		t.Errorf("响应 = %s", rec.Body.String())
	}

	dirRec := request(t, srv, http.MethodGet, "/api/resources/"+dir.ID, nil, access)
	if dirRec.Code != http.StatusOK {
		t.Fatalf("目录状态码 = %d", dirRec.Code)
	}
	if decodeBody(t, dirRec)["item_count"] != float64(1) {
		t.Errorf("目录 item_count = %v, 期望 1", decodeBody(t, dirRec)["item_count"])
	}

	missing := request(t, srv, http.MethodGet, "/api/resources/deadbeef", nil, access)
	if missing.Code != http.StatusNotFound {
		t.Errorf("不存在状态码 = %d, 期望 404", missing.Code)
	}
	if got := decodeBody(t, missing)["error"]; got != "资源不存在" {
		t.Errorf("错误文案 = %v", got)
	}
}

func TestUpdateResourceRename(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	file := seedFile(t, srv, "/素材/logo.png", "x")
	oldAbs := srv.absPath(file.Path)

	rec := request(t, srv, http.MethodPatch, "/api/resources/"+file.ID,
		map[string]any{"name": "brand.png"}, access)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200, 响应: %s", rec.Code, rec.Body.String())
	}

	body := decodeBody(t, rec)
	if body["name"] != "brand.png" || body["path"] != "/素材/brand.png" {
		t.Errorf("响应 = %s", rec.Body.String())
	}
	mustExist(t, srv.absPath("/素材/brand.png"))
	mustNotExist(t, oldAbs)

	// 记录与磁盘一致。
	got, err := srv.store.GetByPath(context.Background(), "/素材/brand.png")
	if err != nil || got.ID != file.ID {
		t.Errorf("记录未同步: %+v, err = %v", got, err)
	}
}

func TestUpdateResourceMove(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	seedDir(t, srv, "/归档")
	file := seedFile(t, srv, "/素材/logo.png", "x")

	rec := request(t, srv, http.MethodPatch, "/api/resources/"+file.ID,
		map[string]any{"path": "/归档"}, access)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200, 响应: %s", rec.Code, rec.Body.String())
	}
	if decodeBody(t, rec)["path"] != "/归档/logo.png" {
		t.Errorf("响应 = %s", rec.Body.String())
	}
	mustExist(t, srv.absPath("/归档/logo.png"))
	mustNotExist(t, srv.absPath("/素材/logo.png"))
}

func TestUpdateResourceMoveAndRename(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	seedDir(t, srv, "/归档")
	file := seedFile(t, srv, "/素材/logo.png", "x")

	rec := request(t, srv, http.MethodPatch, "/api/resources/"+file.ID,
		map[string]any{"path": "/归档", "name": "brand.png"}, access)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200", rec.Code)
	}
	if decodeBody(t, rec)["path"] != "/归档/brand.png" {
		t.Errorf("响应 = %s", rec.Body.String())
	}
	mustExist(t, srv.absPath("/归档/brand.png"))
}

func TestUpdateResourceTags(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "root", "adminpass", "admin")
	ctx := context.Background()

	file := seedFile(t, srv, "/a.png", "x", "old")

	rec := request(t, srv, http.MethodPatch, "/api/resources/"+file.ID,
		map[string]any{"tags": []string{" 素材 ", "Important", "素材"}}, access)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200", rec.Code)
	}
	tags, _ := decodeBody(t, rec)["tags"].([]any)
	if len(tags) != 2 || tags[0] != "important" || tags[1] != "素材" {
		t.Errorf("标签 = %v, 期望 [important 素材]", tags)
	}

	// 传空数组清空标签。
	clear := request(t, srv, http.MethodPatch, "/api/resources/"+file.ID,
		map[string]any{"tags": []string{}}, access)
	if clear.Code != http.StatusOK {
		t.Fatalf("清空标签状态码 = %d", clear.Code)
	}
	got, err := srv.store.GetByID(ctx, file.ID)
	if err != nil || len(got.Tags) != 0 {
		t.Errorf("标签未清空: %v, err = %v", got.Tags, err)
	}
}

func TestUpdateResourceConflict(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	seedFile(t, srv, "/a.png", "first")
	second := seedFile(t, srv, "/b.png", "second")

	rec := request(t, srv, http.MethodPatch, "/api/resources/"+second.ID,
		map[string]any{"name": "a.png"}, access)
	if rec.Code != http.StatusConflict {
		t.Fatalf("状态码 = %d, 期望 409", rec.Code)
	}
	if got := decodeBody(t, rec)["error"]; got != "目标位置已有同名资源" {
		t.Errorf("错误文案 = %v", got)
	}
	// 冲突时磁盘与记录都不变：原文件仍在，目标文件内容未被覆盖。
	mustExist(t, srv.absPath("/b.png"))
	if data, err := os.ReadFile(srv.absPath("/a.png")); err != nil || string(data) != "first" {
		t.Errorf("目标文件被改动: %q, err = %v", data, err)
	}
	if _, err := srv.store.GetByPath(context.Background(), "/b.png"); err != nil {
		t.Errorf("原记录被改动: %v", err)
	}

	// 磁盘上存在同名文件但库中无记录，同样视为冲突。
	seedDir(t, srv, "/目标")
	if err := os.WriteFile(srv.absPath("/目标/c.png"), []byte("stray"), 0o644); err != nil {
		t.Fatalf("写入文件失败: %v", err)
	}
	diskConflict := request(t, srv, http.MethodPatch, "/api/resources/"+second.ID,
		map[string]any{"path": "/目标", "name": "c.png"}, access)
	if diskConflict.Code != http.StatusConflict {
		t.Errorf("磁盘冲突状态码 = %d, 期望 409", diskConflict.Code)
	}
}

func TestUpdateDirectoryMove(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "root", "adminpass", "admin")
	ctx := context.Background()

	seedDir(t, srv, "/归档")
	dir := seedDir(t, srv, "/素材")
	seedDir(t, srv, "/素材/活动")
	inner := seedFile(t, srv, "/素材/活动/海报.png", "x")

	rec := request(t, srv, http.MethodPatch, "/api/resources/"+dir.ID,
		map[string]any{"path": "/归档", "name": "素材库"}, access)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200, 响应: %s", rec.Code, rec.Body.String())
	}
	if decodeBody(t, rec)["path"] != "/归档/素材库" {
		t.Errorf("响应 = %s", rec.Body.String())
	}

	// 物理子树整体移动。
	mustExist(t, srv.absPath("/归档/素材库/活动/海报.png"))
	mustNotExist(t, srv.absPath("/素材"))

	// 子孙记录路径同步。
	got, err := srv.store.GetByID(ctx, inner.ID)
	if err != nil {
		t.Fatalf("读取子资源失败: %v", err)
	}
	if got.Path != "/归档/素材库/活动/海报.png" || got.ParentPath != "/归档/素材库/活动" {
		t.Errorf("子资源路径 = %q / %q", got.Path, got.ParentPath)
	}

	// 列表按新路径可见。
	list := request(t, srv, http.MethodGet, "/api/resources?path=/归档/素材库/活动", nil, access)
	if decodeBody(t, list)["total"] != float64(1) {
		t.Errorf("移动后子目录列表 = %s", list.Body.String())
	}
}

func TestUpdateResourceInvalid(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	file := seedFile(t, srv, "/a.png", "x")
	dir := seedDir(t, srv, "/d")
	seedDir(t, srv, "/d/sub")

	cases := []struct {
		name string
		id   string
		body map[string]any
	}{
		{"名称含斜杠", file.ID, map[string]any{"name": "a/b.png"}},
		{"名称为空", file.ID, map[string]any{"name": ""}},
		{"名称为上级目录", file.ID, map[string]any{"name": ".."}},
		{"目标目录不存在", file.ID, map[string]any{"path": "/不存在"}},
		{"目标路径含上级目录段", file.ID, map[string]any{"path": "/a/../b"}},
		{"目标不是目录", file.ID, map[string]any{"path": "/a.png"}},
		{"目录移入自身", dir.ID, map[string]any{"path": "/d"}},
		{"目录移入子目录", dir.ID, map[string]any{"path": "/d/sub"}},
		{"无更新字段", file.ID, map[string]any{}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			rec := request(t, srv, http.MethodPatch, "/api/resources/"+tc.id, tc.body, access)
			if rec.Code != http.StatusBadRequest {
				t.Errorf("状态码 = %d, 期望 400, 响应: %s", rec.Code, rec.Body.String())
			}
		})
	}

	missing := request(t, srv, http.MethodPatch, "/api/resources/deadbeef",
		map[string]any{"name": "x.png"}, access)
	if missing.Code != http.StatusNotFound {
		t.Errorf("不存在状态码 = %d, 期望 404", missing.Code)
	}
}

func TestDeleteResource(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "root", "adminpass", "admin")
	ctx := context.Background()

	file := seedFile(t, srv, "/素材/logo.png", "x")
	trashAbs := filepath.Join(srv.cfg.DataDir, config.TrashDirName, file.ID)

	rec := request(t, srv, http.MethodDelete, "/api/resources/"+file.ID, nil, access)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("状态码 = %d, 期望 204, 响应: %s", rec.Code, rec.Body.String())
	}

	mustExist(t, trashAbs)
	mustNotExist(t, srv.absPath("/素材/logo.png"))

	if _, err := srv.store.GetByID(ctx, file.ID); err == nil {
		t.Error("删除后记录仍可读取")
	}
	list := request(t, srv, http.MethodGet, "/api/resources?path=/素材", nil, access)
	if decodeBody(t, list)["total"] != float64(0) {
		t.Errorf("删除后列表仍包含资源: %s", list.Body.String())
	}

	// 原路径释放，可重新上传同名文件。
	seedFile(t, srv, "/素材/logo.png", "y")
	mustExist(t, srv.absPath("/素材/logo.png"))

	if rec := request(t, srv, http.MethodDelete, "/api/resources/deadbeef", nil, access); rec.Code != http.StatusNotFound {
		t.Errorf("不存在状态码 = %d, 期望 404", rec.Code)
	}
}

func TestDeleteDirectoryTree(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "root", "adminpass", "admin")
	ctx := context.Background()

	dir := seedDir(t, srv, "/素材")
	seedDir(t, srv, "/素材/活动")
	inner := seedFile(t, srv, "/素材/活动/海报.png", "x")

	rec := request(t, srv, http.MethodDelete, "/api/resources/"+dir.ID, nil, access)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("状态码 = %d, 期望 204", rec.Code)
	}

	// 整树平移（决策 8）。
	mustExist(t, filepath.Join(srv.cfg.DataDir, config.TrashDirName, dir.ID, "活动", "海报.png"))
	mustNotExist(t, srv.absPath("/素材"))

	if _, err := srv.store.GetByID(ctx, inner.ID); err == nil {
		t.Error("子资源记录未被标记删除")
	}
}

func TestBatchDelete(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	first := seedFile(t, srv, "/a.png", "x")
	second := seedFile(t, srv, "/b.png", "y")

	rec := request(t, srv, http.MethodPost, "/api/resources/batch", map[string]any{
		"action": "delete",
		"ids":    []string{first.ID, "deadbeef", second.ID},
	}, access)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 期望 200, 响应: %s", rec.Code, rec.Body.String())
	}

	body := decodeBody(t, rec)
	if body["succeeded"] != float64(2) || body["failed"] != float64(1) {
		t.Errorf("计数 = %v / %v, 期望 2 / 1", body["succeeded"], body["failed"])
	}
	results, _ := body["results"].([]any)
	if len(results) != 3 {
		t.Fatalf("results 数量 = %d, 期望 3", len(results))
	}
	first0 := results[0].(map[string]any)
	second1 := results[1].(map[string]any)
	third2 := results[2].(map[string]any)
	if first0["ok"] != true || first0["id"] != first.ID {
		t.Errorf("第一项 = %v", first0)
	}
	if second1["ok"] != false || second1["error"] != "资源不存在" {
		t.Errorf("第二项 = %v", second1)
	}
	if third2["ok"] != true {
		t.Errorf("第三项 = %v, 失败项不应影响其他项", third2)
	}
}

func TestBatchMove(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	seedDir(t, srv, "/目标")
	first := seedFile(t, srv, "/a.png", "x")
	second := seedFile(t, srv, "/b.png", "y")

	rec := request(t, srv, http.MethodPost, "/api/resources/batch", map[string]any{
		"action":      "move",
		"ids":         []string{first.ID, second.ID},
		"target_path": "/目标",
	}, access)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}
	if decodeBody(t, rec)["succeeded"] != float64(2) {
		t.Errorf("成功数 = %v", decodeBody(t, rec)["succeeded"])
	}
	mustExist(t, srv.absPath("/目标/a.png"))
	mustExist(t, srv.absPath("/目标/b.png"))

	// 目标目录不存在时逐项失败，整体仍返回 200。
	fail := request(t, srv, http.MethodPost, "/api/resources/batch", map[string]any{
		"action":      "move",
		"ids":         []string{first.ID},
		"target_path": "/不存在",
	}, access)
	if fail.Code != http.StatusOK {
		t.Errorf("整体状态码 = %d, 期望 200", fail.Code)
	}
	if decodeBody(t, fail)["failed"] != float64(1) {
		t.Errorf("失败数 = %v", decodeBody(t, fail)["failed"])
	}
}

func TestBatchTag(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "root", "adminpass", "admin")

	file := seedFile(t, srv, "/a.png", "x", "原有")

	rec := request(t, srv, http.MethodPost, "/api/resources/batch", map[string]any{
		"action": "tag",
		"ids":    []string{file.ID},
		"tags":   []string{"新增", "原有"},
	}, access)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}

	got, err := srv.store.GetByID(context.Background(), file.ID)
	if err != nil {
		t.Fatalf("读取资源失败: %v", err)
	}
	// 追加而非替换，规范化后去重。
	if len(got.Tags) != 2 || got.Tags[0] != "原有" || got.Tags[1] != "新增" {
		t.Errorf("标签 = %v, 期望 [原有 新增]", got.Tags)
	}
}

func TestBatchInvalid(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "root", "adminpass", "admin")
	file := seedFile(t, srv, "/a.png", "x")

	cases := []map[string]any{
		{"action": "explode", "ids": []string{file.ID}},
		{"action": "delete", "ids": []string{}},
		{"action": "move", "ids": []string{file.ID}},
		{"action": "tag", "ids": []string{file.ID}},
	}
	for _, body := range cases {
		rec := request(t, srv, http.MethodPost, "/api/resources/batch", body, access)
		if rec.Code != http.StatusBadRequest {
			t.Errorf("请求 %v 状态码 = %d, 期望 400", body, rec.Code)
		}
	}
}

// TestResourcePermissions 覆盖权限分级：读接口所有登录用户可用，写接口仅管理员。
func TestResourcePermissions(t *testing.T) {
	srv, au, _ := newTestServer(t)
	userAccess, _ := loginAs(t, srv, au, "alice", "secret123", "user")
	adminAccess, _ := loginAs(t, srv, au, "root", "adminpass", "admin")
	file := seedFile(t, srv, "/a.png", "x")

	if rec := request(t, srv, http.MethodGet, "/api/resources", nil, userAccess); rec.Code != http.StatusOK {
		t.Errorf("普通用户读列表状态码 = %d, 期望 200", rec.Code)
	}
	if rec := request(t, srv, http.MethodGet, "/api/resources/"+file.ID, nil, userAccess); rec.Code != http.StatusOK {
		t.Errorf("普通用户读详情状态码 = %d, 期望 200", rec.Code)
	}

	writeRequests := []struct {
		method string
		path   string
		body   any
	}{
		{http.MethodPatch, "/api/resources/" + file.ID, map[string]any{"name": "b.png"}},
		{http.MethodDelete, "/api/resources/" + file.ID, nil},
		{http.MethodPost, "/api/resources/batch", map[string]any{"action": "delete", "ids": []string{file.ID}}},
	}
	for _, req := range writeRequests {
		if rec := request(t, srv, req.method, req.path, req.body, userAccess); rec.Code != http.StatusForbidden {
			t.Errorf("普通用户 %s %s 状态码 = %d, 期望 403", req.method, req.path, rec.Code)
		}
		if rec := request(t, srv, req.method, req.path, req.body, ""); rec.Code != http.StatusUnauthorized {
			t.Errorf("无 token %s %s 状态码 = %d, 期望 401", req.method, req.path, rec.Code)
		}
	}

	// 越权请求不应改动任何状态。
	mustExist(t, srv.absPath("/a.png"))
	if rec := request(t, srv, http.MethodGet, "/api/resources/"+file.ID, nil, adminAccess); rec.Code != http.StatusOK {
		t.Errorf("管理员读详情状态码 = %d", rec.Code)
	}
}
