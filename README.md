# NutVault 果壳仓

自托管的多用户素材库。资源以文件形式落盘、元数据存入 SQLite，服务端提供 39 个 HTTP 接口；管理页（Vue 3）构建后内嵌进服务端二进制，部署主体只有一个可执行文件加一个数据目录，视频缩略图另依赖 FFmpeg（Docker 镜像已内置）。客户端用 Flutter 编写，覆盖 Android、iOS、Web 与 Windows 桌面。

**当前进度**：服务端、管理页与客户端均已完成（M0–M4），正在做发布前验收（M5，见 `TASKS.md`）。

## 已实现的能力

- **存储分离**：资源按库内路径落盘，元数据存 SQLite；启动时扫描磁盘与元数据的一致性，只报告差异、不做任何删除。
- **多用户鉴权**：access token（15 分钟）+ refresh token（30 天），角色分管理员与普通用户。普通用户可浏览、上传与托管密码，写操作（改名、移动、删除、审核、校准、用户管理）仅管理员可用。登录连续失败 5 次锁定 15 分钟（429）；密码不少于 8 个字符且不超过 72 字节；改密、重置密码、降权与禁用都会立即吊销该用户的全部 refresh token。
- **分片上传**：5 MB 分片，三步式（建会话 → 传分片 → 完成），支持乱序与断点续传；按内容哈希去重，同名冲突可选 `reject` 或 `rename`；会话 24 小时过期并自动清理。
- **上传审核**：普通用户上传的文件进入待审核区，管理员通过后才入库；管理员自己的上传直接入库。
- **搜索**：文件名（`LIKE`）、标签（精确匹配）、类型（`:pdf`）、全文内容（FTS5 trigram，仅纯文本）。语法 `#标签`、`:类型`、`"内容"`，可组合。
- **预览接口**：文件内容支持 Range 分段、ETag 与条件请求；图片缩略图按需生成并缓存（jpg/png/gif/webp，宽度 32–1024，源图单边超过 8192 像素或 64 MP 时不生成），视频通过 FFmpeg 抽取首帧生成缩略图（15 秒超时）；压缩包可列目录树并流式读取内部文件（zip/7z/rar，均支持密码解密，密码走 `X-Archive-Password` 请求头，条目数超过 10 万或解压总量超过 64 GB 时返回 413）。
- **密码托管**：客户端加密后的密文存服务端，服务端不持有明文与解密密钥。
- **回收站**：整树平移、还原、彻底清除、清空；不自动清理，占用超过阈值时在管理页告警。
- **一致性校准**：识别「磁盘有库无」「库有磁盘无」「路径不一致」三类差异，逐条选择处理方式。
- **操作日志**：写操作与校准动作留痕，读操作不记录；支持按动作、操作人、时间区间查询。字段按字符截断到 256，未认证的登录失败不会撑爆库。
- **安全防护**：用户上传内容与管理页响应带 `nosniff`、CSP 与 `X-Frame-Options`；资源树与运行时目录收紧到 0750、落盘文件 0640；上传落盘用独占占位加会话级互斥，避免并发覆盖；一致性处理前复核差异是否仍然成立，不成立返回 409。
- **管理页**：七个功能区（统计概览、资源管理、上传审核、回收站、差异校准、操作日志、用户管理），构建产物内嵌在服务端。
- **客户端**：Android、iOS、Web、Windows 四端。目录浏览（Finder 风格侧栏与目录树、面包屑、列表与网格、图片与视频缩略图、游标分页、排序、桌面端快捷键 `Ctrl/Cmd+F` / `F5` / `Alt+↑`）、搜索（300 ms 防抖、四种语法、按类型分组）、六类预览（图片缩放与滑动切换、视频可选直接播放或下载后播放并支持倍速与全屏、音频播放、文本行号与复制、PDF 翻页、压缩包条目就地预览）、多选上传队列（独立进度、取消、失败重试 3 次、断点续传）、下载（Web 交给浏览器、桌面弹保存框、移动端可写系统下载目录或自选位置），并配备亮暗主题、Liquid Glass 穿透滚动顶栏、WCAG 4.5:1 语义色对比度与网格动态字号适配。

## 目录结构

```
nut-vault/
├── admin/                  管理页前端（Vue 3 + Vite）
│   ├── src/
│   │   ├── api.js          请求封装（401 自动续期）
│   │   ├── router.js       七区路由
│   │   └── views/          登录、布局与七个功能区
│   └── vite.config.js      产物输出到 server/internal/api/webui
├── docs/
│   ├── API.md              39 个接口的契约
│   └── rar-encryption-verification.md
├── client/                 Flutter 客户端（Android / iOS / Web / Windows）
│   ├── lib/
│   │   ├── core/           常量、主题、本地存储
│   │   ├── models/         资源、分页、用户、上传任务
│   │   ├── services/       HTTP 与鉴权、上传队列、下载落位、密码托管
│   │   ├── pages/          登录、浏览、搜索、预览、设置
│   │   └── widgets/        目录树、毛玻璃与状态胶囊、列表与网格、六类预览器、上传面板
│   └── android/            Android 下载落位通道（MediaStore / SAF）
├── server/                 Go 服务端
│   ├── cmd/nutvault/       入口：配置装配、启动扫描、优雅退出
│   └── internal/
│       ├── model/          领域模型与纯函数（类型归类、路径校验、哈希）
│       ├── config/         环境变量与数据目录
│       ├── store/          SQLite 存储层（CRUD、分页、搜索、回收站、审计）
│       ├── auth/           用户、bcrypt、双 token
│       ├── thumb/          缩略图生成与缓存
│       ├── archive/        zip / 7z / rar 读取与解密
│       └── api/            HTTP 路由、中间件、处理函数、内嵌 webui
├── PLAN.md                 72 项设计与决策
├── TASKS.md                分阶段任务卡
└── README.md
```

依赖方向单向向下：`api → store / auth / thumb / archive → model`，`api → config`。

## 快速开始

需要 Go 1.27 及以上、Node.js 18 及以上。

首次构建要先产出管理页，再编译服务端——管理页产物通过 `go:embed` 打进二进制。

```bash
# 1. 构建管理页
cd admin
npm install
npm run build          # 产物写入 server/internal/api/webui

# 2. 编译服务端（单二进制，Windows 上产物为 nutvault.exe）
cd ../server
go build ./cmd/nutvault

# 3. 启动
./nutvault        # Windows: ./nutvault.exe
```

默认监听 `http://localhost:8080`，数据写入工作目录下的 `data/`。

首次启动（用户表为空）会创建管理员并在日志中打印一次初始密码：

```
已创建管理员账号 admin，初始密码：xxxxxxxx
```

打开 <http://localhost:8080/admin/> 用该账号登录，并尽快在「用户管理」中修改密码与创建其他账号。

### 客户端

需要 Flutter 3.50.2（与 CI 一致；迁移到 `material_ui` 后最低 3.47）。客户端不内置服务端地址，首次登录时填写。

```bash
cd client
flutter pub get
flutter run -d chrome        # 或 -d windows，或已连接的 Android 设备
```

打包：

```bash
flutter build apk --release       # Android，产物在 build/app/outputs/flutter-apk/app-release.apk
flutter build windows --release   # Windows 桌面
flutter build web --release       # Web
```

服务端地址按运行环境填写：真机填局域网 IP（如 `http://192.168.1.10:8080`），Android 模拟器用 `http://10.0.2.2:8080`，桌面与 Web 用 `http://localhost:8080`。

Android 构建要求 Gradle 9.5.0、AGP 9.3.1 与 Kotlin Gradle Plugin 2.4.20（Flutter 3.50.2 模板默认值）；首次构建需拉取依赖，耗时明显长于后续构建。

两点构建提示：

- **签名**：`client/android/key.properties` 与 `app/nut-vault-release.jks` 不入库（见 `.gitignore`），缺失时 release 包会回退 debug 签名。CI 上缺 4 个签名 Secret 会直接构建失败，只有把仓库变量 `ALLOW_DEBUG_SIGNING` 设为 `1` 才放行。
- **依赖镜像**：本机直连 `dl.google.com` 不稳定时，用用户级 `~/.gradle/init.gradle` 把 `pluginManagement` 与工程仓库指向阿里云（`maven.aliyun.com/repository/google`、`central`、`gradle-plugin`）。这份配置在仓库外，不影响 CI。

### 开发模式

前后端分开跑，前端热更新，接口请求由 Vite 代理到服务端：

```bash
# 终端 1：服务端
cd server && go run ./cmd/nutvault

# 终端 2：管理页
cd admin && npm run dev     # http://localhost:5173
```

前端改动后需要重新 `npm run build` 并重新编译服务端，否则二进制内仍是旧页面（`server/internal/api/webui/` 除 `.gitkeep` 外已加入 `.gitignore`，打包或跑 `webui_test.go` 前需先构建）。

## 数据目录

默认 `data/`，由 `NUTVAULT_DATA_DIR` 指定。启动时自动创建下列结构：

```
data/                          NUTVAULT_DATA_DIR（数据根）
├── library/                   NUTVAULT_LIBRARY_DIR   资源树，库内路径的基准
│   └── 素材/…                 资源文件，按库内路径存放
├── runtime/                   NUTVAULT_RUNTIME_DIR   运行时状态
│   ├── .pending/              普通用户上传的待审核文件
│   ├── .uploads/<会话 ID>/    分片上传的临时分片
│   ├── .thumbs/               缩略图缓存
│   └── .trash/<资源 ID>/      回收站（整树平移）
└── meta/                      NUTVAULT_DB_DIR        元数据库（SQLite，WAL 模式）
    ├── nutvault.db
    ├── nutvault.db-wal
    └── nutvault.db-shm
```

三个子目录都可以单独指到别处（`NUTVAULT_LIBRARY_DIR`、`NUTVAULT_RUNTIME_DIR`、`NUTVAULT_DB_DIR`，或用 `NUTVAULT_DB` 直接给数据库完整路径）。**资源树与运行时目录必须同卷**：回收站平移、审核通过与上传落盘都依赖 `os.Rename` 的原子性；元数据库可以放到另一块盘或另一个卷，便于分开备份——元数据小而频繁，资源大而少变。

一致性扫描只遍历资源树；`runtime/` 不在其中，数据库文件即使被配置到资源树内也会被跳过。

从旧布局（资源树、四个点目录与数据库混在数据根，或数据库在独立目录）迁移用 `scripts/migrate_layout.py`：先停服，脚本只移动文件、不改 `.env`。

## 环境变量

进程环境变量优先于配置文件，配置文件优先于默认值。服务端启动时读取工作目录下的 `.env`，可用 `NUTVAULT_ENV_FILE` 指定其他路径。示例见 `server/.env.example`，直接运行与 Docker 共用同一份 `server/.env`：

- **直接运行**：`cd server && ./nutvault`，工作目录即 `server/`，读到 `server/.env`。
- **Docker**：根目录的 `docker-compose.yml` 用 `env_file: ./server/.env` 把同一份文件注入容器。容器内 `NUTVAULT_DATA_DIR`、三个子目录与 `PORT` 由 compose 固定为 `/data`、`/data/library`、`/data/runtime`、`/data/meta` 与 `8080`，盖过 `.env` 里的同名值——`.env` 里这五项只有直接运行时生效。

`.env` 不入库（见 `.gitignore`），首次使用从 `server/.env.example` 复制并填入密钥。

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `PORT` | `8080` | 监听端口 |
| `NUTVAULT_DATA_DIR` | `data` | 数据根，三个子目录的父目录 |
| `NUTVAULT_LIBRARY_DIR` | `<数据根>/library` | 资源树根目录，库内路径的基准 |
| `NUTVAULT_RUNTIME_DIR` | `<数据根>/runtime` | 运行时状态（暂存、分片、缩略图、回收站），必须与资源树同卷 |
| `NUTVAULT_DB_DIR` | `<数据根>/meta` | 元数据库目录；可与资源分卷 |
| `NUTVAULT_DB` | `<NUTVAULT_DB_DIR>/nutvault.db` | 元数据库完整路径，优先于 `NUTVAULT_DB_DIR` |
| `NUTVAULT_MAX_UPLOAD_MB` | `2048` | 单文件上传上限（2 GB） |
| `NUTVAULT_TRASH_WARN_MB` | `5120` | 回收站占用告警阈值（5 GB） |
| `NUTVAULT_FFMPEG` | `ffmpeg` | 视频抽帧使用的 FFmpeg 可执行文件，默认从 `PATH` 查找；直接运行需自行安装，Docker 镜像已内置 |
| `NUTVAULT_JWT_SECRET` | 启动时随机生成 | access token 签名密钥；未配置时进程重启即失效 |
| `NUTVAULT_ENV_FILE` | `.env` | 配置文件路径，只能取自进程环境变量 |

## 接口概览

完整契约见 [docs/API.md](docs/API.md)，共 39 个接口：

| 分类 | 数量 | 说明 |
| --- | --- | --- |
| 健康检查 | 1 | 运行状态、版本、资源与待审核数量、上传上限 |
| 认证 | 5 | 登录、续期、退出、当前用户、修改密码 |
| 资源 | 5 | 列表（搜索/排序/游标分页）、详情、更新、删除、批量 |
| 上传 | 5 | 建会话、传分片、查状态、完成、取消 |
| 审核 | 3 | 待审核列表、通过、驳回 |
| 文件内容 | 2 | 文件流（Range/ETag）、缩略图 |
| 压缩包 | 3 | 目录树、内部文件流、密码解密 |
| 密码托管 | 3 | 读取、写入、删除密文 |
| 回收站 | 4 | 列表、还原、彻底清除、清空 |
| 一致性 | 2 | 扫描差异、逐条处理 |
| 用户管理 | 4 | 列表、创建、更新、删除 |
| 操作日志 | 1 | 按动作、操作人、时间查询 |
| 统计 | 1 | 资源、待审核、回收站、磁盘、用户 |

除健康检查、登录与续期外，接口都需要 `Authorization: Bearer <access token>`；标「管理员」的接口对普通用户返回 403。

## 测试

```bash
cd server && go test ./...     # 7 个包有测试，336 个测试函数
cd client && flutter test      # 81 项
cd client && flutter analyze   # 必须零告警
```

| 包 | 测试函数 | 覆盖内容 |
| --- | --- | --- |
| `api` | 166 | 39 个接口的正常路径、错误码、越权、静态服务；登录限流、密码规则、会话吊销、并发上传与回收站回归、安全响应头、一致性复核、三目录布局映射 |
| `store` | 56 | CRUD、分页、搜索、回收站、一致性、审计 |
| `archive` | 27 | zip/7z/rar 格式识别与解密（含真实加密样本）、体量上限 |
| `model` | 26 | 类型归类、路径校验、标签规范化、时间格式 |
| `auth` | 25 | 登录、续期、禁用、最后管理员保护、密码规则与吊销 |
| `config` | 22 | 默认值、覆盖、非法值、目录权限、子目录回退 |
| `thumb` | 14 | 宽度收敛、缩放、缓存清理、尺寸上限与不支持标记 |

客户端 81 项覆盖 HTTP 与续期、登录态、目录浏览、搜索、六类预览的调度（含音频预览）、上传队列（分片切法、并发、取消、重试上限、断点续传）、下载落位与密码托管。`flutter analyze` 无告警，Android、Web、Windows 三端均能构建。

改动接口后跑 `python scripts/check_api_contract.py` 核对契约与实现（接口、字段、状态码）。

管理页没有自动化测试，靠手动验证；服务端的静态资源与 SPA 回退有测试覆盖。

另有两个自检脚本：`scripts/check_api_contract.py` 核对契约与实现是否一致，`scripts/smoke_e2e.py` 对运行中的服务端跑全链路冒烟。完整的验收步骤见 [docs/acceptance-checklist.md](docs/acceptance-checklist.md)。

## 已知限制

- **客户端仍有少量验收子项未逐一点验。** 46 项手工验收中 45 项通过、1 项部分通过（见 [docs/acceptance-checklist.md](docs/acceptance-checklist.md)）；仅余大文件上传进度/重试次数目视、超 2 MB 文本截断提示与视频倍速/全屏控件待补验。
- **Web 端不提供流式视频播放。** `<video>` 无法携带 `Authorization` 头，而服务端只接受 Bearer 头，流式请求必然 401；视频入口页的「直接播放」在 Web 上置灰并说明原因，「下载后播放」（取字节后转 Blob URL）可用。桌面与移动端由播放后端下发鉴权头，不受此限制。
- **Android 客户端允许明文 HTTP。** 主清单开启 `usesCleartextTraffic`（决策 75）：自建服务常见 http 局域网部署，而 ExoPlayer 等 Java HTTP 栈受明文策略限制、dart:io 不受限，不开这一项会出现「登录与下载正常、视频流式失败」。若只允许 HTTPS，应改为 network security config 按域白名单放行。
- **Android 保存到系统下载目录需要 Android 10 及以上。** 该版本起用 MediaStore 写入公共目录且无需权限；更低版本退回应用专属目录，避免申请存储权限。
- **密码托管需要本次会话的登录密码。** 密钥由登录密码派生，密码只驻留内存；自动登录（仅凭 refresh token）时没有密码，需重新登录一次才能自动填入加密文件的密码。
- **7z 没有真实样本验证。** zip 与 rar 用 libarchive 的真实样本验证过（含加密路径，见 [docs/rar-encryption-verification.md](docs/rar-encryption-verification.md)），7z 只覆盖格式识别与错误映射。
- **solid 压缩包只能读出首个文件。** solid 归档的后续文件依赖前序解码，当前实现基于条目随机读取，后续条目会报「密码错误」（误导性提示）。修复方向见验证文档第 6 节。
- **PDF 的加密标记未检测。** `encrypted` 字段目前只对压缩包回写；PDF 需要解析 trailer 中的加密字典，尚未实现。
- **一致性校准的「忽略」不持久化。** 忽略只在当前进程内有效，重启后重新扫描会再次列出。
- **access token 无状态。** 禁用、删除、改密、重置密码或降权后，该用户的 refresh token 会立即全部吊销，但已签发的 access token 在过期前（最长 15 分钟）仍然有效。
- **登录限流只存在进程内存。** 连续失败 5 次锁定 15 分钟，重启后计数清零；按用户名计数，攻击者可以锁定指定用户名（不存在的用户名同样计数，避免探测账号是否存在）。
- **权限收紧只影响新文件。** 资源树与运行时目录按 0750、落盘文件按 0640 创建，历史文件仍是 0755 / 0644，需要时自行 `chmod`。
- **归档上限按声明值判断。** 条目数与解压总量取自压缩包头部，伪造头部的压缩包仍可能解压出更多数据；读取条目时并发已限制为 4。
- **缩略图的两个上限数值等价。** 单边 8192 像素的平方正好是 64 MP，总像素检查目前只是兜底。
- **回收站不自动清理。** 超过阈值只在管理页告警，需要管理员手动清空。
- **单实例部署。** SQLite 与本地文件系统，不支持多实例共享同一数据目录。

## 部署注意

- 生产环境务必设置 `NUTVAULT_JWT_SECRET`：未设置时每次启动随机生成，重启会让所有 access token 失效（客户端需用 refresh token 续期）。
- 单文件上限默认为 2 GB，反向代理需要放开请求体大小；上传走分片，单片 5 MB，代理无需按 2 GB 配置。
- 建议前置 HTTPS 反向代理；接口与页面同源，不需要额外配置 CORS。跨域放行头已包含 `X-Archive-Password`。
- 备份时同时备份 `library/`、`runtime/` 与 `meta/`（`.db` 与 `-wal`、`-shm` 一起复制）。建议分开备份：数据库用 SQLite 在线备份（`.backup` 或 `VACUUM INTO`）高频保存，资源树做低频增量；恢复时先恢复资源再恢复数据库，然后看启动日志的一致性扫描报告。
- 启动时会把资源树根目录、运行时目录与四个运行时子目录收紧到 0750（已存在的目录也会 `chmod`），落盘文件为 0640；元数据库所在目录只确保存在、不改权限，因为它可能与其它服务共用。
- CI 发布需要 4 个签名 Secret（`ANDROID_KEYSTORE_BASE64`、`ANDROID_KEYSTORE_PASSWORD`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_PASSWORD`），缺任一即构建失败；仅在验证流水线时把仓库变量 `ALLOW_DEBUG_SIGNING` 设为 `1` 临时放行。
- 本地打包产物放在 `dist/`（已被 `.gitignore` 忽略）：`nutvault`（Linux amd64）、`nutvault.exe`（Windows）、`nutvault-release.apk`（Android 正式签名）。

## 文档

| 文件 | 内容 |
| --- | --- |
| [PLAN.md](PLAN.md) | 设计与 72 项决策，含技术选型与取舍理由 |
| [docs/API.md](docs/API.md) | 39 个接口的契约：参数、响应体、状态码、错误文案 |
| [TASKS.md](TASKS.md) | 分阶段任务卡与验收标准 |
| [docs/acceptance-checklist.md](docs/acceptance-checklist.md) | 验收清单：自动检查命令与 46 项手工验收步骤 |
| [docs/rar-encryption-verification.md](docs/rar-encryption-verification.md) | 加密 rar 的验证记录与已知限制 |

## 约束

- 服务端测试使用内存库，不写入工作区。
- 管理页构建产物输出到 `server/internal/api/webui/`，除 `.gitkeep` 外已加入 `.gitignore`，不再入库；打包或跑 `webui_test.go` 前需先执行 `npm run build`。
- 客户端测试不依赖原生资产：网络图片统一失败由 errorBuilder 兜底，PDF 只断言组件渲染，视频用替身播放平台验证两种播放方式的入口、鉴权头、进度与取消，上传与下载通过替换平台实现验证。
- npm 依赖走 `registry.npmmirror.com`；Flutter 依赖走 `pub.flutter-io.cn`；Go 模块代理不可达时可用 `go env -w GOPROXY=https://goproxy.cn,direct`。
