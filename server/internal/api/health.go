package api

import (
	"net/http"

	"nutvault/internal/api/handler"
)

// handleHealth 委托至 handler.Handler.Health。
func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	s.newHandler().Health(w, r)
}

func (s *Server) newHandler() *handler.Handler {
	return handler.New(s.cfg, s.store, s.auth, s.version, s.diskUsage)
}
