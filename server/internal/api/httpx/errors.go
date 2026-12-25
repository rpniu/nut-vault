package httpx

import (
	"errors"
	"log"
	"net/http"
)

// APIError 携带状态码与可直接展示的中文文案。
//
// 业务函数返回该类型，处理器据此输出统一错误体。
type APIError struct {
	Code int
	Msg  string
}

func (e *APIError) Error() string {
	return e.Msg
}

// BadRequest 构造 400 错误。
func BadRequest(msg string) *APIError {
	return &APIError{Code: http.StatusBadRequest, Msg: msg}
}

// NotFound 构造 404 错误。
func NotFound(msg string) *APIError {
	return &APIError{Code: http.StatusNotFound, Msg: msg}
}

// Conflict 构造 409 错误。
func Conflict(msg string) *APIError {
	return &APIError{Code: http.StatusConflict, Msg: msg}
}

// InternalError 构造 500 错误。
func InternalError(msg string) *APIError {
	return &APIError{Code: http.StatusInternalServerError, Msg: msg}
}

// WriteAPIError 输出业务错误；非 APIError 一律按内部错误处理并记录日志。
func WriteAPIError(w http.ResponseWriter, err error) {
	var ae *APIError
	if errors.As(err, &ae) {
		WriteError(w, ae.Code, ae.Msg)
		return
	}
	log.Printf("内部错误: %v", err)
	WriteError(w, http.StatusInternalServerError, MsgInternal)
}
