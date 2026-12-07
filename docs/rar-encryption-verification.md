# 加密 RAR 解密验证记录

- 验证日期：2026-12-07
- 范围：`internal/archive` 的 rar 解密路径、`GET /api/resources/{id}/archive` 与 `/archive/entry` 的错误映射
- 结论：RAR4 与 RAR5 的三种加密形态（仅数据加密、头部加密、部分条目加密）均能正确解密，错误映射与 `docs/API.md` 一致；**solid 归档存在已知限制**，见第 6 节

## 1. 背景

决策 22 原为「zip + 7z + rar；rar 不支持解密」，依据是 `rardecode` 没有密码参数。实际上 `github.com/nwaples/rardecode/v2` v2.4.6 已提供 `Password` 选项，该前提不成立。经确认后开放 rar 解密，并按「先改契约再改实现」更新了 `PLAN.md` 决策 22、`docs/API.md`（删除 422）与任务书 T2-3。

实现完成后需要验证：真实加密 rar 能否解密、错误码是否符合契约、库的错误形态是否与预期一致。

## 2. 样本

本机没有 WinRAR、7-Zip 等 rar 打包工具，`rardecode` 也不提供写入能力，无法自行构造样本。改用 **libarchive 官方测试集**中的真实文件（BSD-2-Clause 许可），经 GitHub contents API 下载后用 uuencode 解码得到。

| 文件 | 格式 | 大小 | 加密形态 | 密码 |
| --- | --- | --- | --- | --- |
| `rar_encryption_data.rar` | RAR4 | 185 B | 仅数据加密，头部明文 | `12345678` |
| `rar_encryption_header.rar` | RAR4 | 220 B | 头部加密，无密码连条目都读不到 | `12345678` |
| `rar_encryption_partially.rar` | RAR4 | 173 B | 部分条目加密 | `12345678` |
| `rar5_encrypted.rar` | RAR5 | 391 B | 部分条目加密：`b.txt` 用 `password`、`d.txt` 用 `password2` | `password` / `password2` |
| `rar5_encrypted_filenames.rar` | RAR5 | 718 B | 文件名加密 | `password` |

样本存放在 `server/internal/archive/testdata/`，随测试一起提交，来源与许可见第 8 节。

## 3. 验证方法

三层验证，从库行为到接口契约逐层收紧：

1. **探针**：临时测试遍历「密码 × 条目」组合，记录库的真实返回（含错误文本），用于确定实现应如何处理。
2. **包级测试**：`server/internal/archive/rar_test.go`，断言 `Open`、`Entries`、`Open(entry)` 的行为与错误类型。
3. **接口测试**：`server/internal/api/archive_rar_test.go`，通过 HTTP 断言状态码与响应体，覆盖 400 需要密码、403 密码错误、200 列出与读取。

复现：

```bash
cd server
go test ./internal/archive/ -run TestRar -v
go test ./internal/api/ -run TestArchiveRar -v
```

## 4. 验证结果

### 4.1 RAR4

| 样本 | 无密码列出条目 | 无密码读取条目 | 正确密码 |
| --- | --- | --- | --- |
| 仅数据加密 | 成功，2 条 | `400 需要密码` | 列出并读出 `data of foo.txt` |
| 头部加密 | `400 需要密码` | — | 列出 2 条并读出内容 |
| 部分条目加密 | 成功，2 条 | `400 需要密码` | 内容正确 |

### 4.2 RAR5

| 样本 | 无密码 | 密码 `password` | 密码 `password2` |
| --- | --- | --- | --- |
| `rar5_encrypted` | 列出 4 条；`a.txt`、`c.txt` 可读；`b.txt`、`d.txt` 报需要密码 | `b.txt` 可读，`d.txt` 报密码错误 | `d.txt` 可读，`b.txt` 报密码错误 |
| `rar5_encrypted_filenames` | `400 需要密码` | 4 条全部可读 | — |

RAR5 的部分加密样本同时验证了「同一归档内不同条目使用不同密码」：单个密码参数只能解开对应条目，其余条目返回密码错误而不是静默失败。

### 4.3 错误映射

| 场景 | 库的实际表现 | 对外错误 | 状态码 |
| --- | --- | --- | --- |
| 文件不是 rar（签名不符） | `ErrNoSig` | 压缩包已损坏 | 400 |
| 头部加密，未提供密码 | `ErrBadPassword` | 需要密码 | 400 |
| 头部加密，密码错误 | `unexpected EOF`（头部结构异常） | 密码错误 | 403 |
| 仅数据加密，未提供密码 | `ErrBadPassword` | 需要密码 | 400 |
| 仅数据加密，密码错误 | `bad file checksum`（读取阶段） | 密码错误 | 403 |

## 5. 验证中发现并修正的问题

验证前实现是「按错误文本猜加密」的粗粒度映射，实测暴露三处问题：

1. **`ErrBadPassword` 覆盖不全**。库只在部分场景返回该错误：头部加密的密码错误表现为头部结构异常（`unexpected EOF`），数据解密失败表现为校验和不符（`bad file checksum`）。原实现把这两类一律映射为「压缩包已损坏」，用户会看到误导性提示。现改为按「签名是否有效（`ErrNoSig`）+ 是否提供了密码」区分损坏、需要密码与密码错误。

2. **读取阶段的错误被透传**。仅数据加密的包在 `Open(entry)` 时不报错，密码错误要到读取流时才出现，原实现直接把 `rardecode: bad file checksum` 这类英文原文返回给客户端。现在包装返回的 reader，读取错误也走同一套映射。

3. **流式响应先发头后出错**。压缩包内文件是流式输出的，密码错误发生在响应头之后，客户端只会看到 `200` 加一个空响应体。现改为先读一个字节再写响应头，使密码错误与损坏在写头前返回 400/403。

## 6. 已知限制：solid 归档

用 libarchive 的 `rar4_solid_encrypted.rar` 与 `rar5_solid_encrypted.rar` 实测（两个样本未纳入仓库，仅作验证）：

| 操作 | 结果 |
| --- | --- |
| 无密码列出条目 | 成功，4 条 |
| 带正确密码读取第一个文件 | 成功 |
| 带正确密码读取后续文件 | 报「密码错误」 |
| 带错误密码读取 | 报「密码错误」 |

原因：solid 归档的后续文件依赖前序文件的解码结果，而 `rardecode` 的 `File.Open` 明确不支持 solid 文件（库注释：`Open is not supported on Solid File's`）。当前实现基于 `List` + `File.Open`，因此只能读出首个文件。

影响：solid rar 中除首个文件外的条目无法预览，且提示为「密码错误」——对用户是误导。

建议的修复方向（未实施）：改为顺序解码，用 `rardecode.OpenReader` + `Next()` 逐条前进，读取目标条目时跳过前序文件的数据；或在 `List` 结果中识别 solid 并返回明确的能力缺失提示。

## 7. 测试与覆盖率

| 测试 | 覆盖内容 |
| --- | --- |
| `TestRarEncryptionData` | 仅数据加密：可列条目、读取需要密码、带密码读内容 |
| `TestRarEncryptionHeader` | 头部加密：无密码需要密码、错密码密码错误、正确密码列出并读取 |
| `TestRarEncryptionPartially` | 部分条目加密 |
| `TestRarWrongPasswordOnData` | 仅数据加密的错密码在读取阶段被发现 |
| `TestRarPasswordOnCorruptFile` | 损坏文件不会因提供密码被误判为密码错误 |
| `TestRarEntryNotFound` | 条目不存在 |
| `TestRar5Encrypted` | RAR5 部分加密与多密码 |
| `TestRar5EncryptedFilenames` | RAR5 文件名加密 |
| `TestArchiveRarHeaderEncrypted` 等 3 个 | 接口层的 400 / 403 / 200 与内容 |

覆盖率变化：`internal/archive` 66.1% → 75.1%，`internal/api` 70.1% → 72.4%。

## 8. 样本来源与许可

样本取自 [libarchive](https://github.com/libarchive/libarchive) 的测试集（`libarchive/test/*.rar.uu`），项目采用 BSD-2-Clause 许可。原始文件为 uuencode 编码，解码后为对应的 rar 归档。

- RAR4 样本：`test_read_format_rar_encryption_{data,header,partially}.rar.uu`，密码见 `test_read_format_rar_encryption_data.c` 的文件头注释
- RAR5 样本：`test_read_format_rar5_{encrypted,encrypted_filenames}.rar.uu`，密码见 `test_read_format_rar_encryption.c`

下载方式：`raw.githubusercontent.com` 在当前网络环境下 TLS 握手被阻断，改用 `https://api.github.com/repos/libarchive/libarchive/contents/<path>` 获取 base64 内容，再用 `binascii.a2b_uu` 逐行解码。
