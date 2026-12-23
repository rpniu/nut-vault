package api

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"log"
	"net/http"
	"strconv"
	"time"

	"nutvault/internal/model"
	"nutvault/internal/store"
)

// fileTicketTTL 是浏览器流式播放签名 URL 的有效期。
const fileTicketTTL = 15 * time.Minute

type fileTicketResponse struct {
	URL       string `json:"url"`
	ExpiresAt string `json:"expires_at"`
}

// handleCreateFileTicket 为指定文件签发短时效 HMAC 签名 URL（docs/API.md「文件内容」）。
//
// 浏览器 <video>/<audio> 标签无法附带 Authorization 请求头，调用方先持 Bearer
// 换取绑定资源 ID 与过期时间的签名地址，避免把长期 token 暴露在 URL 或日志中。
func (s *Server) handleCreateFileTicket(w http.ResponseWriter, r *http.Request) {
	res, err := s.store.GetByID(r.Context(), r.PathValue("id"))
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "资源不存在")
		return
	}
	if err != nil {
		log.Printf("读取资源失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	if res.IsDir() {
		writeError(w, http.StatusBadRequest, "目录没有文件内容")
		return
	}

	expiresAt := s.now().Add(fileTicketTTL)
	exp := expiresAt.Unix()
	sig := signFileTicket(s.cfg.JWTSecret, res.ID, exp)
	writeJSON(w, http.StatusOK, fileTicketResponse{
		URL:       fmt.Sprintf("/api/resources/%s/file?exp=%d&sig=%s", res.ID, exp, sig),
		ExpiresAt: model.FormatTime(expiresAt),
	})
}

// fileAuth 允许文件内容接口同时接受 Bearer 头或有效的签名查询参数。
func (s *Server) fileAuth(next http.Handler) http.Handler {
	authed := s.authenticated(next)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		expStr := q.Get("exp")
		sig := q.Get("sig")
		if r.Header.Get("Authorization") != "" || (expStr == "" && sig == "") {
			authed.ServeHTTP(w, r)
			return
		}
		if !verifyFileTicket(s.cfg.JWTSecret, r.PathValue("id"), expStr, sig, s.now()) {
			writeError(w, http.StatusUnauthorized, "签名无效或已过期")
			return
		}
		next.ServeHTTP(w, r)
	})
}

func signFileTicket(secret, resourceID string, exp int64) string {
	mac := hmac.New(sha256.New, []byte(secret))
	mac.Write([]byte(resourceID))
	mac.Write([]byte{'\n'})
	mac.Write([]byte(strconv.FormatInt(exp, 10)))
	return hex.EncodeToString(mac.Sum(nil))
}

func verifyFileTicket(secret, resourceID, expStr, sig string, now time.Time) bool {
	if resourceID == "" || expStr == "" || sig == "" {
		return false
	}
	exp, err := strconv.ParseInt(expStr, 10, 64)
	if err != nil || exp <= now.Unix() {
		return false
	}
	got, err := hex.DecodeString(sig)
	if err != nil {
		return false
	}
	want, err := hex.DecodeString(signFileTicket(secret, resourceID, exp))
	if err != nil {
		return false
	}
	return hmac.Equal(got, want)
}
