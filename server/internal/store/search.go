package store

import (
	"fmt"
	"strings"
	"unicode"
	"unicode/utf8"

	"nutvault/internal/model"
)

// SearchQuery 是解析后的搜索条件。
//
// 各组内部与组之间均为 AND 关系（决策 30）。搜索在全库范围内进行，
// 调用方应忽略目录路径条件。
type SearchQuery struct {
	// Names 要求文件名同时包含这些词。
	Names []string
	// Tags 要求资源带有这些标签，精确匹配。
	Tags []string
	// Kinds 要求资源属于这些类别。
	Kinds []string
	// Contents 要求文本内容包含这些短语。
	Contents []string
}

// IsEmpty 返回是否不含任何条件。
func (q *SearchQuery) IsEmpty() bool {
	return q == nil || (len(q.Names) == 0 && len(q.Tags) == 0 && len(q.Kinds) == 0 && len(q.Contents) == 0)
}

// ParseQuery 解析搜索词（决策 30）：
//
//	logo            文件名含 logo
//	#素材           标签为素材
//	:pdf            类型为 pdf
//	"hello world"   文本内容含 hello world
//	logo #素材 :pdf 三者同时满足
//
// 标签按规范化后精确匹配，类型必须是合法类别。语法非法时返回 ErrInvalidQuery。
func ParseQuery(q string) (*SearchQuery, error) {
	out := &SearchQuery{}
	runes := []rune(q)

	for i := 0; i < len(runes); {
		if unicode.IsSpace(runes[i]) {
			i++
			continue
		}

		switch runes[i] {
		case '#':
			i++
			word := readToken(runes, &i)
			tag := model.NormalizeTag(word)
			if tag == "" {
				return nil, fmt.Errorf("%w: 标签不能为空", ErrInvalidQuery)
			}
			out.Tags = append(out.Tags, tag)

		case ':':
			i++
			word := readToken(runes, &i)
			kind := strings.ToLower(word)
			if !model.ValidKind(kind) {
				return nil, fmt.Errorf("%w: 未知类型 %q", ErrInvalidQuery, word)
			}
			out.Kinds = append(out.Kinds, kind)

		case '"':
			i++
			var buf []rune
			closed := false
			for i < len(runes) {
				if runes[i] == '"' {
					closed = true
					i++
					break
				}
				buf = append(buf, runes[i])
				i++
			}
			if !closed {
				return nil, fmt.Errorf("%w: 引号未闭合", ErrInvalidQuery)
			}
			phrase := strings.TrimSpace(string(buf))
			if phrase == "" {
				return nil, fmt.Errorf("%w: 内容不能为空", ErrInvalidQuery)
			}
			out.Contents = append(out.Contents, phrase)

		default:
			word := readToken(runes, &i)
			out.Names = append(out.Names, word)
		}
	}

	return out, nil
}

// readToken 从当前位置读取到下一个空白字符，并推进下标。
func readToken(runes []rune, i *int) string {
	start := *i
	for *i < len(runes) && !unicode.IsSpace(runes[*i]) {
		*i++
	}
	return string(runes[start:*i])
}

// where 生成搜索条件的 SQL 片段与参数。
func (q *SearchQuery) where() (string, []any) {
	if q.IsEmpty() {
		return "", nil
	}

	var (
		clauses []string
		args    []any
	)

	for _, name := range q.Names {
		clauses = append(clauses, `r.name LIKE ? ESCAPE '\'`)
		args = append(args, "%"+escapeLike(name)+"%")
	}
	for _, tag := range q.Tags {
		clauses = append(clauses,
			`EXISTS (SELECT 1 FROM resource_tags t WHERE t.resource_id = r.id AND t.tag = ?)`)
		args = append(args, tag)
	}
	for _, kind := range q.Kinds {
		clauses = append(clauses, `r.kind = ?`)
		args = append(args, kind)
	}
	for _, content := range q.Contents {
		clause, arg := contentCondition(content)
		clauses = append(clauses, clause)
		args = append(args, arg)
	}

	return strings.Join(clauses, " AND "), args
}

// trigramMinLen 是 trigram 分词器可处理的最小查询长度（按字符计）。
const trigramMinLen = 3

const (
	// ftsContentClause 走全文索引，命中资源 ID 集合。
	ftsContentClause = `r.id IN (SELECT resource_id FROM resource_fts WHERE resource_fts MATCH ?)`
	// likeContentClause 对内容列做 LIKE 扫描，用于短于 trigram 最小长度的查询。
	likeContentClause = `r.id IN (SELECT resource_id FROM resource_fts WHERE content LIKE ? ESCAPE '\')`
)

// contentCondition 为内容短语选择匹配方式。
//
// trigram 索引按 3 字符滑动窗口建立，短于 3 个字符的查询无法命中任何行，
// 这类查询改用对内容列的 LIKE 扫描，保证短词同样可搜。
func contentCondition(phrase string) (clause string, arg any) {
	if utf8.RuneCountInString(phrase) >= trigramMinLen {
		return ftsContentClause, ftsPhrase(phrase)
	}
	return likeContentClause, "%" + escapeLike(phrase) + "%"
}

// ftsPhrase 把内容短语构造为 FTS5 短语查询，内部的引号按 FTS5 规则转义。
func ftsPhrase(phrase string) string {
	return `"` + strings.ReplaceAll(phrase, `"`, `""`) + `"`
}
