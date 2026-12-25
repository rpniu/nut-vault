# AGENTS.md

NutVault：Go 服务端（内嵌 Vue 3 管理页）+ Flutter 客户端。接口契约以 `docs/API.md` 为准。

## 1. 构建与测试

- 顺序固定：`cd admin && npm install && npm run build`（产物写入 `server/internal/api/webui`，由 `go:embed` 打进二进制；`admin/vite.config.js` 的 `keepGitkeep` 会在构建后自动补回 `.gitkeep`）→ `cd server && go build ./cmd/nutvault`。只改前端不重建，二进制里仍是旧页面。
- 验证构建输出到工作区外：`go build -o /tmp/nutvault.exe ./cmd/nutvault`；`go build ./...` 会在仓库留下可执行文件。
- `cd server && go test ./...`（7 个包有测试、336 个测试函数）；`cd client && flutter test`（81 项）；`cd client && flutter analyze` 必须零告警；改接口后跑 `python scripts/check_api_contract.py`。
- 发布流水线（`.github/workflows/release.yml`）拆为 `test` / `android` / `windows` / `server` / `release` 五个作业；`android` 与 `windows` 构建通过 `--build-name` / `--build-number` 与 `--dart-define=APP_VERSION / APP_BUILD_NUMBER / GITHUB_REPO` 注入版本号；`server` 作业在 `ubuntu-latest` 用 Node 22 构建管理页后再以 `CGO_ENABLED=0` 交叉编译，产物按 `nutvault-client-<ver>-*` 与 `nutvault-server-<ver>-*` 区分。
- 测试不写工作区、不发真实网络请求：服务端用内存库，客户端用 `client/test/support/mock_api.dart`。临时连本地服务端的 live 测试跑完即删。
- 测试红了先判断是代码错还是期望过时，不应直接改期望值让测试变绿。
- Go 命令带 `GOPROXY=https://goproxy.cn,direct`（默认代理返回 502）；npm 用 `registry.npmmirror.com`。新增依赖用 `go get`，不应执行 `go mod tidy`（会删掉已声明但尚未被引用的依赖）。
- Android 构建要求 Gradle ≥ 9.5.0、AGP ≥ 9.3.1、Kotlin Gradle Plugin ≥ 2.4.20（Flutter 3.50.2 模板默认值；低于 AGP 9.1.1 / Gradle 9.3.1 / Kotlin 2.4.10 时 Flutter 的依赖校验会中止构建）；`client/android/gradle.properties` 的堆、并行度与 Kotlin 增量设置不应改回默认。
- 本机 Android 构建直连 `dl.google.com` 不稳定时，用用户级 `~/.gradle/init.gradle` 指向阿里云镜像（`google` / `central` / `gradle-plugin`），这份配置不进仓库、不影响 CI；插件原生编译要写 pub 缓存目录（`%LOCALAPPDATA%\Pub\Cache`），在受限沙箱内构建会因权限失败。

## 2. 偏离默认的写法

- 契约先行：接口行为有变，先改 `docs/API.md`，再改实现。
- 依赖方向单向 `api → store / auth / thumb / archive → model`、`api → config`；`model` 不依赖内部包；HTTP 层只用标准库 `net/http`，不引入 Web 框架。
- 错误响应统一经 `writeError` / `writeAPIError`，固定为 `{"error": "中文文案"}`，不应手写错误体。
- 用户上传内容（文件、压缩包条目、缩略图）与管理页的响应必须调用 `setUserContentSecurityHeaders` / `setAdminSecurityHeaders`，新增响应时不应漏掉 `nosniff`、CSP 与 `X-Frame-Options`。
- 压缩包密码走 `X-Archive-Password` 请求头，查询参数只保留兼容；密码不应进 URL、也不应进访问日志。
- 上传落盘用 `O_EXCL` 独占目标文件名加会话级互斥（`lockUpload`），不应退回「先查库再 `os.Rename`」。
- 资源树根目录、运行时目录与四个运行时子目录为 0750、落盘文件为 0640；元数据库所在目录只确保存在、不改权限（可能与其它服务共用）。
- 路径前缀长度用 `utf8.RuneCountInString`（SQLite 的 `substr` 按字符计数、`len()` 按字节，中文路径会算错）；物理文件是唯一真相，移动与删除先动文件再改记录，记录失败则把文件移回。
- Dart 用单引号；`dart:io` 不进 Web 共用代码，平台差异用条件导入拆成 stub / io / web；不应执行 `dart format`（全仓大 diff）。
- Vue 用 `<script setup>`、单引号、无分号；不引组件库，样式只引用 `admin/src/styles.css` 的 CSS 变量。
- 删除文件用 Python（`os.remove` / `shutil.rmtree`），不用 `rm`。

## 3. 注释规范

- 注释与 docstring 用中文，写「为什么」而非复述代码。读者是脱离本次对话的人：结论从哪来、边界在哪、什么情况下失效，写完自检哪句话只能靠猜。
- 引用必须是持久索引：`docs/API.md` 的接口名、`PLAN.md` 的「决策 N」、文件路径或符号名；不应出现只在本次会话有意义的编号。
- 变更史与调试过程不进注释（归 git 历史与提交信息）。判据：删掉这段，剩下的约束依然完整成立，就该删。实测行为写成「实测行为 + 语义描述」，可复核的标定挂测试或 fixture 路径。
- 一条注释一个主题；带索引、槽位、序号语义的整型字段必须注明坐标系与取值时机。
- 表述用「不应／必须／注意」，不用「别…／踩坑／雷区」。

## 4. 不应触碰

- `server/internal/api/webui/`：构建产物，只由 `npm run build` 生成；除 `.gitkeep` 外已加入 `.gitignore`，不再入库。打包或跑 `webui_test.go` 前须先执行 `npm run build`。
- `data/`、`.env`、`*.exe`、`*.test`、`.workbuddy/`、`client/assets/icons/drafts/`、`dist/`（本地打包产物）：不入库，不提交、不手工清理。
- 运行时目录（默认 `data/runtime/`）内的 `.pending/`、`.uploads/`、`.thumbs/`、`.trash/`：运行时状态，不应手动删除。

## 5. 提交

- 未经用户确认不执行 `git commit`、`git push`、`git reset`、删除分支。`git add` 逐文件点名，不使用 `add -A` 或目录级 add。
- 每张任务卡一个原子提交，提交后可构建、测试通过。信息 `类型: 简述`，类型限 feat / fix / refactor / perf / test / docs / style / build / ci / chore，简述不超过 50 字符且不以句号结尾；正文写为什么改，不重复 diff。
- `main` 只用 merge；禁止 rebase、amend、reset 改写已推送历史，撤回用 `git revert`；个人分支强推必须带 `--force-with-lease --force-if-includes`。
- 提交前跑 `git status` 与 `git diff --staged` 核对，提交后用 `git show --stat` 复核入库面与申报面一致；不提交密钥、调试残留与无关文件。
- 每次功能更新、修复或重要改动必须同步记录到 `CHANGELOG.md`（按版本分节，供发布流程 `scripts/extract_changelog.py` 提取）。

## 6. 深入阅读

只在当前任务确实需要时再看：

- `docs/API.md`：40 个接口的契约，参数、响应体、状态码、错误文案
- `docs/FEATURES.md`：服务端、管理页与客户端功能说明（含本地已保存与更新流程）
