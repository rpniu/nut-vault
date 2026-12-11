# NutVault 客户端

Flutter 客户端，覆盖 Android、iOS、Web 与 Windows 桌面。浏览、搜索、预览、上传与下载自建 NutVault 服务端上的素材；不内置服务端地址，首次登录时填写。

整体说明见 [../README.md](../README.md)，接口契约见 [../docs/API.md](../docs/API.md)。

## 运行

需要 Flutter 3.50.2（迁移到 `material_ui` 后最低 3.47）。

```bash
flutter pub get
flutter run -d chrome        # 或 -d windows，或已连接的 Android 设备
```

登录页的服务端地址按环境填写：桌面与 Web 用 `http://localhost:8080`，Android 模拟器用 `http://10.0.2.2:8080`，真机填电脑的局域网 IP。

## 构建

```bash
flutter build apk --release       # 产物：build/app/outputs/flutter-apk/app-release.apk
flutter build windows --release
flutter build web --release
```

- **签名**：`android/key.properties` 与 `android/app/nut-vault-release.jks` 不入库，缺失时 release 包回退 debug 签名。
- **依赖镜像**：本机直连 `dl.google.com` 不稳定时，用用户级 `~/.gradle/init.gradle` 指向阿里云镜像（`google` / `central` / `gradle-plugin`）。这份配置在仓库外，不影响 CI。
- **明文 HTTP**：主清单开启 `usesCleartextTraffic`，因为自建服务常见 http 局域网部署，而 ExoPlayer 等 Java HTTP 栈受明文策略限制。只允许 HTTPS 时改为 network security config 按域白名单放行。
- **备份**：清单已设 `allowBackup="false"`，令牌不会随设备备份或换机迁移。

## 目录结构

```
lib/
├── core/        常量、主题、本地存储（令牌、用户、服务端地址）
├── models/      资源、分页、用户、上传任务
├── services/    HTTP 与鉴权、上传队列、下载落位、密码托管、播放源
├── pages/       登录、浏览、搜索、预览、设置、强制改密
└── widgets/     目录树、列表与网格、五类预览器、上传面板
```

平台差异用条件导入拆成 stub / io / web，`dart:io` 不进 Web 共用代码。

## 与服务端的关键约定

- 令牌走 `Authorization: Bearer`；401 时用 refresh token 自动续期并重试一次。改密、重置密码、降权或禁用后，服务端会吊销该用户的全部 refresh token，客户端需重新登录。
- 压缩包密码走 `X-Archive-Password` 请求头，查询参数只保留兼容。
- 登录连续失败 5 次锁定 15 分钟（429）；密码不少于 8 个字符且不超过 72 字节。
- 普通用户上传进入待审核，管理员上传直接入库。

## 测试

```bash
flutter test       # 64 项
flutter analyze    # 必须零告警
```

网络请求通过替换 HTTP 适配器与 `test/support/mock_api.dart` 验证，不发真实请求。
