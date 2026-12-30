# 服务端更新日志

> 仅记录服务端内部变更（按日期维护，不跟随客户端版本号，也不会同步到 GitHub Release）。

## 2026-12-28

### 新增
- 新增内置本地应急重置命令 `nutvault reset-password`（支持 `--username`、`--password`、`--keep-disabled`、`--must-change`），自动读取 `.env` 定位数据库，完成密码重置（Go 原生 `$2a$` bcrypt）、按需解除账号禁用、递增 `token_version`、吊销全部 `refresh_token`，并在提交后清空该用户在所有来源 IP 下的 `login_attempts` 记录。
- `internal/store` 新增 `ClearLoginAttemptsForUser`，`internal/auth` 新增 `ResetPasswordByUsername`。

### 优化
- 登录限流由「连续失败 5 次硬锁定 15 分钟（返回 429）」改为**渐进式延迟**（暂不启用人机验证）：前 2 次失败无延迟，第 3 次起指数递增 `1s → 2s → 4s → 8s → 15s`，15 分钟无失败自动归零；仍按「用户名 + 来源 IP」双维度持久化在 `login_attempts` 表，并对同 key 并发请求串行化（`lockKey`）以及在请求断连时使用 `WithoutCancel` 防止绕过失败计数，不再硬性禁用管理员账号，旧库残留的 15 分钟锁定记录最多只等待 `15s`。

### 修复
- 修复 `scripts/reset_password.py` 未解析 `.env` 可能写错数据库、Python `bcrypt` 默认生成 `$2b$` 与 Go 端 `$2a$` 不一致、缺少密码长度校验（8 字符 ~ 72 字节），以及重置后未解除 `disabled`、未递增 `token_version` 和未清理 `login_attempts` 的问题。

## 2026-12-25

### 优化
- `internal/api` 按职责拆分为 `handler` / `httpx` / `middleware` 子包；移除 `GET /api/health` 的版本号返回并同步更新 `docs/API.md`。

### 修复
- 修复 `internal/api/api_test.go` 拆分包后 CORS 常量未导出的编译错误。
