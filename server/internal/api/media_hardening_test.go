package api

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"testing"

	"nutvault/internal/archive"
	"nutvault/internal/auth"
	"nutvault/internal/thumb"
)

// TestArchivePasswordPrefersHeader 密码优先取请求头，查询参数仅作兼容。
func TestArchivePasswordPrefersHeader(t *testing.T) {
	both := httptest.NewRequest(http.MethodGet, "/api/resources/x/archive?password=from-query", nil)
	both.Header.Set("X-Archive-Password", "from-header")
	if got := archivePassword(both); got != "from-header" {
		t.Errorf("密码 = %q, 期望 from-header", got)
	}

	queryOnly := httptest.NewRequest(http.MethodGet, "/api/resources/x/archive?password=from-query", nil)
	if got := archivePassword(queryOnly); got != "from-query" {
		t.Errorf("密码 = %q, 期望 from-query", got)
	}

	none := httptest.NewRequest(http.MethodGet, "/api/resources/x/archive", nil)
	if got := archivePassword(none); got != "" {
		t.Errorf("密码 = %q, 期望空串", got)
	}
}

// TestWriteArchiveErrorTooLarge 压缩包体量超限映射为 413。
func TestWriteArchiveErrorTooLarge(t *testing.T) {
	rec := httptest.NewRecorder()
	writeArchiveError(rec, fmt.Errorf("%w: 条目数超限", archive.ErrTooLarge))
	if rec.Code != http.StatusRequestEntityTooLarge {
		t.Errorf("状态码 = %d, 期望 413", rec.Code)
	}
}

// TestThumbUnsupportedMarker 解码失败的源图返回 404 并写入不支持标记，
// 后续请求命中标记直接返回，不再重复解码。
func TestThumbUnsupportedMarker(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", auth.RoleUser)
	res := seedFile(t, srv, "/素材/broken.png", "not a png")

	for i := 0; i < 2; i++ {
		rec := request(t, srv, http.MethodGet, "/api/resources/"+res.ID+"/thumb", nil, access)
		if rec.Code != http.StatusNotFound {
			t.Fatalf("第 %d 次请求状态码 = %d, 期望 404, 响应: %s", i+1, rec.Code, rec.Body.String())
		}
	}

	if _, err := os.Stat(srv.thumbs.UnsupportedPath(res.ID, thumb.DefaultWidth)); err != nil {
		t.Errorf("未写入不支持标记: %v", err)
	}
}
