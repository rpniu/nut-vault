package model

import "testing"

func TestCleanPath(t *testing.T) {
	valid := map[string]string{
		"":              "/",
		"/":             "/",
		"//":            "/",
		"素材":            "/素材",
		"/素材":           "/素材",
		"/素材/":          "/素材",
		"//素材//活动//":    "/素材/活动",
		"/a/b/c":        "/a/b/c",
		"/a b/c-d_e":    "/a b/c-d_e",
		"/中文/路径/文件.png": "/中文/路径/文件.png",
	}
	for in, want := range valid {
		got, err := CleanPath(in)
		if err != nil {
			t.Errorf("CleanPath(%q) 返回错误: %v", in, err)
			continue
		}
		if got != want {
			t.Errorf("CleanPath(%q) = %q, 期望 %q", in, got, want)
		}
	}

	invalid := []string{
		"/a/./b",
		"/a/../b",
		"/..",
		"/a/..",
		"/a\\b",
		"/a:b",
		"/a*b",
		"/a?b",
		`/a"b`,
		"/a<b",
		"/a>b",
		"/a|b",
		"/a\nb",
		"/a\x00b",
	}
	for _, in := range invalid {
		if got, err := CleanPath(in); err == nil {
			t.Errorf("CleanPath(%q) = %q, 期望返回错误", in, got)
		}
	}
}

func TestParentPath(t *testing.T) {
	cases := map[string]string{
		"/":         "/",
		"/a":        "/",
		"/a/b":      "/a",
		"/a/b/c":    "/a/b",
		"/素材/活动":    "/素材",
		"/素材/活动/海报": "/素材/活动",
	}
	for in, want := range cases {
		if got := ParentPath(in); got != want {
			t.Errorf("ParentPath(%q) = %q, 期望 %q", in, got, want)
		}
	}
}

func TestBaseName(t *testing.T) {
	cases := map[string]string{
		"/":      "",
		"/a":     "a",
		"/a/b":   "b",
		"/素材/活动": "活动",
	}
	for in, want := range cases {
		if got := BaseName(in); got != want {
			t.Errorf("BaseName(%q) = %q, 期望 %q", in, got, want)
		}
	}
}

func TestJoinPath(t *testing.T) {
	cases := []struct {
		parent string
		name   string
		want   string
	}{
		{"/", "logo.png", "/logo.png"},
		{"/素材", "logo.png", "/素材/logo.png"},
		{"/素材/", "logo.png", "/素材/logo.png"},
		{"素材", "logo.png", "/素材/logo.png"},
		{"/素材/活动", "海报.jpg", "/素材/活动/海报.jpg"},
	}
	for _, tc := range cases {
		got, err := JoinPath(tc.parent, tc.name)
		if err != nil {
			t.Errorf("JoinPath(%q, %q) 返回错误: %v", tc.parent, tc.name, err)
			continue
		}
		if got != tc.want {
			t.Errorf("JoinPath(%q, %q) = %q, 期望 %q", tc.parent, tc.name, got, tc.want)
		}
	}

	invalidNames := []string{"", ".", "..", "a/b", "a\\b", "a:b", "a*b", "a\nb"}
	for _, name := range invalidNames {
		if got, err := JoinPath("/素材", name); err == nil {
			t.Errorf("JoinPath(/素材, %q) = %q, 期望返回错误", name, got)
		}
	}

	if got, err := JoinPath("/a/../b", "c"); err == nil {
		t.Errorf("JoinPath(/a/../b, c) = %q, 期望返回错误", got)
	}
}

func TestValidName(t *testing.T) {
	valid := []string{"logo.png", "活动", "a b", "a-b_c.1", "全角名称"}
	for _, name := range valid {
		if err := ValidName(name); err != nil {
			t.Errorf("ValidName(%q) 返回错误: %v", name, err)
		}
	}

	invalid := []string{"", ".", "..", "a/b", "a\\b", "a:b", "a*b", "a?b", `a"b`, "a<b", "a>b", "a|b", "a\tb", "a\x7fb"}
	for _, name := range invalid {
		if err := ValidName(name); err == nil {
			t.Errorf("ValidName(%q) 期望返回错误", name)
		}
	}
}
