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


def load_dotenv_vars() -> dict[str, str]:
    """按常见位置读取 .env，使从仓库根目录或 server/ 目录执行都能命中同一数据库。"""
    env_file = os.environ.get("NUTVAULT_ENV_FILE")
    if env_file:
        if not os.path.isfile(env_file):
            raise SystemExit(f"错误：NUTVAULT_ENV_FILE 指向的文件不存在：{env_file}")
        candidates = [env_file]
    else:
        candidates = [".env", os.path.join("server", ".env")]

    for path in candidates:
        if not os.path.isfile(path):
            continue
        vars_map: dict[str, str] = {}
        base_dir = os.path.dirname(os.path.abspath(path))
        with open(path, "r", encoding="utf-8") as fh:
            for raw in fh:
                line = raw.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                v = v.strip()
                if (v.startswith('"') and v.endswith('"')) or (v.startswith("'") and v.endswith("'")):
                    v = v[1:-1]
                elif " #" in v:
                    v = v.split(" #", 1)[0].rstrip()
                vars_map[k.strip()] = v
        # 把相对路径按 .env 所在目录解析，避免在仓库根目录跑脚本时找错位置。
        for key in ("NUTVAULT_DB", "NUTVAULT_DB_DIR", "NUTVAULT_DATA_DIR"):
            if key in vars_map and vars_map[key] and not os.path.isabs(vars_map[key]):
                vars_map[key] = os.path.normpath(os.path.join(base_dir, vars_map[key]))
        return vars_map
    return {}


def resolve_db_path(args: argparse.Namespace) -> str:
    """解析数据库路径：--db > 进程环境变量/.env > <数据根>/meta/nutvault.db。"""
    if args.db:
        return args.db
    dotenv = load_dotenv_vars()

    def get_var(name: str) -> str:
        return os.environ.get(name) or dotenv.get(name, "")

    env_db = get_var("NUTVAULT_DB")
    if env_db:
        return env_db
    db_dir = get_var("NUTVAULT_DB_DIR")
    if db_dir:
        return os.path.join(db_dir, "nutvault.db")
    data_dir = get_var("NUTVAULT_DATA_DIR")
    if data_dir:
        return os.path.join(data_dir, "meta", "nutvault.db")
    server_default = os.path.join("server", "data", "meta", "nutvault.db")
    if os.path.exists(server_default) and not os.path.exists(os.path.join("data", "meta", "nutvault.db")):
        return server_default
    return os.path.join("data", "meta", "nutvault.db")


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
    """停服直写：更新 $2a$ bcrypt 哈希、启用账号、递增 token_version、吊销令牌并清空限流记录。"""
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
    if len(new_password) < 8:
        print("密码至少 8 个字符")
        return 1
    if len(new_password.encode("utf-8")) > 72:
        print("密码不能超过 72 字节（bcrypt 上限）")
        return 1

    # 使用 $2a$ 前缀与 Go 端 golang.org/x/crypto/bcrypt 完全一致。
    salt = bcrypt.gensalt(rounds=BCRYPT_ROUNDS, prefix=b"2a")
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
            # 原子完成：更新密码哈希、解除禁用、递增 token_version、吊销 refresh token、清空 login_attempts。
            conn.execute(
                "UPDATE users SET password_hash = ?, disabled = 0, must_change_password = 1, "
                "token_version = token_version + 1 WHERE id = ?",
                (password_hash, uid),
            )
            conn.execute("DELETE FROM refresh_tokens WHERE user_id = ?", (uid,))
            escaped = args.username.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
            conn.execute(
                "DELETE FROM login_attempts WHERE attempt_key LIKE ? ESCAPE '\\'",
                (escaped + "\x00%",),
            )
            conn.commit()
        except sqlite3.OperationalError as err:
            print(f"写入失败（{err}）。数据库可能被占用：请先停止服务端再执行本地重置，"
                  "或改用 --api 在线模式。")
            return 1
    finally:
        conn.close()

    print(f"已重置：{args.username}（id={uid}，数据库：{db_path}）")
    print("已启用账号、吊销全部旧令牌、清空登录失败/延迟记录，下次登录需先改密。")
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
