# NutVault 服务端镜像：Go 服务端 + go:embed 的管理页。
#
# 构建顺序遵循仓库约定（AGENTS.md §1）：先 admin 前端构建（产物写入
# server/internal/api/webui），再 go build——只改前端不重建，二进制里仍是旧页面。
# SQLite 驱动为 modernc.org/sqlite（纯 Go），CGO_ENABLED=0 产出静态服务端二进制；
# 运行镜像额外安装 FFmpeg，用于视频首帧缩略图。
#
# 构建：docker build -t nutvault .
# 运行：docker run -d -p 8080:8080 -v nutvault-data:/data \
#         -e NUTVAULT_JWT_SECRET=<32字节随机串> nutvault
# 注意：JWT 密钥不设置时每次启动随机生成，容器重启后所有已签发 access token 失效；
# 生产环境必须固定密钥。数据都在 /data 卷：资源树 /data/library、运行时状态 /data/runtime
# （缩略图、待审核、分片、回收站）、元数据库 /data/meta。

# ---------- 阶段 1：管理页前端 ----------
FROM node:22-alpine AS webui
WORKDIR /src/admin
# 先拷 package 文件再 npm ci，利用层缓存：源码变动不触发重装依赖。
COPY admin/package.json admin/package-lock.json ./
RUN npm ci --registry=https://registry.npmmirror.com
COPY admin/ ./
# vite outDir 指向 ../server/internal/api/webui（vite.config.js）
RUN npm run build

# ---------- 阶段 2：Go 编译 ----------
FROM golang:1.27-alpine AS build
WORKDIR /src
# 先拷 go.mod / go.sum 下载依赖，源码变动不触发重新下载。
COPY server/go.mod server/go.sum ./server/
RUN cd server && GOPROXY=https://goproxy.cn,direct go mod download
COPY server/ ./server/
# 用阶段 1 的产物覆盖 embed 目录，保证二进制里的管理页与最新前端一致。
COPY --from=webui /src/server/internal/api/webui/ ./server/internal/api/webui/
RUN cd server && CGO_ENABLED=0 GOOS=linux go build -trimpath -ldflags "-s -w" \
      -o /out/nutvault ./cmd/nutvault

# ---------- 阶段 3：运行镜像 ----------
FROM alpine:3.21
# FFmpeg 负责视频首帧抽帧；非 root 运行，/data 卷首次挂载时沿用镜像内目录属主。
RUN apk add --no-cache ffmpeg \
    && addgroup -S nutvault && adduser -S -G nutvault nutvault \
    && mkdir -p /data && chown -R nutvault:nutvault /data
WORKDIR /app
COPY --from=build /out/nutvault ./

ENV PORT=8080 \
    NUTVAULT_DATA_DIR=/data
VOLUME /data
EXPOSE 8080
USER nutvault
ENTRYPOINT ["/app/nutvault"]
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s \
  CMD wget -qO- "http://127.0.0.1:${PORT:-8080}/api/health" || exit 1
