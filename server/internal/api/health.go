package api

import (
	"log"
	"net/http"

	"nutvault/internal/config"
)

// healthResponse 是 GET /api/health 的响应体，字段与 docs/API.md 一致。
type healthResponse struct {
	Status         string `json:"status"`
	Version        string `json:"version"`
	ResourceCount  int    `json:"resource_count"`
	PendingCount   int    `json:"pending_count"`
	MaxUploadBytes int64  `json:"max_upload_bytes"`
	ChunkSize      int64  `json:"chunk_size"`
}

// handleHealth 响应健康检查，无需鉴权。
//
// 客户端据此探测连通性、获取上传上限与版本号（决策 48）。
func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	resourceCount, err := s.store.CountActive(r.Context())
	if err != nil {
		log.Printf("统计资源总数失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	pendingCount, _, err := s.store.CountPending(r.Context())
	if err != nil {
		log.Printf("统计待审核数量失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	writeJSON(w, http.StatusOK, healthResponse{
		Status:         "ok",
		Version:        s.version,
		ResourceCount:  resourceCount,
		PendingCount:   pendingCount,
		MaxUploadBytes: s.cfg.MaxUploadBytes,
		ChunkSize:      config.ChunkSize,
	})
}
