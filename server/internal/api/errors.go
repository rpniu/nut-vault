package api

import (
	"errors"
	"log"
	"net/http"
)

// apiError 携带状态码与可直接展示的中文文案。
//
// 接口内部的业务函数返回该类型，处理器据此输出统一错误体。
type apiError struct {
	code int
	msg  string
}

func (e *apiError) Error() string {
	return e.msg
}

func badRequest(msg string) *apiError {
	return &apiError{code: http.StatusBadRequest, msg: msg}
}

func notFound(msg string) *apiError {
	return &apiError{code: http.StatusNotFound, msg: msg}
}

func conflict(msg string) *apiError {
	return &apiError{code: http.StatusConflict, msg: msg}
}

func internalError(msg string) *apiError {
	return &apiError{code: http.StatusInternalServerError, msg: msg}
}

// writeAPIError 输出业务错误；非 apiError 一律按内部错误处理并记录日志。
func writeAPIError(w http.ResponseWriter, err error) {
	var ae *apiError
	if errors.As(err, &ae) {
		writeError(w, ae.code, ae.msg)
		return
	}
	log.Printf("内部错误: %v", err)
	writeError(w, http.StatusInternalServerError, msgInternal)
}
