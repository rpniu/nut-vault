package api

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"
	"time"
)

func postFileTicket(srv *Server, path, token string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodPost, path, nil)
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	rec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec, req)
	return rec
}

func TestFileTicketFlowAndSecurity(t *testing.T) {
	srv, au, _ := newTestServer(t)
	token, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	file := seedFile(t, srv, "/demo.mp4", "0123456789abcdef")

	// 未登录不能签发 ticket。
	rec := postFileTicket(srv, "/api/resources/"+file.ID+"/file-ticket", "")
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("未登录签发状态码 = %d, 期望 401", rec.Code)
	}

	// 不存在的资源返回 404。
	rec = postFileTicket(srv, "/api/resources/missing-id/file-ticket", token)
	if rec.Code != http.StatusNotFound {
		t.Fatalf("缺失资源签发状态码 = %d, 期望 404", rec.Code)
	}

	// 正常签发。
	rec = postFileTicket(srv, "/api/resources/"+file.ID+"/file-ticket", token)
	if rec.Code != http.StatusOK {
		t.Fatalf("签发状态码 = %d, 期望 200, body = %s", rec.Code, rec.Body.String())
	}
	var ticket fileTicketResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &ticket); err != nil {
		t.Fatalf("解析 ticket 失败: %v", err)
	}
	if ticket.URL == "" || ticket.ExpiresAt == "" {
		t.Fatalf("ticket 字段不完整: %+v", ticket)
	}

	// 无 Bearer 头使用签名 URL 访问并支持 Range 206。
	rec = getFile(t, srv, ticket.URL, "", map[string]string{"Range": "bytes=0-3"})
	if rec.Code != http.StatusPartialContent {
		t.Fatalf("签名 Range 请求状态码 = %d, 期望 206, body = %s", rec.Code, rec.Body.String())
	}
	if rec.Body.String() != "0123" {
		t.Fatalf("Range 内容 = %q, 期望 0123", rec.Body.String())
	}

	// 篡改签名必须返回 401。
	parsed, err := url.Parse(ticket.URL)
	if err != nil {
		t.Fatalf("解析 URL 失败: %v", err)
	}
	q := parsed.Query()
	badURL := "/api/resources/" + file.ID + "/file?exp=" + q.Get("exp") + "&sig=0000"
	rec = getFile(t, srv, badURL, "", nil)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("篡改签名状态码 = %d, 期望 401", rec.Code)
	}

	// 跨资源复用签名必须返回 401。
	other := seedFile(t, srv, "/other.mp4", "abcdef")
	crossURL := "/api/resources/" + other.ID + "/file?" + parsed.RawQuery
	rec = getFile(t, srv, crossURL, "", nil)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("跨资源复用签名状态码 = %d, 期望 401", rec.Code)
	}

	// 过期签名必须返回 401。
	srv.now = func() time.Time { return time.Now().Add(fileTicketTTL + time.Minute) }
	rec = getFile(t, srv, ticket.URL, "", nil)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("过期签名状态码 = %d, 期望 401", rec.Code)
	}
}
