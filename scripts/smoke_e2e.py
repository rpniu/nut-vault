#!/usr/bin/env python3
"""端到端冒烟：对运行中的服务端跑完整业务链路（T5-3）。

覆盖：健康检查、登录、建用户、分片上传、审核、列表与四种搜索、文件流（Range）、
缩略图、压缩包目录、密码托管、下载、标签、删除与回收站还原、一致性扫描、统计、
操作日志、用户管理。

用法：
    python scripts/smoke_e2e.py --base-url http://localhost:8080 --admin-password xxx

任何一步不符合预期都以非零状态退出，并打印实际响应，便于定位。
"""

from __future__ import annotations

import argparse
import io
import json
import sys
import urllib.error
import urllib.request
import zipfile
from urllib.parse import quote
from typing import Any

# Windows 控制台默认编码是 GBK，输出里的 ✓ 与中文会直接抛 UnicodeEncodeError。
# 统一改成 UTF-8，无法编码的字符降级替换，保证脚本在任何终端都能跑完。
for _stream in (sys.stdout, sys.stderr):
    if hasattr(_stream, "reconfigure"):
        _stream.reconfigure(encoding="utf-8", errors="replace")


def make_png() -> bytes:
    """生成 1x1 的合法 PNG，用于验证缩略图链路。"""
    import struct
    import zlib

    def chunk(tag: bytes, data: bytes) -> bytes:
        return (
            struct.pack(">I", len(data))
            + tag
            + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        )

    ihdr = struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)  # 1×1，8 位，RGB
    raw = b"\x00\xff\x00\x00"  # 过滤类型 0 + 一个红色像素
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", zlib.compress(raw))
        + chunk(b"IEND", b"")
    )


PNG_BYTES = make_png()

passed: list[str] = []


def check(condition: bool, message: str, detail: Any = None) -> None:
    if condition:
        passed.append(message)
        print(f"  ✓ {message}")
        return
    print(f"  ✗ {message}")
    if detail is not None:
        print(f"    实际：{detail}")
    raise SystemExit(1)


class Client:
    def __init__(self, base_url: str) -> None:
        self.base = base_url.rstrip("/")
        self.token: str | None = None

    def call(
        self,
        method: str,
        path: str,
        *,
        body: dict[str, Any] | None = None,
        raw: bytes | None = None,
        headers: dict[str, str] | None = None,
        expect: int | tuple[int, ...] = 200,
    ) -> tuple[int, Any, dict[str, str]]:
        url = self.base + path
        data = None
        hdrs: dict[str, str] = {}
        if body is not None:
            data = json.dumps(body).encode()
            hdrs["Content-Type"] = "application/json"
        elif raw is not None:
            data = raw
            hdrs["Content-Type"] = "application/octet-stream"
        if self.token:
            hdrs["Authorization"] = f"Bearer {self.token}"
        if headers:
            hdrs.update(headers)

        request = urllib.request.Request(url, data=data, headers=hdrs, method=method)
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                payload = response.read()
                status = response.status
                ctype = response.headers.get("Content-Type", "")
                resp_headers = dict(response.headers)
        except urllib.error.HTTPError as err:
            payload = err.read()
            status = err.code
            ctype = err.headers.get("Content-Type", "")
            resp_headers = dict(err.headers)

        expected = (expect,) if isinstance(expect, int) else expect
        if status not in expected:
            print(f"    {method} {path} → {status}，期望 {expected}")
            print(f"    响应：{payload[:400]!r}")
            raise SystemExit(1)

        if "application/json" in ctype:
            return status, json.loads(payload or b"null"), resp_headers
        return status, payload, resp_headers

    def login(self, username: str, password: str) -> dict[str, Any]:
        _, data, _ = self.call(
            "POST", "/api/auth/login", body={"username": username, "password": password}
        )
        self.token = data["access_token"]
        return data


def upload(client: Client, name: str, content: bytes, path: str = "/") -> dict[str, Any]:
    """按分片协议上传，返回 complete 的响应。"""
    _, session, _ = client.call(
        "POST",
        "/api/uploads",
        body={"filename": name, "size": len(content), "path": path},
        expect=201,
    )
    chunk_size = session["chunk_size"]
    for index in range(session["total_chunks"]):
        piece = content[index * chunk_size : (index + 1) * chunk_size]
        client.call("PUT", f"/api/uploads/{session['upload_id']}/chunks/{index}", raw=piece)
    _, done, _ = client.call("POST", f"/api/uploads/{session['upload_id']}/complete", expect=201)
    return done


def find(items: list[dict[str, Any]], name: str, key: str = "name") -> dict[str, Any] | None:
    """按指定字段查找条目。资源用 name，用户用 username。"""
    for item in items:
        if item.get(key) == name:
            return item
    return None


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--base-url", default="http://localhost:8080")
    parser.add_argument("--admin-password", required=True)
    parser.add_argument("--admin-user", default="admin")
    parser.add_argument("--keep", action="store_true", help="结束后不删除测试用户与资源")
    args = parser.parse_args()

    admin = Client(args.base_url)

    print("\n[1] 健康检查与登录")
    _, health, _ = admin.call("GET", "/api/health")
    check(health.get("status") == "ok", f"健康检查正常（版本 {health.get('version')}）", health)
    check(health.get("chunk_size", 0) > 0, f"分片大小 {health.get('chunk_size')} 字节", health)

    session = admin.login(args.admin_user, args.admin_password)
    check(session.get("user", {}).get("role") == "admin", "管理员登录成功", session.get("user"))

    print("\n[2] 清理上一轮遗留的测试数据")
    smoke_names = ("smoke-logo.png", "smoke-pack.zip", "smoke-note.txt")
    _, current, _ = admin.call("GET", "/api/resources?path=/")
    removed = 0
    for name in smoke_names:
        target = find(current["items"], name)
        if target is not None:
            admin.call("DELETE", f"/api/resources/{target['id']}", expect=(204, 404))
            removed += 1
    # 彻底清除，否则内容哈希判重仍会命中。
    admin.call("DELETE", "/api/trash", expect=(200, 204))
    _, existing_users, _ = admin.call("GET", "/api/users")
    user_list = existing_users["items"] if isinstance(existing_users, dict) else existing_users
    leftover = find(user_list, "smoke-user", key="username")
    if leftover is not None:
        admin.call("DELETE", f"/api/users/{leftover['id']}", expect=(204, 404))
        removed += 1
    check(True, f"清理完成（移除 {removed} 项遗留数据）")

    print("\n[3] 创建普通用户并登录")
    username = "smoke-user"
    password = "smoke-pass-123"
    admin.call("POST", "/api/users", body={"username": username, "password": password, "role": "user"}, expect=(201, 409))

    _, users, _ = admin.call("GET", "/api/users")
    user_list = users["items"] if isinstance(users, dict) else users
    user = find(user_list, username, key="username")
    check(user is not None, f"用户列表包含 {username}", user_list)
    user_id = user["id"]

    member = Client(args.base_url)
    member.login(username, password)
    check(member.token is not None, "普通用户登录成功")

    print("\n[4] 分片上传（普通用户，进待审核）")
    done = upload(member, "smoke-logo.png", PNG_BYTES, path="/")
    check(done.get("status") == "pending", f"上传返回 status={done.get('status')}", done)

    print("\n[5] 审核通过")
    _, pending, _ = admin.call("GET", "/api/pending")
    pending_items = pending["items"] if isinstance(pending, dict) else pending
    item = find(pending_items, "smoke-logo.png")
    check(item is not None, "待审核列表包含上传的文件", pending_items)
    _, approved, _ = admin.call("POST", f"/api/pending/{item['id']}/approve")
    logo = approved["resource"]
    check(logo.get("id"), f"审核通过，资源 id={logo['id']}", approved)

    print("\n[6] 列表与四种搜索")
    _, listing, _ = admin.call("GET", "/api/resources?path=/")
    items = listing["items"] if isinstance(listing, dict) else listing
    check(find(items, "smoke-logo.png") is not None, "目录列表包含刚审核的文件", items)

    _, by_name, _ = admin.call("GET", "/api/resources?q=smoke-logo")
    check(find(by_name["items"], "smoke-logo.png") is not None, "按文件名搜索命中", by_name["items"])

    _, by_kind, _ = admin.call("GET", "/api/resources?q=:image")
    check(find(by_kind["items"], "smoke-logo.png") is not None, "按类型 :image 命中", by_kind["items"])

    admin.call("PATCH", f"/api/resources/{logo['id']}", body={"tags": ["smoke"]})
    _, by_tag, _ = admin.call("GET", "/api/resources?q=%23smoke")
    check(find(by_tag["items"], "smoke-logo.png") is not None, "按标签 #smoke 命中", by_tag["items"])


    print("\n[6b] 文本内容搜索")
    note = upload(admin, "smoke-note.txt", b"the quick brown fox jumps\n", path="/")
    check(note.get("status") == "active", "文本文件由管理员直接入库", note)
    _, by_text, _ = admin.call("GET", "/api/resources?q=%22quick%22")
    check(find(by_text["items"], "smoke-note.txt") is not None, "按内容 \"quick\" 命中", by_text["items"])

    print("\n[7] 预览：文件流、Range、缩略图")
    _, full_body, headers = admin.call("GET", f"/api/resources/{logo['id']}/file")
    check(full_body == PNG_BYTES, f"完整下载字节一致（{len(full_body)} 字节）", len(full_body))
    check("etag" in {k.lower() for k in headers}, "响应带 ETag", list(headers))

    status, part, _ = admin.call(
        "GET", f"/api/resources/{logo['id']}/file", headers={"Range": "bytes=0-7"}, expect=206
    )
    check(part == PNG_BYTES[:8], "Range 请求返回前 8 字节", part)

    status, thumb, _ = admin.call("GET", f"/api/resources/{logo['id']}/thumb?w=64")
    check(status == 200 and len(thumb) > 0, f"缩略图生成成功（{len(thumb)} 字节）", status)

    print("\n[8] 压缩包目录")
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        archive.writestr("docs/readme.md", "hello smoke\n")
        archive.writestr("data.txt", "payload\n")
    zip_bytes = buffer.getvalue()
    zip_done = upload(admin, "smoke-pack.zip", zip_bytes, path="/")
    check(zip_done.get("status") == "active", "管理员上传直接入库", zip_done)

    _, zip_listing, _ = admin.call("GET", "/api/resources?path=/")
    pack = find(zip_listing["items"], "smoke-pack.zip")
    check(pack is not None, "压缩包出现在列表", zip_listing["items"])

    _, archive_info, _ = admin.call("GET", f"/api/resources/{pack['id']}/archive")
    names = [entry["name"] for entry in archive_info["entries"]]
    check("docs/readme.md" in names, f"压缩包目录树包含条目：{names}", names)
    check(archive_info.get("format") == "zip", f"识别格式为 {archive_info.get('format')}", archive_info)

    entry_content = admin.call(
        "GET",
        f"/api/resources/{pack['id']}/archive/entry?path={quote('docs/readme.md')}",
    )[1]
    check(entry_content == b"hello smoke\n", "压缩包内部文件可读取", entry_content)

    print("\n[9] 密码托管")
    envelope = {
        "cipher": "aes-256-gcm",
        "kdf": "pbkdf2-sha256",
        "iterations": 210000,
        "salt": "c2FsdA==",
        "nonce": "bm9uY2U=",
        "ciphertext": "Y2lwaGVy",
    }
    admin.call("PUT", f"/api/resources/{pack['id']}/secret", body=envelope, expect=204)
    _, stored, _ = admin.call("GET", f"/api/resources/{pack['id']}/secret")
    check(stored.get("ciphertext") == envelope["ciphertext"], "托管密文可原样取回", stored)
    admin.call("DELETE", f"/api/resources/{pack['id']}/secret", expect=204)
    admin.call("GET", f"/api/resources/{pack['id']}/secret", expect=404)
    check(True, "删除托管后返回 404")

    print("\n[10] 删除、回收站与还原")
    admin.call("DELETE", f"/api/resources/{logo['id']}", expect=204)
    _, trash, _ = admin.call("GET", "/api/trash")
    trash_items = trash["items"] if isinstance(trash, dict) else trash
    trashed = find(trash_items, "smoke-logo.png")
    check(trashed is not None, "回收站包含被删文件", trash_items)

    _, restored, _ = admin.call("POST", f"/api/trash/{trashed['id']}/restore")
    check(restored.get("resource", {}).get("id") == logo["id"], "还原成功", restored)

    print("\n[11] 统计、一致性、操作日志")
    _, stats, _ = admin.call("GET", "/api/stats")
    check(stats["resources"]["total"] >= 2, f"统计资源总数 {stats['resources']['total']}", stats["resources"])
    check("disk" in stats and "users" in stats, "统计含磁盘与用户信息", list(stats))

    _, diff, _ = admin.call("GET", "/api/consistency/diff")
    check("diffs" in diff, f"一致性扫描返回差异 {len(diff['diffs'])} 条", diff)

    _, audit, _ = admin.call("GET", "/api/audit?limit=20")
    actions = [item["action"] for item in audit["items"]]
    check("auth.login" in actions, f"操作日志含登录记录（共 {len(actions)} 条）", actions[:8])
    check("pending.approve" in actions, "操作日志含审核记录", actions[:8])
    check("trash.restore" in actions, "操作日志含还原记录", actions[:8])

    print("\n[12] 用户管理")
    admin.call("PATCH", f"/api/users/{user_id}", body={"disabled": True}, expect=204)
    anon = Client(args.base_url)
    status, _, _ = anon.call(
        "POST",
        "/api/auth/login",
        body={"username": username, "password": password},
        expect=(401, 403),
    )
    passed.append("禁用后登录被拒")
    print(f"  ✓ 禁用后登录被拒（{status}）")

    admin.call("PATCH", f"/api/users/{user_id}", body={"disabled": False}, expect=204)
    member = Client(args.base_url)
    member.login(username, password)
    check(member.token is not None, "重新启用后可登录")

    print("\n[13] 收尾")
    if not args.keep:
        admin.call("DELETE", f"/api/users/{user_id}", expect=204)
        check(True, f"删除测试用户 {username}")
        for name in ("smoke-pack.zip", "smoke-logo.png", "smoke-note.txt"):
            _, current, _ = admin.call("GET", "/api/resources?path=/")
            target = find(current["items"], name)
            if target is not None:
                admin.call("DELETE", f"/api/resources/{target['id']}", expect=204)
        admin.call("DELETE", "/api/trash", expect=(204, 200))
        check(True, "测试资源已清理")

    print(f"\n全部通过：{len(passed)} 项检查")
    return 0


if __name__ == "__main__":
    sys.exit(main())
