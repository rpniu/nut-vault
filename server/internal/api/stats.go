package api

import "net/http"

// handleStats 委托至 handler.Handler.Stats。
func (s *Server) handleStats(w http.ResponseWriter, r *http.Request) {
	s.newHandler().Stats(w, r)
}
