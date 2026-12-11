package api

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"os"
	"sync"
	"testing"

	"nutvault/internal/model"
)

// serveRaw 发送请求且不依赖 *testing.T，供并发用例在 goroutine 中调用。
func serveRaw(srv *Server, method, path string, body []byte, token string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, path, bytes.NewReader(body))
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	rec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec, req)
	return rec
}

// TestCompleteUploadTwice 重复完成同一会话不应重复落盘。
//
// 会话在第一次完成后被清理，第二次在会话锁内重新读取时已不存在，返回 404；
// 落盘文件与记录保持第一次的结果。
func TestCompleteUploadTwice(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)
	seedDir(t, srv, "/素材")

	content := []byte("png-bytes")
	uploadID := mustCreateSession(t, srv, admin, createUploadRequest{
		Filename: "logo.png", Size: int64(len(content)), Path: "/素材",
	})
	if rec := putChunk(t, srv, admin, uploadID, 0, content); rec.Code != http.StatusOK {
		t.Fatalf("上传分片状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}

	first := completeUpload(t, srv, admin, uploadID)
	if first.Code != http.StatusCreated {
		t.Fatalf("首次完成状态码 = %d, 期望 201, 响应: %s", first.Code, first.Body.String())
	}

	second := completeUpload(t, srv, admin, uploadID)
	if second.Code != http.StatusNotFound {
		t.Errorf("重复完成状态码 = %d, 期望 404, 响应: %s", second.Code, second.Body.String())
	}

	data, err := os.ReadFile(srv.absPath("/素材/logo.png"))
	if err != nil || !bytes.Equal(data, content) {
		t.Errorf("落盘内容 = %q, err = %v", data, err)
	}

	list := request(t, srv, http.MethodGet, "/api/resources?path=/素材", nil, admin)
	if items := itemsOf(t, decodeBody(t, list)); len(items) != 1 {
		t.Errorf("记录数 = %d, 期望 1", len(items))
	}
}

// TestConcurrentCompleteUpload 同一会话并发完成只应有一次落盘。
//
// 修复前两个请求会互相截断同一 merged.tmp，先完成者入库后，后到者仍持有同一 inode
// 继续写入，把已登记的文件写坏。
func TestConcurrentCompleteUpload(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)
	seedDir(t, srv, "/素材")

	content := bytes.Repeat([]byte("nutvault"), 512)
	uploadID := mustCreateSession(t, srv, admin, createUploadRequest{
		Filename: "logo.png", Size: int64(len(content)), Path: "/素材",
	})
	if rec := putChunk(t, srv, admin, uploadID, 0, content); rec.Code != http.StatusOK {
		t.Fatalf("上传分片状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}

	const workers = 6
	codes := make([]int, workers)
	start := make(chan struct{})
	var wg sync.WaitGroup
	for i := range workers {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			<-start
			codes[i] = serveRaw(srv, http.MethodPost,
				"/api/uploads/"+uploadID+"/complete", nil, admin).Code
		}(i)
	}
	close(start)
	wg.Wait()

	created, gone := 0, 0
	for _, code := range codes {
		switch code {
		case http.StatusCreated:
			created++
		case http.StatusNotFound:
			gone++
		default:
			t.Errorf("并发完成状态码 = %d, 期望 201 或 404", code)
		}
	}
	if created != 1 || gone != workers-1 {
		t.Errorf("并发完成结果：成功 %d 次、会话已清理 %d 次，期望 1 与 %d", created, gone, workers-1)
	}

	data, err := os.ReadFile(srv.absPath("/素材/logo.png"))
	if err != nil || !bytes.Equal(data, content) {
		t.Fatalf("落盘内容长度 = %d, err = %v, 期望 %d", len(data), err, len(content))
	}

	list := request(t, srv, http.MethodGet, "/api/resources?path=/素材", nil, admin)
	items := itemsOf(t, decodeBody(t, list))
	if len(items) != 1 {
		t.Fatalf("记录数 = %d, 期望 1", len(items))
	}
	wantHash, err := model.HashFile(srv.absPath("/素材/logo.png"))
	if err != nil {
		t.Fatalf("计算落盘文件哈希失败: %v", err)
	}
	if items[0]["hash"] != wantHash {
		t.Errorf("记录哈希 = %v, 期望 %v（文件被并发写入污染）", items[0]["hash"], wantHash)
	}
	mustNotExist(t, srv.uploadDir(uploadID))
}

// TestConcurrentSameNameUploadNoOverwrite 两个会话并发上传同名文件时不得互相覆盖。
//
// 修复前后到者会覆盖先到者刚落盘的文件，随后入库撞唯一索引失败并删除该文件，
// 导致先到者的记录指向不存在的文件。
func TestConcurrentSameNameUploadNoOverwrite(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)
	seedDir(t, srv, "/素材")

	first := bytes.Repeat([]byte("A"), 4096)
	second := bytes.Repeat([]byte("B"), 4096)

	// 两个会话都在目标名空闲时创建，随后并发完成。
	idA := mustCreateSession(t, srv, admin, createUploadRequest{
		Filename: "same.png", Size: int64(len(first)), Path: "/素材", OnConflict: conflictReject,
	})
	idB := mustCreateSession(t, srv, admin, createUploadRequest{
		Filename: "same.png", Size: int64(len(second)), Path: "/素材", OnConflict: conflictReject,
	})
	if rec := putChunk(t, srv, admin, idA, 0, first); rec.Code != http.StatusOK {
		t.Fatalf("上传 A 分片状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}
	if rec := putChunk(t, srv, admin, idB, 0, second); rec.Code != http.StatusOK {
		t.Fatalf("上传 B 分片状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}

	codes := make([]int, 2)
	start := make(chan struct{})
	var wg sync.WaitGroup
	for i, uploadID := range []string{idA, idB} {
		wg.Add(1)
		go func(i int, uploadID string) {
			defer wg.Done()
			<-start
			codes[i] = serveRaw(srv, http.MethodPost,
				"/api/uploads/"+uploadID+"/complete", nil, admin).Code
		}(i, uploadID)
	}
	close(start)
	wg.Wait()

	if codes[0] == codes[1] {
		t.Fatalf("两个并发完成的状态码相同 = %d，期望一方 201 一方 409", codes[0])
	}
	winner := first
	if codes[1] == http.StatusCreated {
		winner = second
	}
	for i, code := range codes {
		if code != http.StatusCreated && code != http.StatusConflict {
			t.Errorf("会话 %d 完成状态码 = %d, 期望 201 或 409", i, code)
		}
	}

	data, err := os.ReadFile(srv.absPath("/素材/same.png"))
	if err != nil {
		t.Fatalf("读取落盘文件失败: %v（成功方的文件被并发请求删除或覆盖）", err)
	}
	if !bytes.Equal(data, winner) {
		t.Errorf("落盘内容长度 = %d, 期望成功方内容长度 %d", len(data), len(winner))
	}

	list := request(t, srv, http.MethodGet, "/api/resources?path=/素材", nil, admin)
	items := itemsOf(t, decodeBody(t, list))
	if len(items) != 1 {
		t.Fatalf("记录数 = %d, 期望 1", len(items))
	}
	wantHash, err := model.HashFile(srv.absPath("/素材/same.png"))
	if err != nil {
		t.Fatalf("计算落盘文件哈希失败: %v", err)
	}
	if items[0]["hash"] != wantHash {
		t.Errorf("记录哈希 = %v, 期望 %v（文件内容与记录不一致）", items[0]["hash"], wantHash)
	}
}
