#!/usr/bin/env python3
"""修改 NutVault 用户密码的维护脚本。

两种模式：

1. 本地重置（默认，忘记密码时的恢复手段）：停服后直写 SQLite 里的 bcrypt 哈希。
   密码哈希只在登录时读取，改完不需要重启服务端，但脚本要求执行时服务端已停止，
   避免与运行中的写入（WAL）撞锁。
2. 在线修改（--api）：走服务端接口。自己改自己用 POST /api/auth/password（需要旧
   密码）；管理员重置他人用 PATCH /api/users/{id}（不需要目标用户的旧密码，
   docs/API.md「用户管理」）。

用法示例：
    python scripts/reset_password.py --username admin               # 本地重置，交互输入新密码
    python scripts/reset_password.py --username admin --password '新密码'
    python scripts/reset_password.py --list                         # 只列出用户
    python scripts/reset_password.py --api --username admin         # 在线改自己（提示输旧密码）
    python scripts/reset_password.py --api --reset-user alice       # 管理员在线重置他人

依赖：本地模式需要 bcrypt（pip install bcrypt）；在线模式仅用标准库。
"""

from __future__ import annotations

import argparse
import getpass
import json
import os
import sqlite3
import sys
import urllib.error
import urllib.request

# 与 server/internal/auth 一致：bcrypt.DefaultCost = 10，成本不一致不影响校验，只影响速度。
BCRYPT_ROUNDS = 10


def resolve_db_path(args: argparse.Namespace) -> str:
    """解析数据库路径：--db > NUTVAULT_DB > NUTVAULT_DB_DIR/nutvault.db > <数据根>/meta/nutvault.db。

    只读进程环境变量，不解析 .env：数据库目录写在配置文件里时用 --db 显式指定。
    """
    if args.db:
        return args.db
    env_db = os.environ.get("NUTVAULT_DB")
    if env_db:
        return env_db
    db_dir = os.environ.get("NUTVAULT_DB_DIR")
    if db_dir:
        return os.path.join(db_dir, "nutvault.db")
    data_dir = os.environ.get("NUTVAULT_DATA_DIR") or "data"
    return os.path.join(data_dir, "meta", "nutvault.db")


def list_users(db_path: str) -> int:
    if not os.path.exists(db_path):
        print(f"数据库不存在：{db_path}")
        return 1
    conn = sqlite3.connect(db_path)
    try:
        rows = conn.execute(
            "SELECT id, username, role, disabled FROM users ORDER BY id"
        ).fetchall()
    finally:
        conn.close()
    if not rows:
        print("用户表为空")
        return 1
    for uid, name, role, disabled in rows:
        mark = "（已禁用）" if disabled else ""
        print(f"  {uid:>3}  {name}  {role}{mark}")
    return 0


def reset_local(args: argparse.Namespace) -> int:
    """停服直写：UPDATE users SET password_hash。哈希只在 Login 时读取，无需重启。"""
    try:
        import bcrypt
    except ImportError:
        print("缺少依赖：pip install bcrypt")
        return 1

    db_path = resolve_db_path(args)
    if not os.path.exists(db_path):
        print(f"数据库不存在：{db_path}（可用 --db 或 NUTVAULT_DB 指定，"
              "NUTVAULT_DB_DIR 指定数据库目录，NUTVAULT_DATA_DIR 指定数据根）")
        return 1

    new_password = args.password or getpass.getpass(f"为 {args.username} 输入新密码：")
    if not new_password:
        print("密码不能为空")
        return 1

    # rounds=10 与 Go 端 DefaultCost 一致；先生成再落库，库锁住的时间最短。
    salt = bcrypt.gensalt(rounds=BCRYPT_ROUNDS)
    password_hash = bcrypt.hashpw(new_password.encode("utf-8"), salt).decode("ascii")
    if not bcrypt.checkpw(new_password.encode("utf-8"), password_hash.encode("ascii")):
        print("自校验失败，中止写入")
        return 1

    conn = sqlite3.connect(db_path, timeout=5)
    try:
        row = conn.execute(
            "SELECT id, username FROM users WHERE username = ?", (args.username,)
        ).fetchone()
        if row is None:
            print(f"用户不存在：{args.username}（--list 可列出用户）")
            return 1
        uid = row[0]
        try:
            # 与服务端 UpdateUser 的重置路径保持一致：标记待改密并吊销全部 refresh token，
            # 否则被窃取的旧令牌仍可续期，重置后的密码也会被长期沿用。
            conn.execute(
                "UPDATE users SET password_hash = ?, must_change_password = 1 WHERE id = ?",
                (password_hash, uid),
            )
            conn.execute("DELETE FROM refresh_tokens WHERE user_id = ?", (uid,))
            conn.commit()
        except sqlite3.OperationalError as err:
            print(f"写入失败（{err}）。数据库可能被占用：请先停止服务端再执行本地重置，"
                  "或改用 --api 在线模式。")
            return 1
    finally:
        conn.close()

    print(f"已重置：{args.username}（id={uid}）")
    print("该账号已标记为待改密，其全部 refresh token 已吊销，下次登录需先改密。")
    print("注意：改密码后，此前用登录密码派生密钥托管的压缩包密码密文将无法解密，"
          "重新打开加密包时需重输密码并覆盖托管（决策 67）。")
    return 0


def api_call(method: str, url: str, token: str | None = None, body: dict | None = None) -> tuple[int, dict]:
    request = urllib.request.Request(url, method=method)
    if token:
        request.add_header("Authorization", f"Bearer {token}")
    data = b""
    if body is not None:
        data = json.dumps(body).encode("utf-8")
        request.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(request, data=data, timeout=30) as response:
            raw = response.read()
            return response.status, (json.loads(raw) if raw else {})
    except urllib.error.HTTPError as err:
        raw = err.read().decode("utf-8", "replace")
        try:
            return err.code, json.loads(raw)
        except json.JSONDecodeError:
            return err.code, {"error": raw.strip()}


def api_change(args: argparse.Namespace) -> int:
    """在线模式：先登录拿 token，再按目标决定走自改接口还是管理员重置接口。"""
    base = args.base_url.rstrip("/")
    old_password = args.old_password or getpass.getpass("当前登录密码：")
    status, data = api_call("POST", f"{base}/api/auth/login", body={
        "username": args.username, "password": old_password})
    if status != 200:
        print(f"登录失败（{status}）：{data.get('error', '?')}")
        return 1
    token = data["access_token"]
    me = data["user"]

    new_password = args.password or getpass.getpass("输入新密码：")
    if not new_password:
        print("密码不能为空")
        return 1

    if args.reset_user:
        if me.get("role") != "admin":
            print("只有管理员能重置他人密码")
            return 1
        status, users = api_call("GET", f"{base}/api/users", token=token)
        if status != 200:
            print(f"读取用户列表失败（{status}）：{users.get('error', '?')}")
            return 1
        target = next((u for u in users.get("items", []) if u["username"] == args.reset_user), None)
        if target is None:
            print(f"用户不存在：{args.reset_user}")
            return 1
        status, data = api_call("PATCH", f"{base}/api/users/{target['id']}", token=token,
                                body={"password": new_password})
        label = args.reset_user
    else:
        if args.username != me["username"]:
            print("与登录账号不一致；重置他人请用 --reset-user")
            return 1
        # 契约是 PATCH（docs/API.md §2）；POST 会 404「接口不存在」。
        status, data = api_call("PATCH", f"{base}/api/auth/password", token=token,
                                body={"old_password": old_password, "new_password": new_password})
        label = args.username

    if status not in (200, 204):
        print(f"修改失败（{status}）：{data.get('error', '?')}")
        return 1
    print(f"已修改：{label}")
    print("该账号的 refresh token 已全部吊销，需重新登录。")
    print("注意：托管的压缩包密码密文无法再用新密码解密，需重新输入并覆盖托管（决策 67）。")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="修改 NutVault 用户密码（本地重置或在线修改）")
    parser.add_argument("--username", default="admin", help="登录/目标用户名，默认 admin")
    parser.add_argument("--password", help="新密码；缺省时交互输入，避免进 shell 历史")
    parser.add_argument("--old-password", help="在线模式用的当前密码；缺省时交互输入")
    parser.add_argument("--list", action="store_true", help="只列出用户，不修改")
    parser.add_argument("--db", help="SQLite 路径；默认按 NUTVAULT_DB > NUTVAULT_DB_DIR/nutvault.db > <NUTVAULT_DATA_DIR>/meta/nutvault.db")
    parser.add_argument("--api", action="store_true", help="走服务端接口在线修改，而不是直写数据库")
    parser.add_argument("--base-url", default="http://localhost:8080", help="在线模式的服务端地址")
    parser.add_argument("--reset-user", metavar="NAME", help="在线模式下管理员重置指定用户")
    args = parser.parse_args()

    sys.stdout.reconfigure(encoding="utf-8")
    if args.list:
        return list_users(resolve_db_path(args))
    return api_change(args) if args.api else reset_local(args)


if __name__ == "__main__":
    raise SystemExit(main())
