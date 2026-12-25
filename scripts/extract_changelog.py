#!/usr/bin/env python3
"""从 CHANGELOG.md 提取指定版本的更新日志小节。

兼容以下常见二级标题格式：
- ``## v1.0.1``
- ``## 1.0.1``
- ``## [v1.0.1]``
- ``## [1.0.1] - 2026-12-24``

用法：
    python3 scripts/extract_changelog.py --version v1.0.1 --output release-notes.md
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

HEADING_PATTERN = re.compile(r"^##\s+\[?v?([^\]\s]+)\]?")


def normalize_version(raw: str) -> str:
    cleaned = raw.strip()
    if cleaned.startswith(("v", "V")):
        cleaned = cleaned[1:]
    plus_index = cleaned.find("+")
    if plus_index >= 0:
        cleaned = cleaned[:plus_index]
    return cleaned


def extract_section(markdown: str, version: str) -> str:
    target = normalize_version(version)
    if not target:
        return ""

    lines = markdown.splitlines()
    start_index = -1
    end_index = len(lines)

    for i, line in enumerate(lines):
        stripped = line.strip()
        if not stripped.startswith("## "):
            continue
        if start_index >= 0:
            end_index = i
            break
        match = HEADING_PATTERN.match(stripped)
        if match and normalize_version(match.group(1)) == target:
            start_index = i + 1

    if start_index < 0:
        return ""
    return "\n".join(lines[start_index:end_index]).strip()


def main() -> int:
    parser = argparse.ArgumentParser(description="从 CHANGELOG.md 提取指定版本的更新说明")
    parser.add_argument("--version", required=True, help="目标版本号（如 v1.0.1 或 1.0.1）")
    parser.add_argument("--input", default="CHANGELOG.md", help="输入的更新日志文件路径")
    parser.add_argument("--output", default="release-notes.md", help="输出的 Release Notes 文件路径")
    args = parser.parse_args()

    input_path = Path(args.input)
    output_path = Path(args.output)

    if not input_path.is_file():
        if output_path.exists():
            output_path.unlink()
        print(f"未找到 {input_path}，跳过提取。", file=sys.stderr)
        return 0

    section = extract_section(input_path.read_text(encoding="utf-8"), args.version)
    if not section:
        if output_path.exists():
            output_path.unlink()
        print(f"未在 {input_path} 中找到版本 {args.version} 的更新日志。", file=sys.stderr)
        return 0

    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(section + "\n", encoding="utf-8")
    print(f"已提取版本 {args.version} 的更新日志到 {output_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
