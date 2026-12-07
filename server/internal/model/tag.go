package model

import "strings"

// NormalizeTag 规范化单个标签：去除首尾空白并统一为小写（决策 42）。
//
// 规范化在服务端统一执行，保证库中不会出现仅大小写或空格不同的同义标签。
func NormalizeTag(tag string) string {
	return strings.ToLower(strings.TrimSpace(tag))
}

// NormalizeTags 规范化标签列表：丢弃空标签并去重，保持首次出现的顺序。
//
// 返回值永不为 nil，调用方可直接序列化。
func NormalizeTags(tags []string) []string {
	out := make([]string, 0, len(tags))
	seen := make(map[string]struct{}, len(tags))
	for _, tag := range tags {
		normalized := NormalizeTag(tag)
		if normalized == "" {
			continue
		}
		if _, ok := seen[normalized]; ok {
			continue
		}
		seen[normalized] = struct{}{}
		out = append(out, normalized)
	}
	return out
}
