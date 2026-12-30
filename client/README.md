# NutVault 客户端

Flutter 客户端，覆盖 Android 与 Windows 桌面。浏览、搜索、预览、上传与下载自建 NutVault 服务端上的素材；不内置服务端地址，首次登录时填写。

整体说明见 [../README.md](../README.md)，接口契约见 [../docs/API.md](../docs/API.md)。

## 运行

需要 Flutter 3.50.2（迁移到 `material_ui` 后最低 3.47）。

```bash
flutter pub get
flutter run -d windows       # 或已连接的 Android 设备
```

登录页的服务端地址按环境填写：Windows 桌面用 `http://localhost:8080`，Android 模拟器用 `http://10.0.2.2:8080`，真机填电脑的局域网 IP。

## 构建与版本号注入

版本号通过打包命令参数统一注入，不需手工改动 `pubspec.yaml`：

```bash
flutter build apk --release \
  --build-name=1.2.0 --build-number=12 \
  --dart-define=APP_VERSION=1.2.0 \
  --dart-define=APP_BUILD_NUMBER=12 \
  --dart-define=GITHUB_REPO=rpniu/nut-vault

flutter build windows --release \
  --build-name=1.2.0 --build-number=12 \
  --dart-define=APP_VERSION=1.2.0 \
  --dart-define=APP_BUILD_NUMBER=12 \
  --dart-define=GITHUB_REPO=rpniu/nut-vault
```

- **签名**：`android/key.properties` 与 `*.jks` 密钥库不入库（位置以 `key.properties` 的 `storeFile` 为准，CI 默认还原到 `android/nut-vault-release.jks`，本地也可放在 `android/app/nut-vault-release.jks`），缺失时 release 包回退 debug 签名。
- **依赖镜像**：本机直连 `dl.google.com` 不稳定时，用用户级 `~/.gradle/init.gradle` 指向阿里云镜像（`google` / `central` / `gradle-plugin`）。这份配置在仓库外，不影响 CI。
- **明文 HTTP**：主清单开启 `usesCleartextTraffic`，因为自建服务常见 http 局域网部署，而 ExoPlayer 等 Java HTTP 栈受明文策略限制。只允许 HTTPS 时改为 network security config 按域白名单放行。
- **备份**：清单已设 `allowBackup="false"`，令牌不会随设备备份或换机迁移。

## 目录结构

```
lib/
├── core/        常量（含注入版本号与更新仓库）、语义化亮暗主题、本地存储
├── models/      资源、分页、用户、上传任务
├── services/    HTTP 与鉴权、上传队列、下载落位、密码托管、播放源、统一预览源（preview_source / preview_providers / system_open）、本地虚拟目录树（local_saved_tree）、更新服务
├── pages/       登录、浏览、搜索、预览、本地已保存（兼容路由）、设置、强制改密
└── widgets/     目录树、毛玻璃与状态胶囊、列表与网格、预览器（MarkdownView / 代码高亮等）、上传面板
```

仅保留 Android 与 Windows 两端；平台差异用条件导入拆成 stub / io。

## 界面与交互特性

- **亮暗主题与 Liquid Glass 分层**：跟随系统或手动切换亮暗外观；浏览页（宽屏悬浮工具栏 / 窄屏顶栏）、搜索页与设置页支持内容穿透滚动到毛玻璃顶栏下方，高对比度模式下自动回退为不透明表面与清晰描边。
- **对比度与无障碍**：亮色语义色（`primary`、`success`、`warning`、`error`）与暗色状态胶囊前景均校准至 WCAG 4.5:1 以上；目录树折叠按钮与面包屑扩大点击热区并补充语义标签及提示文案，旋转动画遵循系统减少动画设置。
- **舒适阅读与动态字号**：超宽桌面屏下列表与搜索页自动限制最大阅读宽度并居中；网格卡片高度按系统字号缩放比例（`textScaler`）动态扩展，避免大字号下文字溢出或挤压缩略图；空目录直接提供「上传文件」入口。
- **桌面端快捷键**（浏览页）：`Ctrl+F` / `Cmd+F` 打开搜索，`F5` / `Ctrl+R` / `Cmd+R` 刷新目录与目录树，`Alt+↑` / `Cmd+↑` 返回上一级（非根目录生效）。
- **统一浏览与目录树**：本地已保存视图已并入主界面文件管理器（支持在「云端 / 本地」间切换）；目录树支持单击展开/折叠、双击跳转与展开状态持久化；全局支持单次返回上一目录/页面，根目录连按两次退回后台。
- **软件内更新**（设置页）：查询 `GitHub Releases` 最新正式版本，按语义化版本号对比当前注入版本；自动匹配当前平台产物（Android `-android-universal.apk` / Windows `-windows-x64.zip`），支持 Markdown 更新说明、忽略版本、右上角紧凑弹窗展示提醒与实时下载进度、取消下载；默认下载到系统「下载」目录（Android 10 及以上经 MediaStore），完成后可一键打开定位。

## 与服务端的关键约定

- 令牌走 `Authorization: Bearer`；401 时用 refresh token 自动续期并重试一次。改密、重置密码、角色变更、禁用或删除账号后，服务端会递增 `token_version`、吊销全部 refresh token，旧 access token 立即失效，客户端需重新登录。
- 压缩包密码走 `X-Archive-Password` 请求头，查询参数只保留兼容。
- 连续登录失败施加渐进式延迟（前 2 次无延迟，第 3 次起 1s 递增至 15s 封顶，15 分钟无失败自动归零，不硬性锁定账号）；密码不少于 8 个字符且不超过 72 字节。
- 普通用户上传进入待审核，管理员上传直接入库。

## 测试

```bash
flutter test
flutter analyze    # 必须零告警
```

网络请求通过替换 HTTP 适配器与 `test/support/mock_api.dart` 验证，不发真实请求。
