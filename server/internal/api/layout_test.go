package api

import (
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"golang.org/x/crypto/bcrypt"

	"nutvault/internal/auth"
	"nutvault/internal/config"
	"nutvault/internal/store"
)

// newLayoutServer 创建使用三目录布局（library / runtime / meta）的接口层实例。
func newLayoutServer(t *testing.T) (*Server, *auth.Service) {
	t.Helper()

	st, err := store.OpenMemory("layout-" + strings.ReplaceAll(t.Name(), "/", "-"))
	if err != nil {
		t.Fatalf("打开内存库失败: %v", err)
	}
	t.Cleanup(func() { st.Close() })

	clock := newFakeClock()
	au, err := auth.NewService(st.DB(), auth.Options{
		Secret:     "test-secret",
		BcryptCost: bcrypt.MinCost,
		Now:        clock.Now,
	})
	if err != nil {
		t.Fatalf("创建鉴权服务失败: %v", err)
	}

	root := t.TempDir()
	cfg := &config.Config{
		Port:           "8080",
		DataDir:        root,
		LibraryDir:     filepath.Join(root, config.LibraryDirName),
		RuntimeDir:     filepath.Join(root, config.RuntimeDirName),
		DBDir:          filepath.Join(root, config.DBDirName),
		DBPath:         filepath.Join(root, config.DBDirName, config.DefaultDBName),
		MaxUploadBytes: 2 << 30,
		TrashWarnBytes: int64(config.DefaultTrashWarnMB) << 20,
		JWTSecret:      "test-secret",
	}
	return New(cfg, st, au, testVersion), au
}

// TestPathRoots 路径映射：资源走 library，回收站、待审核与上传会话走 runtime。
func TestPathRoots(t *testing.T) {
	srv, _ := newLayoutServer(t)

	if got, want := srv.absPath("/素材/a.png"), filepath.Join(srv.cfg.LibraryRoot(), "素材", "a.png"); got != want {
		t.Errorf("absPath = %q, 期望 %q", got, want)
	}
	if got, want := srv.absRuntimePath(".trash/x"), filepath.Join(srv.cfg.RuntimeRoot(), ".trash", "x"); got != want {
		t.Errorf("absRuntimePath = %q, 期望 %q", got, want)
	}
	if got, want := srv.uploadDir("u-1"), filepath.Join(srv.cfg.RuntimeRoot(), config.UploadsDirName, "u-1"); got != want {
		t.Errorf("uploadDir = %q, 期望 %q", got, want)
	}
	if got, want := srv.pendingPath("p1"), filepath.Join(srv.cfg.RuntimeRoot(), config.PendingDirName, "p1"); got != want {
		t.Errorf("pendingPath = %q, 期望 %q", got, want)
	}
}

// TestThreeDirLayout 上传落盘进 library，删除后文件进 runtime/.trash，资源树里不出现运行时目录。
func TestThreeDirLayout(t *testing.T) {
	srv, au := newLayoutServer(t)
	admin, _ := adminAndUser(t, srv, au)
	seedDir(t, srv, "/素材")

	content := []byte("png-bytes")
	uploadID := mustCreateSession(t, srv, admin, createUploadRequest{
		Filename: "logo.png", Size: int64(len(content)), Path: "/素材",
	})
	if rec := putChunk(t, srv, admin, uploadID, 0, content); rec.Code != http.StatusOK {
		t.Fatalf("上传分片状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}
	if rec := completeUpload(t, srv, admin, uploadID); rec.Code != http.StatusCreated {
		t.Fatalf("完成状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}

	mustExist(t, srv.absPath("/素材/logo.png"))
	if _, err := os.Stat(filepath.Join(srv.cfg.LibraryRoot(), config.UploadsDirName)); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("资源树里不应出现上传会话目录: %v", err)
	}

	list := request(t, srv, http.MethodGet, "/api/resources?path=/素材", nil, admin)
	items := itemsOf(t, decodeBody(t, list))
	if len(items) != 1 {
		t.Fatalf("列表项数 = %d, 期望 1", len(items))
	}
	id, _ := items[0]["id"].(string)

	if rec := request(t, srv, http.MethodDelete, "/api/resources/"+id, nil, admin); rec.Code != http.StatusNoContent {
		t.Fatalf("删除状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}
	mustExist(t, filepath.Join(srv.cfg.RuntimeRoot(), config.TrashDirName, id))
	mustNotExist(t, srv.absPath("/素材/logo.png"))
}
