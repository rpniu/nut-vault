package api

import (
	"net/http"
	"testing"
)

// TestCreateDirectory 逐级创建缺失的目录，并返回本次新建的层级。
func TestCreateDirectory(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")

	rec := request(t, srv, http.MethodPost, "/api/resources/directories",
		map[string]any{"path": "/素材/海报/2026"}, access)
	if rec.Code != http.StatusCreated {
		t.Fatalf("状态码 = %d, 期望 201, 响应: %s", rec.Code, rec.Body.String())
	}

	body := decodeBody(t, rec)
	resource, ok := body["resource"].(map[string]any)
	if !ok {
		t.Fatalf("响应缺少 resource: %v", body)
	}
	if resource["path"] != "/素材/海报/2026" || resource["type"] != "dir" {
		t.Errorf("目录对象 = %v", resource)
	}
	created, ok := body["created"].([]any)
	if !ok || len(created) != 3 {
		t.Fatalf("created = %v, 期望 3 级", body["created"])
	}
	for i, want := range []string{"/素材", "/素材/海报", "/素材/海报/2026"} {
		if created[i] != want {
			t.Errorf("created[%d] = %v, 期望 %s", i, created[i], want)
		}
	}

	for _, dir := range []string{"/素材", "/素材/海报", "/素材/海报/2026"} {
		mustExist(t, srv.absPath(dir))
	}

	// 新建的目录可直接作为上传目标。
	rec = request(t, srv, http.MethodGet, "/api/resources?path=/素材/海报", nil, access)
	if rec.Code != http.StatusOK {
		t.Fatalf("列目录状态码 = %d, 期望 200", rec.Code)
	}
	items, _ := decodeBody(t, rec)["items"].([]any)
	if len(items) != 1 {
		t.Fatalf("子项 = %v, 期望 1 个目录", items)
	}
}

// TestCreateDirectoryExisting 保留已存在的层级，只创建缺失的部分。
func TestCreateDirectoryExisting(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")
	seedDir(t, srv, "/素材")

	rec := request(t, srv, http.MethodPost, "/api/resources/directories",
		map[string]any{"path": "/素材/海报"}, access)
	if rec.Code != http.StatusCreated {
		t.Fatalf("状态码 = %d, 期望 201, 响应: %s", rec.Code, rec.Body.String())
	}

	created, _ := decodeBody(t, rec)["created"].([]any)
	if len(created) != 1 || created[0] != "/素材/海报" {
		t.Errorf("created = %v, 期望 [/素材/海报]", created)
	}

	// 重复创建同一目录不产生第二条记录。
	rec = request(t, srv, http.MethodPost, "/api/resources/directories",
		map[string]any{"path": "/素材/海报"}, access)
	if rec.Code != http.StatusCreated {
		t.Fatalf("重复创建状态码 = %d, 期望 201", rec.Code)
	}
	if created, _ := decodeBody(t, rec)["created"].([]any); len(created) != 0 {
		t.Errorf("重复创建 created = %v, 期望空", created)
	}

	rec = request(t, srv, http.MethodGet, "/api/resources?path=/素材", nil, access)
	items, _ := decodeBody(t, rec)["items"].([]any)
	if len(items) != 1 {
		t.Errorf("子项 = %v, 期望只有 1 个目录", items)
	}
}

// TestCreateDirectoryInvalid 覆盖不合法路径与被文件占用的层级。
func TestCreateDirectoryInvalid(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")
	seedFile(t, srv, "/素材/logo.png", "x")

	cases := []struct {
		name string
		path string
		want int
	}{
		{"根目录", "/", http.StatusBadRequest},
		{"空路径", "", http.StatusBadRequest},
		{"路径穿越", "/素材/../etc", http.StatusBadRequest},
		{"非法字符", "/素材/a:b", http.StatusBadRequest},
		{"被文件占用", "/素材/logo.png/子目录", http.StatusBadRequest},
		{"文件本身", "/素材/logo.png", http.StatusBadRequest},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			rec := request(t, srv, http.MethodPost, "/api/resources/directories",
				map[string]any{"path": tc.path}, access)
			if rec.Code != tc.want {
				t.Errorf("状态码 = %d, 期望 %d, 响应: %s", rec.Code, tc.want, rec.Body.String())
			}
		})
	}

	mustNotExist(t, srv.absPath("/素材/logo.png/子目录"))
}

// TestCreateDirectoryUnauthorized 未登录不能创建目录。
func TestCreateDirectoryUnauthorized(t *testing.T) {
	srv, _, _ := newTestServer(t)

	rec := request(t, srv, http.MethodPost, "/api/resources/directories",
		map[string]any{"path": "/素材"}, "")
	if rec.Code != http.StatusUnauthorized {
		t.Errorf("状态码 = %d, 期望 401, 响应: %s", rec.Code, rec.Body.String())
	}
	mustNotExist(t, srv.absPath("/素材"))
}
