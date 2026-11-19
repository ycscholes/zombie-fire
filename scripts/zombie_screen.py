"""只读屏幕证据：窗口截图 + Vision OCR，用于业务效果验收（不投递任何输入）。"""

from __future__ import annotations

import json
import subprocess
from pathlib import Path
from typing import Any, List, Optional

ROOT = Path(__file__).resolve().parents[1]
GENERATED = ROOT / ".generated"
OCR_SOURCE = Path(__file__).with_name("zombie_ocr.swift")
OCR_BINARY = GENERATED / "zombie_ocr"


class ScreenEvidenceError(RuntimeError):
    """截图或 OCR 不可用；属于环境问题，不是业务判定失败。"""


def _ensure_ocr_binary() -> Path:
    """按需编译 Vision OCR 工具；编译失败时给出明确错误。"""
    if OCR_BINARY.exists() and OCR_BINARY.stat().st_mtime >= OCR_SOURCE.stat().st_mtime:
        return OCR_BINARY
    GENERATED.mkdir(parents=True, exist_ok=True)
    result = subprocess.run(
        ["swiftc", "-O", "-o", str(OCR_BINARY), str(OCR_SOURCE),
         "-framework", "Vision", "-framework", "AppKit"],
        text=True, capture_output=True, timeout=300,
    )
    if result.returncode != 0:
        raise ScreenEvidenceError(f"编译 OCR 工具失败：{result.stderr.strip()[-800:]}")
    return OCR_BINARY


def capture_window(window_id: int, path: Path) -> Path:
    """只读截取指定窗口；不激活、不移动任何窗口。"""
    path.parent.mkdir(parents=True, exist_ok=True)
    result = subprocess.run(
        ["screencapture", "-x", "-o", "-l", str(int(window_id)), str(path)],
        text=True, capture_output=True, timeout=30,
    )
    if result.returncode != 0 or not path.exists() or path.stat().st_size == 0:
        raise ScreenEvidenceError(f"窗口截图失败：{result.stderr.strip() or '输出为空'}")
    return path


def ocr_lines(path: Path) -> List[dict[str, Any]]:
    """识别图片中的文本行，返回 text 与归一化位置。"""
    binary = _ensure_ocr_binary()
    result = subprocess.run([str(binary), str(path), "--json"],
                            text=True, capture_output=True, timeout=120)
    if result.returncode != 0:
        raise ScreenEvidenceError(f"OCR 失败：{result.stderr.strip()[-500:]}")
    try:
        return json.loads(result.stdout or "[]")
    except json.JSONDecodeError as exc:
        raise ScreenEvidenceError("OCR 输出不是合法 JSON") from exc


def find_text(lines: List[dict[str, Any]], needle: str) -> Optional[dict[str, Any]]:
    """在识别结果中按子串查找；返回首个匹配行及其位置。"""
    for line in lines:
        if needle in str(line.get("text") or ""):
            return line
    return None


def text_titles(lines: List[dict[str, Any]], keywords: List[str]) -> List[tuple[float, str]]:
    """挑出含业务关键词的标题行，按纵向位置排序，便于比对滚动前后位移。"""
    rows: List[tuple[float, str]] = []
    for line in lines:
        text = str(line.get("text") or "")
        if any(word in text for word in keywords):
            rows.append((round(float(line.get("y") or 0.0), 3), text))
    return sorted(rows)
