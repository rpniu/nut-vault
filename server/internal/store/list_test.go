package store

import (
	"context"
	"errors"
	"testing"
	"time"

	"nutvault/internal/model"
)

// idsOf 提取结果中的资源 ID，便于比对顺序。
func idsOf(items []*model.Resource) []string {
	out := make([]string, len(items))
	for i, r := range items {
		out[i] = r.ID
	}
	return out
}

func equalIDs(got []string, want ...string) bool {
	if len(got) != len(want) {
		return false
	}
	for i := range got {
		if got[i] != want[i] {
			return false
		}
	}
	return true
}

// seedRoot 写入一组根目录下的目录与文件。
func seedRoot(t *testing.T, s *Store) {
	t.Helper()
	mustCreate(t, s, newDir("dirB", "/b_dir"))
	mustCreate(t, s, newDir("dirA", "/a_dir"))
	mustCreate(t, s, newFile("fZ", "/z.txt"))
	mustCreate(t, s, newFile("fA", "/a.txt"))
	mustCreate(t, s, newFile("fM", "/M.txt"))
}

// TestListDirectoryOrder 覆盖默认排序：目录恒在前，名称按 NOCASE 升序。
func TestListDirectoryOrder(t *testing.T) {
	s := openTestStore(t)
	seedRoot(t, s)

	res, err := s.List(context.Background(), ListParams{Path: "/"})
	if err != nil {
		t.Fatalf("List 失败: %v", err)
	}
	if !equalIDs(idsOf(res.Items), "dirA", "dirB", "fA", "fM", "fZ") {
		t.Errorf("顺序 = %v, 期望 [dirA dirB fA fM fZ]", idsOf(res.Items))
	}
	if res.Total != 5 || res.HasMore || res.NextCursor != "" {
		t.Errorf("total = %d, has_more = %v, cursor = %q", res.Total, res.HasMore, res.NextCursor)
	}
}

func TestListSortVariants(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()
	base := time.Date(2026, 12, 6, 10, 0, 0, 0, time.UTC)

	mustCreate(t, s, newDir("d1", "/dir"))
	mustCreate(t, s, newFileAt("f1", "/small.txt", base.Add(3*time.Hour), 100))
	mustCreate(t, s, newFileAt("f2", "/large.txt", base.Add(1*time.Hour), 900))
	mustCreate(t, s, newFileAt("f3", "/medium.txt", base.Add(2*time.Hour), 500))

	cases := []struct {
		name  string
		sort  string
		order string
		want  []string
	}{
		{"大小升序，目录在前", SortSize, OrderAsc, []string{"d1", "f1", "f3", "f2"}},
		{"大小降序，目录仍在前", SortSize, OrderDesc, []string{"d1", "f2", "f3", "f1"}},
		{"时间升序", SortModified, OrderAsc, []string{"d1", "f2", "f3", "f1"}},
		{"时间降序", SortModified, OrderDesc, []string{"d1", "f1", "f3", "f2"}},
		{"名称降序", SortName, OrderDesc, []string{"d1", "f1", "f3", "f2"}},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			res, err := s.List(ctx, ListParams{Path: "/", Sort: tc.sort, Order: tc.order})
			if err != nil {
				t.Fatalf("List 失败: %v", err)
			}
			if !equalIDs(idsOf(res.Items), tc.want...) {
				t.Errorf("顺序 = %v, 期望 %v", idsOf(res.Items), tc.want)
			}
		})
	}
}

// TestListPagination 覆盖游标分页的三页边界：不重不漏，末页游标为空。
func TestListPagination(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	for _, id := range []string{"f1", "f2", "f3", "f4", "f5"} {
		mustCreate(t, s, newFile(id, "/"+id+".txt"))
	}

	first, err := s.List(ctx, ListParams{Path: "/", Limit: 2})
	if err != nil {
		t.Fatalf("首页查询失败: %v", err)
	}
	if !equalIDs(idsOf(first.Items), "f1", "f2") {
		t.Errorf("首页 = %v, 期望 [f1 f2]", idsOf(first.Items))
	}
	if !first.HasMore || first.NextCursor == "" || first.Total != 5 {
		t.Errorf("首页 has_more = %v, cursor = %q, total = %d", first.HasMore, first.NextCursor, first.Total)
	}

	second, err := s.List(ctx, ListParams{Path: "/", Limit: 2, Cursor: first.NextCursor})
	if err != nil {
		t.Fatalf("第二页查询失败: %v", err)
	}
	if !equalIDs(idsOf(second.Items), "f3", "f4") {
		t.Errorf("第二页 = %v, 期望 [f3 f4]", idsOf(second.Items))
	}
	if !second.HasMore || second.Total != 5 {
		t.Errorf("第二页 has_more = %v, total = %d", second.HasMore, second.Total)
	}

	third, err := s.List(ctx, ListParams{Path: "/", Limit: 2, Cursor: second.NextCursor})
	if err != nil {
		t.Fatalf("第三页查询失败: %v", err)
	}
	if !equalIDs(idsOf(third.Items), "f5") {
		t.Errorf("第三页 = %v, 期望 [f5]", idsOf(third.Items))
	}
	if third.HasMore || third.NextCursor != "" {
		t.Errorf("末页 has_more = %v, cursor = %q, 期望 false 与空", third.HasMore, third.NextCursor)
	}
}

// TestListPaginationEqualKeys 覆盖排序键完全相同时靠 ID 继续翻页。
func TestListPaginationEqualKeys(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()
	at := time.Date(2026, 12, 6, 10, 0, 0, 0, time.UTC)

	for _, id := range []string{"a", "b", "c", "d"} {
		mustCreate(t, s, newFileAt(id, "/"+id+".txt", at, 100))
	}

	seen := map[string]int{}
	cursor := ""
	for page := 0; page < 10; page++ {
		res, err := s.List(ctx, ListParams{Path: "/", Limit: 1, Sort: SortSize, Cursor: cursor})
		if err != nil {
			t.Fatalf("第 %d 页查询失败: %v", page+1, err)
		}
		for _, id := range idsOf(res.Items) {
			seen[id]++
		}
		if !res.HasMore {
			break
		}
		cursor = res.NextCursor
	}

	if len(seen) != 4 {
		t.Errorf("翻页覆盖 %d 条, 期望 4 条", len(seen))
	}
	for id, n := range seen {
		if n != 1 {
			t.Errorf("资源 %s 出现 %d 次, 期望 1 次", id, n)
		}
	}
}

// TestListPaginationDescending 覆盖降序翻页方向。
func TestListPaginationDescending(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	for _, id := range []string{"f1", "f2", "f3"} {
		mustCreate(t, s, newFile(id, "/"+id+".txt"))
	}

	first, err := s.List(ctx, ListParams{Path: "/", Limit: 2, Order: OrderDesc})
	if err != nil {
		t.Fatalf("首页查询失败: %v", err)
	}
	if !equalIDs(idsOf(first.Items), "f3", "f2") {
		t.Errorf("降序首页 = %v, 期望 [f3 f2]", idsOf(first.Items))
	}

	second, err := s.List(ctx, ListParams{Path: "/", Limit: 2, Order: OrderDesc, Cursor: first.NextCursor})
	if err != nil {
		t.Fatalf("第二页查询失败: %v", err)
	}
	if !equalIDs(idsOf(second.Items), "f1") {
		t.Errorf("降序第二页 = %v, 期望 [f1]", idsOf(second.Items))
	}
	if second.HasMore {
		t.Error("降序末页 has_more 应为 false")
	}
}

func TestListCursorInvalid(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()
	mustCreate(t, s, newFile("f1", "/a.txt"))
	mustCreate(t, s, newFile("f2", "/b.txt"))

	if _, err := s.List(ctx, ListParams{Path: "/", Limit: 1, Cursor: "not-base64!!"}); !errors.Is(err, ErrInvalidCursor) {
		t.Errorf("非法编码游标错误 = %v, 期望 ErrInvalidCursor", err)
	}
	if _, err := s.List(ctx, ListParams{Path: "/", Limit: 1, Cursor: "eyJpZCI6ImYxIn0="}); !errors.Is(err, ErrInvalidCursor) {
		t.Errorf("结构不符的游标错误 = %v, 期望 ErrInvalidCursor", err)
	}

	first, err := s.List(ctx, ListParams{Path: "/", Limit: 1})
	if err != nil {
		t.Fatalf("首页查询失败: %v", err)
	}
	// 游标与排序条件绑定，排序字段变化后旧游标失效。
	if _, err := s.List(ctx, ListParams{Path: "/", Limit: 1, Sort: SortSize, Cursor: first.NextCursor}); !errors.Is(err, ErrInvalidCursor) {
		t.Errorf("跨排序复用游标错误 = %v, 期望 ErrInvalidCursor", err)
	}
	if _, err := s.List(ctx, ListParams{Path: "/", Limit: 1, Order: OrderDesc, Cursor: first.NextCursor}); !errors.Is(err, ErrInvalidCursor) {
		t.Errorf("跨顺序复用游标错误 = %v, 期望 ErrInvalidCursor", err)
	}
}

func TestListInvalidParams(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	cases := []struct {
		name   string
		params ListParams
	}{
		{"未知排序字段", ListParams{Sort: "size_desc"}},
		{"未知排序顺序", ListParams{Order: "up"}},
		{"limit 超过上限", ListParams{Limit: MaxLimit + 1}},
		{"limit 为负", ListParams{Limit: -1}},
		{"路径含上级目录段", ListParams{Path: "/a/../b"}},
		{"路径含非法字符", ListParams{Path: "/a:b"}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if _, err := s.List(ctx, tc.params); !errors.Is(err, ErrInvalidParam) {
				t.Errorf("错误 = %v, 期望 ErrInvalidParam", err)
			}
		})
	}

	// limit 为 0 表示使用默认值。
	if _, err := s.List(ctx, ListParams{Limit: 0}); err != nil {
		t.Errorf("limit 为 0 时应使用默认值, err = %v", err)
	}
}

func TestListItemCount(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newDir("d1", "/素材"))
	mustCreate(t, s, newDir("d2", "/空目录"))
	mustCreate(t, s, newDir("d3", "/素材/子"))
	mustCreate(t, s, newFile("f1", "/素材/a.png"))
	mustCreate(t, s, newFile("f2", "/素材/b.png"))
	mustCreate(t, s, newFile("f3", "/素材/子/c.png"))

	res, err := s.List(ctx, ListParams{Path: "/"})
	if err != nil {
		t.Fatalf("List 失败: %v", err)
	}

	counts := map[string]int{}
	for _, r := range res.Items {
		if r.IsDir() {
			if r.ItemCount == nil {
				t.Errorf("目录 %s 缺少 item_count", r.Path)
				continue
			}
			counts[r.Path] = *r.ItemCount
		} else if r.ItemCount != nil {
			t.Errorf("文件 %s 不应带 item_count", r.Path)
		}
	}
	if counts["/素材"] != 3 {
		t.Errorf("/素材 item_count = %d, 期望 3", counts["/素材"])
	}
	if counts["/空目录"] != 0 {
		t.Errorf("/空目录 item_count = %d, 期望 0", counts["/空目录"])
	}
}

// TestListOnlyDirectChildren 覆盖只列当前层直接子项（决策 38）。
func TestListOnlyDirectChildren(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newDir("d1", "/素材"))
	mustCreate(t, s, newFile("f1", "/素材/a.png"))
	mustCreate(t, s, newFile("f2", "/素材/子/b.png"))

	res, err := s.List(ctx, ListParams{Path: "/素材"})
	if err != nil {
		t.Fatalf("List 失败: %v", err)
	}
	if !equalIDs(idsOf(res.Items), "f1") {
		t.Errorf("子项 = %v, 期望仅直接子项 [f1]", idsOf(res.Items))
	}
	if res.Total != 1 {
		t.Errorf("total = %d, 期望 1", res.Total)
	}
}

// TestListExcludesDeleted 覆盖软删除资源不出现在列表中。
func TestListExcludesDeleted(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newFile("f1", "/a.png"))
	mustCreate(t, s, newFile("f2", "/b.png"))
	if _, err := s.SoftDeleteTree(ctx, "f2", "admin", "f2", model.Now()); err != nil {
		t.Fatalf("软删除失败: %v", err)
	}

	res, err := s.List(ctx, ListParams{Path: "/"})
	if err != nil {
		t.Fatalf("List 失败: %v", err)
	}
	if !equalIDs(idsOf(res.Items), "f1") || res.Total != 1 {
		t.Errorf("列表 = %v, total = %d, 期望仅 [f1]", idsOf(res.Items), res.Total)
	}
}

// TestListSearchIgnoresPath 覆盖搜索时忽略目录路径，在全库范围查找。
func TestListSearchIgnoresPath(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newDir("d1", "/素材"))
	mustCreate(t, s, newFile("f1", "/素材/logo.png"))
	mustCreate(t, s, newFile("f2", "/归档/logo2.png"))

	q, err := ParseQuery("logo")
	if err != nil {
		t.Fatalf("解析搜索词失败: %v", err)
	}
	res, err := s.List(ctx, ListParams{Path: "/不存在", Query: q})
	if err != nil {
		t.Fatalf("搜索失败: %v", err)
	}
	if res.Total != 2 {
		t.Errorf("搜索命中 %d 条, 期望全库 2 条", res.Total)
	}
}

func TestListTagsLoaded(t *testing.T) {
	s := openTestStore(t)

	r := newFile("f1", "/a.png")
	r.Tags = []string{"素材", "重要"}
	mustCreate(t, s, r)

	res, err := s.List(context.Background(), ListParams{Path: "/"})
	if err != nil {
		t.Fatalf("List 失败: %v", err)
	}
	if len(res.Items) != 1 || len(res.Items[0].Tags) != 2 {
		t.Fatalf("列表标签 = %+v", res.Items)
	}
	if res.Items[0].Tags[0] != "素材" || res.Items[0].Tags[1] != "重要" {
		t.Errorf("标签 = %q", res.Items[0].Tags)
	}
}
