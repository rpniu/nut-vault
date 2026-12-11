#!/usr/bin/env python3
"""把元数据库从资源目录迁到独立目录（资源与运行时目录保持在一起）。

背景：元数据库默认落在 NUTVAULT_DATA_DIR 里，与资源文件混放。分开存放后可以分别
备份——元数据小而频繁，资源大而少变——数据库也可以放到另一块盘。

脚本只移动文件，不改 .env：确认无误后由使用者自己把 NUTVAULT_DB_DIR 写进配置，
避免脚本误改含密钥的配置文件。

用法（必须先停掉服务端：SQLite WAL 与文件移动不能热做）：

    python scripts/split_storage.py --data-dir server/data --db-dir server/meta --dry-run
    python scripts/split_storage.py --data-dir server/data --db-dir server/meta

迁移后：

1. 在 server/.env 里加一行 NUTVAULT_DB_DIR=<db-dir>
2. 启动服务端，确认日志里的「一致性扫描发现 0 处差异」
"""

from __future__ import annotations

import argparse
import os
import sys

DB_NAME = "nutvault.db"
# 数据库在 WAL 模式下的三个文件，缺一不可。
SIDECARS = ("", "-wal", "-shm")


def main() -> int:
    parser = argparse.ArgumentParser(description="把元数据库迁到独立目录")
    parser.add_argument(
        "--data-dir",
        default=os.environ.get("NUTVAULT_DATA_DIR", "data"),
        help="资源目录，默认取 NUTVAULT_DATA_DIR 或 data",
    )
    parser.add_argument("--db-dir", required=True, help="元数据库目标目录")
    parser.add_argument("--dry-run", action="store_true", help="只打印将要执行的操作")
    args = parser.parse_args()

    data_dir = os.path.abspath(args.data_dir)
    db_dir = os.path.abspath(args.db_dir)

    if not os.path.isdir(data_dir):
        print(f"资源目录不存在：{data_dir}")
        return 1
    if os.path.normcase(db_dir) == os.path.normcase(data_dir):
        print("目标目录与资源目录相同，无需迁移")
        return 1

    moves: list[tuple[str, str]] = []
    for suffix in SIDECARS:
        src = os.path.join(data_dir, DB_NAME + suffix)
        dst = os.path.join(db_dir, DB_NAME + suffix)
        if not os.path.exists(src):
            continue
        if os.path.exists(dst):
            print(f"目标已存在，拒绝覆盖：{dst}")
            return 1
        moves.append((src, dst))

    if not moves:
        print(f"在 {data_dir} 下没有找到 {DB_NAME}，无需迁移")
        return 0

    for src, dst in moves:
        print(f"{'将移动' if args.dry_run else '移动'} {src} → {dst}")

    if args.dry_run:
        print("（dry-run，未做任何改动）")
        return 0

    os.makedirs(db_dir, mode=0o700, exist_ok=True)
    for src, dst in moves:
        try:
            # 同卷时是原子改名；跨卷或文件被占用会抛 OSError。
            os.replace(src, dst)
        except OSError as err:
            print(f"移动失败（{err}）。请确认服务端已停止，且目标与源在同一卷。")
            return 1

    print("迁移完成。接下来：")
    print(f"  1. 在 server/.env 里加一行 NUTVAULT_DB_DIR={db_dir}")
    print("  2. 启动服务端，确认日志里的「一致性扫描发现 0 处差异」")
    return 0


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    raise SystemExit(main())
