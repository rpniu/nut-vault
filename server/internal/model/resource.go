// Package model 定义领域模型与纯函数工具。
//
// 本包不依赖任何内部包，也不访问数据库与网络，便于独立测试。
package model

import "time"

// Type 区分资源是文件还是目录。
type Type string

const (
	TypeFile Type = "file"
	TypeDir  Type = "dir"
)

// Resource 是一条资源记录，对应磁盘上的一个物理文件或目录（决策 1、2）。
//
// 物理文件是唯一真相，本结构只是它的索引记录。字段含义与 docs/API.md
// 「资源对象」一致，时间戳在接口层按 TimeLayout 序列化。
type Resource struct {
	ID         string
	Type       Type
	Name       string
	Path       string
	ParentPath string
	Kind       Kind
	MIME       string
	Size       int64
	// Hash 是内容哈希，形如 sha256:<hex>；目录为空串。
	Hash string
	// Tags 是规范化后的标签，无标签时为空切片。
	Tags []string
	// Encrypted 表示文件是否为加密的压缩包或 PDF。
	Encrypted bool
	// ItemCount 是目录的直接子项数量，文件为 nil。
	ItemCount *int
	CreatedAt time.Time
	UpdatedAt time.Time
	// DeletedAt、DeletedBy 与 TrashPath 仅在资源已进入回收站时有值。
	DeletedAt time.Time
	DeletedBy string
	// TrashPath 是资源在回收站中的相对路径，以正斜杠表示。
	TrashPath string
}

// IsDir 返回资源是否为目录。
func (r *Resource) IsDir() bool {
	return r.Type == TypeDir
}
