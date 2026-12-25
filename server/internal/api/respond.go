package api

import (
	"net/http"

	"nutvault/internal/api/httpx"
)

// 以下常量与转发函数保持 package api 内现有处理器与测试兼容；
// 实际实现已迁移至 internal/api/httpx。
const maxJSONBody = httpx.MaxJSONBody

func setUserContentSecurityHeaders(w http.ResponseWriter) {
	httpx.SetUserContentSecurityHeaders(w)
}

func setAdminSecurityHeaders(w http.ResponseWriter) {
	httpx.SetAdminSecurityHeaders(w)
}

func writeJSON(w http.ResponseWriter, code int, body any) {
	httpx.WriteJSON(w, code, body)
}

func writeError(w http.ResponseWriter, code int, message string) {
	httpx.WriteError(w, code, message)
}

func writeNoContent(w http.ResponseWriter) {
	httpx.WriteNoContent(w)
}

func decodeJSON(r *http.Request, dst any) error {
	return httpx.DecodeJSON(r, dst)
}

func decodeOptionalJSON(r *http.Request, dst any) (bool, error) {
	return httpx.DecodeOptionalJSON(r, dst)
}

func formatBytes(n int64) string {
	return httpx.FormatBytes(n)
}
