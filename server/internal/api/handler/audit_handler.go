package handler

import (
	"errors"
	"log"
	"net/http"
	"strconv"

	"nutvault/internal/api/httpx"
	"nutvault/internal/model"
	"nutvault/internal/store"
)

// auditEntryDTO 是操作日志的对外对象。
type auditEntryDTO struct {
	ID       int64   `json:"id"`
	UserID   int64   `json:"user_id"`
	Username string  `json:"username"`
	Action   string  `json:"action"`
	Target   string  `json:"target"`
	Result   string  `json:"result"`
	Detail   *string `json:"detail"`
	At       string  `json:"at"`
}

type auditListResponse struct {
	Items      []auditEntryDTO `json:"items"`
	NextCursor *string         `json:"next_cursor"`
	HasMore    bool            `json:"has_more"`
}

// ListAudit 按时间与操作人查询操作日志。管理员专用。
func (h *Handler) ListAudit(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	params := store.AuditParams{
		Action: q.Get("action"),
		Cursor: q.Get("cursor"),
	}

	if raw := q.Get("limit"); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil {
			httpx.WriteError(w, http.StatusBadRequest, "limit 必须为整数")
			return
		}
		params.Limit = n
	}
	if raw := q.Get("user_id"); raw != "" {
		n, err := strconv.ParseInt(raw, 10, 64)
		if err != nil {
			httpx.WriteError(w, http.StatusBadRequest, "user_id 必须为整数")
			return
		}
		params.UserID = &n
	}
	if raw := q.Get("from"); raw != "" {
		t, err := model.ParseTime(raw)
		if err != nil {
			httpx.WriteError(w, http.StatusBadRequest, "from 必须为固定宽度 UTC 时间戳")
			return
		}
		params.From = &t
	}
	if raw := q.Get("to"); raw != "" {
		t, err := model.ParseTime(raw)
		if err != nil {
			httpx.WriteError(w, http.StatusBadRequest, "to 必须为固定宽度 UTC 时间戳")
			return
		}
		params.To = &t
	}

	res, err := h.Store.ListAudit(r.Context(), params)
	if err != nil {
		switch {
		case errors.Is(err, store.ErrInvalidParam):
			httpx.WriteError(w, http.StatusBadRequest, err.Error())
		case errors.Is(err, store.ErrInvalidCursor):
			httpx.WriteError(w, http.StatusBadRequest, "游标无效")
		default:
			log.Printf("查询操作日志失败: %v", err)
			httpx.WriteError(w, http.StatusInternalServerError, httpx.MsgInternal)
		}
		return
	}

	items := make([]auditEntryDTO, len(res.Items))
	for i, e := range res.Items {
		items[i] = auditEntryDTO{
			ID:       e.ID,
			UserID:   e.UserID,
			Username: e.Username,
			Action:   e.Action,
			Target:   e.Target,
			Result:   e.Result,
			Detail:   e.Detail,
			At:       model.FormatTime(e.At),
		}
	}

	var nextCursor *string
	if res.NextCursor != "" {
		c := res.NextCursor
		nextCursor = &c
	}
	httpx.WriteJSON(w, http.StatusOK, auditListResponse{
		Items:      items,
		NextCursor: nextCursor,
		HasMore:    res.HasMore,
	})
}
