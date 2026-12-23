// Package api 提供 HTTP 路由、中间件与请求处理。
//
// 本包只依赖 store、auth、config 与 model 暴露的接口，不直接操作数据库与磁盘。
package api

import (
	"log"
	"net/http"
	"path/filepath"
	"time"

	"nutvault/internal/auth"
	"nutvault/internal/config"
	"nutvault/internal/model"
	"nutvault/internal/store"
	"nutvault/internal/thumb"
)

// Server 持有接口层所需的依赖与路由表。
type Server struct {
	cfg     *config.Config
	store   *store.Store
	auth    *auth.Service
	thumbs  *thumb.Generator
	version string
	mux     *http.ServeMux
	// now 返回当前时间，测试可注入。
	now func() time.Time
	// freeSpace 返回指定路径所在卷的可用字节数，测试可注入。
	freeSpace func(path string) (uint64, error)
	// diskUsage 返回指定路径所在卷的总字节数与可用字节数，测试可注入。
	diskUsage func(path string) (total, free uint64, err error)
	// consistency 缓存最近一次一致性扫描的结果。
	consistency consistencyState
	// loginLimiter 按用户名统计连续登录失败次数，达到上限后锁定一段时间。
	loginLimiter *loginLimiter
}

// New 创建接口层实例并注册路由。
func New(cfg *config.Config, st *store.Store, au *auth.Service, version string) *Server {
	s := &Server{
		cfg:          cfg,
		store:        st,
		auth:         au,
		thumbs:       thumb.New(filepath.Join(cfg.RuntimeRoot(), config.ThumbsDirName), cfg.FFmpegPath),
		version:      version,
		mux:          http.NewServeMux(),
		now:          model.Now,
		freeSpace:    diskFree,
		diskUsage:    diskUsage,
		loginLimiter: newPersistentLoginLimiter(st, model.Now),
	}
	s.routes()
	return s
}

// routes 注册全部路由。公开接口直接挂载，其余接口按需登录或管理员权限。
func (s *Server) routes() {
	// 公开接口（契约「鉴权」一节）。
	s.mux.HandleFunc("GET /api/health", s.handleHealth)
	s.mux.HandleFunc("POST /api/auth/login", s.handleLogin)
	s.mux.HandleFunc("POST /api/auth/refresh", s.handleRefresh)

	// 需登录接口：所有登录用户可访问。
	s.mux.Handle("POST /api/auth/logout", s.authenticated(http.HandlerFunc(s.handleLogout)))
	s.mux.Handle("GET /api/auth/me", s.authenticated(http.HandlerFunc(s.handleMe)))
	s.mux.Handle("PATCH /api/auth/password", s.authenticated(http.HandlerFunc(s.handleChangePassword)))
	s.mux.Handle("GET /api/resources", s.authenticated(http.HandlerFunc(s.handleListResources)))
	s.mux.Handle("GET /api/resources/{id}", s.authenticated(http.HandlerFunc(s.handleGetResource)))
	s.mux.Handle("GET /api/resources/{id}/file", s.fileAuth(http.HandlerFunc(s.handleResourceFile)))
	s.mux.Handle("POST /api/resources/{id}/file-ticket", s.authenticated(http.HandlerFunc(s.handleCreateFileTicket)))
	s.mux.Handle("GET /api/resources/{id}/thumb", s.authenticated(http.HandlerFunc(s.handleResourceThumb)))
	s.mux.Handle("GET /api/resources/{id}/archive", s.authenticated(http.HandlerFunc(s.handleArchiveList)))
	s.mux.Handle("GET /api/resources/{id}/archive/entry", s.authenticated(http.HandlerFunc(s.handleArchiveEntry)))
	s.mux.Handle("GET /api/resources/{id}/secret", s.authenticated(http.HandlerFunc(s.handleGetSecret)))
	s.mux.Handle("PUT /api/resources/{id}/secret", s.authenticated(http.HandlerFunc(s.handlePutSecret)))
	s.mux.Handle("DELETE /api/resources/{id}/secret", s.authenticated(http.HandlerFunc(s.handleDeleteSecret)))
	// 创建目录与上传同权限：普通用户可建目录，文件仍进待审核（决策 56）。
	s.mux.Handle("POST /api/resources/directories", s.authenticated(http.HandlerFunc(s.handleCreateDirectory)))

	// 管理员接口（决策 32）。
	s.mux.Handle("PATCH /api/resources/{id}", s.adminOnly(http.HandlerFunc(s.handleUpdateResource)))
	s.mux.Handle("DELETE /api/resources/{id}", s.adminOnly(http.HandlerFunc(s.handleDeleteResource)))
	s.mux.Handle("POST /api/resources/batch", s.adminOnly(http.HandlerFunc(s.handleBatchResources)))
	s.mux.Handle("GET /api/pending", s.adminOnly(http.HandlerFunc(s.handleListPending)))
	s.mux.Handle("POST /api/pending/{id}/approve", s.adminOnly(http.HandlerFunc(s.handleApprovePending)))
	s.mux.Handle("POST /api/pending/{id}/reject", s.adminOnly(http.HandlerFunc(s.handleRejectPending)))
	s.mux.Handle("GET /api/trash", s.adminOnly(http.HandlerFunc(s.handleListTrash)))
	s.mux.Handle("POST /api/trash/{id}/restore", s.adminOnly(http.HandlerFunc(s.handleRestoreTrash)))
	s.mux.Handle("DELETE /api/trash/{id}", s.adminOnly(http.HandlerFunc(s.handlePurgeTrash)))
	s.mux.Handle("DELETE /api/trash", s.adminOnly(http.HandlerFunc(s.handleEmptyTrash)))
	s.mux.Handle("GET /api/consistency/diff", s.adminOnly(http.HandlerFunc(s.handleConsistencyDiff)))
	s.mux.Handle("POST /api/consistency/resolve", s.adminOnly(http.HandlerFunc(s.handleConsistencyResolve)))
	s.mux.Handle("GET /api/audit", s.adminOnly(http.HandlerFunc(s.handleListAudit)))
	s.mux.Handle("GET /api/stats", s.adminOnly(http.HandlerFunc(s.handleStats)))
	s.mux.Handle("GET /api/users", s.adminOnly(http.HandlerFunc(s.handleListUsers)))
	s.mux.Handle("POST /api/users", s.adminOnly(http.HandlerFunc(s.handleCreateUser)))
	s.mux.Handle("PATCH /api/users/{id}", s.adminOnly(http.HandlerFunc(s.handleUpdateUser)))
	s.mux.Handle("DELETE /api/users/{id}", s.adminOnly(http.HandlerFunc(s.handleDeleteUser)))

	// 上传接口：所有登录用户可用，普通用户上传的文件进入待审核（决策 56）。
	s.mux.Handle("POST /api/uploads", s.authenticated(http.HandlerFunc(s.handleCreateUpload)))
	s.mux.Handle("PUT /api/uploads/{upload_id}/chunks/{index}", s.authenticated(http.HandlerFunc(s.handleUploadChunk)))
	s.mux.Handle("GET /api/uploads/{upload_id}", s.authenticated(http.HandlerFunc(s.handleUploadStatus)))
	s.mux.Handle("POST /api/uploads/{upload_id}/complete", s.authenticated(http.HandlerFunc(s.handleCompleteUpload)))
	s.mux.Handle("DELETE /api/uploads/{upload_id}", s.authenticated(http.HandlerFunc(s.handleCancelUpload)))

	// 管理页（决策 71、72）：静态资源与前端路由回退。
	s.mux.Handle("/admin/", s.adminHandler())
	s.mux.HandleFunc("/admin", func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "/admin/", http.StatusMovedPermanently)
	})

	// 兜底：根路径跳到管理页，其余未注册路径返回统一的 JSON 错误体。
	s.mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/" {
			http.Redirect(w, r, "/admin/", http.StatusFound)
			return
		}
		s.notFound(w, r)
	})
}

// Handler 返回挂载好中间件的处理器。
//
// 中间件自外向内：异常恢复、访问日志、CORS。
func (s *Server) Handler() http.Handler {
	return recoverMiddleware(logMiddleware(cors(s.mux)))
}

// notFound 统一处理未注册的路径与方法。
func (s *Server) notFound(w http.ResponseWriter, r *http.Request) {
	log.Printf("未注册的请求: %s %s", r.Method, r.URL.Path)
	writeError(w, http.StatusNotFound, "接口不存在")
}
