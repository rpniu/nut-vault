# NutVault 果壳仓

自托管的多用户素材库。服务端由 Go 编写（内嵌 Vue 3 管理页，元数据存 SQLite、资源文件落盘），客户端使用 Flutter（Android / Windows）。

- 功能详情：[docs/FEATURES.md](docs/FEATURES.md)
- 接口契约：[docs/API.md](docs/API.md)（40 个 HTTP 接口）

## 目录结构

```text
nut-vault/
├── admin/          管理页前端（Vue 3 + Vite，产物输出到 server/internal/api/webui）
├── client/         Flutter 客户端（Android / Windows）
│   └── test/       按 services/、pages/、widgets/、support/ 分目录组织
├── docs/
│   ├── API.md      接口契约
│   └── FEATURES.md 功能说明
├── server/         Go 服务端（cmd/nutvault 与 internal/{api/{handler,httpx,middleware},archive,auth,config,model,store,thumb}）
└── scripts/        辅助与自检脚本（check_api_contract.py、extract_changelog.py、reset_password.py、smoke_e2e.py）
```

## 快速开始

### 服务端（含管理页）

需要 Go 1.27+、Node.js 22（与 Dockerfile 和 CI 一致），视频缩略图依赖 FFmpeg（Docker 镜像已内置）。

```bash
# 1. 构建管理页（产物不入库，通过 go:embed 内嵌进二进制；缺失时编译会直接报错）
cd admin
npm install
npm run build

# 2. 编译并启动服务端
cd ../server
go build ./cmd/nutvault
./nutvault          # Windows: ./nutvault.exe
```

默认监听 `http://localhost:8080`，首次启动会创建 `admin` 账号并在日志中打印一次初始密码，打开 `http://localhost:8080/admin/` 登录并及时修改密码。

忘记管理员密码时，停服后在 `server/` 执行 `./nutvault reset-password --username admin`（按提示输入新密码；默认解除禁用并吊销旧令牌与限流记录）。

### 客户端

需要 Flutter 3.50.2（与 CI 一致）。

```bash
cd client
flutter pub get
flutter run -d windows       # 或已连接的 Android 设备
```

打包 Release（版本号通过参数注入，供软件内更新检测使用）：

```bash
flutter build apk --release --build-name=1.2.0 --build-number=12 --dart-define=APP_VERSION=1.2.0 --dart-define=APP_BUILD_NUMBER=12 --dart-define=GITHUB_REPO=rpniu/nut-vault
flutter build windows --release --build-name=1.2.0 --build-number=12 --dart-define=APP_VERSION=1.2.0 --dart-define=APP_BUILD_NUMBER=12 --dart-define=GITHUB_REPO=rpniu/nut-vault
```

### 开发模式

```bash
# 终端 1：服务端
cd server && go run ./cmd/nutvault

# 终端 2：管理页（热更新并代理接口到服务端）
cd admin && npm run dev
```

## 数据目录与关键配置

默认数据根为 `data/`（`NUTVAULT_DATA_DIR`）：

- `library/`（`NUTVAULT_LIBRARY_DIR`）：资源文件树。
- `runtime/`（`NUTVAULT_RUNTIME_DIR`）：`.pending/`、`.uploads/`、`.thumbs/`、`.trash/`（须与 `library/` 同卷）。
- `meta/`（`NUTVAULT_DB_DIR` / `NUTVAULT_DB`）：SQLite 元数据库。

常用环境变量（可配置在 `server/.env`，示例见 `server/.env.example`）：

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `PORT` | `8080` | 监听端口 |
| `NUTVAULT_DATA_DIR` | `data` | 数据根目录 |
| `NUTVAULT_MAX_UPLOAD_MB` | `2048` | 单文件上传上限（MB） |
| `NUTVAULT_TRASH_WARN_MB` | `5120` | 回收站占用告警阈值（MB） |
| `NUTVAULT_TRASH_AUTO_PURGE_DAYS` | `0` | 回收站自动清理保留天数（0 表示关闭） |
| `NUTVAULT_FFMPEG` | `ffmpeg` | 视频抽帧 FFmpeg 路径 |
| `NUTVAULT_JWT_SECRET` | 随机生成 | 生产环境务必显式设置 |
| `NUTVAULT_ENV_FILE` | `.env` | 配置文件路径（仅进程环境变量可指定） |

## 测试

```bash
cd server && go test ./...
cd client && flutter analyze && flutter test
cd admin && npm test
python scripts/check_api_contract.py
```

## 发布与 CI

推送 `v*` 标签会触发 `.github/workflows/release.yml`：`test` 作业运行 Flutter 静态检查与测试，`android` / `windows` 在其通过后并行构建，`server` 作业并行构建管理页、运行 `go test ./...` 并交叉编译多平台服务端包；`release` 汇总生成 `SHA256SUMS.txt` 后创建 GitHub Release（发布说明由 `scripts/extract_changelog.py` 从 `CHANGELOG.md` 提取）。Android 正式签名需配置 `ANDROID_KEYSTORE_BASE64`、`ANDROID_KEYSTORE_PASSWORD`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_PASSWORD`（临时放行可设仓库变量 `ALLOW_DEBUG_SIGNING=1`）。
