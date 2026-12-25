// Package handler 提供按业务模块拆分的 HTTP 处理器。
//
// 处理器只负责解析请求参数、调用下层存储或服务、映射错误到 HTTP 状态码与 JSON 响应。
package handler

import (
	"nutvault/internal/auth"
	"nutvault/internal/config"
	"nutvault/internal/store"
)

// DiskUsageFunc 返回指定路径所在卷的总字节数与可用字节数。
type DiskUsageFunc func(path string) (total, free uint64, err error)

// Handler 持有无状态/只读及管理类 HTTP 处理器共享的依赖。
type Handler struct {
	Cfg       *config.Config
	Store     *store.Store
	Auth      *auth.Service
	Version   string
	DiskUsage DiskUsageFunc
}

// New 创建处理器集合实例。
func New(cfg *config.Config, st *store.Store, au *auth.Service, version string, diskUsage DiskUsageFunc) *Handler {
	return &Handler{
		Cfg:       cfg,
		Store:     st,
		Auth:      au,
		Version:   version,
		DiskUsage: diskUsage,
	}
}
