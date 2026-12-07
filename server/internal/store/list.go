package store

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"strings"

	"nutvault/internal/model"
)

// 排序字段与顺序取值。
const (
	SortName     = "name"
	SortModified = "modified"
	SortSize     = "size"

	OrderAsc  = "asc"
	OrderDesc = "desc"
)

// 分页条数约束（决策 39）。
const (
	DefaultLimit = 50
	MaxLimit     = 200
)

// ListParams 是列表查询条件。
type ListParams struct {
	// Path 是要列出的目录，Query 非空时忽略。
	Path string
	// Cursor 是上一页返回的 next_cursor，首页为空。
	Cursor string
	// Limit 是每页条数，0 表示使用默认值。
	Limit int
	// Sort 取 SortName / SortModified / SortSize，空表示按名称。
	Sort string
	// Order 取 OrderAsc / OrderDesc，空表示升序。
	Order string
	// Query 是搜索条件，非空时在全库范围内查找并忽略 Path。
	Query *SearchQuery
}

// ListResult 是列表查询结果。
type ListResult struct {
	Items []*model.Resource
	// NextCursor 是下一页游标，HasMore 为 false 时为空串。
	NextCursor string
	HasMore    bool
	// Total 是当前条件下的总条数，不受分页影响。
	Total int
}

// rankExpr 让目录恒排在文件之前（决策 40）。
const rankExpr = `(CASE WHEN r.type = 'dir' THEN 1 ELSE 0 END)`

// List 按目录或搜索条件列出资源，游标分页（决策 38、39、40）。
//
// 排序规则：目录恒在前，其后按排序字段与 ID 定向排列。参数非法时返回
// ErrInvalidParam，游标无法解析或与当前排序条件不一致时返回 ErrInvalidCursor。
func (s *Store) List(ctx context.Context, p ListParams) (*ListResult, error) {
	sort, order, limit, err := normalizeListParams(p)
	if err != nil {
		return nil, err
	}

	where := []string{"r.deleted_at IS NULL"}
	var args []any

	if p.Query.IsEmpty() {
		path, err := model.CleanPath(p.Path)
		if err != nil {
			return nil, fmt.Errorf("%w: %v", ErrInvalidParam, err)
		}
		where = append(where, "r.parent_path = ?")
		args = append(args, path)
	} else {
		clause, qArgs := p.Query.where()
		where = append(where, clause)
		args = append(args, qArgs...)
	}

	baseWhere := strings.Join(where, " AND ")

	var total int
	if err := s.db.QueryRowContext(ctx,
		`SELECT COUNT(*) FROM resources r WHERE `+baseWhere, args...).Scan(&total); err != nil {
		return nil, fmt.Errorf("统计总数失败: %w", err)
	}

	keyExpr := sortKeyExpr(sort)
	cmp := ">"
	if order == OrderDesc {
		cmp = "<"
	}

	pageArgs := append([]any(nil), args...)
	pageWhere := baseWhere

	if p.Cursor != "" {
		c, err := decodeCursor(p.Cursor, sort, order)
		if err != nil {
			return nil, err
		}
		// 游标条件按 ORDER BY 的列顺序逐级比较：目录位次、排序键、ID。
		pageWhere += fmt.Sprintf(` AND (%[1]s < ? OR (%[1]s = ? AND (%[2]s %[3]s ? OR (%[2]s = ? AND r.id %[3]s ?))))`,
			rankExpr, keyExpr, cmp)
		pageArgs = append(pageArgs, c.Rank, c.Rank, c.key(sort), c.key(sort), c.ID)
	}

	query := fmt.Sprintf(`SELECT %s FROM resources r WHERE %s
		ORDER BY %s DESC, %s %s, r.id %s
		LIMIT ?`,
		resourceColumns, pageWhere, rankExpr, keyExpr, strings.ToUpper(order), strings.ToUpper(order))
	pageArgs = append(pageArgs, limit+1)

	rows, err := s.db.QueryContext(ctx, query, pageArgs...)
	if err != nil {
		return nil, fmt.Errorf("列表查询失败: %w", err)
	}
	defer rows.Close()

	items := make([]*model.Resource, 0, limit+1)
	for rows.Next() {
		r, err := scanResource(rows)
		if err != nil {
			return nil, fmt.Errorf("扫描资源失败: %w", err)
		}
		items = append(items, r)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("遍历资源失败: %w", err)
	}

	result := &ListResult{Total: total, HasMore: len(items) > limit}
	if result.HasMore {
		items = items[:limit]
	}

	if err := s.loadTags(ctx, items); err != nil {
		return nil, err
	}
	if err := s.loadItemCounts(ctx, items); err != nil {
		return nil, err
	}

	result.Items = items
	if result.HasMore && len(items) > 0 {
		last := items[len(items)-1]
		result.NextCursor = encodeCursor(cursor{
			Sort:  sort,
			Order: order,
			Rank:  rankOf(last),
			Name:  last.Name,
			Mod:   model.FormatTime(last.UpdatedAt),
			Size:  last.Size,
			ID:    last.ID,
		})
	}
	return result, nil
}

// normalizeListParams 校验并补全列表参数。
func normalizeListParams(p ListParams) (sort, order string, limit int, err error) {
	sort = p.Sort
	if sort == "" {
		sort = SortName
	}
	switch sort {
	case SortName, SortModified, SortSize:
	default:
		return "", "", 0, fmt.Errorf("%w: 未知排序字段 %q", ErrInvalidParam, sort)
	}

	order = p.Order
	if order == "" {
		order = OrderAsc
	}
	if order != OrderAsc && order != OrderDesc {
		return "", "", 0, fmt.Errorf("%w: 未知排序顺序 %q", ErrInvalidParam, order)
	}

	limit = p.Limit
	if limit == 0 {
		limit = DefaultLimit
	}
	if limit < 1 || limit > MaxLimit {
		return "", "", 0, fmt.Errorf("%w: limit 取值范围为 1~%d", ErrInvalidParam, MaxLimit)
	}
	return sort, order, limit, nil
}

// sortKeyExpr 返回排序键的 SQL 表达式。名称按 NOCASE 比较，避免大小写影响顺序。
func sortKeyExpr(sort string) string {
	switch sort {
	case SortModified:
		return "r.updated_at"
	case SortSize:
		return "r.size"
	default:
		return "r.name COLLATE NOCASE"
	}
}

func rankOf(r *model.Resource) int {
	if r.IsDir() {
		return 1
	}
	return 0
}

// loadItemCounts 批量填充目录的直接子项数量，文件保持 nil。
func (s *Store) loadItemCounts(ctx context.Context, items []*model.Resource) error {
	var dirs []*model.Resource
	for _, r := range items {
		if r.IsDir() {
			dirs = append(dirs, r)
		}
	}
	if len(dirs) == 0 {
		return nil
	}

	placeholders := make([]string, len(dirs))
	args := make([]any, len(dirs))
	index := make(map[string]*model.Resource, len(dirs))
	for i, r := range dirs {
		placeholders[i] = "?"
		args[i] = r.Path
		index[r.Path] = r
	}

	rows, err := s.db.QueryContext(ctx,
		`SELECT parent_path, COUNT(*) FROM resources
		 WHERE deleted_at IS NULL AND parent_path IN (`+strings.Join(placeholders, ",")+`)
		 GROUP BY parent_path`, args...)
	if err != nil {
		return fmt.Errorf("批量统计子项数量失败: %w", err)
	}
	defer rows.Close()

	for rows.Next() {
		var path string
		var count int
		if err := rows.Scan(&path, &count); err != nil {
			return fmt.Errorf("扫描子项数量失败: %w", err)
		}
		if r, ok := index[path]; ok {
			n := count
			r.ItemCount = &n
		}
	}
	if err := rows.Err(); err != nil {
		return fmt.Errorf("遍历子项数量失败: %w", err)
	}

	// 空目录在 GROUP BY 结果中不出现，需显式置 0。
	for _, r := range dirs {
		if r.ItemCount == nil {
			zero := 0
			r.ItemCount = &zero
		}
	}
	return nil
}

// cursor 是游标的明文结构，base64 编码后对客户端不透明（决策 39）。
//
// 排序键按排序字段分列存放，避免类型在 JSON 中丢失。
type cursor struct {
	Sort  string `json:"sort"`
	Order string `json:"order"`
	Rank  int    `json:"rank"`
	Name  string `json:"name,omitempty"`
	Mod   string `json:"mod,omitempty"`
	Size  int64  `json:"size,omitempty"`
	ID    string `json:"id"`
}

// key 返回当前排序字段对应的排序键值。
func (c cursor) key(sort string) any {
	switch sort {
	case SortModified:
		return c.Mod
	case SortSize:
		return c.Size
	default:
		return c.Name
	}
}

func encodeCursor(c cursor) string {
	raw, err := json.Marshal(c)
	if err != nil {
		// 结构固定为字符串与整数，序列化不会失败。
		return ""
	}
	return base64.StdEncoding.EncodeToString(raw)
}

func decodeCursor(raw, sort, order string) (cursor, error) {
	data, err := base64.StdEncoding.DecodeString(raw)
	if err != nil {
		return cursor{}, fmt.Errorf("%w: 无法解码", ErrInvalidCursor)
	}
	var c cursor
	if err := json.Unmarshal(data, &c); err != nil {
		return cursor{}, fmt.Errorf("%w: 无法解析", ErrInvalidCursor)
	}
	// 游标与排序条件绑定：排序方式变化后旧游标不再有效。
	if c.Sort != sort || c.Order != order || c.ID == "" {
		return cursor{}, fmt.Errorf("%w: 与当前排序条件不一致", ErrInvalidCursor)
	}
	return c, nil
}
