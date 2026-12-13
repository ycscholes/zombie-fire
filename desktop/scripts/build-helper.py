#!/usr/bin/env python3
"""从窗口定向输入源码构建 macOS 后台输入 sidecar 资源。"""

from __future__ import annotations

import subprocess
import sys
from pathlib import Path


DESKTOP_ROOT = Path(__file__).resolve().parents[1]
REPOSITORY_ROOT = DESKTOP_ROOT.parent

def main() -> int:
    """编译后台输入协议 helper；源码直接取仓库文件，不复用旧点击缓存。"""
    if sys.platform != "darwin":
        print("后台输入 helper 只能在 macOS 上构建。", file=sys.stderr)
        return 2
    helper_dir = DESKTOP_ROOT / "src-tauri" / "resources" / "bin"
    helper_dir.mkdir(parents=True, exist_ok=True)
    source = REPOSITORY_ROOT / "scripts" / "zombie_background_input.m"
    binary = helper_dir / "zombie_background_input"
    if not source.is_file():
        print(f"缺少后台输入源码：{source}", file=sys.stderr)
        return 2
    subprocess.run(
        [
            "clang",
            "-fobjc-arc",
            "-Wall",
            "-Wextra",
            "-O2",
            str(source),
            "-framework",
            "AppKit",
            "-framework",
            "ApplicationServices", "-DZF_ENABLE_OCR", "-framework", "Vision",
            "-o",
            str(binary),
        ],
        check=True,
    )
    binary.chmod(binary.stat().st_mode | 0o111)
    print(f"Built {binary}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
