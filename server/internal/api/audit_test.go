package api

import (
	"net/http"
	"net/url"
	"os"
	"strconv"
	"testing"
	"time"

	"nutvault/internal/auth"
	"nutvault/internal/model"
	"nutvault/internal/store"
)

// formatInt 把整数格式化为十进制字符串。
func formatInt(n int64) string {
	return strconv.FormatInt(n, 10)
}

// loginViaHTTP 创建用户并通过登录接口获取 access token，登录动作因此留痕。
//
// 新建账号默认待改密（决策 24），这里先改一次密码模拟用户完成首次改密，
// 否则拿到的 token 会被中间件拦截，访问业务接口一律 403。
func loginViaHTTP(t *testing.T, srv *Server, au *auth.Service, username, password, role string) string {
	t.Helper()

	created, err := au.CreateUser(t.Context(), username, password, role)
	if err != nil {
		t.Fatalf("创建用户失败: %v", err)
	}
	if err := au.ChangePassword(t.Context(), created.ID, password, password); err != nil {
		t.Fatalf("清除待改密标记失败: %v", err)
	}
	rec := request(t, srv, http.MethodPost, "/api/auth/login",
		map[string]string{"username": username, "password": password}, "")
	if rec.Code != http.StatusOK {
		t.Fatalf("登录状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}
	token, ok := decodeBody(t, rec)["access_token"].(string)
	if !ok || token == "" {
		t.Fatalf("登录响应缺少 access_token: %s", rec.Body.String())
	}
	return token
}

// auditItems 查询操作日志并返回条目。
func auditItems(t *testing.T, srv *Server, token, query string) []map[string]any {
	t.Helper()

	path := "/api/audit"
	if query != "" {
		path += "?" + query
	}
	rec := request(t, srv, http.MethodGet, path, nil, token)
	if rec.Code != http.StatusOK {
		t.Fatalf("查询日志状态码 = %d, 响应: %s", rec.Code, rec.Body.String())
	}
	return itemsOf(t, decodeBody(t, rec))
}

// findAudit 按动作与目标查找日志条目。
func findAudit(items []map[string]any, action, target string) map[string]any {
	for _, item := range items {
		if item["action"] != action {
			continue
		}
		if target == "" || item["target"] == target {
			return item
		}
	}
	return nil
}

func TestAuditRecordsWriteOperations(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin := loginViaHTTP(t, srv, au, "root", "adminpass", "admin")
	user := loginViaHTTP(t, srv, au, "alice", "secret123", "user")

	// 登录本身留痕。
	login := findAudit(auditItems(t, srv, admin, "action=auth.login"), store.ActionAuthLogin, "root")
	if login == nil {
		t.Fatal("缺少登录日志")
	}
	if login["result"] != store.ResultOK || login["username"] != "root" {
		t.Errorf("登录日志 = %v", login)
	}

	// 资源创建：管理员上传。
	seedDir(t, srv, "/素材")
	content := []byte("content")
	uploadID := mustCreateSession(t, srv, admin, createUploadRequest{
		Filename: "logo.png", Size: int64(len(content)), Path: "/素材",
	})
	if rec := putChunk(t, srv, admin, uploadID, 0, content); rec.Code != http.StatusOK {
		t.Fatalf("上传分片状态码 = %d", rec.Code)
	}
	done := completeUpload(t, srv, admin, uploadID)
	if done.Code != http.StatusCreated {
		t.Fatalf("完成状态码 = %d", done.Code)
	}
	resourceID := decodeBody(t, done)["resource"].(map[string]any)["id"].(string)

	items := auditItems(t, srv, admin, "")
	if entry := findAudit(items, store.ActionResourceCreate, "/素材/logo.png"); entry == nil {
		t.Errorf("缺少创建日志: %v", items)
	}

	// 标签更新。
	if rec := request(t, srv, http.MethodPatch, "/api/resources/"+resourceID,
		map[string]any{"tags": []string{"素材"}}, admin); rec.Code != http.StatusOK {
		t.Fatalf("打标签状态码 = %d", rec.Code)
	}
	items = auditItems(t, srv, admin, "")
	tagged := findAudit(items, store.ActionResourceTag, "/素材/logo.png")
	if tagged == nil {
		t.Errorf("缺少标签日志: %v", items)
	}

	// 重命名与移动分别记录。
	if rec := request(t, srv, http.MethodPatch, "/api/resources/"+resourceID,
		map[string]any{"name": "brand.png"}, admin); rec.Code != http.StatusOK {
		t.Fatalf("重命名状态码 = %d", rec.Code)
	}
	if rec := request(t, srv, http.MethodPatch, "/api/resources/"+resourceID,
		map[string]any{"path": "/"}, admin); rec.Code != http.StatusOK {
		t.Fatalf("移动状态码 = %d", rec.Code)
	}
	items = auditItems(t, srv, admin, "")
	if entry := findAudit(items, store.ActionResourceUpdate, "/素材/brand.png"); entry == nil {
		t.Errorf("缺少重命名日志: %v", items)
	}
	move := findAudit(items, store.ActionResourceMove, "/brand.png")
	if move == nil {
		t.Errorf("缺少移动日志: %v", items)
	}
	if detail, ok := move["detail"].(string); !ok || detail == "" {
		t.Errorf("移动日志应记录原路径: %v", move)
	}

	// 删除、还原、彻底清除。
	if rec := request(t, srv, http.MethodDelete, "/api/resources/"+resourceID, nil, admin); rec.Code != http.StatusNoContent {
		t.Fatalf("删除状态码 = %d", rec.Code)
	}
	if rec := request(t, srv, http.MethodPost, "/api/trash/"+resourceID+"/restore", nil, admin); rec.Code != http.StatusOK {
		t.Fatalf("还原状态码 = %d", rec.Code)
	}
	if rec := request(t, srv, http.MethodDelete, "/api/resources/"+resourceID, nil, admin); rec.Code != http.StatusNoContent {
		t.Fatalf("再次删除状态码 = %d", rec.Code)
	}
	if rec := request(t, srv, http.MethodDelete, "/api/trash/"+resourceID, nil, admin); rec.Code != http.StatusNoContent {
		t.Fatalf("彻底清除状态码 = %d", rec.Code)
	}

	items = auditItems(t, srv, admin, "")
	for _, action := range []string{
		store.ActionResourceDelete,
		store.ActionTrashRestore,
		store.ActionTrashPurge,
	} {
		if findAudit(items, action, "") == nil {
			t.Errorf("缺少 %s 日志", action)
		}
	}

	// 审核通过与驳回。
	pendingID := uploadPending(t, srv, user, "poster.jpg", []byte("poster"))
	if rec := request(t, srv, http.MethodPost, "/api/pending/"+pendingID+"/approve", nil, admin); rec.Code != http.StatusOK {
		t.Fatalf("审核通过状态码 = %d", rec.Code)
	}
	rejectID := uploadPending(t, srv, user, "bad.jpg", []byte("bad"))
	if rec := request(t, srv, http.MethodPost, "/api/pending/"+rejectID+"/reject",
		map[string]string{"reason": "尺寸不符合要求"}, admin); rec.Code != http.StatusNoContent {
		t.Fatalf("驳回状态码 = %d", rec.Code)
	}

	items = auditItems(t, srv, admin, "")
	if entry := findAudit(items, store.ActionPendingApprove, "/poster.jpg"); entry == nil {
		t.Errorf("缺少审核通过日志: %v", items)
	}
	rejected := findAudit(items, store.ActionPendingReject, "/bad.jpg")
	if rejected == nil {
		t.Errorf("缺少驳回日志: %v", items)
	}
	if rejected["detail"] != "尺寸不符合要求" {
		t.Errorf("驳回原因 = %v", rejected["detail"])
	}

	// 一致性校准。
	if err := os.WriteFile(srv.absPath("/stray.png"), []byte("x"), 0o644); err != nil {
		t.Fatalf("写入文件失败: %v", err)
	}
	diff := findDiff(scanDiffs(t, srv, admin), diffDiskOnly, "/stray.png")
	if diff == nil {
		t.Fatal("缺少差异")
	}
	if rec := resolve(t, srv, admin, int(diff["id"].(float64)), actionRegister); rec.Code != http.StatusOK {
		t.Fatalf("校准状态码 = %d", rec.Code)
	}
	items = auditItems(t, srv, admin, "")
	if entry := findAudit(items, store.ActionConsistencyResolve, "/stray.png"); entry == nil {
		t.Errorf("缺少校准日志: %v", items)
	}
}

// uploadPending 以普通用户身份上传一个待审核文件，返回待审核 ID。
func uploadPending(t *testing.T, srv *Server, token, filename string, content []byte) string {
	t.Helper()

	uploadID := mustCreateSession(t, srv, token, createUploadRequest{
		Filename: filename, Size: int64(len(content)),
	})
	if rec := putChunk(t, srv, token, uploadID, 0, content); rec.Code != http.StatusOK {
		t.Fatalf("上传分片状态码 = %d", rec.Code)
	}
	done := completeUpload(t, srv, token, uploadID)
	if done.Code != http.StatusCreated {
		t.Fatalf("完成状态码 = %d, 响应: %s", done.Code, done.Body.String())
	}
	return decodeBody(t, done)["resource"].(map[string]any)["id"].(string)
}

// TestAuditSkipsReadOperations 覆盖读操作不留痕（决策 37）。
func TestAuditSkipsReadOperations(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	file := seedFile(t, srv, "/素材/logo.png", "content")
	seedDir(t, srv, "/素材")

	before := len(auditItems(t, srv, admin, ""))

	// 列表、详情、搜索、预览、下载、缩略图、压缩包、托管密码读取。
	request(t, srv, http.MethodGet, "/api/resources", nil, admin)
	request(t, srv, http.MethodGet, "/api/resources?path=/素材", nil, admin)
	request(t, srv, http.MethodGet, "/api/resources?q=logo", nil, admin)
	request(t, srv, http.MethodGet, "/api/resources/"+file.ID, nil, admin)
	getFile(t, srv, "/api/resources/"+file.ID+"/file", admin, nil)
	getFile(t, srv, "/api/resources/"+file.ID+"/thumb", admin, nil)
	getFile(t, srv, "/api/resources/"+file.ID+"/secret", admin, nil)
	request(t, srv, http.MethodGet, "/api/health", nil, "")
	request(t, srv, http.MethodGet, "/api/trash", nil, admin)
	request(t, srv, http.MethodGet, "/api/consistency/diff", nil, admin)
	request(t, srv, http.MethodGet, "/api/pending", nil, admin)

	after := len(auditItems(t, srv, admin, ""))
	if after != before {
		t.Errorf("读操作不应留痕: 之前 %d 条, 之后 %d 条", before, after)
	}
}

func TestAuditFiltersAndPaging(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin := loginViaHTTP(t, srv, au, "root", "adminpass", "admin")
	user := loginViaHTTP(t, srv, au, "alice", "secret123", "user")

	// 产生若干条日志：登录 2 条 + 管理员上传 1 条 + 普通用户上传 1 条。
	content := []byte("x")
	adminUpload := mustCreateSession(t, srv, admin, createUploadRequest{
		Filename: "a.png", Size: int64(len(content)),
	})
	putChunk(t, srv, admin, adminUpload, 0, content)
	completeUpload(t, srv, admin, adminUpload)

	userUpload := mustCreateSession(t, srv, user, createUploadRequest{
		Filename: "b.png", Size: int64(len(content)),
	})
	putChunk(t, srv, user, userUpload, 0, content)
	completeUpload(t, srv, user, userUpload)

	// 两条登录日志加管理员上传一条；普通用户上传进暂存区，不产生 resource.create。
	all := auditItems(t, srv, admin, "")
	if len(all) < 3 {
		t.Fatalf("日志条数 = %d, 期望至少 3", len(all))
	}

	// 按动作过滤。
	logins := auditItems(t, srv, admin, "action="+url.QueryEscape(store.ActionAuthLogin))
	if len(logins) != 2 {
		t.Errorf("登录日志 = %d 条, 期望 2", len(logins))
	}

	// 按操作人过滤：取普通用户的登录日志中的 user_id。
	var userID float64
	for _, item := range logins {
		if item["username"] == "alice" {
			userID = item["user_id"].(float64)
		}
	}
	if userID == 0 {
		t.Fatalf("未找到普通用户的登录日志: %v", logins)
	}
	byUser := auditItems(t, srv, admin, "user_id="+url.QueryEscape(formatInt(int64(userID))))
	if len(byUser) == 0 {
		t.Error("按操作人过滤应返回该用户的日志")
	}
	for _, item := range byUser {
		if item["user_id"] != userID {
			t.Errorf("按操作人过滤混入其他用户: %v", item)
		}
	}

	// 按时间过滤：from 取未来时间应无结果。
	future := model.FormatTime(srv.now().Add(time.Hour))
	if items := auditItems(t, srv, admin, "from="+url.QueryEscape(future)); len(items) != 0 {
		t.Errorf("from 为未来时间时应无结果, 实际 %d 条", len(items))
	}
	past := model.FormatTime(srv.now().Add(-time.Hour))
	if items := auditItems(t, srv, admin, "from="+url.QueryEscape(past)); len(items) == 0 {
		t.Error("from 为过去时间时应有结果")
	}

	// 分页。
	first := request(t, srv, http.MethodGet, "/api/audit?limit=2", nil, admin)
	if first.Code != http.StatusOK {
		t.Fatalf("分页状态码 = %d", first.Code)
	}
	firstBody := decodeBody(t, first)
	if len(itemsOf(t, firstBody)) != 2 || firstBody["has_more"] != true {
		t.Errorf("首页 = %s", first.Body.String())
	}
	cursor, ok := firstBody["next_cursor"].(string)
	if !ok || cursor == "" {
		t.Fatalf("首页缺少 next_cursor: %s", first.Body.String())
	}

	second := request(t, srv, http.MethodGet, "/api/audit?limit=2&cursor="+url.QueryEscape(cursor), nil, admin)
	if second.Code != http.StatusOK {
		t.Fatalf("第二页状态码 = %d", second.Code)
	}
	secondItems := itemsOf(t, decodeBody(t, second))
	firstItems := itemsOf(t, firstBody)
	if len(secondItems) == 0 || secondItems[0]["id"] == firstItems[0]["id"] {
		t.Errorf("第二页与首页重复: %v", secondItems)
	}

	// 末页游标为 null。
	last := request(t, srv, http.MethodGet, "/api/audit?limit=200", nil, admin)
	lastBody := decodeBody(t, last)
	if lastBody["has_more"] != false || lastBody["next_cursor"] != nil {
		t.Errorf("末页 = %s", last.Body.String())
	}
}

func TestAuditInvalidParams(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	cases := []string{
		"limit=abc",
		"limit=201",
		"user_id=abc",
		"from=2026-12-06",
		"to=not-a-time",
		"cursor=not-base64!!",
	}
	for _, query := range cases {
		rec := request(t, srv, http.MethodGet, "/api/audit?"+query, nil, admin)
		if rec.Code != http.StatusBadRequest {
			t.Errorf("%s 状态码 = %d, 期望 400", query, rec.Code)
		}
	}
}

func TestAuditPermissions(t *testing.T) {
	srv, au, _ := newTestServer(t)
	_, user := adminAndUser(t, srv, au)

	if rec := request(t, srv, http.MethodGet, "/api/audit", nil, user); rec.Code != http.StatusForbidden {
		t.Errorf("普通用户状态码 = %d, 期望 403", rec.Code)
	}
	if rec := request(t, srv, http.MethodGet, "/api/audit", nil, ""); rec.Code != http.StatusUnauthorized {
		t.Errorf("未登录状态码 = %d, 期望 401", rec.Code)
	}
}

func TestAuditLoginFailure(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := adminAndUser(t, srv, au)

	if rec := request(t, srv, http.MethodPost, "/api/auth/login",
		map[string]string{"username": "root", "password": "wrong"}, ""); rec.Code != http.StatusUnauthorized {
		t.Fatalf("登录状态码 = %d", rec.Code)
	}

	items := auditItems(t, srv, admin, "action="+url.QueryEscape(store.ActionAuthLogin))
	failed := findAudit(items, store.ActionAuthLogin, "root")
	if failed == nil || failed["result"] != store.ResultError {
		t.Errorf("失败登录应留痕: %v", items)
	}
}
