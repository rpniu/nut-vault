package api

import (
	"bytes"
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"

	"nutvault/internal/auth"
	"nutvault/internal/config"
	"nutvault/internal/model"
	"nutvault/internal/store"
)

// requestRaw 发送原始字节请求体，用于分片上传。
func requestRaw(t *testing.T, srv *Server, method, path string, body []byte, token string) *httptest.ResponseRecorder {
	t.Helper()

	req := httptest.NewRequest(method, path, bytes.NewReader(body))
	req.Header.Set("Content-Type", "application/octet-stream")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}

	rec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec, req)
	return rec
}

// createSession 创建上传会话并返回响应记录。
func createSession(t *testing.T, srv *Server, token string, req createUploadRequest) *httptest.ResponseRecorder {
	t.Helper()
	return request(t, srv, http.MethodPost, "/api/uploads", req, token)
}

// mustCreateSession 创建会话并返回会话 ID。
func mustCreateSession(t *testing.T, srv *Server, token string, req createUploadRequest) string {
	t.Helper()
	rec := createSession(t, srv, token, req)
	if rec.Code != http.StatusCreated {
		t.Fatalf("创建会话状态码 = %d, 期望 201, 响应: %s", rec.Code, rec.Body.String())
	}
	id, ok := decodeBody(t, rec)["upload_id"].(string)
	if !ok || id == "" {
		t.Fatalf("响应缺少 upload_id: %s", rec.Body.String())
	}
	return id
}

// putChunk 上传一个分片。
func putChunk(t *testing.T, srv *Server, token, uploadID string, index int, data []byte) *httptest.ResponseRecorder {
	t.Helper()
	return requestRaw(t, srv, http.MethodPut,
		fmt.Sprintf("/api/uploads/%s/chunks/%d", uploadID, index), data, token)
}

func completeUpload(t *testing.T, srv *Server, token, uploadID string) *httptest.ResponseRecorder {
	t.Helper()
	return request(t, srv, http.MethodPost, "/api/uploads/"+uploadID+"/complete", nil, token)
}

// adminAndUser 创建管理员与普通用户并返回两者的 access token。
func adminAndUser(t *testing.T, srv *Server, au *auth.Service) (adminToken, userToken string) {
	t.Helper()
	adminAccess, _ := loginAs(t, srv, au, "root", "adminpass", "admin")
	userAccess, _ := loginAs(t, srv, au, "alice", "secret123", "user")
	return adminAccess, userAccess
}

func TestUploadFlowAdmin(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)
	seedDir(t, srv, "/素材")

	content := []byte("png-bytes")
	rec := createSession(t, srv, admin, createUploadRequest{
		Filename: "logo.png", Size: int64(len(content)), Path: "/素材",
	})
	if rec.Code != http.StatusCreated {
		t.Fatalf("创建会话状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}
	body := decodeBody(t, rec)
	if body["chunk_size"] != float64(config.ChunkSize) || body["total_chunks"] != float64(1) {
		t.Errorf("分片信息 = %v / %v", body["chunk_size"], body["total_chunks"])
	}
	if chunks, ok := body["uploaded_chunks"].([]any); !ok || len(chunks) != 0 {
		t.Errorf("uploaded_chunks = %v, 期望 []", body["uploaded_chunks"])
	}
	if _, ok := body["expires_at"].(string); !ok {
		t.Errorf("expires_at = %v", body["expires_at"])
	}
	uploadID := body["upload_id"].(string)

	chunk := putChunk(t, srv, admin, uploadID, 0, content)
	if chunk.Code != http.StatusOK {
		t.Fatalf("上传分片状态码 = %d, 响应: %s", chunk.Code, chunk.Body.String())
	}
	chunkBody := decodeBody(t, chunk)
	if chunkBody["index"] != float64(0) || chunkBody["received"] != float64(len(content)) {
		t.Errorf("分片响应 = %v", chunkBody)
	}

	done := completeUpload(t, srv, admin, uploadID)
	if done.Code != http.StatusCreated {
		t.Fatalf("完成状态码 = %d, 期望 201, 响应: %s", done.Code, done.Body.String())
	}
	doneBody := decodeBody(t, done)
	if doneBody["status"] != statusActive {
		t.Errorf("status = %v, 期望 active", doneBody["status"])
	}
	resource, ok := doneBody["resource"].(map[string]any)
	if !ok || resource["path"] != "/素材/logo.png" || resource["id"] == "" {
		t.Fatalf("resource = %v", doneBody["resource"])
	}

	// 物理文件落盘且内容完整。
	data, err := os.ReadFile(srv.absPath("/素材/logo.png"))
	if err != nil || !bytes.Equal(data, content) {
		t.Errorf("落盘内容 = %q, err = %v", data, err)
	}

	// 记录已入库，列表可见。
	list := request(t, srv, http.MethodGet, "/api/resources?path=/素材", nil, admin)
	items := itemsOf(t, decodeBody(t, list))
	if len(items) != 1 || items[0]["id"] != resource["id"] || items[0]["kind"] != "image" {
		t.Errorf("列表 = %v", items)
	}

	// 记录中的哈希等于落盘文件的实际哈希。
	wantHash, err := model.HashFile(srv.absPath("/素材/logo.png"))
	if err != nil {
		t.Fatalf("计算落盘文件哈希失败: %v", err)
	}
	if items[0]["hash"] != wantHash {
		t.Errorf("hash = %v, 期望 %v", items[0]["hash"], wantHash)
	}

	// 会话目录已清理。
	mustNotExist(t, srv.uploadDir(uploadID))
}

func TestUploadIndexesTextContent(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	content := []byte("hello nutvault world")
	uploadID := mustCreateSession(t, srv, admin, createUploadRequest{
		Filename: "notes.txt", Size: int64(len(content)),
	})
	if rec := putChunk(t, srv, admin, uploadID, 0, content); rec.Code != http.StatusOK {
		t.Fatalf("上传分片状态码 = %d", rec.Code)
	}
	if rec := completeUpload(t, srv, admin, uploadID); rec.Code != http.StatusCreated {
		t.Fatalf("完成状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}

	// 文本内容已进入索引，可被内容搜索命中。
	search := request(t, srv, http.MethodGet, "/api/resources?q="+urlEncode(`"nutvault"`), nil, admin)
	if decodeBody(t, search)["total"] != float64(1) {
		t.Errorf("内容搜索结果 = %s", search.Body.String())
	}
}

func TestUploadFlowUserPending(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, user := adminAndUser(t, srv, au)
	seedDir(t, srv, "/素材")

	content := []byte("poster-bytes")
	uploadID := mustCreateSession(t, srv, user, createUploadRequest{
		Filename: "poster.jpg", Size: int64(len(content)), Path: "/素材",
	})
	if rec := putChunk(t, srv, user, uploadID, 0, content); rec.Code != http.StatusOK {
		t.Fatalf("上传分片状态码 = %d", rec.Code)
	}

	done := completeUpload(t, srv, user, uploadID)
	if done.Code != http.StatusCreated {
		t.Fatalf("完成状态码 = %d, 响应: %s", done.Code, done.Body.String())
	}
	doneBody := decodeBody(t, done)
	if doneBody["status"] != statusPending {
		t.Errorf("status = %v, 期望 pending", doneBody["status"])
	}
	resource := doneBody["resource"].(map[string]any)
	if resource["path"] != "/素材/poster.jpg" {
		t.Errorf("目标路径 = %v", resource["path"])
	}
	pendingID := resource["id"].(string)

	// 普通用户看不到待审核文件。
	list := request(t, srv, http.MethodGet, "/api/resources?path=/素材", nil, user)
	if decodeBody(t, list)["total"] != float64(0) {
		t.Errorf("普通用户不应看到待审核文件: %s", list.Body.String())
	}
	mustNotExist(t, srv.absPath("/素材/poster.jpg"))
	mustExist(t, srv.pendingPath(pendingID))

	// 管理员可见待审核列表。
	pendingList := request(t, srv, http.MethodGet, "/api/pending", nil, admin)
	if pendingList.Code != http.StatusOK {
		t.Fatalf("待审核列表状态码 = %d", pendingList.Code)
	}
	pendingBody := decodeBody(t, pendingList)
	if pendingBody["total"] != float64(1) || pendingBody["total_size"] != float64(len(content)) {
		t.Errorf("统计 = %v / %v", pendingBody["total"], pendingBody["total_size"])
	}
	items := itemsOf(t, pendingBody)
	if items[0]["id"] != pendingID || items[0]["name"] != "poster.jpg" ||
		items[0]["target_path"] != "/素材" || items[0]["kind"] != "image" ||
		items[0]["uploader"] != "alice" {
		t.Errorf("待审核项 = %v", items[0])
	}
	if _, ok := items[0]["uploaded_at"].(string); !ok {
		t.Errorf("uploaded_at = %v", items[0]["uploaded_at"])
	}

	// 审核通过后入库并对所有用户可见。
	approve := request(t, srv, http.MethodPost, "/api/pending/"+pendingID+"/approve", nil, admin)
	if approve.Code != http.StatusOK {
		t.Fatalf("审核通过状态码 = %d, 响应: %s", approve.Code, approve.Body.String())
	}
	approved, ok := decodeBody(t, approve)["resource"].(map[string]any)
	if !ok || approved["path"] != "/素材/poster.jpg" {
		t.Errorf("审核结果 = %s", approve.Body.String())
	}
	mustExist(t, srv.absPath("/素材/poster.jpg"))
	mustNotExist(t, srv.pendingPath(pendingID))

	after := request(t, srv, http.MethodGet, "/api/resources?path=/素材", nil, user)
	if decodeBody(t, after)["total"] != float64(1) {
		t.Errorf("审核后普通用户应可见: %s", after.Body.String())
	}
	if rec := request(t, srv, http.MethodGet, "/api/pending", nil, admin); decodeBody(t, rec)["total"] != float64(0) {
		t.Errorf("审核后待审核列表应为空: %s", rec.Body.String())
	}
}

func TestRejectPending(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, user := adminAndUser(t, srv, au)

	content := []byte("reject-me")
	uploadID := mustCreateSession(t, srv, user, createUploadRequest{
		Filename: "bad.png", Size: int64(len(content)),
	})
	if rec := putChunk(t, srv, user, uploadID, 0, content); rec.Code != http.StatusOK {
		t.Fatalf("上传分片状态码 = %d", rec.Code)
	}
	done := completeUpload(t, srv, user, uploadID)
	pendingID := decodeBody(t, done)["resource"].(map[string]any)["id"].(string)
	mustExist(t, srv.pendingPath(pendingID))

	reject := request(t, srv, http.MethodPost, "/api/pending/"+pendingID+"/reject",
		map[string]string{"reason": "尺寸不符合要求"}, admin)
	if reject.Code != http.StatusNoContent {
		t.Fatalf("驳回状态码 = %d, 响应: %s", reject.Code, reject.Body.String())
	}
	mustNotExist(t, srv.pendingPath(pendingID))
	if rec := request(t, srv, http.MethodGet, "/api/pending", nil, admin); decodeBody(t, rec)["total"] != float64(0) {
		t.Errorf("驳回后待审核列表应为空: %s", rec.Body.String())
	}

	// 重复审核返回 404。
	if rec := request(t, srv, http.MethodPost, "/api/pending/"+pendingID+"/reject", nil, admin); rec.Code != http.StatusNotFound {
		t.Errorf("重复驳回状态码 = %d, 期望 404", rec.Code)
	}
}

func TestApprovePendingConflict(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, user := adminAndUser(t, srv, au)

	content := []byte("dup")
	uploadID := mustCreateSession(t, srv, user, createUploadRequest{
		Filename: "logo.png", Size: int64(len(content)),
	})
	if rec := putChunk(t, srv, user, uploadID, 0, content); rec.Code != http.StatusOK {
		t.Fatalf("上传分片状态码 = %d", rec.Code)
	}
	done := completeUpload(t, srv, user, uploadID)
	pendingID := decodeBody(t, done)["resource"].(map[string]any)["id"].(string)

	// 审核前目标位置被占用。
	seedFile(t, srv, "/logo.png", "existing")

	approve := request(t, srv, http.MethodPost, "/api/pending/"+pendingID+"/approve", nil, admin)
	if approve.Code != http.StatusConflict {
		t.Fatalf("状态码 = %d, 期望 409, 响应: %s", approve.Code, approve.Body.String())
	}
	if got := decodeBody(t, approve)["error"]; got != "目标位置已有同名资源" {
		t.Errorf("错误文案 = %v", got)
	}
	// 冲突时待审核项保留，可稍后重试。
	mustExist(t, srv.pendingPath(pendingID))
	if rec := request(t, srv, http.MethodGet, "/api/pending", nil, admin); decodeBody(t, rec)["total"] != float64(1) {
		t.Errorf("冲突后待审核项应保留: %s", rec.Body.String())
	}
}

func TestUploadChunkValidation(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	content := []byte("1234567890")
	uploadID := mustCreateSession(t, srv, admin, createUploadRequest{
		Filename: "a.bin", Size: int64(len(content)),
	})

	// 分片大小不符。
	if rec := putChunk(t, srv, admin, uploadID, 0, []byte("short")); rec.Code != http.StatusBadRequest {
		t.Errorf("分片过小状态码 = %d, 期望 400", rec.Code)
	}
	if rec := putChunk(t, srv, admin, uploadID, 0, []byte("too-long-bytes")); rec.Code != http.StatusBadRequest {
		t.Errorf("分片过大状态码 = %d, 期望 400", rec.Code)
	}
	// 分片序号越界。
	for _, index := range []int{-1, 1, 99} {
		if rec := putChunk(t, srv, admin, uploadID, index, content); rec.Code != http.StatusBadRequest {
			t.Errorf("序号 %d 状态码 = %d, 期望 400", index, rec.Code)
		}
	}
	// 正确分片可重复上传（幂等）。
	for i := 0; i < 2; i++ {
		if rec := putChunk(t, srv, admin, uploadID, 0, content); rec.Code != http.StatusOK {
			t.Errorf("第 %d 次上传状态码 = %d", i+1, rec.Code)
		}
	}
}

func TestUploadIncomplete(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	uploadID := mustCreateSession(t, srv, admin, createUploadRequest{
		Filename: "a.bin", Size: 10,
	})

	rec := completeUpload(t, srv, admin, uploadID)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("状态码 = %d, 期望 400", rec.Code)
	}
	if got := decodeBody(t, rec)["error"]; got != "分片不完整" {
		t.Errorf("错误文案 = %v", got)
	}
}

// TestUploadResume 覆盖多分片上传与断点续传。
func TestUploadResume(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	first := bytes.Repeat([]byte("a"), int(config.ChunkSize))
	last := []byte("tail-bytes")
	total := int64(len(first) + len(last))

	uploadID := mustCreateSession(t, srv, admin, createUploadRequest{
		Filename: "big.bin", Size: total,
	})

	// 先传末片，模拟乱序与中断。
	if rec := putChunk(t, srv, admin, uploadID, 1, last); rec.Code != http.StatusOK {
		t.Fatalf("末片状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}

	status := request(t, srv, http.MethodGet, "/api/uploads/"+uploadID, nil, admin)
	if status.Code != http.StatusOK {
		t.Fatalf("查询会话状态码 = %d", status.Code)
	}
	statusBody := decodeBody(t, status)
	if statusBody["upload_id"] != uploadID || statusBody["total_chunks"] != float64(2) {
		t.Errorf("会话状态 = %v", statusBody)
	}
	uploaded, ok := statusBody["uploaded_chunks"].([]any)
	if !ok || len(uploaded) != 1 || uploaded[0] != float64(1) {
		t.Errorf("uploaded_chunks = %v, 期望 [1]", statusBody["uploaded_chunks"])
	}

	// 未传完时不能完成。
	if rec := completeUpload(t, srv, admin, uploadID); rec.Code != http.StatusBadRequest {
		t.Errorf("分片未齐时完成状态码 = %d, 期望 400", rec.Code)
	}

	// 从断点续传首片。
	if rec := putChunk(t, srv, admin, uploadID, 0, first); rec.Code != http.StatusOK {
		t.Fatalf("首片状态码 = %d", rec.Code)
	}
	done := completeUpload(t, srv, admin, uploadID)
	if done.Code != http.StatusCreated {
		t.Fatalf("完成状态码 = %d, 响应: %s", done.Code, done.Body.String())
	}

	data, err := os.ReadFile(srv.absPath("/big.bin"))
	if err != nil {
		t.Fatalf("读取落盘文件失败: %v", err)
	}
	if int64(len(data)) != total || !bytes.Equal(data[:len(first)], first) || !bytes.Equal(data[len(first):], last) {
		t.Errorf("合并后内容不符, 长度 = %d", len(data))
	}
}

func TestUploadDuplicateAtCreate(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	existing := seedFile(t, srv, "/归档/logo.png", "same-content")

	rec := createSession(t, srv, admin, createUploadRequest{
		Filename: "logo.png", Size: 12, Path: "/", Hash: existing.Hash,
	})
	if rec.Code != http.StatusConflict {
		t.Fatalf("状态码 = %d, 期望 409, 响应: %s", rec.Code, rec.Body.String())
	}
	body := decodeBody(t, rec)
	if body["error"] != "该内容已存在" {
		t.Errorf("错误文案 = %v", body["error"])
	}
	ref, ok := body["existing"].(map[string]any)
	if !ok || ref["id"] != existing.ID || ref["path"] != "/归档/logo.png" {
		t.Errorf("existing = %v", body["existing"])
	}
}

func TestUploadDuplicateAtComplete(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	seedFile(t, srv, "/归档/logo.png", "same-content")

	content := []byte("same-content")
	uploadID := mustCreateSession(t, srv, admin, createUploadRequest{
		Filename: "logo.png", Size: int64(len(content)),
	})
	if rec := putChunk(t, srv, admin, uploadID, 0, content); rec.Code != http.StatusOK {
		t.Fatalf("上传分片状态码 = %d", rec.Code)
	}

	rec := completeUpload(t, srv, admin, uploadID)
	if rec.Code != http.StatusConflict {
		t.Fatalf("状态码 = %d, 期望 409, 响应: %s", rec.Code, rec.Body.String())
	}
	body := decodeBody(t, rec)
	if body["error"] != "该内容已存在" {
		t.Errorf("错误文案 = %v", body["error"])
	}
	if ref, ok := body["existing"].(map[string]any); !ok || ref["path"] != "/归档/logo.png" {
		t.Errorf("existing = %v", body["existing"])
	}
	// 重复内容不应落盘。
	mustNotExist(t, srv.absPath("/logo.png"))
}

func TestUploadHashMismatch(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	content := []byte("content")
	wrongHash := model.HashPrefix + strings.Repeat("0", 64)
	uploadID := mustCreateSession(t, srv, admin, createUploadRequest{
		Filename: "a.bin", Size: int64(len(content)), Hash: wrongHash,
	})
	if rec := putChunk(t, srv, admin, uploadID, 0, content); rec.Code != http.StatusOK {
		t.Fatalf("上传分片状态码 = %d", rec.Code)
	}

	rec := completeUpload(t, srv, admin, uploadID)
	if rec.Code != http.StatusConflict {
		t.Fatalf("状态码 = %d, 期望 409", rec.Code)
	}
	if got := decodeBody(t, rec)["error"]; got != "哈希校验失败" {
		t.Errorf("错误文案 = %v", got)
	}
	mustNotExist(t, srv.absPath("/a.bin"))
}

func TestUploadConflictPolicies(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)
	seedFile(t, srv, "/logo.png", "existing")

	content := []byte("new-content")

	// reject 策略：目标同名时拒绝。
	rejectID := mustCreateSession(t, srv, admin, createUploadRequest{
		Filename: "logo.png", Size: int64(len(content)), OnConflict: conflictReject,
	})
	if rec := putChunk(t, srv, admin, rejectID, 0, content); rec.Code != http.StatusOK {
		t.Fatalf("上传分片状态码 = %d", rec.Code)
	}
	reject := completeUpload(t, srv, admin, rejectID)
	if reject.Code != http.StatusConflict {
		t.Fatalf("reject 策略状态码 = %d, 期望 409, 响应: %s", reject.Code, reject.Body.String())
	}
	if got := decodeBody(t, reject)["error"]; got != "目标位置已有同名资源" {
		t.Errorf("错误文案 = %v", got)
	}
	if data, err := os.ReadFile(srv.absPath("/logo.png")); err != nil || string(data) != "existing" {
		t.Errorf("原文件被覆盖: %q, err = %v", data, err)
	}

	// rename 策略：自动改名后落盘。
	renameID := mustCreateSession(t, srv, admin, createUploadRequest{
		Filename: "logo.png", Size: int64(len(content)), OnConflict: conflictRename,
	})
	if rec := putChunk(t, srv, admin, renameID, 0, content); rec.Code != http.StatusOK {
		t.Fatalf("上传分片状态码 = %d", rec.Code)
	}
	renamed := completeUpload(t, srv, admin, renameID)
	if renamed.Code != http.StatusCreated {
		t.Fatalf("rename 策略状态码 = %d, 响应: %s", renamed.Code, renamed.Body.String())
	}
	resource := decodeBody(t, renamed)["resource"].(map[string]any)
	if resource["path"] != "/logo (1).png" {
		t.Errorf("改名结果 = %v, 期望 /logo (1).png", resource["path"])
	}
	mustExist(t, srv.absPath("/logo (1).png"))
	if data, err := os.ReadFile(srv.absPath("/logo.png")); err != nil || string(data) != "existing" {
		t.Errorf("原文件被覆盖: %q, err = %v", data, err)
	}
}

func TestUploadTooLarge(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	rec := createSession(t, srv, admin, createUploadRequest{
		Filename: "big.bin", Size: srv.cfg.MaxUploadBytes + 1,
	})
	if rec.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("状态码 = %d, 期望 413", rec.Code)
	}
	if got := decodeBody(t, rec)["error"]; got != "上传体积超过上限 2GB" {
		t.Errorf("错误文案 = %v", got)
	}
}

func TestUploadDiskFull(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	srv.freeSpace = func(string) (uint64, error) { return 1024, nil }

	rec := createSession(t, srv, admin, createUploadRequest{
		Filename: "a.bin", Size: 4096,
	})
	if rec.Code != http.StatusInsufficientStorage {
		t.Fatalf("状态码 = %d, 期望 507, 响应: %s", rec.Code, rec.Body.String())
	}
	if got := decodeBody(t, rec)["error"]; got != "磁盘空间不足" {
		t.Errorf("错误文案 = %v", got)
	}
}

func TestUploadSessionExpired(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)
	// 会话有效期与登录态时钟分开，只推进会话时钟，避免 access token 一并过期。
	sessionClock := newFakeClock()
	srv.now = sessionClock.Now

	content := []byte("content")
	uploadID := mustCreateSession(t, srv, admin, createUploadRequest{
		Filename: "a.bin", Size: int64(len(content)),
	})

	// 会话过期后各操作返回 410。
	sessionClock.Advance(uploadTTL + time.Minute)

	if rec := putChunk(t, srv, admin, uploadID, 0, content); rec.Code != http.StatusGone {
		t.Errorf("过期后上传分片状态码 = %d, 期望 410", rec.Code)
	}
	if rec := request(t, srv, http.MethodGet, "/api/uploads/"+uploadID, nil, admin); rec.Code != http.StatusGone {
		t.Errorf("过期后查询状态码 = %d, 期望 410", rec.Code)
	}
	if rec := completeUpload(t, srv, admin, uploadID); rec.Code != http.StatusGone {
		t.Errorf("过期后完成状态码 = %d, 期望 410", rec.Code)
	}
}

func TestCleanupExpiredUploads(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)
	sessionClock := newFakeClock()
	srv.now = sessionClock.Now

	first := mustCreateSession(t, srv, admin, createUploadRequest{Filename: "a.bin", Size: 10})
	second := mustCreateSession(t, srv, admin, createUploadRequest{Filename: "b.bin", Size: 10})

	// 前两个会话过期后再创建第三个，它不应被清理。
	sessionClock.Advance(uploadTTL + time.Minute)
	third := mustCreateSession(t, srv, admin, createUploadRequest{Filename: "c.bin", Size: 10})

	cleaned, err := srv.CleanupExpiredUploads(context.Background())
	if err != nil {
		t.Fatalf("清理失败: %v", err)
	}
	if cleaned != 2 {
		t.Errorf("清理数量 = %d, 期望 2", cleaned)
	}
	mustNotExist(t, srv.uploadDir(first))
	mustNotExist(t, srv.uploadDir(second))
	mustExist(t, srv.uploadDir(third))

	if _, err := srv.store.GetUploadSession(context.Background(), first); err == nil {
		t.Error("过期会话记录未被删除")
	}
	if _, err := srv.store.GetUploadSession(context.Background(), third); err != nil {
		t.Errorf("未过期会话被误删: %v", err)
	}
}

func TestUploadCancel(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	content := []byte("content")
	uploadID := mustCreateSession(t, srv, admin, createUploadRequest{
		Filename: "a.bin", Size: int64(len(content)),
	})
	if rec := putChunk(t, srv, admin, uploadID, 0, content); rec.Code != http.StatusOK {
		t.Fatalf("上传分片状态码 = %d", rec.Code)
	}

	cancel := request(t, srv, http.MethodDelete, "/api/uploads/"+uploadID, nil, admin)
	if cancel.Code != http.StatusNoContent {
		t.Fatalf("取消状态码 = %d, 期望 204", cancel.Code)
	}
	mustNotExist(t, srv.uploadDir(uploadID))
	if _, err := srv.store.GetUploadSession(context.Background(), uploadID); err == nil {
		t.Error("取消后会话记录仍存在")
	}
	if rec := request(t, srv, http.MethodGet, "/api/uploads/"+uploadID, nil, admin); rec.Code != http.StatusNotFound {
		t.Errorf("取消后查询状态码 = %d, 期望 404", rec.Code)
	}
}

func TestUploadInvalidParams(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)
	seedDir(t, srv, "/素材")
	seedFile(t, srv, "/a.png", "x")

	cases := []struct {
		name string
		req  createUploadRequest
	}{
		{"文件名为空", createUploadRequest{Filename: "", Size: 10}},
		{"文件名为路径", createUploadRequest{Filename: "/", Size: 10}},
		{"文件名含非法字符", createUploadRequest{Filename: "a:b.png", Size: 10}},
		{"大小为零", createUploadRequest{Filename: "a.png", Size: 0}},
		{"大小为负", createUploadRequest{Filename: "a.png", Size: -1}},
		{"未知冲突策略", createUploadRequest{Filename: "a.png", Size: 10, OnConflict: "overwrite"}},
		{"目标目录不存在", createUploadRequest{Filename: "a.png", Size: 10, Path: "/不存在"}},
		{"目标不是目录", createUploadRequest{Filename: "a.png", Size: 10, Path: "/a.png"}},
		{"目标路径含上级目录段", createUploadRequest{Filename: "a.png", Size: 10, Path: "/a/../b"}},
		{"哈希格式错误", createUploadRequest{Filename: "a.png", Size: 10, Hash: "md5:abc"}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			rec := createSession(t, srv, admin, tc.req)
			if rec.Code != http.StatusBadRequest {
				t.Errorf("状态码 = %d, 期望 400, 响应: %s", rec.Code, rec.Body.String())
			}
		})
	}
}

// TestUploadFilenameSanitized 覆盖客户端提交带路径的文件名时被剥离路径部分。
func TestUploadFilenameSanitized(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	content := []byte("x")
	uploadID := mustCreateSession(t, srv, admin, createUploadRequest{
		Filename: `C:\Users\alice\logo.png`, Size: int64(len(content)),
	})
	if rec := putChunk(t, srv, admin, uploadID, 0, content); rec.Code != http.StatusOK {
		t.Fatalf("上传分片状态码 = %d", rec.Code)
	}
	done := completeUpload(t, srv, admin, uploadID)
	if done.Code != http.StatusCreated {
		t.Fatalf("完成状态码 = %d, 响应: %s", done.Code, done.Body.String())
	}
	if got := decodeBody(t, done)["resource"].(map[string]any)["path"]; got != "/logo.png" {
		t.Errorf("落盘路径 = %v, 期望 /logo.png", got)
	}
}

func TestUploadSessionOwnership(t *testing.T) {
	srv, au, _ := newTestServer(t)
	owner, _ := loginAs(t, srv, au, "alice", "secret123", "user")
	other, _ := loginAs(t, srv, au, "bob", "secret123", "user")

	uploadID := mustCreateSession(t, srv, owner, createUploadRequest{Filename: "a.bin", Size: 10})

	// 另一个普通用户不能操作他人会话。
	if rec := request(t, srv, http.MethodGet, "/api/uploads/"+uploadID, nil, other); rec.Code != http.StatusForbidden {
		t.Errorf("他人查询状态码 = %d, 期望 403", rec.Code)
	}
	if rec := putChunk(t, srv, other, uploadID, 0, []byte("0123456789")); rec.Code != http.StatusForbidden {
		t.Errorf("他人上传分片状态码 = %d, 期望 403", rec.Code)
	}

	// 未登录不可操作。
	if rec := request(t, srv, http.MethodGet, "/api/uploads/"+uploadID, nil, ""); rec.Code != http.StatusUnauthorized {
		t.Errorf("未登录状态码 = %d, 期望 401", rec.Code)
	}
	if rec := createSession(t, srv, "", createUploadRequest{Filename: "a.bin", Size: 10}); rec.Code != http.StatusUnauthorized {
		t.Errorf("未登录创建会话状态码 = %d, 期望 401", rec.Code)
	}
}

func TestPendingRequiresAdmin(t *testing.T) {
	srv, au, _ := newTestServer(t)
	_, user := adminAndUser(t, srv, au)

	if rec := request(t, srv, http.MethodGet, "/api/pending", nil, user); rec.Code != http.StatusForbidden {
		t.Errorf("普通用户列出待审核状态码 = %d, 期望 403", rec.Code)
	}
	if rec := request(t, srv, http.MethodPost, "/api/pending/x/approve", nil, user); rec.Code != http.StatusForbidden {
		t.Errorf("普通用户审核状态码 = %d, 期望 403", rec.Code)
	}
	if rec := request(t, srv, http.MethodGet, "/api/pending", nil, ""); rec.Code != http.StatusUnauthorized {
		t.Errorf("未登录状态码 = %d, 期望 401", rec.Code)
	}
}

func TestHealthPendingCount(t *testing.T) {
	srv, au, _ := newTestServer(t)
	_, user := adminAndUser(t, srv, au)

	content := []byte("pending-bytes")
	uploadID := mustCreateSession(t, srv, user, createUploadRequest{
		Filename: "a.bin", Size: int64(len(content)),
	})
	if rec := putChunk(t, srv, user, uploadID, 0, content); rec.Code != http.StatusOK {
		t.Fatalf("上传分片状态码 = %d", rec.Code)
	}
	if rec := completeUpload(t, srv, user, uploadID); rec.Code != http.StatusCreated {
		t.Fatalf("完成状态码 = %d", rec.Code)
	}

	health := request(t, srv, http.MethodGet, "/api/health", nil, "")
	if got := decodeBody(t, health)["pending_count"]; got != float64(1) {
		t.Errorf("pending_count = %v, 期望 1", got)
	}
}

func TestFormatBytes(t *testing.T) {
	cases := map[int64]string{
		2 << 30:    "2GB",
		512 << 20:  "512MB",
		1 << 30:    "1GB",
		1536 << 20: "1.5GB",
		1024:       "1024B",
		0:          "0B",
	}
	for in, want := range cases {
		if got := formatBytes(in); got != want {
			t.Errorf("formatBytes(%d) = %q, 期望 %q", in, got, want)
		}
	}
}

func TestTotalChunksAndChunkSize(t *testing.T) {
	sess := &store.UploadSession{Size: config.ChunkSize, TotalChunks: 1}
	if got := expectedChunkSize(sess, 0); got != config.ChunkSize {
		t.Errorf("整分片大小 = %d", got)
	}

	sess = &store.UploadSession{Size: config.ChunkSize + 10, TotalChunks: 2}
	if got := expectedChunkSize(sess, 0); got != config.ChunkSize {
		t.Errorf("首片大小 = %d, 期望 %d", got, config.ChunkSize)
	}
	if got := expectedChunkSize(sess, 1); got != 10 {
		t.Errorf("末片大小 = %d, 期望 10", got)
	}

	if got := totalChunks(1); got != 1 {
		t.Errorf("totalChunks(1) = %d", got)
	}
	if got := totalChunks(config.ChunkSize); got != 1 {
		t.Errorf("totalChunks(整片) = %d, 期望 1", got)
	}
	if got := totalChunks(config.ChunkSize + 1); got != 2 {
		t.Errorf("totalChunks(整片+1) = %d, 期望 2", got)
	}
}

func TestSanitizeFilename(t *testing.T) {
	cases := map[string]string{
		"logo.png":        "logo.png",
		"  logo.png  ":    "logo.png",
		"dir/logo.png":    "logo.png",
		`C:\dir\logo.png`: "logo.png",
		"/a/b/c/logo.png": "logo.png",
		"活动海报.jpg":        "活动海报.jpg",
	}
	for in, want := range cases {
		got, err := sanitizeFilename(in)
		if err != nil {
			t.Errorf("sanitizeFilename(%q) 返回错误: %v", in, err)
			continue
		}
		if got != want {
			t.Errorf("sanitizeFilename(%q) = %q, 期望 %q", in, got, want)
		}
	}

	for _, in := range []string{"", "  ", "/", "..", "a:b.png", "a/b:c.png"} {
		if got, err := sanitizeFilename(in); err == nil {
			t.Errorf("sanitizeFilename(%q) = %q, 期望返回错误", in, got)
		}
	}
}
