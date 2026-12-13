"""为 macOS 后台游戏窗口输入提供能力握手与单次 native 调用。"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[1]
NATIVE_SOURCE_PATH = Path(__file__).with_suffix(".m")
NATIVE_BINARY_PATH = ROOT / ".generated" / "zombie_background_input"
PROTOCOL = "zombie-background-input/v1"
RESOURCE = "zombie_background_input"
OPERATIONS = ("inspect", "fit", "click", "drag", "scroll")
# 只在helper明确声明能力时启用，旧helper拒绝而非降级。
BOUND_OPERATIONS = ("check-bound", "click-bound", "drag-bound")
# 仅供协调者单次验证的可选变体，不纳入生产任务动作集合。
# 离线构造诊断与显式后台候选均只供协调者验证，不接入生产动作。
PROBE_OPERATIONS = (
    "drag-delta-probe", "drag-source-probe", "scroll-source-probe",
    "scroll-window-probe", "event-diff-self-test", "drag-raw-probe",
    "psn-self-test", "drag-psn-probe", "observe-target-input",
    "window-owner-self-test", "drag-owner-field-probe", "drag-routing-flags-probe",
    "raw-timestamp-self-test", "drag-hid-mirror-probe",
    "drag-natural", "drag-natural-flag",
)
BUILD_TIMEOUT_SECONDS = 30
RUN_TIMEOUT_SECONDS = 8
OBSERVE_TIMEOUT_SECONDS = 13

_helper_path: Path | None = None
_capabilities: dict[str, Any] | None = None
_capability_file_identity: tuple[int, int, int, int] | None = None


class NativeInputError(RuntimeError):
    """Native helper、能力握手或后台窗口输入失败。"""

    def __init__(self, message: str, payload: dict[str, Any] | None = None) -> None:
        super().__init__(message)
        self.payload = payload


def reset_helper_cache() -> None:
    """清除测试可控的 helper 路径与协议缓存。"""
    global _helper_path, _capabilities, _capability_file_identity
    _helper_path = None
    _capabilities = None
    _capability_file_identity = None


def _resolve_helper_path() -> Path:
    """选择独立的新 helper；旧环境覆盖值只会先接受只读能力握手。"""
    override = os.environ.get("ZOMBIE_CGCLICK_BIN")
    if override:
        return Path(override).expanduser()

    override = os.environ.get("ZOMBIE_BACKGROUND_INPUT_BIN")
    if override:
        return Path(override).expanduser()

    if getattr(sys, "frozen", False):
        bundled_root = getattr(sys, "_MEIPASS", None)
        if bundled_root:
            candidate = Path(bundled_root) / "resources" / "bin" / "zombie_background_input"
            if candidate.is_file() and os.access(candidate, os.X_OK):
                return candidate
            legacy = Path(bundled_root) / "resources" / "bin" / "zombie_cgclick"
            if legacy.is_file() and os.access(legacy, os.X_OK):
                return legacy
        raise NativeInputError("冻结应用未包含后台输入 helper；拒绝回退到旧全局输入 helper")

    _build_native_helper()
    return NATIVE_BINARY_PATH


def _build_native_helper() -> None:
    """使用系统 clang 编译独立 AppKit/CoreGraphics 后台输入 helper。"""
    if (
        NATIVE_BINARY_PATH.is_file()
        and os.access(NATIVE_BINARY_PATH, os.X_OK)
        and NATIVE_BINARY_PATH.stat().st_mtime >= NATIVE_SOURCE_PATH.stat().st_mtime
    ):
        return
    NATIVE_BINARY_PATH.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    try:
        result = subprocess.run(
            [
                "clang", "-fobjc-arc", "-O2", "-Wall", "-Wextra",
                str(NATIVE_SOURCE_PATH), "-framework", "AppKit",
                "-framework", "ApplicationServices", "-DZF_ENABLE_OCR", "-framework", "Vision", "-o", str(NATIVE_BINARY_PATH),
            ],
            text=True,
            capture_output=True,
            check=False,
            timeout=BUILD_TIMEOUT_SECONDS,
        )
    except subprocess.TimeoutExpired as exc:
        raise NativeInputError("编译后台输入 helper 超过 30 秒") from exc
    if result.returncode != 0:
        raise NativeInputError(result.stderr.strip() or "编译后台输入 helper 失败")


def _invoke(path: Path, arguments: tuple[object, ...]) -> dict[str, Any]:
    """单次调用 native helper；超时或异常结果不会重发同一个输入命令。"""
    command = [str(path), *(str(value) for value in arguments)]
    mode = str(arguments[0]) if arguments else "unknown"
    timeout = OBSERVE_TIMEOUT_SECONDS if mode == "observe-target-input" else RUN_TIMEOUT_SECONDS
    try:
        result = subprocess.run(
            command,
            text=True,
            capture_output=True,
            check=False,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired as exc:
        raise NativeInputError(
            f"后台输入 helper 在 {arguments[0] if arguments else 'unknown'} 模式超时；"
            "输入结果可能未知，禁止自动重试"
        ) from exc
    except OSError as exc:
        raise NativeInputError(
            f"后台输入 helper 启动失败：{exc}；未尝试其他输入路由"
        ) from exc
    try:
        payload = json.loads(result.stdout)
    except (json.JSONDecodeError, TypeError) as exc:
        detail = result.stderr.strip() or result.stdout.strip() or "helper 未返回 JSON"
        raise NativeInputError(f"后台输入 helper 返回无效结果：{detail}") from exc
    if not isinstance(payload, dict):
        raise NativeInputError("后台输入 helper 的 JSON 顶层必须是对象")
    if result.returncode != 0:
        detail = payload.get("error") or result.stderr.strip() or f"exit {result.returncode}"
        raise NativeInputError(str(detail), payload)
    return payload


def _ensure_capabilities(path: Path) -> None:
    """在任何输入命令前校验 helper 协议、资源名和完整操作集合。"""
    global _capabilities, _capability_file_identity
    try:
        stat = path.stat()
    except OSError as exc:
        raise NativeInputError(f"后台输入 helper 不可读取：{path}") from exc
    identity = (stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns)
    if _capabilities is not None and _capability_file_identity == identity:
        return
    payload = _invoke(path, ("capabilities",))
    operations = payload.get("operations")
    if (
        payload.get("mode") != "capabilities"
        or payload.get("protocol") != PROTOCOL
        or payload.get("resource") != RESOURCE
        or not isinstance(operations, list)
        or set(OPERATIONS) - set(operations)
    ):
        _capabilities = None
        _capability_file_identity = None
        raise NativeInputError("native helper 能力握手不兼容；拒绝发送输入")
    _capabilities = payload
    _capability_file_identity = identity


def run(mode: str, *arguments: object) -> dict[str, Any]:
    """先核对协议，再恰好调用一次指定的只读或输入操作。"""
    global _helper_path, _capabilities, _capability_file_identity
    if mode not in {"capabilities", *OPERATIONS, *BOUND_OPERATIONS, *PROBE_OPERATIONS}:
        raise NativeInputError(f"不支持的 native 操作：{mode}")
    if mode == "capabilities":
        _helper_path = _resolve_helper_path()
        _capabilities = None
        _capability_file_identity = None
        _ensure_capabilities(_helper_path)
        assert _capabilities is not None
        return _capabilities
    resolved_path = _resolve_helper_path()
    if _helper_path != resolved_path:
        _capabilities = None
        _capability_file_identity = None
    _helper_path = resolved_path
    _ensure_capabilities(_helper_path)
    if _capabilities is None or mode not in _capabilities.get("operations", []):
        raise NativeInputError(f"native helper 不支持 {mode}；拒绝发送输入")
    return _invoke(_helper_path, (mode, *arguments))


def main(argv: list[str] | None = None) -> int:
    """中文 CLI 入口：先完成 helper 能力握手，再执行一次显式诊断或后台操作。"""
    arguments = list(sys.argv[1:] if argv is None else argv)
    if not arguments:
        print("用法：python3 scripts/zombie_background_input.py raw-timestamp-self-test | event-diff-self-test | psn-self-test | window-owner-self-test pid window_id bounds_x bounds_y bounds_width bounds_height | observe-target-input pid window_id bounds_x bounds_y bounds_width bounds_height | drag-owner-field-probe pid window_id x1 y1 x2 y2 bounds_x bounds_y bounds_width bounds_height | drag-routing-flags-probe/drag-hid-mirror-probe pid window_id x1 y1 x2 y2 bounds_x bounds_y bounds_width bounds_height observed_field101_value | drag-raw-probe/drag-psn-probe pid window_id x1 y1 x2 y2 bounds_x bounds_y bounds_width bounds_height | scroll-window-probe pid window_id x y lines bounds_x bounds_y bounds_width bounds_height", file=sys.stderr)
        return 2
    mode, *values = arguments
    try:
        payload = run(mode, *values)
    except NativeInputError as exc:
        print(json.dumps(exc.payload or {"error": str(exc)}, ensure_ascii=False, separators=(",", ":")))
        return 1
    print(json.dumps(payload, ensure_ascii=False, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
