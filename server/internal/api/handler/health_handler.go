package handler

import (
	"log"
	"net/http"

	"nutvault/internal/api/httpx"
	"nutvault/internal/config"
)

// healthResponse 是 GET /api/health 的响应体，字段与 docs/API.md 一致。
type healthResponse struct {
	Status         string `json:"status"`
	ResourceCount  int    `json:"resource_count"`
	PendingCount   int    `json:"pending_count"`
	MaxUploadBytes int64  `json:"max_upload_bytes"`
	ChunkSize      int64  `json:"chunk_size"`
}

// Health 响应健康检查，无需鉴权。
//
// 客户端据此探测连通性与获取上传上限（决策 48）。
func (h *Handler) Health(w http.ResponseWriter, r *http.Request) {
	resourceCount, err := h.Store.CountActive(r.Context())
	if err != nil {
		log.Printf("统计资源总数失败: %v", err)
		httpx.WriteError(w, http.StatusInternalServerError, httpx.MsgInternal)
		return
	}
	pendingCount, _, err := h.Store.CountPending(r.Context())
	if err != nil {
		log.Printf("统计待审核数量失败: %v", err)
		httpx.WriteError(w, http.StatusInternalServerError, httpx.MsgInternal)
		return
	}

	httpx.WriteJSON(w, http.StatusOK, healthResponse{
		Status:         "ok",
		ResourceCount:  resourceCount,
		PendingCount:   pendingCount,
		MaxUploadBytes: h.Cfg.MaxUploadBytes,
		ChunkSize:      config.ChunkSize,
	})
}
