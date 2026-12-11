#!/usr/bin/env python3
"""把扁平的数据根迁到 library / runtime / meta 三个子目录。

背景：早期版本把资源树、四个运行时点目录与元数据库都放在 NUTVAULT_DATA_DIR 根下
（元数据库也可能被单独指到另一个目录）。现在三者各占数据根下的一个子目录：资源树进
library/，.pending / .uploads / .thumbs / .trash 进 runtime/，数据库（含 -wal、-shm）
进 meta/。资源树与运行时目录必须同卷——回收站平移、审核通过与上传落盘依赖 os.Rename
的原子性——放在同一个数据根下即满足。

脚本只移动文件，不改 .env：确认无误后由使用者自己清理配置里指向旧位置的
NUTVAULT_DB_DIR / NUTVAULT_DB，避免脚本误改含密钥的配置文件。

用法（必须先停掉服务端：SQLite WAL 与文件移动不能热做）：

    python scripts/migrate_layout.py --data-dir server/data --dry-run
    python scripts/migrate_layout.py --data-dir server/data
    # 数据库此前在独立目录时
    python scripts/migrate_layout.py --data-dir server/data --from-db-dir server/meta

迁移后启动服务端，确认启动日志里没有「一致性扫描发现 N 处差异」——扫描只在有差异时
打印这一行，资源树与库对不上（例如资源树没搬过去）时它会列出来。
"""

from __future__ import annotations

import argparse
import os
import sys

DB_NAME = "nutvault.db"
# 数据库在 WAL 模式下的三个文件，缺一不可。
DB_FILES = tuple(DB_NAME + suffix for suffix in ("", "-wal", "-shm"))
RUNTIME_DIRS = (".pending", ".uploads", ".thumbs", ".trash")
LIBRARY_DIR = "library"
RUNTIME_DIR = "runtime"
META_DIR = "meta"
# 新布局的三个子目录本身不参与搬动。
LAYOUT_DIRS = (LIBRARY_DIR, RUNTIME_DIR, META_DIR)


def same_path(left: str, right: str) -> bool:
    return os.path.normcase(os.path.realpath(left)) == os.path.normcase(os.path.realpath(right))


def inside(child: str, parent: str) -> bool:
    """判断 child 是否位于 parent 之下（不含相等），用于拒绝会互相踩踏的目录组合。"""
    child_real = os.path.normcase(os.path.realpath(child))
    parent_real = os.path.normcase(os.path.realpath(parent))
    return child_real.startswith(parent_real + os.sep)


def collect_moves(data_dir: str, from_db_dir: str | None) -> list[tuple[str, str]]:
    """列出 (源, 目标) 对：数据根下的条目按类型归位，旧数据库目录里的库文件进 meta/。"""
    moves: list[tuple[str, str]] = []
    for name in sorted(os.listdir(data_dir)):
        src = os.path.join(data_dir, name)
        if name in LAYOUT_DIRS:
            if not os.path.isdir(src):
                raise SystemExit(f"数据根下存在名为 {name} 的文件，与新布局的子目录重名，请先处理：{src}")
            continue
        if name in RUNTIME_DIRS:
            target_dir = RUNTIME_DIR
        elif name in DB_FILES:
            target_dir = META_DIR
        else:
            target_dir = LIBRARY_DIR
        moves.append((src, os.path.join(data_dir, target_dir, name)))

    if from_db_dir:
        for name in DB_FILES:
            src = os.path.join(from_db_dir, name)
            if os.path.exists(src):
                moves.append((src, os.path.join(data_dir, META_DIR, name)))
    return moves


def main() -> int:
    parser = argparse.ArgumentParser(description="把数据根迁到 library / runtime / meta 三个子目录")
    parser.add_argument(
        "--data-dir",
        default=os.environ.get("NUTVAULT_DATA_DIR", "data"),
        help="数据根目录，默认取 NUTVAULT_DATA_DIR 或 data",
    )
    parser.add_argument(
        "--from-db-dir",
        help="数据库此前所在的独立目录（用过 NUTVAULT_DB_DIR 时指定）",
    )
    parser.add_argument("--dry-run", action="store_true", help="只打印将要执行的操作")
    args = parser.parse_args()

    data_dir = os.path.abspath(args.data_dir)
    if not os.path.isdir(data_dir):
        print(f"数据根目录不存在：{data_dir}")
        return 1

    from_db_dir = os.path.abspath(args.from_db_dir) if args.from_db_dir else None
    if from_db_dir:
        if not os.path.isdir(from_db_dir):
            print(f"旧数据库目录不存在：{from_db_dir}")
            return 1
        if same_path(from_db_dir, os.path.join(data_dir, META_DIR)):
            print(f"旧数据库目录已是新位置 {META_DIR}/，其中的库文件无需移动")
            from_db_dir = None
        elif inside(from_db_dir, data_dir):
            # 旧库文件在被搬动的目录里，先移走目录会让库文件的源路径失效。
            print(f"旧数据库目录在数据根内（{from_db_dir}），请先把它移出数据根再迁移")
            return 1

    moves = collect_moves(data_dir, from_db_dir)

    # 同一目标只允许一个来源；目标已存在时拒绝覆盖，避免把两边的同名内容混在一起。
    sources: dict[str, str] = {}
    for src, dst in moves:
        key = os.path.normcase(os.path.abspath(dst))
        if key in sources:
            print(f"两个来源指向同一目标，拒绝迁移：{sources[key]} 与 {src} → {dst}")
            return 1
        sources[key] = src
        if os.path.exists(dst):
            print(f"目标已存在，拒绝覆盖：{dst}")
            return 1

    if not moves:
        print(f"{data_dir} 已是三目录布局，无需迁移")
        return 0

    for src, dst in moves:
        print(f"{'将移动' if args.dry_run else '移动'} {src} → {dst}")

    if args.dry_run:
        print("（dry-run，未做任何改动）")
        return 0

    for name in LAYOUT_DIRS:
        # 与服务端 EnsureDirs 一致：资源树与运行时目录 0750，元数据库目录 0700。
        os.makedirs(os.path.join(data_dir, name), mode=0o700 if name == META_DIR else 0o750, exist_ok=True)

    for src, dst in moves:
        try:
            # 同卷时是原子改名；跨卷或文件被占用会抛 OSError。
            os.replace(src, dst)
        except OSError as err:
            print(f"移动失败（{err}）。请确认服务端已停止，且目标与源在同一卷；"
                  "已移动的条目不会回滚，修正后重新执行即可，已就位的条目不会再次出现。")
            return 1

    print("迁移完成。接下来：")
    print("  1. 清理 server/.env 里指向旧位置的 NUTVAULT_DB_DIR / NUTVAULT_DB（默认布局下不需要这两项）")
    print("  2. 启动服务端，确认启动日志里没有「一致性扫描发现 N 处差异」")
    if from_db_dir and not os.listdir(from_db_dir):
        print(f"  旧数据库目录已空，可自行删除：{from_db_dir}")
    return 0


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    raise SystemExit(main())
