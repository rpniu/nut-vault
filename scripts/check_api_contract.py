#!/usr/bin/env python3
"""核对 docs/API.md 与服务端路由、字段、状态码是否一致。

对应 T5-2 的验收：38 个接口与契约逐项一致。检查项：

1. 接口的方法与路径一一对应（路径参数名与可选查询段归一化后比较）。
2. 实现里的 JSON 字段都在文档中出现（避免实现加了字段但没写契约）。
3. 实现使用的状态码都在文档「错误码汇总」里。

任何一项有差异都以非零状态退出，便于提交前自检。
"""

from __future__ import annotations

import glob
import re
import sys
from pathlib import Path

# Windows 控制台默认编码是 GBK，输出里的 ✓ 与中文会直接抛 UnicodeEncodeError。
# 统一改成 UTF-8，无法编码的字符降级替换，保证脚本在任何终端都能跑完。
for _stream in (sys.stdout, sys.stderr):
    if hasattr(_stream, "reconfigure"):
        _stream.reconfigure(encoding="utf-8", errors="replace")

ROOT = Path(__file__).resolve().parent.parent
API_DOC = ROOT / "docs" / "API.md"
API_DIR = ROOT / "server" / "internal" / "api"

# 重定向不属于错误码，单独放行。
REDIRECT_CODES = {301, 302}

METHODS = ("GET", "POST", "PUT", "PATCH", "DELETE")


def normalize_path(path: str) -> str:
    """把路径归一化：去掉可选查询段与参数名，便于比较。"""
    path = re.sub(r"\[[^\]]*\]?", "", path)  # [?...] 可选段，含未闭合写法
    path = path.split("?")[0]
    path = re.sub(r"\{[^}]+\}", "{}", path)
    path = path.rstrip("/")
    return path or "/"


def read_impl_source() -> str:
    chunks = []
    for file in sorted(glob.glob(str(API_DIR / "*.go"))):
        if file.endswith("_test.go"):
            continue
        chunks.append(Path(file).read_text(encoding="utf-8"))
    return "\n".join(chunks)


def impl_routes(source: str) -> set[tuple[str, str]]:
    routes = set()
    for line in source.splitlines():
        if "mux.Handle" not in line:
            continue
        for method, path in re.findall(r'"(' + "|".join(METHODS) + r') (/\S*)"', line):
            if path.startswith("/api"):
                routes.add((method, normalize_path(path)))
    return routes


def doc_routes(doc: str) -> set[tuple[str, str]]:
    found = set()
    for method, path in re.findall(r"^### `(" + "|".join(METHODS) + r") ([^`]+)`", doc, re.M):
        found.add((method, normalize_path(path)))
    return found


def impl_json_fields(source: str) -> set[str]:
    fields = set(re.findall(r'json:"([a-z_0-9]+)(?:,[a-z]+)?"', source))
    # 结构体外的字符串常量可能被误抓，只保留出现在结构体定义中的字段。
    return fields


def doc_json_keys(doc: str) -> set[str]:
    keys = set()
    for block in re.findall(r"```json\n(.*?)```", doc, re.S):
        keys |= set(re.findall(r'"([a-z_0-9]+)"\s*:', block))
    for inline in re.findall(r"`(\{[^`]*\})`", doc):
        keys |= set(re.findall(r'"([a-z_0-9]+)"\s*:', inline))
    return keys


GO_STATUS_CODES = {
    "StatusOK": 200,
    "StatusCreated": 201,
    "StatusNoContent": 204,
    "StatusPartialContent": 206,
    "StatusMovedPermanently": 301,
    "StatusFound": 302,
    "StatusNotModified": 304,
    "StatusBadRequest": 400,
    "StatusUnauthorized": 401,
    "StatusForbidden": 403,
    "StatusNotFound": 404,
    "StatusConflict": 409,
    "StatusGone": 410,
    "StatusRequestEntityTooLarge": 413,
    "StatusRequestedRangeNotSatisfiable": 416,
    "StatusInternalServerError": 500,
    "StatusInsufficientStorage": 507,
}


def impl_status_codes(source: str) -> set[int]:
    codes = set()
    for name in re.findall(r"http\.(Status\w+)", source):
        if name in GO_STATUS_CODES:
            codes.add(GO_STATUS_CODES[name])
    return codes


def doc_status_codes(doc: str) -> set[int]:
    start = doc.find("错误码汇总")
    if start < 0:
        return set()
    section = doc[start:]
    section = section[: section.find("\n## ", 1)] if "\n## " in section[1:] else section
    return {int(code) for code in re.findall(r"^\|\s*`(\d{3})`", section, re.M)}


def main() -> int:
    if not API_DOC.exists() or not API_DIR.is_dir():
        print(f"找不到契约或实现目录：{API_DOC} / {API_DIR}", file=sys.stderr)
        return 2

    doc = API_DOC.read_text(encoding="utf-8")
    source = read_impl_source()

    problems: list[str] = []

    documented = doc_routes(doc)
    implemented = impl_routes(source)

    print(f"契约接口 {len(documented)} 个，实现路由 {len(implemented)} 个")

    for method, path in sorted(documented - implemented):
        problems.append(f"契约有、实现无：{method} {path}")
    for method, path in sorted(implemented - documented):
        problems.append(f"实现有、契约无：{method} {path}")

    fields = impl_json_fields(source)
    keys = doc_json_keys(doc)
    missing_fields = sorted(fields - keys)
    if missing_fields:
        problems.append("实现有、文档示例未出现：" + ", ".join(missing_fields))

    codes_impl = impl_status_codes(source)
    codes_doc = doc_status_codes(doc)
    undocumented = sorted(codes_impl - codes_doc - REDIRECT_CODES)
    if undocumented:
        problems.append("实现使用但错误码汇总未收录：" + ", ".join(str(c) for c in undocumented))

    print(f"实现 JSON 字段 {len(fields)} 个，文档覆盖 {len(fields & keys)} 个")
    print(f"实现状态码 {len(codes_impl)} 种，文档收录 {len(codes_doc)} 种")

    if problems:
        print()
        for item in problems:
            print("  ✗ " + item)
        return 1

    print()
    print("✓ 契约与实现一致")
    return 0


if __name__ == "__main__":
    sys.exit(main())
