# NutVault 任务书 · 第一版

依据 `PLAN.md` 的 74 项决策拆解，接口以 `docs/API.md` 的契约为准。

每张任务卡标注依赖的决策编号与对应接口，可独立验收。勾选进度即可跟踪完成情况。

## 里程碑总览

| 里程碑 | 内容 | 任务数 | 产出 |
| --- | --- | --- | --- |
| M0 | 仓库与骨架 | 4 | 能启动的空服务 |
| M1 | 服务端核心 | 6 | 资源 CRUD + 鉴权 |
| M2 | 服务端内容与一致性 | 8 | 预览、回收站、校准、统计 |
| M3 | 管理页 | 3 | 七个功能区可用 |
| M4 | 客户端 | 7 | 移动端与桌面端可浏览上传 |
| M5 | 文档与验收 | 3 | 文档齐备、端到端通过 |

共 31 张任务卡。M1、M2 可并行；M3 依赖 M2；M4 依赖 M1。

---

## M0 · 仓库与骨架

- [x] **T0-1 初始化仓库与目录骨架**
  - [x] `git init`，配 `.gitignore`（忽略 `data/`、`uploads/`、`.pending/`、`.uploads/`、`.thumbs/`、`build/`、`.dart_tool/`、`node_modules/`、`dist/`）
  - [x] 建目录 `server/cmd/nutvault`、`server/internal/{config,model,store,api,auth,thumb,archive,audit}`、`admin/`、`client/`
  - [x] 验收：`git status` 干净，目录结构与规划一致，`.gitignore` 规则生效
  - 依赖决策：无（基础设施）

- [x] **T0-2 服务端依赖与入口**
  - [x] `server/go.mod`，依赖 `modernc.org/sqlite`、`golang.org/x/image`、`github.com/bodgit/sevenzip`、`github.com/nwaples/rardecode/v2`、JWT 库
  - [x] `cmd/nutvault/main.go`：读配置、建数据目录、起 HTTP 服务、优雅退出
  - [x] 验收：`go build ./...` 通过，`go run ./cmd/nutvault` 能启动并响应 `/api/health`
  - 依赖决策：25、47

- [x] **T0-3 配置模块**
  - [x] `internal/config`：环境变量读取（`PORT`、`NUTVAULT_DATA_DIR`、`NUTVAULT_LIBRARY_DIR`、`NUTVAULT_RUNTIME_DIR`、`NUTVAULT_DB_DIR`、`NUTVAULT_DB`、`NUTVAULT_MAX_UPLOAD_MB`、JWT 密钥）
  - [x] 上传上限默认 2 GB
  - [x] 验收：单元测试覆盖默认值与覆盖值
  - 依赖决策：43

- [x] **T0-4 数据目录初始化**
  - [x] 启动时确保目录存在：`<data>/library/`、`<data>/runtime/{.thumbs,.pending,.uploads,.trash}/`、`<data>/meta/`
  - [x] 验收：目录不存在时自动创建，已存在时不报错
  - 依赖决策：73、74

---

## M1 · 服务端核心

- [x] **T1-1 模型层**
  - [x] `internal/model`：`Resource` 结构、类型归类（按扩展名）、哈希计算、标签规范化
  - [x] 纯函数，无外部依赖
  - [x] 验收：单元测试覆盖全部扩展名归类、大小写扩展名、标签去空格与小写化
  - 依赖决策：1、2、9、42

- [x] **T1-2 存储层（SQLite）**
  - [x] `internal/store`：建表、CRUD、游标分页查询、排序、搜索（文件名/标签/类型/内容）
  - [x] 全文索引：仅纯文本文件，用 SQLite FTS5
  - [x] 排序：名称/时间/大小，目录始终在前
  - [x] 游标：排序键 + ID
  - [x] 验收：内存库测试覆盖分页边界、排序、搜索转义（`%` `_` 按字面量）、标签精确匹配
  - 契约：`GET /api/resources`
  - 依赖决策：2、3、4、25、29、30、31、38、39、40、41、42

- [x] **T1-3 用户与鉴权**
  - [x] `internal/auth`：用户表、密码哈希（bcrypt）、JWT 签发与验证、refresh token 存取
  - [x] 启动时若用户表为空则建管理员，密码打印日志
  - [x] 角色两级：管理员 / 普通用户
  - [x] 验收：登录流程测试、token 过期测试、禁用用户后 refresh 失效测试
  - 契约：`POST /api/auth/login`、`/api/auth/refresh`、`/api/auth/logout`、`GET /api/auth/me`、`PATCH /api/auth/password`
  - 依赖决策：12、13、14、15、16

- [x] **T1-4 权限中间件**
  - [x] `internal/api` 中间件：验证 JWT、注入用户身份、写接口校验管理员角色
  - [x] 读接口所有登录用户可访问
  - [x] 验收：普通用户调写接口返回 403，无 token 返回 401，过期 token 返回 401
  - 依赖决策：32

- [x] **T1-5 资源 CRUD 接口**
  - [x] 列表（游标分页 + 排序 + 搜索）、详情、删除（软删除进回收站）
  - [x] 重命名、移动、打标签（管理员）
  - [x] 验收：接口测试覆盖正常路径、404、非法参数、越权
  - 契约：`GET/PATCH/DELETE /api/resources/{id}`、`POST /api/resources/batch`
  - 依赖决策：7、8、11、33、34

- [x] **T1-6 上传接口（含分片与审核）**
  - [x] 分片上传三步：建会话 → 传分片 → 完成
  - [x] 分片 5 MB，存 `.uploads/<会话ID>/`，24 小时过期清理
  - [x] 普通用户上传落 `.pending/` 待审核；管理员上传直接入库
  - [x] 哈希重复检测：重复则拒绝并告知已有位置
  - [x] `onConflict`：`reject` / `rename`
  - [x] 原子落盘：临时文件 + 改名
  - [x] 验收：2 GB 内文件上传、分片续传、重复拒绝、冲突两策略、磁盘不足错误、会话过期清理
  - 契约：`POST /api/uploads`、`PUT /api/uploads/{id}/chunks/{n}`、`GET/DELETE /api/uploads/{id}`、`POST /api/uploads/{id}/complete`、`GET /api/pending`、`POST /api/pending/{id}/approve`、`POST /api/pending/{id}/reject`
  - 依赖决策：9、10、11、43、44、46、49、56、73、74

---

## M2 · 服务端内容与一致性

- [x] **T2-1 文件内容服务**
  - [x] Range 支持、ETag、`immutable` 缓存头、`?download=1` 附件头
  - [x] 验收：206 分段、416 越界、304 条件请求、中文文件名附件头
  - 契约：`GET /api/resources/{id}/file`
  - 依赖决策：26、27

- [x] **T2-2 缩略图**
  - [x] `internal/thumb`：按需生成 JPEG 并缓存到 `.thumbs/`，宽度收敛 32~1024
  - [x] 支持 jpg/png/gif/webp；视频通过 FFmpeg 抽首帧，PDF 回退类型图标
  - [x] 生命周期同步清理
  - [x] 验收：图片与视频生成、缓存命中、宽度收敛、不支持类型 404、删除时清理
  - 契约：`GET /api/resources/{id}/thumb`
  - 依赖决策：28、50

- [x] **T2-3 压缩包服务**
  - [x] `internal/archive`：列目录树、读取内部文件字节流（不落盘）
  - [x] zip / 7z / rar 三格式，均支持密码解密
  - [x] 验收：三格式目录树、内部文件流式读取、加密包密码解密
  - 契约：`GET /api/resources/{id}/archive`、`GET /api/resources/{id}/archive/entry`
  - 依赖决策：19、20、22

- [x] **T2-4 密码托管**
  - [x] 资源可存加密密码：客户端用登录密码派生密钥加密后提交，服务端只存密文
  - [x] 预览加密文件时服务端用该密文无法解密——需客户端提供派生密钥
  - [x] 验收：密文存取、派生密钥验证、错误密钥失败
  - 契约：`GET/PUT/DELETE /api/resources/{id}/secret`
  - 依赖决策：21、67

- [x] **T2-5 回收站**
  - [x] 列表、还原、彻底清除
  - [x] 还原时原路径被占用则拒绝并提示
  - [x] 整树平移：目录连同子内容一起进回收站
  - [x] 占用超阈值时告警
  - [x] 验收：还原冲突、彻底清除后物理文件删除、阈值告警
  - 契约：`GET/DELETE /api/trash`、`POST /api/trash/{id}/restore`、`DELETE /api/trash/{id}`
  - 依赖决策：7、8、35、45

- [x] **T2-6 一致性检查与校准**
  - [x] 启动时扫描：磁盘有库无、库有磁盘无、路径不一致
  - [x] 列出差异 + 可选处理方式，逐条处理（管理员）
  - [x] 验收：三类差异识别、逐条处理生效、处理后重新检查无差异
  - 契约：`GET /api/consistency/diff`、`POST /api/consistency/resolve`
  - 依赖决策：5、6、36

- [x] **T2-7 操作日志**
  - [x] `internal/audit`：记录写操作与校准动作（操作人、时间、类型、路径、结果）
  - [x] 读操作不记录
  - [x] 验收：写操作留痕、读操作不留痕、日志可按时间与操作人查询
  - 契约：`GET /api/audit`
  - 依赖决策：37

- [x] **T2-8 统计与用户管理接口**
  - [x] `GET /api/stats`：资源总数与占用、类型分布、待审核数量与占用、回收站占用、磁盘剩余与使用率、用户数
  - [x] 用户管理：`GET/POST /api/users`、`PATCH/DELETE /api/users/{id}`
  - [x] 禁用用户时同步删除其全部 refresh token
  - [x] 不能删除最后一个管理员
  - [x] 验收：统计数字与实际一致、用户 CRUD 生效、禁用后 token 立即失效
  - 契约：`GET /api/stats`、`GET/POST /api/users`、`PATCH/DELETE /api/users/{id}`
  - 依赖决策：14、16、45

---

## M3 · 管理页

- [x] **T3-1 管理页工程与内嵌**
  - [x] `admin/`：Vue 3 + Vite 项目，路由 `/admin/*`
  - [x] 构建产物通过 Go `embed` 嵌入服务端，`go build` 后单二进制
  - [x] 与 API 同源，共用 JWT 鉴权
  - [x] 验收：`npm run build` 后 `go build` 产出单文件，浏览器可打开管理页并登录
  - 依赖决策：24、71、72

- [x] **T3-2 管理页骨架与导航**
  - [x] 登录页（复用 `/api/auth/login`）
  - [x] 七区导航布局、请求拦截器（自动续期）、错误提示
  - [x] 验收：登录后进入首页、token 过期自动续期、七个入口可切换
  - 依赖决策：15、70

- [x] **T3-3 七个功能区**
  - [x] 统计概览：资源总数、占用、类型分布、待审核数量与占用、回收站占用、磁盘剩余
  - [x] 差异校准：三类差异清单 + 逐条处理
  - [x] 上传审核：待审核列表、通过、驳回（可填原因）
  - [x] 回收站管理：列表、还原、彻底清除
  - [x] 资源管理：列表（搜索/筛选）、预览、下载、重命名、移动、打标签、删除、批量操作
  - [x] 用户管理：创建、禁用、删除、改密码
  - [x] 操作日志：按时间与操作人查询
  - [x] 验收：七区功能可用，写操作留日志
  - 依赖决策：33、34、35、36、37、70

---

## M4 · 客户端

- [x] **T4-1 客户端骨架**
  - [x] `flutter create` 生成平台目录（android/ios/web/windows）
  - [x] `pubspec.yaml` 依赖：dio、flutter_riverpod、shared_preferences、file_picker、path_provider、video_player、photo_view、flutter_svg、pdfx
  - [x] 目录：`lib/{core,models,services,pages,widgets,dialogs}`
  - [x] 验收：`dart analyze` 零告警（No issues found!）
  - 依赖决策：17、57

- [x] **T4-2 HTTP 层与鉴权**
  - [x] `services/api_service.dart`：dio 单例、base URL 可配、JWT 注入、自动续期（401 时用 refresh token 换新，并发去重）
  - [x] token 存本地安全存储（SharedPreferences）
  - [x] 验收：登录、续期、续期失败跳登录页（AuthExpiredException → signedOut → root_gate）
  - 依赖决策：15、60、61

- [x] **T4-3 登录页与设置**
  - [x] 登录页：服务端地址 + 用户名 + 密码
  - [x] 设置页：服务端地址、主题（跟随系统/亮/暗）、退出登录
  - [x] 验收：首次使用填地址、主题切换持久化
  - 依赖决策：58、60、61

- [x] **T4-4 目录浏览与导航**
  - [x] 桌面端：侧边栏常驻目录树 + 文件列表
  - [x] 移动端：单页内容区 + 左上角菜单唤出抽屉（上目录树、下功能入口）
  - [x] 面包屑导航、网格/列表视图切换、游标分页上拉加载
  - [x] 排序（名称/时间/大小，目录在前）
  - [x] 验收：桌面与移动布局、层级进出、视图切换、分页加载、排序
  - 依赖决策：38、39、40、51、52、53、54

- [x] **T4-5 搜索**
  - [x] 搜索框：实时搜索（防抖 300ms）、符号语法提示（`#标签` `:类型` `"内容"`）
  - [x] 结果按类型分组（目录/图片/视频/文本/PDF/压缩包），目录可点击进入
  - [x] 验收：四类语法生效、组合条件 AND、分组展示、点击目录进入
  - 依赖决策：29、30、41、68

- [x] **T4-6 预览页**
  - [x] 图片：缩放、拖动、单击显隐工具栏、左右切换（进入时拉完整有序列表）
  - [x] 视频：播放/暂停、进度、倍速 0.5x~2x、全屏、音量
  - [x] 文本：行号、可选中复制
  - [x] PDF：应用内渲染、缩放、翻页、页码跳转
  - [x] 压缩包：目录树 + 右侧预览区（点击文件就地预览）
  - [x] 加密文件：提示输密码，密码加密后存服务端
  - [x] 验收：五类预览可用、切换范围完整、加密文件解密预览
  - 依赖决策：18、19、20、21、22、62、63、64、65、66、67

- [x] **T4-7 上传与下载**
  - [x] 上传：多选队列、每文件独立进度、可取消、失败自动重试 3 次；完成后提示等待审核
  - [x] 下载：各平台默认位置（Web 浏览器下载 / 移动端系统下载目录 / 桌面端弹选择框）
  - [x] 验收：多文件并发上传、进度准确、取消生效、重试生效、下载落位正确
  - 依赖决策：44、55、56、59、69、73

---

## M5 · 文档与验收

- [x] **T5-1 重写 README**
  - [x] 项目简介、目录结构、启动方式、环境变量、已知限制
  - [x] 替换旧设计内容
  - [x] 验收：命令可照做
  - 依赖决策：无

- [x] **T5-2 按契约实现并核对接口**
  - [x] 契约已定稿于 `docs/API.md`（39 个接口），实现时逐项对照
  - [x] 实现完成后核对：方法、路径、参数、请求体、响应体、状态码、错误文案
  - [x] 发现契约与实现冲突时，先改契约再改实现，保持单一真相
  - [x] 验收：39 个接口与契约逐项一致，无出入
  - 依赖决策：26、48

- [x] **T5-3 端到端验收**
  - [x] 全链路冒烟：登录、上传（分片）、审核、列表、搜索、预览、下载、删除、回收站还原、校准、用户管理
  - [x] 客户端手工验证：桌面与移动布局、五类预览、上传队列
    - 已完成：窄屏与宽屏两套布局、图片/文本/压缩包预览、搜索（防抖、分组、内容命中）
    - 2026-12-08 验收会话（本轮）：
      - 自动化层：契约检查 38 路由通过、冒烟 E2E 38 项全绿、服务端六类真实素材处理 27 项全绿
      - 素材重新生成并上传：photo.png / notes.txt / pack.zip / secret.zip(加密 12345678) / manual.pdf(6页) / clip.mp4
      - Windows 桌面客户端用注入的真实会话进入主页（沙箱禁止键盘事件，见清单 §5）
      - 已点验：PDF 预览（pdfium 加载 + 翻页控件）、Windows 下载保存与取消、加密 zip 服务端链路、密码托管密文存取
      - 上传队列逻辑层用临时 live 测试连真实服务端验证 7 项全通过（并发、取消、重试、判重、管理员/普通用户去向、路径源），测试已删除
      - **视频预览已解决**（决策 73、74）：接入 `fvp` 替换 `video_player_win`（后者的自研 HTTP 流写死 HTTPS，带 header 时访问不了 `http://` 自建服务）。视频入口页给「直接播放」（流式，fvp 用 `avio.headers` 下发 Bearer 头，服务端收到 206 分段）与「下载后播放」（dio 带鉴权头整文件下载后本地播放，退出预览删临时文件）两个按钮，Windows 桌面、Web、Android 三端均点验通过
      - **Android 补验完成**（雷电模拟器 Android 14）：竖屏抽屉（目录树 / 设置 / 退出登录）、视频两种播放方式、下载四种落位（下载目录、选择其他位置、取消无残留、同名加 `(1)`）、上传队列面板与判重提示、退出登录后需重新登录
      - **Android 缺陷已修**（决策 75）：主清单补 `INTERNET` 权限与 `usesCleartextTraffic`。原先 release 包无联网权限；明文被禁时 ExoPlayer 报 Source error，表现为「登录与下载正常、视频流式失败」
      - **缺陷**：GUI 选文件时 `lengthSync()` 为 null 或选中目录会按 0 字节提交，服务端返回 400（已修，见 `client/lib/services/upload_picker.dart`）
      - **本轮补验完成（2026-12-08 晚）**：登录错误提示（3.1.2/3.1.3）、主题持久化（3.1.4）、目录回跳与网格视图（3.3.1/3.3.2）、排序切换（3.3.3）、分页加载 60 项（3.3.4）、下拉刷新（3.3.5）、搜索 `:image` / `:text "quick"` / 点目录定位（3.4.3/3.4.5/3.4.6）、图片滑动切文件（3.5.2）、加密 zip GUI 密码链路（3.5.7）、密码托管全场景（3.8.1/3.8.2/3.8.4：勾选记住后「密码已托管」，重启重登自动填入，refresh token 自动登录下记住禁用且不托管）、改地址立即生效（3.9.1）、设置页版本与资源数（3.9.2）。服务端日志与截图双重留证
      - 验证手段说明：中文搜索词 `adb input text` 打不了，3.4.6 用接口把目录临时改 ASCII 名（sucai）验证后已改回；refresh token 自动登录场景用 force-stop 重启构造
    - 客户端手工验证已完成：仅余子项缺口（3.5.4 超 2 MB 截断提示、3.5.3 倍速/全屏控件未逐一点击）
  - [x] 验收：清单 45/46 通过，1 项部分通过（3.6.2 进度未目视），无不通过项（见 `docs/acceptance-checklist.md`）
  - 依赖决策：全部

---

## M6 · 预览与一致性补齐（后续迭代）

依据 `PLAN.md`、`README.md` 已知限制与后续演进需求拆解；涉及接口变更的卡片必须先改 `docs/API.md` 再改实现。

- [x] **T6-1 音频预览**
  - [x] 服务端类型归类确认常见音频扩展名（`mp3` / `wav` / `flac` / `aac` / `m4a` / `ogg`）及 Range 直出支持（`server/internal/model/kind.go` 已支持）
  - [x] 客户端与管理端补齐音频预览器（管理端已支持；客户端新增 `AudioPreview`，补齐标签/图标）
  - [x] 验收：`flutter analyze` 零告警，`audio_preview_test.dart` 4 项全绿
  - 依赖决策：23

- [x] **T6-2 PDF 加密状态检测**
  - [x] 入库、上传完成与一致性校准时解析 PDF trailer / XRef 加密字典，回写 `encrypted` 字段（`server/internal/api/pdf.go`、`uploads.go`、`consistency.go`）
  - [x] 验收：`go test ./internal/api -run TestIsPDFEncrypted -v` 全部通过（10 个用例，含加密/未加密、XRef 流、防误判）

- [x] **T6-3 solid 压缩包处理**
  - [x] 识别 `f.Solid` 标记，改走 `rardecode.OpenReader` + `Next()` 顺序解码并消费前序条目数据（`server/internal/archive/rar.go`）
  - [x] 验收：`go test ./internal/archive -v` 27 项全部通过（含 RAR4/RAR5 加密用例；仓库内暂未附带 solid rar fixture）

- [x] **T6-4 一致性「忽略」持久化**
  - [x] SQLite 新增 `consistency_ignored` 表与存取方法（`store/consistency.go`），替换进程内存 map；管理页「查看/取消忽略」界面可按需后续补齐接口
  - [x] 验收：`go test ./internal/store -run TestConsistencyIgnoredPaths -v` 与 `go test ./internal/api -run TestConsistency -v`（11 项）全部通过
  - 契约：`GET /api/consistency/diff`、`POST /api/consistency/resolve`

- [ ] **T6-5 Web 端流式视频播放**
  - [ ] 设计并实现短时效签名 URL（或受控 Cookie 鉴权），使浏览器 `<video>` 可在无 Bearer 头下安全分段播放
  - [ ] 验收：Web 端「直接播放」可正常拖动进度，签名过期后返回 401/403，不影响桌面与移动端现有链路

---

## M7 · 安全、运维与质量补强（后续迭代）

- [ ] **T7-1 登录限流持久化与维度优化**
  - [ ] 失败计数改为 SQLite 持久化，结合用户名 + IP 双维度限流并提供管理员手动解锁入口
  - [ ] 验收：重启后锁定仍生效，不因单一用户名误锁所有来源

- [ ] **T7-2 Token 实时吊销（可选）**
  - [ ] 增加用户级 `token_version`（或短周期黑名单），使禁用/删号/降权/改密即时让已签发 access token 失效
  - [ ] 验收：变更权限或密码后旧 access token 立即返回 401

- [ ] **T7-3 7z 真实加密样本验证**
  - [ ] 在 `server/internal/archive` 补齐真实加密 7z 测试样本与解密单测
  - [ ] 验收：`go test ./internal/archive` 覆盖 7z 正常解密与错密报错

- [ ] **T7-4 回收站可选自动清理策略**
  - [ ] 新增默认关闭的配置项（如 `NUTVAULT_TRASH_AUTO_PURGE_DAYS`），开启后定期清理超期条目并记录操作日志
  - [ ] 验收：默认行为不变，开启后仅清理超期条目且物理文件与缩略图同步清理

- [ ] **T7-5 管理页前端自动化测试**
  - [ ] 为 `admin/` 七个功能区补齐关键交互的组件测试或轻量 E2E 测试
  - [ ] 验收：CI 可自动执行并通过

- [ ] **T7-6 手工验收子项收尾**
  - [ ] 补验 `docs/acceptance-checklist.md` 中剩余子项：大文件上传进度/面板重试次数目视、超 2 MB 文本截断提示、视频倍速/全屏控件
  - [ ] 验收：更新清单记录与 `README.md` 已知限制

---

## 依赖关系

```
M0 ──→ M1 ──┬──→ M2 ──→ M3
            │
            └──→ M4
                      M5（贯穿，收集文档与验收）
```

- M0 必须最先完成
- M1 完成后 M2 与 M4 可并行
- M3 依赖 M2 的全部接口
- M5 在 M3、M4 完成后收尾

## 约束

- 每张任务卡一个原子提交，提交后可构建、测试通过
- 服务端测试用内存库，不落盘污染工作区
- 客户端测试不依赖原生资产（PDF 用 pdfx 预编译 pdfium，避免打挂 `flutter test`）
- Go 代理用 `GOPROXY=https://goproxy.cn`，npm 走 `registry.npmmirror.com`
