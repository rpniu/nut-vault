package api

import (
	"net/http"
	"testing"

	"nutvault/internal/auth"
)

func TestStats(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, user := adminAndUser(t, srv, au)

	// 资源：两个目录、三个不同类别的文件。
	seedDir(t, srv, "/素材")
	seedFile(t, srv, "/素材/a.png", "12345")
	seedFile(t, srv, "/素材/b.pdf", "123")
	seedFile(t, srv, "/c.txt", "1")
	seedFile(t, srv, "/d.bin", "12")

	// 待审核：一个文件。
	pendingID := uploadPending(t, srv, user, "poster.jpg", []byte("1234567"))

	// 回收站：一个文件。
	trashed := seedFile(t, srv, "/旧.png", "1234")
	deleteResource(t, srv, admin, trashed.ID)

	// 禁用一个用户。
	users, err := au.ListUsers(t.Context())
	if err != nil {
		t.Fatalf("列出用户失败: %v", err)
	}
	var aliceID int64
	for _, u := range users {
		if u.Username == "alice" {
			aliceID = u.ID
		}
	}
	disabled := true
	if err := au.UpdateUser(t.Context(), aliceID, auth.UserPatch{Disabled: &disabled}); err != nil {
		t.Fatalf("禁用用户失败: %v", err)
	}

	// 磁盘容量注入固定值，便于核对使用率。
	srv.diskUsage = func(string) (uint64, uint64, error) { return 1000, 400, nil }

	rec := request(t, srv, http.MethodGet, "/api/stats", nil, admin)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}
	body := decodeBody(t, rec)

	// 已进回收站的文件不计入资源统计。
	resources := body["resources"].(map[string]any)
	if resources["total"] != float64(5) {
		t.Errorf("resources.total = %v, 期望 5（一个目录四个文件）", resources["total"])
	}
	if resources["total_size"] != float64(5+3+1+2) {
		t.Errorf("resources.total_size = %v, 期望 11", resources["total_size"])
	}

	byKind := body["by_kind"].(map[string]any)
	if byKind["image"] != float64(1) || byKind["pdf"] != float64(1) ||
		byKind["text"] != float64(1) || byKind["other"] != float64(1) {
		t.Errorf("by_kind = %v", byKind)
	}
	if _, ok := byKind[""]; ok {
		t.Error("by_kind 不应包含目录")
	}

	pending := body["pending"].(map[string]any)
	if pending["total"] != float64(1) || pending["total_size"] != float64(7) {
		t.Errorf("pending = %v", pending)
	}
	_ = pendingID

	trash := body["trash"].(map[string]any)
	if trash["total"] != float64(1) || trash["total_size"] != float64(4) {
		t.Errorf("trash = %v", trash)
	}
	if trash["threshold_exceeded"] != false {
		t.Errorf("threshold_exceeded = %v", trash["threshold_exceeded"])
	}

	disk := body["disk"].(map[string]any)
	if disk["total"] != float64(1000) || disk["free"] != float64(400) || disk["used_percent"] != float64(60) {
		t.Errorf("disk = %v", disk)
	}

	usersStat := body["users"].(map[string]any)
	if usersStat["total"] != float64(2) || usersStat["disabled"] != float64(1) {
		t.Errorf("users = %v", usersStat)
	}
}

func TestStatsThresholdAndEmptyLibrary(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	srv.diskUsage = func(string) (uint64, uint64, error) { return 100, 50, nil }
	rec := request(t, srv, http.MethodGet, "/api/stats", nil, admin)
	body := decodeBody(t, rec)
	if body["resources"].(map[string]any)["total"] != float64(0) {
		t.Errorf("空库 total = %v", body["resources"])
	}
	if byKind := body["by_kind"].(map[string]any); len(byKind) != 0 {
		t.Errorf("空库 by_kind = %v", byKind)
	}

	// 回收站超过阈值时告警。
	trashed := seedFile(t, srv, "/big.bin", "0123456789")
	deleteResource(t, srv, admin, trashed.ID)
	srv.cfg.TrashWarnBytes = 5

	rec = request(t, srv, http.MethodGet, "/api/stats", nil, admin)
	trash := decodeBody(t, rec)["trash"].(map[string]any)
	if trash["threshold_exceeded"] != true {
		t.Errorf("超过阈值时应告警: %v", trash)
	}
}

func TestStatsDiskUnsupported(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	// 磁盘容量无法查询时其余统计照常返回。
	srv.diskUsage = func(string) (uint64, uint64, error) { return 0, 0, errDiskUnsupported }
	rec := request(t, srv, http.MethodGet, "/api/stats", nil, admin)
	if rec.Code != http.StatusOK {
		t.Fatalf("状态码 = %d", rec.Code)
	}
	disk := decodeBody(t, rec)["disk"].(map[string]any)
	if disk["total"] != float64(0) || disk["free"] != float64(0) || disk["used_percent"] != float64(0) {
		t.Errorf("disk = %v, 期望全为 0", disk)
	}
}

func TestStatsPermissions(t *testing.T) {
	srv, au, _ := newTestServer(t)
	_, user := adminAndUser(t, srv, au)

	if rec := request(t, srv, http.MethodGet, "/api/stats", nil, user); rec.Code != http.StatusForbidden {
		t.Errorf("普通用户状态码 = %d, 期望 403", rec.Code)
	}
	if rec := request(t, srv, http.MethodGet, "/api/stats", nil, ""); rec.Code != http.StatusUnauthorized {
		t.Errorf("未登录状态码 = %d, 期望 401", rec.Code)
	}
}
