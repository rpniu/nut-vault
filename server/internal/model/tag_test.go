package model

import (
	"reflect"
	"testing"
)

func TestNormalizeTag(t *testing.T) {
	cases := map[string]string{
		"素材":        "素材",
		"  素材  ":    "素材",
		"Important": "important",
		"  MiXeD  ": "mixed",
		"":          "",
		"   ":       "",
		"\tTab\n":   "tab",
		"全角　空格":     "全角　空格", // 内部空白保持不变
		"　首尾全角　":    "首尾全角",  // 全角空格属于空白字符，应被去除
	}
	for in, want := range cases {
		if got := NormalizeTag(in); got != want {
			t.Errorf("NormalizeTag(%q) = %q, 期望 %q", in, got, want)
		}
	}
}

func TestNormalizeTags(t *testing.T) {
	cases := []struct {
		name string
		in   []string
		want []string
	}{
		{"nil 输入返回空切片", nil, []string{}},
		{"空切片返回空切片", []string{}, []string{}},
		{"去空白并小写", []string{" 素材 ", "Important"}, []string{"素材", "important"}},
		{"丢弃空标签", []string{"", "  ", "素材"}, []string{"素材"}},
		{"去重并保持首次出现顺序", []string{"B", "a", "b", "A"}, []string{"b", "a"}},
		{"全部为空时返回空切片", []string{"", "   "}, []string{}},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := NormalizeTags(tc.in)
			if got == nil {
				t.Fatal("NormalizeTags 返回 nil，期望非 nil 空切片")
			}
			if !reflect.DeepEqual(got, tc.want) {
				t.Errorf("NormalizeTags(%q) = %q, 期望 %q", tc.in, got, tc.want)
			}
		})
	}
}

func TestNormalizeTagsDoesNotMutateInput(t *testing.T) {
	in := []string{" 素材 ", "Important"}
	NormalizeTags(in)
	if in[0] != " 素材 " || in[1] != "Important" {
		t.Errorf("输入被修改: %q", in)
	}
}
