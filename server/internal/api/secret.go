package api

import (
	"errors"
	"log"
	"net/http"

	"nutvault/internal/store"
)

// maxSecretFieldLen 是密文各字段的长度上限，防止滥用存储。
const maxSecretFieldLen = 64 << 10

// secretDTO 是托管密码的对外对象，字段与 docs/API.md 一致。
type secretDTO struct {
	Cipher     string `json:"cipher"`
	KDF        string `json:"kdf"`
	Iterations int    `json:"iterations"`
	Salt       string `json:"salt"`
	Nonce      string `json:"nonce"`
	Ciphertext string `json:"ciphertext"`
}

// handleGetSecret 取出资源托管的密码密文（决策 21、67）。
func (s *Server) handleGetSecret(w http.ResponseWriter, r *http.Request) {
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

	sec, err := s.store.GetSecret(r.Context(), res.ID)
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "该资源未托管密码")
		return
	}
	if err != nil {
		log.Printf("读取托管密码失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	writeJSON(w, http.StatusOK, secretDTO{
		Cipher:     sec.Cipher,
		KDF:        sec.KDF,
		Iterations: sec.Iterations,
		Salt:       sec.Salt,
		Nonce:      sec.Nonce,
		Ciphertext: sec.Ciphertext,
	})
}

// handlePutSecret 保存资源托管的密码密文。服务端只存密文，不做解密。
func (s *Server) handlePutSecret(w http.ResponseWriter, r *http.Request) {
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

	var req secretDTO
	if err := decodeJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "请求体格式错误")
		return
	}
	if msg := validateSecret(req); msg != "" {
		writeError(w, http.StatusBadRequest, msg)
		return
	}

	sec := &store.Secret{
		Cipher:     req.Cipher,
		KDF:        req.KDF,
		Iterations: req.Iterations,
		Salt:       req.Salt,
		Nonce:      req.Nonce,
		Ciphertext: req.Ciphertext,
		UpdatedAt:  s.now(),
	}
	if err := s.store.PutSecret(r.Context(), res.ID, sec); err != nil {
		if errors.Is(err, store.ErrNotFound) {
			writeError(w, http.StatusNotFound, "资源不存在")
			return
		}
		log.Printf("保存托管密码失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	writeNoContent(w)
}

// handleDeleteSecret 删除资源托管的密码密文，未托管时同样返回 204。
func (s *Server) handleDeleteSecret(w http.ResponseWriter, r *http.Request) {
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

	if err := s.store.DeleteSecret(r.Context(), res.ID); err != nil {
		log.Printf("删除托管密码失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}
	writeNoContent(w)
}

// validateSecret 校验密文字段，返回可直接展示的错误文案；通过时返回空串。
func validateSecret(sec secretDTO) string {
	fields := map[string]string{
		"cipher":     sec.Cipher,
		"kdf":        sec.KDF,
		"salt":       sec.Salt,
		"nonce":      sec.Nonce,
		"ciphertext": sec.Ciphertext,
	}
	for name, value := range fields {
		if value == "" {
			return "缺少字段 " + name
		}
		if len(value) > maxSecretFieldLen {
			return "字段 " + name + " 超过长度上限"
		}
	}
	if sec.Iterations <= 0 {
		return "iterations 必须为正整数"
	}
	return ""
}
