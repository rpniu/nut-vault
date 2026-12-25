package api

import (
	"context"
	"log"
	"net/http"

	"nutvault/internal/store"
)

// audit 记录一条操作日志（决策 37）。
//
// 只记录写操作与校准动作；写入失败仅记录运行日志，不阻断主操作。
func (s *Server) audit(ctx context.Context, id identity, action, target, result, detail string) {
	entry := &store.AuditEntry{
		UserID:   id.UserID,
		Username: id.Username,
		Action:   action,
		Target:   target,
		Result:   result,
		At:       s.now(),
	}
	if detail != "" {
		entry.Detail = &detail
	}
	if err := s.store.RecordAudit(ctx, entry); err != nil {
		log.Printf("写入操作日志失败: %v", err)
	}
}

// auditOK 记录一次成功的操作。
func (s *Server) auditOK(ctx context.Context, id identity, action, target, detail string) {
	s.audit(ctx, id, action, target, store.ResultOK, detail)
}

// auditError 记录一次失败的操作，detail 为失败原因。
func (s *Server) auditError(ctx context.Context, id identity, action, target, detail string) {
	s.audit(ctx, id, action, target, store.ResultError, detail)
}

// handleListAudit 委托至 handler.Handler.ListAudit。
func (s *Server) handleListAudit(w http.ResponseWriter, r *http.Request) {
	s.newHandler().ListAudit(w, r)
}
