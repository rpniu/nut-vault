package api

import (
	"net/http"

	"nutvault/internal/api/httpx"
)

// apiError 及其构造方法转发至 internal/api/httpx。
type apiError = httpx.APIError

func badRequest(msg string) *apiError {
	return httpx.BadRequest(msg)
}

func notFound(msg string) *apiError {
	return httpx.NotFound(msg)
}

func conflict(msg string) *apiError {
	return httpx.Conflict(msg)
}

func internalError(msg string) *apiError {
	return httpx.InternalError(msg)
}

func writeAPIError(w http.ResponseWriter, err error) {
	httpx.WriteAPIError(w, err)
}
