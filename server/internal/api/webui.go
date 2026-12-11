package api

import (
	"embed"
	"io/fs"
	"log"
	"net/http"
	"strings"
)

// webuiFS 是管理页的构建产物，由 `npm run build` 生成（决策 71）。
//
// 产物随 go build 一起打进二进制，部署时只有一个可执行文件。
//
//go:embed all:webui
var webuiFS embed.FS

// adminHandler 服务内嵌的管理页（决策 71、72）。
//
// 命中静态文件时直接返回，未命中的路径回退到 index.html，交给前端路由处理。
func (s *Server) adminHandler() http.Handler {
	sub, err := fs.Sub(webuiFS, "webui")
	if err != nil {
		// 嵌入目录缺失属于构建期问题，运行期无法恢复。
		panic(err)
	}
	fileServer := http.FileServer(http.FS(sub))

	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		setAdminSecurityHeaders(w)

		path := strings.TrimPrefix(r.URL.Path, "/admin")
		if path == "" || path == "/" {
			serveAdminIndex(w, sub)
			return
		}

		relative := strings.TrimPrefix(path, "/")
		if info, err := fs.Stat(sub, relative); err == nil && !info.IsDir() {
			if strings.HasPrefix(path, "/assets/") {
				// 产物文件名带内容哈希，可长期缓存。
				w.Header().Set("Cache-Control", "public, max-age=31536000, immutable")
			}
			cloned := r.Clone(r.Context())
			cloned.URL.Path = path
			fileServer.ServeHTTP(w, cloned)
			return
		}

		// 前端路由的路径在服务端不存在对应文件，回退到入口页面。
		serveAdminIndex(w, sub)
	})
}

// serveAdminIndex 输出管理页入口文件。
func serveAdminIndex(w http.ResponseWriter, sub fs.FS) {
	data, err := fs.ReadFile(sub, "index.html")
	if err != nil {
		log.Printf("读取管理页入口失败: %v", err)
		writeError(w, http.StatusInternalServerError, msgInternal)
		return
	}

	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	// 入口文件不缓存，保证前端更新后能拿到新的资源清单。
	w.Header().Set("Cache-Control", "no-cache")
	w.Write(data)
}
