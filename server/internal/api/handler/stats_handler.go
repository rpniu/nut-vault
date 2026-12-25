package handler

import (
	"log"
	"net/http"

	"nutvault/internal/api/httpx"
)

// statsResponse 是统计页的响应体，字段与 docs/API.md 一致。
type statsResponse struct {
	Resources struct {
		Total     int   `json:"total"`
		TotalSize int64 `json:"total_size"`
	} `json:"resources"`
	ByKind  map[string]int `json:"by_kind"`
	Pending struct {
		Total     int   `json:"total"`
		TotalSize int64 `json:"total_size"`
	} `json:"pending"`
	Trash struct {
		Total             int   `json:"total"`
		TotalSize         int64 `json:"total_size"`
		ThresholdExceeded bool  `json:"threshold_exceeded"`
	} `json:"trash"`
	Disk struct {
		Total       uint64  `json:"total"`
		Free        uint64  `json:"free"`
		UsedPercent float64 `json:"used_percent"`
	} `json:"disk"`
	Users struct {
		Total    int `json:"total"`
		Disabled int `json:"disabled"`
	} `json:"users"`
}

// Stats 返回资源库的整体统计。管理员专用。
func (h *Handler) Stats(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()

	resources, err := h.Store.ResourceStats(ctx)
	if err != nil {
		log.Printf("统计资源失败: %v", err)
		httpx.WriteError(w, http.StatusInternalServerError, httpx.MsgInternal)
		return
	}

	pendingCount, pendingSize, err := h.Store.CountPending(ctx)
	if err != nil {
		log.Printf("统计待审核失败: %v", err)
		httpx.WriteError(w, http.StatusInternalServerError, httpx.MsgInternal)
		return
	}

	trashItems, trashSize, err := h.Store.ListTrash(ctx)
	if err != nil {
		log.Printf("统计回收站失败: %v", err)
		httpx.WriteError(w, http.StatusInternalServerError, httpx.MsgInternal)
		return
	}

	userTotal, userDisabled, err := h.Auth.CountUsers(ctx)
	if err != nil {
		log.Printf("统计用户失败: %v", err)
		httpx.WriteError(w, http.StatusInternalServerError, httpx.MsgInternal)
		return
	}

	var resp statsResponse
	resp.Resources.Total = resources.Total
	resp.Resources.TotalSize = resources.TotalSize
	resp.ByKind = resources.ByKind
	resp.Pending.Total = pendingCount
	resp.Pending.TotalSize = pendingSize
	resp.Trash.Total = len(trashItems)
	resp.Trash.TotalSize = trashSize
	resp.Trash.ThresholdExceeded = trashSize > h.Cfg.TrashWarnBytes
	resp.Users.Total = userTotal
	resp.Users.Disabled = userDisabled

	// 磁盘容量无法查询时保持为 0，不阻断其余统计。
	if h.DiskUsage != nil {
		if total, free, err := h.DiskUsage(h.Cfg.DataDir); err == nil && total > 0 {
			resp.Disk.Total = total
			resp.Disk.Free = free
			resp.Disk.UsedPercent = float64(total-free) / float64(total) * 100
		}
	}

	httpx.WriteJSON(w, http.StatusOK, resp)
}
