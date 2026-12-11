package api

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net/http"
	"strconv"
)

// maxJSONBody 是 JSON 请求体的体积上限。
const maxJSONBody = 1 << 20

// 内容安全策略取值。
const (
	// cspUserContent 用于用户上传的内容：禁止脚本执行与外部加载，浏览器即使直接打开
	// HTML 或 SVG 也不会在同源下执行脚本。配合 nosniff 阻止按内容猜测类型。
	cspUserContent = "default-src 'none'; sandbox"
	// cspAdmin 用于内嵌管理页：只允许同源资源。style-src 放开 unsafe-inline，
	// 因为 Vue 的 :style 绑定会写入行内 style 属性。blob: 仅用于管理页带鉴权
	// 读取后自行创建的媒体与 PDF 对象 URL，用户文件的原始响应仍使用沙箱 CSP。
	cspAdmin = "default-src 'self'; img-src 'self' data: blob:; media-src 'self' blob:; " +
		"frame-src 'self' blob:; style-src 'self' 'unsafe-inline'; " +
		"script-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'self'; form-action 'self'"
)

// setUserContentSecurityHeaders 给用户上传内容的响应加安全头。
func setUserContentSecurityHeaders(w http.ResponseWriter) {
	header := w.Header()
	header.Set("X-Content-Type-Options", "nosniff")
	header.Set("Content-Security-Policy", cspUserContent)
}

// setAdminSecurityHeaders 给管理页响应加安全头。
func setAdminSecurityHeaders(w http.ResponseWriter) {
	header := w.Header()
	header.Set("X-Content-Type-Options", "nosniff")
	header.Set("X-Frame-Options", "DENY")
	header.Set("Referrer-Policy", "no-referrer")
	header.Set("Content-Security-Policy", cspAdmin)
}

// writeJSON 输出 JSON 响应，Content-Type 与契约一致。
func writeJSON(w http.ResponseWriter, code int, body any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(code)
	if body == nil {
		return
	}
	if err := json.NewEncoder(w).Encode(body); err != nil {
		log.Printf("写入响应失败: %v", err)
	}
}

// writeError 输出统一错误体 {"error": "可直接展示的中文文案"}。
func writeError(w http.ResponseWriter, code int, message string) {
	writeJSON(w, code, map[string]string{"error": message})
}

// writeNoContent 输出 204 响应。
func writeNoContent(w http.ResponseWriter) {
	w.WriteHeader(http.StatusNoContent)
}

// decodeJSON 解析 JSON 请求体。
//
// 请求体超过上限或格式非法时返回错误，由调用方决定返回 400。
func decodeJSON(r *http.Request, dst any) error {
	if r.Body == nil {
		return errors.New("请求体为空")
	}
	dec := json.NewDecoder(io.LimitReader(r.Body, maxJSONBody))
	if err := dec.Decode(dst); err != nil {
		return errors.New("请求体不是合法的 JSON")
	}
	return nil
}

// decodeOptionalJSON 解析可选的 JSON 请求体，返回是否存在可解析的请求体。
//
// 空请求体返回 false 且不报错，调用方据此区分「没带请求体」与「请求体非法」。
// 不能用 ContentLength 判断：chunked 编码下它是 -1，带请求体的请求会被误判为空。
func decodeOptionalJSON(r *http.Request, dst any) (bool, error) {
	if r.Body == nil {
		return false, nil
	}
	body, err := io.ReadAll(io.LimitReader(r.Body, maxJSONBody+1))
	if err != nil {
		return false, errors.New("读取请求体失败")
	}
	if len(body) > maxJSONBody {
		return false, errors.New("请求体超过上限")
	}
	if len(bytes.TrimSpace(body)) == 0 {
		return false, nil
	}
	if err := json.Unmarshal(body, dst); err != nil {
		return false, errors.New("请求体不是合法的 JSON")
	}
	return true, nil
}

// formatBytes 以 GB 或 MB 为单位格式化字节数，用于错误文案。
func formatBytes(n int64) string {
	const (
		mb = 1 << 20
		gb = 1 << 30
	)
	switch {
	case n >= gb:
		return strconv.FormatFloat(float64(n)/gb, 'f', -1, 64) + "GB"
	case n >= mb:
		return strconv.FormatFloat(float64(n)/mb, 'f', -1, 64) + "MB"
	default:
		return strconv.FormatInt(n, 10) + "B"
	}
}
