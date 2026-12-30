# NutVault API 契约 · 第一版

**本契约是服务端、客户端、管理页三方的共同约定，实现必须与此一致；历史设计取舍见 git 历史，与本文冲突时以本文为准。**

## 约定

- 所有接口以 `/api` 为前缀，默认端口 8080
- 请求与响应均为 UTF-8；JSON 响应 `Content-Type: application/json; charset=utf-8`
- 时间戳格式固定宽度 UTC：`2026-12-06T13:58:05.344770300Z`
- **传输为 HTTP 明文**，仅适用于可信局域网
- 错误响应体统一为 `{"error": "可直接展示的中文文案"}`

### 跨域

前端与 API 可能不同源，因此所有响应带 CORS 头：

| 响应头 | 值 |
| --- | --- |
| `Access-Control-Allow-Origin` | `*` |
| `Access-Control-Allow-Methods` | `GET,POST,PUT,PATCH,DELETE,OPTIONS` |
| `Access-Control-Allow-Headers` | `Content-Type, Authorization, Range, If-None-Match, X-Archive-Password` |
| `Access-Control-Expose-Headers` | `Content-Length, Content-Range, Accept-Ranges, ETag, Content-Disposition` |

`OPTIONS` 预检返回 `204`。

### 鉴权

除 `/api/health`、`/api/auth/login`、`/api/auth/refresh` 外，所有接口需携带：

```
Authorization: Bearer <access token>
```

| 状态码 | 含义 |
| --- | --- |
| `401` | 未携带 token、token 无效或已过期 |
| `403` | 已登录但权限不足（普通用户调用管理员接口），或账号待改密 |

access token 为 JWT，短期有效；过期后用 refresh token 换新。access token 载荷携带 `token_version`，服务端每次请求核对用户禁用状态与当前 `token_version`：账号禁用、删除、角色变更、改密或重置密码后，旧 access token 立即失效。

### 首次登录强制改密

所有账号在以下三种情况下被标记为待改密：服务端自动创建的管理员、
管理员创建的用户、管理员重置他人密码。标记为真的账号登录成功后，除
`/api/auth/me`、`/api/auth/password`、`/api/auth/refresh`、`/api/auth/logout`
外，其余接口一律返回 `403` `{"error": "请先修改密码"}`，直到调用
`PATCH /api/auth/password` 改密成功。

放行续期接口是为了避免 access token 过期后无法换新而被卡死；标记随新签发的
access token 一起失效，即改密后拿到的 token 不再受该限制。

### 登录限流

按「用户名 + 来源 IP」统计连续登录失败次数，并施加渐进式延迟（不硬性锁定账号）：

- 第 1~2 次失败：`0s`
- 第 3 次：`1s`；第 4 次：`2s`；第 5 次：`4s`；第 6 次：`8s`；第 7 次及以上：`15s`（单次上限）
- 距上次失败超过 15 分钟后计数自动衰减归零
- 输入正确密码后仍可登录并立即清零计数

不存在的用户名同样计数，避免借此探测账号是否存在。计数持久化保存在 SQLite
`login_attempts` 表中，服务端重启后仍然生效；同一键的并发登录校验会串行化，防止并发绕过延迟。

### 密码规则

密码长度不少于 8 个字符且不超过 72 字节（bcrypt 上限）。创建用户、重置密码与改密
接口对不符合规则的密码返回 `400`。

### 权限分级

| 操作 | 普通用户 | 管理员 |
| --- | --- | --- |
| 浏览、搜索、预览、下载 | 可以 | 可以 |
| 上传 | 可以（进 `.pending/` 待审核） | 可以（直接入库） |
| 创建目录 | 可以（立即可见） | 可以（立即可见） |
| 审核、重命名、移动、打标签、删除 | 不可以 | 可以 |
| 回收站、差异校准、批量操作、用户管理 | 不可以 | 可以 |

---

## 1. 健康检查

### `GET /api/health`

无需鉴权。客户端据此探测连通性与获取上传上限。

**响应 200**

```json
{
  "status": "ok",
  "resource_count": 42,
  "pending_count": 3,
  "max_upload_bytes": 2147483648,
  "chunk_size": 5242880
}
```

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `status` | string | 固定 `ok` |
| `resource_count` | int | 正式资源总数（不含待审核） |
| `pending_count` | int | 待审核数量 |
| `max_upload_bytes` | int | 单文件上限（默认 2 GB） |
| `chunk_size` | int | 分片大小（默认 5 MB） |

---

## 2. 认证

### `POST /api/auth/login`

```json
{ "username": "admin", "password": "..." }
```

**响应 200**

```json
{
  "access_token": "eyJ...",
  "refresh_token": "b7f3...",
  "expires_in": 900,
  "user": { "id": 1, "username": "admin", "role": "admin", "must_change_password": true }
}
```

| 字段 | 说明 |
| --- | --- |
| `access_token` | JWT，每次请求带在 `Authorization` 头 |
| `refresh_token` | 随机串，存数据库；退出登录、禁用/删除账号、角色变更、改密或重置密码时删除 |
| `expires_in` | access token 有效期（秒），默认 900 |
| `user.must_change_password` | 为 `true` 时客户端应引导用户改密；见「首次登录强制改密」 |

**响应 401** — `{"error": "用户名或密码错误"}`（用户不存在、密码不符、账号被禁用不区分；连续失败会触发渐进式延迟，见「登录限流」）

### `POST /api/auth/refresh`

```json
{ "refresh_token": "b7f3..." }
```

**响应 200** — 响应结构与登录响应相同（含 access token、refresh token、expires_in 与 user）。

**响应 401** — refresh token 无效或已被删除（用户被禁用、已退出登录），客户端应跳登录页。

### `POST /api/auth/logout`

删除当前用户的 refresh token。**响应 204**。退出登录只吊销 refresh token，不递增 `token_version`；未过期的 access token 在有效期内仍可通过校验，客户端应同时清除本地令牌。

请求体可选：带 `{"refresh_token": "..."}` 时只删除该条，且仅限当前用户名下的令牌
（删除他人令牌无效）；不带请求体时删除当前用户的全部 refresh token。

### `GET /api/auth/me`

**响应 200** — `{"id": 1, "username": "admin", "role": "admin", "must_change_password": false}`

### `PATCH /api/auth/password`

改自己的密码（普通用户也可调用）。

```json
{ "old_password": "...", "new_password": "..." }
```

**响应 204**。成功后清除待改密标记、递增 `token_version` 并**吊销该用户的全部 refresh token**；已签发的旧 access token 立即失效，客户端必须重新登录以取得不带待改密标记的新 token。
**响应 400** — 旧密码错误，或新密码不符合「密码规则」。

---

## 3. 资源

### `GET /api/resources`

列表。目录与文件共用此接口，路径作为查询参数。

**查询参数**

| 参数 | 类型 | 默认 | 说明 |
| --- | --- | --- | --- |
| `path` | string | `/` | 要列出的目录（相对路径）。只返回该层的直接子项 |
| `cursor` | string | — | 游标，上一次响应返回的 `next_cursor` |
| `limit` | int | 50 | 每页条数，取值 1~200 |
| `sort` | string | `name` | `name` / `modified` / `size` |
| `order` | string | `asc` | `asc` / `desc` |
| `q` | string | — | 搜索词，支持符号前缀语法（见下） |

**搜索语法**

```
logo               文件名含 logo
#素材              标签为素材
:pdf               类型为 pdf
"hello world"      文本内容含 hello world
logo #素材 :pdf    三者同时满足（AND）
```

搜索时忽略 `path` 参数，在全库范围内查找。内容搜索仅覆盖纯文本文件。

**响应 200**

```json
{
  "items": [
    {
      "id": "7fcdea33b202a55110e46e2fb637bc0c",
      "type": "file",
      "name": "logo.png",
      "path": "/素材/logo.png",
      "parent_path": "/素材",
      "kind": "image",
      "mime": "image/png",
      "size": 2048,
      "hash": "sha256:3f2a...",
      "tags": ["素材", "重要"],
      "encrypted": false,
      "created_at": "2026-12-06T10:00:00.000000000Z",
      "updated_at": "2026-12-06T11:30:00.000000000Z"
    },
    {
      "id": "a1b2c3d4",
      "type": "dir",
      "name": "活动",
      "path": "/素材/活动",
      "parent_path": "/素材",
      "item_count": 12,
      "created_at": "2026-12-06T10:00:00.000000000Z",
      "updated_at": "2026-12-06T11:30:00.000000000Z"
    }
  ],
  "next_cursor": "eyJzb3J0Ijoi...",
  "has_more": true,
  "total": 128
}
```

| 字段 | 说明 |
| --- | --- |
| `type` | `file` 或 `dir`，目录始终排在文件前 |
| `next_cursor` | 下一页游标，为 `null` 表示到底 |
| `has_more` | 是否还有下一页 |
| `total` | 当前条件下的总数 |

游标由排序键 + ID 组成，不能跳页。

### `GET /api/resources/{id}`

**响应 200** — 单个资源对象（字段同上）。
**响应 404** — `{"error": "资源不存在"}`

### `PATCH /api/resources/{id}` · 管理员

局部更新，未传的字段保持原值。

```json
{ "name": "新名称", "tags": ["素材"], "path": "/新目录" }
```

| 字段 | 说明 |
| --- | --- |
| `name` | 重命名 |
| `tags` | 整体替换，传 `[]` 清空 |
| `path` | 移动到目标目录（物理文件移动后同步改记录） |

**响应 200** — 更新后的资源对象。
**响应 409** — 目标位置已有同名资源。

### `DELETE /api/resources/{id}` · 管理员

软删除，资源进回收站。目录连同子内容整树平移。

**响应 204**

### `POST /api/resources/batch` · 管理员

```json
{
  "action": "delete",
  "ids": ["id1", "id2", "id3"]
}
```

| `action` | 附加参数 | 说明 |
| --- | --- | --- |
| `delete` | — | 批量软删除 |
| `move` | `target_path` | 批量移动到目标目录 |
| `tag` | `tags` | 批量打标签（追加而非替换） |

**响应 200** — 逐项独立处理，失败项不影响其他：

```json
{
  "results": [
    { "id": "id1", "ok": true },
    { "id": "id2", "ok": false, "error": "目标位置已有同名资源" },
    { "id": "id3", "ok": true }
  ],
  "succeeded": 2,
  "failed": 1
}
```

整体返回 200，不因部分失败返回 4xx。

### `POST /api/resources/directories`

按层级创建目录，缺失的父级一并创建。客户端按目录结构批量上传前先补齐层级：
上传接口要求目标目录已存在，本接口不改变该约束。

```json
{ "path": "/素材/海报/2026" }
```

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `path` | 是 | 目标目录，不能是根目录；已存在的层级保持不变 |

**响应 201**

```json
{
  "resource": {
    "id": "a1b2c3d4",
    "type": "dir",
    "name": "2026",
    "path": "/素材/海报/2026",
    "parent_path": "/素材/海报",
    "item_count": 0,
    "created_at": "2026-12-11T10:00:00.000000000Z",
    "updated_at": "2026-12-11T10:00:00.000000000Z"
  },
  "created": ["/素材/海报", "/素材/海报/2026"]
}
```

`created` 只列出本次新建的目录，已存在的层级不出现在其中。目录立即入库可见；
普通用户上传的文件仍进待审核，目录本身不经审核。

**响应 400** — 路径不合法、为根目录，或某一级已被文件占用
**响应 500** — 磁盘或数据库故障

---

## 4. 上传

三步：建会话 → 传分片 → 完成。

### `POST /api/uploads`

```json
{
  "filename": "logo.png",
  "size": 10485760,
  "path": "/素材",
  "on_conflict": "reject",
  "hash": "sha256:3f2a..."
}
```

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `filename` | 是 | 原始文件名，服务端剥离路径部分 |
| `size` | 是 | 文件总字节数 |
| `path` | 否 | 目标目录，默认 `/` |
| `on_conflict` | 否 | `reject`（默认）/ `rename` |
| `hash` | 否 | 完整文件的 SHA-256，用于重复检测。传了则服务端可立即判断重复 |

**响应 201**

```json
{
  "upload_id": "u-9f2c...",
  "chunk_size": 5242880,
  "total_chunks": 2,
  "uploaded_chunks": [],
  "expires_at": "2026-12-07T13:58:05.000000000Z"
}
```

**响应 409** — 内容重复：

```json
{
  "error": "该内容已存在",
  "existing": { "id": "7fcdea33", "path": "/归档/logo.png" }
}
```

**响应 413** — `{"error": "上传体积超过上限 2GB"}`
**响应 507** — `{"error": "磁盘空间不足"}`

### `PUT /api/uploads/{upload_id}/chunks/{index}`

请求体为分片原始字节，`Content-Type: application/octet-stream`。

`index` 从 0 开始。分片可乱序上传，可重传（幂等）。

**响应 200** — `{"index": 0, "received": 5242880}`
**响应 400** — 分片大小不符
**响应 410** — 会话已过期（24 小时）

### `GET /api/uploads/{upload_id}`

查询会话状态，用于断点续传。

**响应 200** — `{"upload_id": "...", "uploaded_chunks": [0, 1], "total_chunks": 2, "expires_at": "..."}`

### `POST /api/uploads/{upload_id}/complete`

服务端合并分片、校验哈希、原子落盘。

**响应 201**

```json
{
  "resource": { "id": "7fcdea33", "path": "/素材/logo.png" },
  "status": "pending"
}
```

| `status` | 含义 |
| --- | --- |
| `pending` | 普通用户上传，落 `.pending/` 待审核 |
| `active` | 管理员上传，直接入库 |

**响应 400** — 分片不完整
**响应 409** — 哈希校验失败或落盘时发现重复
**响应 410** — 会话已过期

### `DELETE /api/uploads/{upload_id}`

取消上传，清理已传分片。**响应 204**。

---

## 5. 审核 · 管理员

### `GET /api/pending`

**响应 200**

```json
{
  "items": [
    {
      "id": "9c3f...",
      "name": "poster.jpg",
      "target_path": "/素材/poster.jpg",
      "size": 3145728,
      "kind": "image",
      "uploader": "alice",
      "uploaded_at": "2026-12-06T13:00:00.000000000Z"
    }
  ],
  "total": 3,
  "total_size": 9437184
}
```

### `POST /api/pending/{id}/approve`

通过，文件移入正式目录并入库。

**响应 200** — `{"resource": { ... }}`
**响应 409** — 目标位置已有同名资源

### `POST /api/pending/{id}/reject`

```json
{ "reason": "尺寸不符合要求" }
```

驳回即删除文件。**响应 204**。

---

## 6. 文件内容

### `GET /api/resources/{id}/file[?download=1][&exp=<unix>&sig=<hex>]`

预览与下载共用。由 `http.ServeContent` 输出，自动处理 Range 与条件请求。

鉴权方式二选一：常规 `Authorization: Bearer <access token>` 请求头，或由 `POST /api/resources/{id}/file-ticket` 签发的短时效签名查询参数 `exp` 与 `sig`（供无法携带 `Authorization` 请求头的播放器进行流式分段请求）。签名绑定 `id` 与过期时间戳，篡改或过期返回 `401`。

**响应头**

| 响应头 | 值 |
| --- | --- |
| `ETag` | `"<id>-<size>"`（强 ETag） |
| `Cache-Control` | `private, max-age=604800, immutable` |
| `Accept-Ranges` | `bytes` |
| `Content-Disposition` | 仅 `download=1` 时下发，含 ASCII 兜底名与 UTF-8 名 |
| `X-Content-Type-Options` | `nosniff` |
| `Content-Security-Policy` | `default-src 'none'; sandbox`（浏览器直接打开 HTML/SVG 时不执行脚本） |

**状态码**

| 码 | 含义 |
| --- | --- |
| `200` | 完整内容 |
| `206` | Range 命中，带 `Content-Range` |
| `304` | `If-None-Match` 命中 |
| `401` | 未登录或签名无效/已过期 |
| `404` | 资源不存在 |
| `416` | Range 越界 |

### `POST /api/resources/{id}/file-ticket`

需登录。为指定文件生成短时效（15 分钟）签名 URL，供无法携带 `Authorization` 请求头的播放器进行流式分段播放。

**响应 200**

```json
{
  "url": "/api/resources/<id>/file?exp=1766480000&sig=<hex>",
  "expires_at": "2026-12-23T10:15:00Z"
}
```

**状态码**：`400`（目标是目录）、`401`（未登录）、`404`（资源不存在）。

### `GET /api/resources/{id}/thumb?w=256`

按需生成并缓存 JPEG。宽度收敛到 32~1024，只缩小不放大。
支持 jpg/png/gif/webp 图片，以及 `model.KindOf` 归类为 video 的 mp4/mkv/avi/mov/wmv/flv/webm/m4v/mpg/mpeg/ts 文件。

源图单边超过 8192 像素或总像素超过 64 MP 时不生成缩略图，按「不支持」返回 404；
解码失败的源图会写入不支持标记，同一资源的后续请求不再重复解码。

视频使用 FFmpeg 抽取首个视频流的首帧，单次抽帧最多执行 15 秒；FFmpeg 路径由
`NUTVAULT_FFMPEG` 配置，默认从 `PATH` 查找 `ffmpeg`。损坏或无视频流的文件按「不支持」处理并
写入不支持标记；FFmpeg 不可用或执行超时属于服务端错误，不写不支持标记，修复环境后可直接重试。

**响应 200** — `image/jpeg`，`Cache-Control: private, max-age=604800, immutable`
**响应 404** — `{"error": "该资源不支持缩略图"}`（非图片/视频、SVG、尺寸超限、解码或抽帧失败）
**响应 500** — FFmpeg 不可用、抽帧超时或其他服务端处理失败

---

## 7. 压缩包

### `GET /api/resources/{id}/archive`

列出压缩包内目录树。

**密码**：加密包需要，优先用请求头 `X-Archive-Password`；查询参数 `password` 保留兼容
（旧客户端与已分享的链接），两者都提供时以请求头为准。

**体量上限**：条目数超过 100000，或条目声明的解压总量超过 64 GB 时返回 `413`。

**响应 200**

```json
{
  "format": "zip",
  "encrypted": true,
  "entries": [
    { "name": "docs/readme.md", "size": 1024, "is_dir": false, "modified_at": "..." },
    { "name": "docs/", "size": 0, "is_dir": true }
  ],
  "total_entries": 2,
  "uncompressed_size": 1024
}
```

**响应 400** — `{"error": "需要密码"}`（加密包未提供密码）
**响应 403** — `{"error": "密码错误"}`
**响应 413** — `{"error": "压缩包体量超出上限"}`

### `GET /api/resources/{id}/archive/entry?path=docs/readme.md&password=xxx`

流式读取压缩包内某个文件（不落盘）。响应同「文件内容」一节，支持 Range。
密码同列表接口，优先用请求头 `X-Archive-Password`；同时读取的条目数上限为 4，超出的请求排队。

**响应 404** — 压缩包内无此路径
**响应 413** — 压缩包体量超出上限

---

## 8. 密码托管

### `GET /api/resources/{id}/secret`

取出该资源加密密码的密文。

**响应 200**

```json
{
  "cipher": "aes-256-gcm",
  "kdf": "pbkdf2-sha256",
  "iterations": 210000,
  "salt": "base64...",
  "nonce": "base64...",
  "ciphertext": "base64..."
}
```

服务端只存密文。客户端用登录密码派生密钥解密。

**响应 404** — 该资源未托管密码

### `PUT /api/resources/{id}/secret`

请求体同上。**响应 204**。

### `DELETE /api/resources/{id}/secret`

**响应 204**。

---

## 9. 回收站 · 管理员

### `GET /api/trash`

**响应 200**

```json
{
  "items": [
    {
      "id": "7fcdea33",
      "type": "file",
      "name": "logo.png",
      "original_path": "/素材/logo.png",
      "size": 2048,
      "deleted_at": "2026-12-06T14:00:00.000000000Z",
      "deleted_by": "admin"
    }
  ],
  "total": 5,
  "total_size": 10485760,
  "threshold_exceeded": false
}
```

`threshold_exceeded` 为 `true` 时管理页顶部告警。

### `POST /api/trash/{id}/restore`

还原到 `original_path`。

**响应 200** — `{"resource": { ... }}`
**响应 409** — `{"error": "原路径已被占用"}`

### `DELETE /api/trash/{id}`

彻底清除，不可逆。**响应 204**。

### `DELETE /api/trash`

清空回收站。**响应 204**。

---

## 10. 一致性 · 管理员

### `GET /api/consistency/diff`

触发扫描并返回差异清单。启动时会自动扫描一次，差异结果缓存。

**响应 200**

```json
{
  "scanned_at": "2026-12-06T14:00:00.000000000Z",
  "diffs": [
    {
      "id": 1,
      "type": "disk_only",
      "path": "/素材/stray.png",
      "size": 1024,
      "actions": ["register", "ignore", "delete_file"]
    },
    {
      "id": 2,
      "type": "db_only",
      "path": "/素材/missing.png",
      "resource_id": "7fcdea33",
      "actions": ["delete_record", "mark_lost"]
    },
    {
      "id": 3,
      "type": "path_mismatch",
      "db_path": "/素材/a.png",
      "disk_path": "/归档/a.png",
      "resource_id": "8b1e...",
      "actions": ["use_disk", "use_db"]
    }
  ],
  "total": 3
}
```

### `POST /api/consistency/resolve`

逐条处理。

```json
{ "diff_id": 1, "action": "register" }
```

| `type` | 可选 `action` | 效果 |
| --- | --- | --- |
| `disk_only` | `register` / `ignore` / `delete_file` | 登记入库 / 忽略 / 删除磁盘文件 |
| `db_only` | `delete_record` / `mark_lost` | 删记录 / 标记丢失 |
| `path_mismatch` | `use_disk` / `use_db` | 采用磁盘路径 / 采用库路径（移动文件） |

**响应 200** — `{"ok": true, "remaining": 2}`
**响应 404** — 差异不存在或已处理
**响应 409** — 差异在扫描之后已变化（路径已被登记、磁盘文件已消失或已出现），
需重新扫描后再处理：差异 ID 每次扫描重新编号，按旧 ID 操作可能作用到另一个对象上

---

## 11. 用户管理 · 管理员

### `GET /api/users`

**响应 200**

```json
{
  "items": [
    {
      "id": 1,
      "username": "admin",
      "role": "admin",
      "disabled": false,
      "must_change_password": false,
      "created_at": "...",
      "last_login_at": "..."
    }
  ]
}
```

### `POST /api/users`

```json
{ "username": "alice", "password": "...", "role": "user" }
```

**响应 201** — 用户对象，其中 `must_change_password` 恒为 `true`（新建账号首次登录必须改密）
**响应 409** — 用户名已存在

### `PATCH /api/users/{id}`

```json
{ "role": "admin", "disabled": true, "password": "..." }
```

带 `password` 时重置密码并把该用户标记为待改密；不带则不改密码、不动该标记。
禁用、修改角色或重置密码时同步递增 `token_version` 并删除该用户的全部 refresh token，旧 access token 立即失效。**响应 204**。

### `DELETE /api/users/{id}`

**响应 204**。**响应 400** — 不能删除最后一个管理员。

---

## 12. 操作日志 · 管理员

### `GET /api/audit`

**查询参数**：`limit`、`cursor`、`user_id`、`action`、`from`、`to`

**响应 200**

```json
{
  "items": [
    {
      "id": 1024,
      "user_id": 1,
      "username": "admin",
      "action": "resource.delete",
      "target": "/素材/logo.png",
      "result": "ok",
      "detail": null,
      "at": "2026-12-06T14:00:00.000000000Z"
    }
  ],
  "next_cursor": null,
  "has_more": false
}
```

`action` 取值：`resource.create` / `resource.update` / `resource.delete` / `resource.move` / `resource.tag` / `pending.approve` / `pending.reject` / `trash.restore` / `trash.purge` / `consistency.resolve` / `user.create` / `user.update` / `user.delete` / `auth.login`。

读操作（浏览、搜索、预览、下载）不记录。

---

## 13. 统计 · 管理员

### `GET /api/stats`

**响应 200**

```json
{
  "resources": { "total": 128, "total_size": 1073741824 },
  "by_kind": { "image": 60, "video": 20, "text": 30, "pdf": 10, "archive": 8 },
  "pending": { "total": 3, "total_size": 9437184 },
  "trash": { "total": 5, "total_size": 10485760, "threshold_exceeded": false },
  "disk": { "total": 107374182400, "free": 53687091200, "used_percent": 50.0 },
  "users": { "total": 4, "disabled": 1 }
}
```

---

## 14. 错误码汇总

| 状态码 | 含义 | 出现场景 |
| --- | --- | --- |
| `200` | 成功 | 查询、更新、批量操作 |
| `201` | 已创建 | 上传完成、创建用户、创建目录 |
| `204` | 无内容 | 删除、登出、改密码 |
| `206` | 部分内容 | Range 命中 |
| `304` | 未修改 | ETag 条件请求命中 |
| `400` | 请求错误 | 参数非法、分片大小不符、缺少必填字段 |
| `401` | 未认证 | 无 token、token 过期、登录失败 |
| `403` | 无权限 | 普通用户调用管理员接口、密码错误、账号待改密 |
| `404` | 不存在 | 资源、文件、路径不存在 |
| `409` | 冲突 | 内容重复、目标路径占用、用户名已存在 |
| `410` | 已过期 | 上传会话超时 |
| `413` | 体积超限 | 超过单文件上限、压缩包体量超出上限 |
| `416` | 区间越界 | Range 起点超出文件末尾 |
| `500` | 服务端错误 | 数据库或磁盘故障 |
| `507` | 空间不足 | 磁盘写满 |

---

## 15. 数据类型

### 资源对象

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `id` | string | 32 位十六进制，不可变 |
| `type` | string | `file` / `dir` |
| `name` | string | 名称 |
| `path` | string | 完整相对路径 |
| `parent_path` | string | 父目录路径 |
| `kind` | string | `image` / `video` / `audio` / `text` / `pdf` / `archive` / `other` |
| `mime` | string | MIME 类型 |
| `size` | int | 字节数 |
| `hash` | string | `sha256:<hex>` |
| `tags` | array\<string\> | 无标签时为 `[]` 而非 `null` |
| `encrypted` | bool | 加密压缩包或加密 PDF 为 `true`，其余为 `false` |
| `item_count` | int | 仅目录：直接子项数量 |
| `created_at` | string | 固定宽度 UTC |
| `updated_at` | string | 固定宽度 UTC |

内部存储文件名不下发。

### 游标

游标是 base64 编码的不透明字符串，客户端不应解析。翻页时原样回传。

---

## 16. 客户端实现要点

### 上传流程

1. 调 `/api/health` 取 `chunk_size` 与 `max_upload_bytes`
2. 本地算 SHA-256（可选但推荐，能在创建会话时就发现重复）
3. `POST /api/uploads` 建会话，拿到 `upload_id` 与 `total_chunks`
4. 并发或顺序 `PUT` 各分片，失败可重传
5. `POST /api/uploads/{upload_id}/complete`
6. 中断后 `GET /api/uploads/{upload_id}` 查已传分片，从断点续传

### 预览切换列表

列表页用游标分页加载（50 条/页）。进入预览页时另调一次列表接口拉取当前条件下的完整有序列表，保证左右切换范围完整。

### token 续期

请求返回 `401` 时，客户端用 refresh token 调 `/api/auth/refresh`；成功则重放原请求，失败则跳登录页。

### 加密压缩包预览

1. `GET /api/resources/{id}` 看 `encrypted` 字段（压缩包在首次列目录时识别并回写）
2. `GET /api/resources/{id}/secret` 取密文；客户端用登录密码派生密钥解密得到明文密码
3. 通过 `X-Archive-Password` 请求头调用 `GET /api/resources/{id}/archive` 或 `/archive/entry`
4. 首次输入密码后 `PUT /api/resources/{id}/secret` 存回服务端
5. 未提供密码返回 `400`「需要密码」，密码错误返回 `403`；服务端不保存明文密码

加密 PDF 仅通过 `encrypted` 字段标识，客户端暂未提供应用内密码解锁预览流程。
