package store

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"nutvault/internal/model"
)

// openTestStore 打开仅供当前测试使用的内存库。
func openTestStore(t *testing.T) *Store {
	t.Helper()
	name := "test-" + strings.ReplaceAll(t.Name(), "/", "-")
	s, err := OpenMemory(name)
	if err != nil {
		t.Fatalf("打开内存库失败: %v", err)
	}
	t.Cleanup(func() { s.Close() })
	return s
}

// newFile 构造一条文件资源记录。
func newFile(id, path string) *model.Resource {
	return newFileAt(id, path, model.Now(), 0)
}

// newFileAt 构造指定更新时间与大小的文件资源记录。
func newFileAt(id, path string, updated time.Time, size int64) *model.Resource {
	return &model.Resource{
		ID:         id,
		Type:       model.TypeFile,
		Name:       model.BaseName(path),
		Path:       path,
		ParentPath: model.ParentPath(path),
		Kind:       model.KindOf(path),
		MIME:       model.MIMEOf(path),
		Size:       size,
		CreatedAt:  updated,
		UpdatedAt:  updated,
		Tags:       []string{},
	}
}

// newDir 构造一条目录资源记录。
func newDir(id, path string) *model.Resource {
	now := model.Now()
	return &model.Resource{
		ID:         id,
		Type:       model.TypeDir,
		Name:       model.BaseName(path),
		Path:       path,
		ParentPath: model.ParentPath(path),
		CreatedAt:  now,
		UpdatedAt:  now,
		Tags:       []string{},
	}
}

func mustCreate(t *testing.T, s *Store, r *model.Resource) {
	t.Helper()
	if err := s.Create(context.Background(), r); err != nil {
		t.Fatalf("创建资源 %s 失败: %v", r.Path, err)
	}
}

func TestCreateAndGet(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	r := newFile("id1", "/素材/logo.png")
	r.Tags = []string{" 素材 ", "Important", "素材"}
	r.Hash = model.HashPrefix + "abc"
	mustCreate(t, s, r)

	got, err := s.GetByID(ctx, "id1")
	if err != nil {
		t.Fatalf("GetByID 失败: %v", err)
	}
	if got.Path != "/素材/logo.png" || got.Name != "logo.png" || got.ParentPath != "/素材" {
		t.Errorf("读取结果路径字段不符: %+v", got)
	}
	if got.Kind != model.KindImage || got.MIME != "image/png" {
		t.Errorf("类别 = %q, MIME = %q", got.Kind, got.MIME)
	}
	// 标签写入前统一规范化并去重。
	if len(got.Tags) != 2 || got.Tags[0] != "important" || got.Tags[1] != "素材" {
		t.Errorf("标签 = %q, 期望 [important 素材]", got.Tags)
	}

	byPath, err := s.GetByPath(ctx, "/素材/logo.png")
	if err != nil || byPath.ID != "id1" {
		t.Errorf("GetByPath = %+v, err = %v", byPath, err)
	}
}

func TestGetNotFound(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	if _, err := s.GetByID(ctx, "missing"); !errors.Is(err, ErrNotFound) {
		t.Errorf("GetByID 错误 = %v, 期望 ErrNotFound", err)
	}
	if _, err := s.GetByPath(ctx, "/missing"); !errors.Is(err, ErrNotFound) {
		t.Errorf("GetByPath 错误 = %v, 期望 ErrNotFound", err)
	}
	if _, err := s.FindByHash(ctx, ""); !errors.Is(err, ErrNotFound) {
		t.Errorf("FindByHash 空哈希错误 = %v, 期望 ErrNotFound", err)
	}
}

func TestCreateConflict(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newFile("id1", "/a.png"))
	if err := s.Create(ctx, newFile("id2", "/a.png")); !errors.Is(err, ErrConflict) {
		t.Errorf("同路径创建错误 = %v, 期望 ErrConflict", err)
	}

	// 软删除后原路径释放，可重新创建（还原时才可能出现占用冲突，决策 35）。
	if _, err := s.SoftDeleteTree(ctx, "id1", "admin", "id1", model.Now()); err != nil {
		t.Fatalf("软删除失败: %v", err)
	}
	mustCreate(t, s, newFile("id3", "/a.png"))
}

func TestFindByHash(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	r := newFile("id1", "/a.png")
	r.Hash = model.HashPrefix + "deadbeef"
	mustCreate(t, s, r)

	got, err := s.FindByHash(ctx, model.HashPrefix+"deadbeef")
	if err != nil || got.ID != "id1" {
		t.Errorf("FindByHash = %+v, err = %v", got, err)
	}
	if _, err := s.FindByHash(ctx, model.HashPrefix+"other"); !errors.Is(err, ErrNotFound) {
		t.Errorf("未命中哈希错误 = %v, 期望 ErrNotFound", err)
	}
}

func TestUpdate(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	r := newFile("id1", "/素材/logo.png")
	r.Tags = []string{"old"}
	mustCreate(t, s, r)
	if err := s.SetContent(ctx, "id1", "hello world"); err != nil {
		t.Fatalf("写入内容索引失败: %v", err)
	}

	r.Name = "brand.png"
	r.Path = "/归档/brand.png"
	r.ParentPath = "/归档"
	r.Tags = []string{"New"}
	r.UpdatedAt = model.Now()
	if err := s.Update(ctx, r); err != nil {
		t.Fatalf("更新失败: %v", err)
	}

	got, err := s.GetByID(ctx, "id1")
	if err != nil {
		t.Fatalf("读取更新结果失败: %v", err)
	}
	if got.Name != "brand.png" || got.Path != "/归档/brand.png" || got.ParentPath != "/归档" {
		t.Errorf("更新后路径字段不符: %+v", got)
	}
	if len(got.Tags) != 1 || got.Tags[0] != "new" {
		t.Errorf("更新后标签 = %q, 期望 [new]", got.Tags)
	}

	// 内容索引在更新后仍然保留。
	q, err := ParseQuery(`"hello world"`)
	if err != nil {
		t.Fatalf("解析搜索词失败: %v", err)
	}
	res, err := s.List(ctx, ListParams{Query: q})
	if err != nil {
		t.Fatalf("搜索失败: %v", err)
	}
	if res.Total != 1 || res.Items[0].ID != "id1" {
		t.Errorf("更新后内容搜索结果 = %d 条, 期望 1 条", res.Total)
	}
}

func TestUpdateConflictAndNotFound(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newFile("id1", "/a.png"))
	mustCreate(t, s, newFile("id2", "/b.png"))

	b := newFile("id2", "/a.png")
	if err := s.Update(ctx, b); !errors.Is(err, ErrConflict) {
		t.Errorf("更新到已占用路径错误 = %v, 期望 ErrConflict", err)
	}

	// 更新自身路径不算冲突。
	a := newFile("id1", "/a.png")
	a.Name = "a2.png"
	if err := s.Update(ctx, a); err != nil {
		t.Errorf("更新自身路径失败: %v", err)
	}

	missing := newFile("id9", "/x.png")
	if err := s.Update(ctx, missing); !errors.Is(err, ErrNotFound) {
		t.Errorf("更新不存在的资源错误 = %v, 期望 ErrNotFound", err)
	}
}

func TestSoftDeleteTree(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newDir("d1", "/素材"))
	mustCreate(t, s, newDir("d2", "/素材/活动"))
	mustCreate(t, s, newFile("f1", "/素材/活动/海报.png"))
	mustCreate(t, s, newFile("f2", "/素材/logo.png"))
	mustCreate(t, s, newFile("f3", "/其他.png"))

	affected, err := s.SoftDeleteTree(ctx, "d1", "admin", "d1", model.Now())
	if err != nil {
		t.Fatalf("软删除失败: %v", err)
	}
	if affected != 4 {
		t.Errorf("标记条数 = %d, 期望 4（目录与三个子孙）", affected)
	}

	for _, id := range []string{"d1", "d2", "f1", "f2"} {
		if _, err := s.GetByID(ctx, id); !errors.Is(err, ErrNotFound) {
			t.Errorf("资源 %s 删除后仍可读取, err = %v", id, err)
		}
	}
	if _, err := s.GetByID(ctx, "f3"); err != nil {
		t.Errorf("范围外的资源被误删: %v", err)
	}
	if list, err := s.ListDescendants(ctx, "/素材"); err != nil || len(list) != 0 {
		t.Errorf("删除后子孙列表 = %d 条, err = %v", len(list), err)
	}
	if _, err := s.SoftDeleteTree(ctx, "d1", "admin", "d1", model.Now()); !errors.Is(err, ErrNotFound) {
		t.Errorf("重复删除错误 = %v, 期望 ErrNotFound", err)
	}
}

// TestSoftDeleteTreeWithLikeChars 覆盖目录名含 LIKE 通配符的情形。
func TestSoftDeleteTreeWithLikeChars(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newDir("d1", "/100%_done"))
	mustCreate(t, s, newFile("f1", "/100%_done/a.png"))
	mustCreate(t, s, newFile("f2", "/100X_done/b.png"))

	if _, err := s.SoftDeleteTree(ctx, "d1", "admin", "d1", model.Now()); err != nil {
		t.Fatalf("软删除失败: %v", err)
	}
	if _, err := s.GetByID(ctx, "f1"); !errors.Is(err, ErrNotFound) {
		t.Errorf("目录内文件未被标记删除, err = %v", err)
	}
	if _, err := s.GetByID(ctx, "f2"); err != nil {
		t.Errorf("名称相近的兄弟目录内容被误删: %v", err)
	}
}

func TestPathExistsAndCountChildren(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newDir("d1", "/素材"))
	mustCreate(t, s, newDir("d3", "/素材/子"))
	mustCreate(t, s, newFile("f1", "/素材/a.png"))
	mustCreate(t, s, newFile("f2", "/素材/b.png"))
	mustCreate(t, s, newFile("f3", "/素材/子/c.png"))

	exists, err := s.PathExists(ctx, "/素材/a.png")
	if err != nil || !exists {
		t.Errorf("PathExists = %v, err = %v", exists, err)
	}
	exists, err = s.PathExists(ctx, "/素材/missing.png")
	if err != nil || exists {
		t.Errorf("PathExists = %v, err = %v", exists, err)
	}

	n, err := s.CountChildren(ctx, "/素材")
	if err != nil || n != 3 {
		t.Errorf("CountChildren = %d, err = %v, 期望 3", n, err)
	}
}

func TestListTags(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	a := newFile("id1", "/a.png")
	a.Tags = []string{"素材", "重要"}
	mustCreate(t, s, a)

	b := newFile("id2", "/b.png")
	b.Tags = []string{"素材"}
	mustCreate(t, s, b)

	// 已删除资源的标签不参与补全。
	c := newFile("id3", "/c.png")
	c.Tags = []string{"废弃"}
	mustCreate(t, s, c)
	if _, err := s.SoftDeleteTree(ctx, "id3", "admin", "id3", model.Now()); err != nil {
		t.Fatalf("软删除失败: %v", err)
	}

	tags, err := s.ListTags(ctx)
	if err != nil {
		t.Fatalf("ListTags 失败: %v", err)
	}
	if len(tags) != 2 || tags[0] != "素材" || tags[1] != "重要" {
		t.Errorf("标签 = %q, 期望 [素材 重要]（按使用次数降序）", tags)
	}
}

func TestSetContentNotFound(t *testing.T) {
	s := openTestStore(t)
	if err := s.SetContent(context.Background(), "missing", "x"); !errors.Is(err, ErrNotFound) {
		t.Errorf("SetContent 错误 = %v, 期望 ErrNotFound", err)
	}
}

// TestSoftDeleteTreeChinesePath 覆盖中文路径下回收站路径的推导。
func TestSoftDeleteTreeChinesePath(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newDir("d1", "/素材"))
	mustCreate(t, s, newDir("d2", "/素材/活动"))
	mustCreate(t, s, newFile("f1", "/素材/活动/海报.png"))

	if _, err := s.SoftDeleteTree(ctx, "d1", "admin", "d1", model.Now()); err != nil {
		t.Fatalf("软删除失败: %v", err)
	}

	want := map[string]string{
		"d1": "d1",
		"d2": "d1/活动",
		"f1": "d1/活动/海报.png",
	}
	for id, wantTrash := range want {
		var trashPath string
		err := s.db.QueryRowContext(ctx,
			`SELECT trash_path FROM resources WHERE id = ?`, id).Scan(&trashPath)
		if err != nil {
			t.Errorf("读取 %s 的回收站路径失败: %v", id, err)
			continue
		}
		if trashPath != wantTrash {
			t.Errorf("%s 的回收站路径 = %q, 期望 %q", id, trashPath, wantTrash)
		}
	}
}

func TestUpdateSubtreePaths(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newDir("d1", "/素材"))
	mustCreate(t, s, newDir("d2", "/素材/活动"))
	mustCreate(t, s, newFile("f1", "/素材/活动/海报.png"))
	mustCreate(t, s, newFile("f2", "/素材/logo.png"))
	mustCreate(t, s, newFile("f3", "/其他.png"))

	// 目录自身由调用方先行更新，本函数只改写子孙。
	self := newDir("d1", "/归档/素材库")
	self.ParentPath = "/归档"
	if err := s.Update(ctx, self); err != nil {
		t.Fatalf("更新目录自身失败: %v", err)
	}

	affected, err := s.UpdateSubtreePaths(ctx, "/素材", "/归档/素材库", model.Now())
	if err != nil {
		t.Fatalf("改写子树路径失败: %v", err)
	}
	if affected != 3 {
		t.Errorf("改写条数 = %d, 期望 3（三个子孙）", affected)
	}

	want := map[string][2]string{
		"d1": {"/归档/素材库", "/归档"},
		"d2": {"/归档/素材库/活动", "/归档/素材库"},
		"f1": {"/归档/素材库/活动/海报.png", "/归档/素材库/活动"},
		"f2": {"/归档/素材库/logo.png", "/归档/素材库"},
		"f3": {"/其他.png", "/"},
	}
	for id, paths := range want {
		r, err := s.GetByID(ctx, id)
		if err != nil {
			t.Errorf("读取 %s 失败: %v", id, err)
			continue
		}
		if r.Path != paths[0] || r.ParentPath != paths[1] {
			t.Errorf("%s 路径 = %q / %q, 期望 %q / %q", id, r.Path, r.ParentPath, paths[0], paths[1])
		}
	}

	// 改写后按新路径可查到。
	if _, err := s.GetByPath(ctx, "/归档/素材库/活动/海报.png"); err != nil {
		t.Errorf("按新路径查询失败: %v", err)
	}
	if _, err := s.GetByPath(ctx, "/素材/logo.png"); !errors.Is(err, ErrNotFound) {
		t.Errorf("旧路径仍可查到, err = %v", err)
	}
}

// TestUpdateSubtreePathsWithLikeChars 覆盖目录名含 LIKE 通配符的情形。
func TestUpdateSubtreePathsWithLikeChars(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newDir("d1", "/100%_done"))
	mustCreate(t, s, newFile("f1", "/100%_done/a.png"))
	mustCreate(t, s, newFile("f2", "/100X_done/b.png"))

	if _, err := s.UpdateSubtreePaths(ctx, "/100%_done", "/归档", model.Now()); err != nil {
		t.Fatalf("改写子树路径失败: %v", err)
	}

	got, err := s.GetByID(ctx, "f1")
	if err != nil || got.Path != "/归档/a.png" {
		t.Errorf("f1 路径 = %+v, err = %v", got, err)
	}
	other, err := s.GetByID(ctx, "f2")
	if err != nil || other.Path != "/100X_done/b.png" {
		t.Errorf("兄弟目录内容被误改: %+v, err = %v", other, err)
	}
}

// TestUpdateSubtreePathsSkipsDeleted 覆盖已删除的子孙不被改写。
func TestUpdateSubtreePathsSkipsDeleted(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newDir("d1", "/素材"))
	mustCreate(t, s, newFile("f1", "/素材/a.png"))
	if _, err := s.SoftDeleteTree(ctx, "f1", "admin", "f1", model.Now()); err != nil {
		t.Fatalf("软删除失败: %v", err)
	}

	affected, err := s.UpdateSubtreePaths(ctx, "/素材", "/归档", model.Now())
	if err != nil {
		t.Fatalf("改写子树路径失败: %v", err)
	}
	if affected != 0 {
		t.Errorf("改写条数 = %d, 期望 0（目录自身不在范围内，唯一子孙已删除）", affected)
	}

	var path string
	if err := s.db.QueryRowContext(ctx, `SELECT path FROM resources WHERE id = 'f1'`).Scan(&path); err != nil {
		t.Fatalf("读取已删除资源失败: %v", err)
	}
	if path != "/素材/a.png" {
		t.Errorf("已删除资源的路径被改写为 %q", path)
	}
}

func TestOpenMemoryIsolated(t *testing.T) {
	first, err := OpenMemory("iso-a")
	if err != nil {
		t.Fatalf("打开第一个内存库失败: %v", err)
	}
	defer first.Close()
	second, err := OpenMemory("iso-b")
	if err != nil {
		t.Fatalf("打开第二个内存库失败: %v", err)
	}
	defer second.Close()

	mustCreate(t, first, newFile("id1", "/a.png"))
	if _, err := second.GetByID(context.Background(), "id1"); !errors.Is(err, ErrNotFound) {
		t.Errorf("两个内存库之间数据串扰, err = %v", err)
	}
}
