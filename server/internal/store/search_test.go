package store

import (
	"context"
	"errors"
	"reflect"
	"testing"

	"nutvault/internal/model"
)

func TestParseQuery(t *testing.T) {
	cases := []struct {
		name string
		in   string
		want SearchQuery
	}{
		{
			"空串",
			"",
			SearchQuery{},
		},
		{
			"纯空白",
			"   \t ",
			SearchQuery{},
		},
		{
			"文件名",
			"logo",
			SearchQuery{Names: []string{"logo"}},
		},
		{
			"标签",
			"#素材",
			SearchQuery{Tags: []string{"素材"}},
		},
		{
			"标签规范化",
			"#MixedCase",
			SearchQuery{Tags: []string{"mixedcase"}},
		},
		{
			"类型",
			":pdf",
			SearchQuery{Kinds: []string{"pdf"}},
		},
		{
			"类型大小写",
			":PDF",
			SearchQuery{Kinds: []string{"pdf"}},
		},
		{
			"内容短语保留空格",
			`"hello world"`,
			SearchQuery{Contents: []string{"hello world"}},
		},
		{
			"内容短语去首尾空白",
			`"  hello  "`,
			SearchQuery{Contents: []string{"hello"}},
		},
		{
			"组合条件",
			"logo #素材 :pdf",
			SearchQuery{Names: []string{"logo"}, Tags: []string{"素材"}, Kinds: []string{"pdf"}},
		},
		{
			"多个文件名条件",
			"logo banner",
			SearchQuery{Names: []string{"logo", "banner"}},
		},
		{
			"多个内容短语",
			`"hello" "world"`,
			SearchQuery{Contents: []string{"hello", "world"}},
		},
		{
			"符号出现在词中间时按文件名处理",
			"a#b c:d",
			SearchQuery{Names: []string{"a#b", "c:d"}},
		},
		{
			"中文内容短语",
			`"你好 世界"`,
			SearchQuery{Contents: []string{"你好 世界"}},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, err := ParseQuery(tc.in)
			if err != nil {
				t.Fatalf("ParseQuery(%q) 返回错误: %v", tc.in, err)
			}
			if !reflect.DeepEqual(*got, tc.want) {
				t.Errorf("ParseQuery(%q) = %+v, 期望 %+v", tc.in, *got, tc.want)
			}
		})
	}
}

func TestParseQueryInvalid(t *testing.T) {
	// 符号前缀后必须紧跟内容：# 与 : 后出现空白视为语法错误。
	cases := []string{":foo", ":", "#", "#   ", "# 素材", `: "x"`, `"未闭合`, `""`, `"   "`}
	for _, in := range cases {
		if _, err := ParseQuery(in); !errors.Is(err, ErrInvalidQuery) {
			t.Errorf("ParseQuery(%q) 错误 = %v, 期望 ErrInvalidQuery", in, err)
		}
	}
}

func TestSearchQueryIsEmpty(t *testing.T) {
	var nilQuery *SearchQuery
	if !nilQuery.IsEmpty() {
		t.Error("nil 查询应判定为空")
	}
	if !(&SearchQuery{}).IsEmpty() {
		t.Error("无条件查询应判定为空")
	}
	if (&SearchQuery{Names: []string{"a"}}).IsEmpty() {
		t.Error("含条件的查询不应判定为空")
	}
}

// searchIDs 执行搜索并返回命中的资源 ID。
func searchIDs(t *testing.T, s *Store, q string) []string {
	t.Helper()
	parsed, err := ParseQuery(q)
	if err != nil {
		t.Fatalf("解析搜索词 %q 失败: %v", q, err)
	}
	res, err := s.List(context.Background(), ListParams{Query: parsed})
	if err != nil {
		t.Fatalf("搜索 %q 失败: %v", q, err)
	}
	if res.Total != len(res.Items) {
		t.Errorf("搜索 %q 的 total = %d 与返回条数 %d 不一致", q, res.Total, len(res.Items))
	}
	return idsOf(res.Items)
}

func TestSearchByName(t *testing.T) {
	s := openTestStore(t)
	mustCreate(t, s, newFile("f1", "/logo.png"))
	mustCreate(t, s, newFile("f2", "/Logo_Banner.png"))
	mustCreate(t, s, newFile("f3", "/other.txt"))

	if got := searchIDs(t, s, "logo"); !equalIDs(got, "f1", "f2") {
		t.Errorf("logo → %v, 期望 [f1 f2]（大小写不敏感）", got)
	}
	if got := searchIDs(t, s, "LOGO"); !equalIDs(got, "f1", "f2") {
		t.Errorf("LOGO → %v, 期望 [f1 f2]", got)
	}
	if got := searchIDs(t, s, "banner"); !equalIDs(got, "f2") {
		t.Errorf("banner → %v, 期望 [f2]", got)
	}
	if got := searchIDs(t, s, "missing"); len(got) != 0 {
		t.Errorf("missing → %v, 期望空", got)
	}
}

// TestSearchNameWildcardsLiteral 覆盖搜索词中的 % 与 _ 按字面量匹配。
func TestSearchNameWildcardsLiteral(t *testing.T) {
	s := openTestStore(t)
	mustCreate(t, s, newFile("f1", "/100%_done.png"))
	mustCreate(t, s, newFile("f2", "/100X_done.png"))
	mustCreate(t, s, newFile("f3", "/100%Ydone.png"))

	cases := map[string][]string{
		// % 与 _ 按字面量匹配，不作为 LIKE 通配符。
		"100%":  {"f1", "f3"},
		"100_":  {},
		"100%_": {"f1"},
		"%_":    {"f1"},
		"100X":  {"f2"},
		"done":  {"f1", "f3", "f2"},
	}
	for q, want := range cases {
		if got := searchIDs(t, s, q); !equalIDs(got, want...) {
			t.Errorf("搜索 %q → %v, 期望 %v", q, got, want)
		}
	}
}

// TestSearchByTagExact 覆盖标签精确匹配。
func TestSearchByTagExact(t *testing.T) {
	s := openTestStore(t)

	a := newFile("f1", "/a.png")
	a.Tags = []string{"素材", "重要"}
	mustCreate(t, s, a)

	b := newFile("f2", "/b.png")
	b.Tags = []string{"素材库"}
	mustCreate(t, s, b)

	c := newFile("f3", "/c.png")
	c.Tags = []string{"素材"}
	mustCreate(t, s, c)

	if got := searchIDs(t, s, "#素材"); !equalIDs(got, "f1", "f3") {
		t.Errorf("#素材 → %v, 期望 [f1 f3]，不应命中「素材库」", got)
	}
	if got := searchIDs(t, s, "#素材库"); !equalIDs(got, "f2") {
		t.Errorf("#素材库 → %v, 期望 [f2]", got)
	}
	if got := searchIDs(t, s, "#素材 #重要"); !equalIDs(got, "f1") {
		t.Errorf("#素材 #重要 → %v, 期望 [f1]", got)
	}
	// 标签含空格时无法用 # 语法表达：空白会把它切成标签与文件名两个条件。
	q, err := ParseQuery("#素 材")
	if err != nil {
		t.Fatalf("解析 #素 材 失败: %v", err)
	}
	if len(q.Tags) != 1 || q.Tags[0] != "素" || len(q.Names) != 1 || q.Names[0] != "材" {
		t.Errorf("#素 材 解析为 %+v, 期望标签 [素] 与文件名 [材]", *q)
	}
}

func TestSearchByKind(t *testing.T) {
	s := openTestStore(t)
	mustCreate(t, s, newFile("f1", "/a.png"))
	mustCreate(t, s, newFile("f2", "/b.pdf"))
	mustCreate(t, s, newFile("f3", "/c.zip"))
	mustCreate(t, s, newFile("f4", "/d.bin"))

	if got := searchIDs(t, s, ":image"); !equalIDs(got, "f1") {
		t.Errorf(":image → %v, 期望 [f1]", got)
	}
	if got := searchIDs(t, s, ":pdf"); !equalIDs(got, "f2") {
		t.Errorf(":pdf → %v, 期望 [f2]", got)
	}
	if got := searchIDs(t, s, ":archive"); !equalIDs(got, "f3") {
		t.Errorf(":archive → %v, 期望 [f3]", got)
	}
	if got := searchIDs(t, s, ":other"); !equalIDs(got, "f4") {
		t.Errorf(":other → %v, 期望 [f4]", got)
	}
	if got := searchIDs(t, s, ":image :pdf"); len(got) != 0 {
		t.Errorf(":image :pdf → %v, 期望空（AND 关系）", got)
	}
}

func TestSearchByContent(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newFile("f1", "/notes.txt"))
	mustCreate(t, s, newFile("f2", "/readme.md"))
	mustCreate(t, s, newFile("f3", "/image.png"))

	if err := s.SetContent(ctx, "f1", "hello world 你好世界"); err != nil {
		t.Fatalf("写入内容索引失败: %v", err)
	}
	if err := s.SetContent(ctx, "f2", "Hello NutVault readme"); err != nil {
		t.Fatalf("写入内容索引失败: %v", err)
	}

	cases := map[string][]string{
		`"hello world"`: {"f1"},
		`"world"`:       {"f1"},
		`"hello"`:       {"f1", "f2"},
		`"HELLO"`:       {"f1", "f2"},
		`"lo wo"`:       {"f1"},
		`"nutvault"`:    {"f2"},
		// 少于 3 个字符的查询走 LIKE 兜底。
		`"hi"`:     {},
		`"你好"`:     {"f1"},
		`"世界"`:     {"f1"},
		`"你好世"`:    {"f1"},
		`"readme"`: {"f2"},
		// 未建立内容索引的文件不参与内容搜索。
		`"image"`: {},
	}
	for q, want := range cases {
		if got := searchIDs(t, s, q); !equalIDs(got, want...) {
			t.Errorf("搜索 %q → %v, 期望 %v", q, got, want)
		}
	}

	// 短词兜底应能命中真实短词。
	if err := s.SetContent(ctx, "f3", "hi there"); err != nil {
		t.Fatalf("写入内容索引失败: %v", err)
	}
	if got := searchIDs(t, s, `"hi"`); !equalIDs(got, "f3") {
		t.Errorf(`"hi" → %v, 期望 [f3]`, got)
	}
}

// TestSearchContentWithFTSChars 覆盖内容短语含 FTS5 语法字符时不报错。
func TestSearchContentWithFTSChars(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newFile("f1", "/a.txt"))
	if err := s.SetContent(ctx, "f1", `say "hello" (world) -test* AND OR NOT`); err != nil {
		t.Fatalf("写入内容索引失败: %v", err)
	}

	for _, q := range []string{`"hello"`, `"world"`, `"test"`, `"AND OR"`, `"-test"`} {
		if _, err := ParseQuery(q); err != nil {
			t.Fatalf("解析 %q 失败: %v", q, err)
		}
		if got := searchIDs(t, s, q); !equalIDs(got, "f1") {
			t.Errorf("搜索 %q → %v, 期望 [f1]", q, got)
		}
	}
}

// TestSearchContentWildcardsLiteral 覆盖短内容词的 % 与 _ 按字面量匹配。
func TestSearchContentWildcardsLiteral(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newFile("f1", "/a.txt"))
	mustCreate(t, s, newFile("f2", "/b.txt"))
	if err := s.SetContent(ctx, "f1", "100%_done"); err != nil {
		t.Fatalf("写入内容索引失败: %v", err)
	}
	if err := s.SetContent(ctx, "f2", "100X_done"); err != nil {
		t.Fatalf("写入内容索引失败: %v", err)
	}

	if got := searchIDs(t, s, `"%_"`); !equalIDs(got, "f1") {
		t.Errorf(`"%%_" → %v, 期望 [f1]`, got)
	}
	if got := searchIDs(t, s, `"100%"`); !equalIDs(got, "f1") {
		t.Errorf(`"100%%" → %v, 期望 [f1]`, got)
	}
}

func TestSearchCombinedConditions(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	a := newFile("f1", "/logo.png")
	a.Tags = []string{"素材"}
	mustCreate(t, s, a)

	b := newFile("f2", "/logo.pdf")
	b.Tags = []string{"素材"}
	mustCreate(t, s, b)

	c := newFile("f3", "/banner.png")
	c.Tags = []string{"素材"}
	mustCreate(t, s, c)

	d := newFile("f4", "/logo2.png")
	mustCreate(t, s, d)

	if err := s.SetContent(ctx, "f1", "brand logo guideline"); err != nil {
		t.Fatalf("写入内容索引失败: %v", err)
	}

	if got := searchIDs(t, s, "logo #素材"); !equalIDs(got, "f2", "f1") {
		t.Errorf("logo #素材 → %v, 期望 [f2 f1]（按名称排序）", got)
	}
	if got := searchIDs(t, s, "logo #素材 :image"); !equalIDs(got, "f1") {
		t.Errorf("logo #素材 :image → %v, 期望 [f1]", got)
	}
	if got := searchIDs(t, s, `logo #素材 "guideline"`); !equalIDs(got, "f1") {
		t.Errorf(`logo #素材 "guideline" → %v, 期望 [f1]`, got)
	}
	if got := searchIDs(t, s, `logo "missing content"`); len(got) != 0 {
		t.Errorf("内容条件不满足时 → %v, 期望空", got)
	}
}

// TestSearchIncludesDirs 覆盖目录参与文件名与标签搜索（决策 41）。
func TestSearchIncludesDirs(t *testing.T) {
	s := openTestStore(t)

	d := newDir("d1", "/活动素材")
	d.Tags = []string{"归档"}
	mustCreate(t, s, d)
	mustCreate(t, s, newFile("f1", "/活动素材/活动海报.png"))

	if got := searchIDs(t, s, "活动"); !equalIDs(got, "d1", "f1") {
		t.Errorf("活动 → %v, 期望目录与文件 [d1 f1]", got)
	}
	if got := searchIDs(t, s, "#归档"); !equalIDs(got, "d1") {
		t.Errorf("#归档 → %v, 期望 [d1]", got)
	}
	// 目录没有内容索引，不参与内容搜索。
	if got := searchIDs(t, s, `"活动"`); len(got) != 0 {
		t.Errorf(`"活动" → %v, 期望空`, got)
	}
}

func TestSearchExcludesDeleted(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	mustCreate(t, s, newFile("f1", "/logo.png"))
	mustCreate(t, s, newFile("f2", "/logo2.png"))
	if _, err := s.SoftDeleteTree(ctx, "f2", "admin", "f2", model.Now()); err != nil {
		t.Fatalf("软删除失败: %v", err)
	}

	if got := searchIDs(t, s, "logo"); !equalIDs(got, "f1") {
		t.Errorf("logo → %v, 期望仅未删除的 [f1]", got)
	}
}

func TestSearchSortAndPaging(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()

	for _, id := range []string{"f1", "f2", "f3"} {
		mustCreate(t, s, newFile(id, "/logo"+id+".png"))
	}

	q, err := ParseQuery("logo")
	if err != nil {
		t.Fatalf("解析搜索词失败: %v", err)
	}

	first, err := s.List(ctx, ListParams{Query: q, Limit: 2})
	if err != nil {
		t.Fatalf("搜索首页失败: %v", err)
	}
	if !equalIDs(idsOf(first.Items), "f1", "f2") || !first.HasMore || first.Total != 3 {
		t.Errorf("首页 = %v, has_more = %v, total = %d", idsOf(first.Items), first.HasMore, first.Total)
	}

	second, err := s.List(ctx, ListParams{Query: q, Limit: 2, Cursor: first.NextCursor})
	if err != nil {
		t.Fatalf("搜索第二页失败: %v", err)
	}
	if !equalIDs(idsOf(second.Items), "f3") || second.HasMore {
		t.Errorf("第二页 = %v, has_more = %v", idsOf(second.Items), second.HasMore)
	}
}
