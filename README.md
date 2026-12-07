# NutVault 果壳仓

多模态资源管理系统，采用 C/S 架构：Go 服务端负责存储与接口，Flutter 客户端负责浏览与预览。

- 资源本体以文件形式落盘，元数据存入 SQLite，两者分离
- 图片、视频、音频、文本、PDF 全部支持应用内在线预览，未归类资源按内容给出文本或十六进制视图
- 客户端支持 Android、iOS、Web、Windows

接口细节见 [docs/API.md](docs/API.md)。

## 目录结构

```
nut-vault/
├── docs/
│   └── API.md          接口文档
├── server/            Go 服务端
│   ├── cmd/nutvault/   入口：配置装配、优雅退出、一致性巡检
│   └── internal/
│       ├── model/      领域模型与类型归类（最底层，无内部依赖）
│       ├── config/     环境变量配置
│       ├── store/      SQLite 存储层（筛选/统计/分页全部下推 SQL）
│       ├── thumb/      缩略图生成与磁盘缓存
│       ├── api/        HTTP 路由、中间件与请求处理
│       └── testutil/   各包测试共用的辅助函数
└── client/            Flutter 客户端
    ├── web/pdfjs/      pdf.js 与 cMap 字体包（浏览器端 PDF 渲染）
    └── lib/
        ├── core/       配置、格式化
        ├── models/     数据模型
        ├── services/   HTTP 层与下载/临时文件落盘的平台适配
        ├── pages/      首页、设置页、各类型预览页
        ├── widgets/    可复用组件
        └── dialogs/    对话框
```

依赖方向单向向下：`api → store / thumb → model`，`api → config`。`api` 只依赖 `store` 与 `thumb` 暴露的接口，不依赖具体实现，因此路由层可在不改动的前提下替换存储或缩略图实现。

## 启动服务端

需要 Go 1.26 及以上。

```bash
cd server
go run ./cmd/nutvault
```

默认监听 `http://localhost:8080`，资源文件写入 `uploads/`，元数据库为 `data/nutvault.db`。

### 环境变量

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `PORT` | `8080` | 监听端口 |
| `NUTVAULT_DATA_DIR` | `uploads` | 资源文件目录 |
| `NUTVAULT_DB` | `data/nutvault.db` | 元数据库路径 |
| `NUTVAULT_MAX_UPLOAD_MB` | `256` | 单文件上传上限 |

启动时会巡检元数据与磁盘文件是否一致，只打印告警，不做任何删除。

## 启动客户端

需要 Flutter 3.47 及以上。

```bash
cd client
flutter pub get
flutter run
```


服务端地址在应用内「设置」页配置，默认值见 `lib/core/constants.dart` 的 `kDefaultServerUrl`：

- 手机真机：填服务端所在机器的局域网 IP
- Android 模拟器：用 `10.0.2.2` 访问宿主机
- Web / Windows 桌面：填 `http://localhost:8080`

设置页的「保存并测试连接」会调用 `/api/health`，返回资源总数与实际上传上限。

## 接口一览

完整说明见 [docs/API.md](docs/API.md)。

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| GET | `/api/health` | 运行状态、资源总数、上传上限 |
| GET | `/api/resources` | 列表，支持 `type` `search` `tag` `page` `size` |
| POST | `/api/resources` | multipart 上传，字段 `file` `name` `tags` `description` |
| GET | `/api/resources/{id}` | 资源详情 |
| PUT | `/api/resources/{id}` | 局部更新 `name` `tags` `description` |
| DELETE | `/api/resources/{id}` | 删除元数据、原始文件与缩略图缓存 |
| GET | `/api/resources/{id}/file` | 预览或下载，支持 Range 与 ETag，`?download=1` 输出附件头 |
| GET | `/api/resources/{id}/thumb` | 缩略图，`w` 取值 32~1024，默认 256 |

列表接口一次返回分页数据与各类型统计。统计与分页共用搜索和标签条件，类型条件只作用于分页，因此筛选条上的数字反映的是当前搜索词下各类型的实际数量。

## 预览能力

所有类型都在应用内预览，无需借助外部程序。

| 类型 | 预览方式 |
| --- | --- |
| 图片 | 缩放与拖动，列表缩略图走服务端缩略图接口；SVG 走矢量渲染器 |
| 视频 | 内嵌播放，支持进度拖动、倍速、全屏，服务端支持 Range 分段 |
| 音频 | 内嵌播放，支持进度拖动 |
| 文本 | 按行虚拟列表加行号，仅加载前 2 MB，按 BOM 识别 UTF-8 / UTF-16，失败回退 GBK |
| PDF | 应用内渲染，支持双指缩放、翻页与页码跳转 |
| 其他 | 按内容判定：可解码为文本时走文本视图，否则走十六进制视图，两者可切换 |

PDF 渲染依赖随包分发的预编译 pdfium；浏览器端改用 pdf.js，脚本与 cMap 字体包已随工程放在 `client/web/pdfjs/`，不依赖 CDN。

## 测试

```bash
cd server && go test ./...     # 55 项
cd client && flutter test     # 36 项
```

## 已知限制

- **文本与未归类资源预览只加载前 2 MB。** 更大的文件会显示截断提示，不提供全文浏览。
- **缩略图仅支持 jpg、jpeg、png、gif、webp。** SVG 需要渲染引擎，视频缩略图需要 ffmpeg，两者都未实现，列表中回退为类型图标。
- **音频复用 `video_player` 的播放内核。** 若某个平台对纯音频容器支持不佳，需要换成专门的音频播放库。
- **Windows 端首次构建 PDF 功能需联网。** pdfx 会在 CMake 阶段下载预编译 pdfium 二进制，之后可离线构建。
- **服务端没有鉴权。** 适用于可信局域网，暴露到公网前需要自行加上访问控制。
- **默认 Go 模块代理不可达时**可切换：`go env -w GOPROXY=https://goproxy.cn,direct`。
