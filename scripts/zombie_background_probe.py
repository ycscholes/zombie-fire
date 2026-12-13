#!/usr/bin/env python3
"""一次性验证按 PID 投递游戏输入，不接入现有自动化后端。"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path
from typing import Any

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from scripts.zombie_actions import ACTIONS
from scripts import zombie_common as common


ROOT = Path(__file__).resolve().parents[1]
NATIVE_SOURCE_PATH = Path(__file__).with_suffix(".m")
NATIVE_SOURCE = NATIVE_SOURCE_PATH.read_text(encoding="utf-8")
NATIVE_BINARY = ROOT / ".generated" / "zombie_background_probe"
NATIVE_TIMEOUT_SECONDS = 8.0
GAME_TITLE = "向僵尸开炮"


class ProbeError(RuntimeError):
    """后台输入 PoC 的参数、窗口定位或本机工具错误。"""


def select_game_window(windows: list[dict[str, Any]]) -> dict[str, Any]:
    """只接受唯一、明确未最小化、几何校准且能映射到 CoreGraphics ID 的游戏窗。"""
    candidates = [window for window in windows if GAME_TITLE in str(window.get("title", ""))]
    if len(candidates) != 1:
        raise ProbeError(
            f"需要唯一的「{GAME_TITLE}」窗口，实际匹配 {len(candidates)} 个；"
            "请用 inspect 查看 PID、窗口 ID 和 AX/CGWindow 映射。"
        )
    window = candidates[0]
    bounds = common.Bounds(
        str(window.get("name", "")),
        str(window.get("bundle", "")),
        int(window.get("x", 0)),
        int(window.get("y", 0)),
        int(window.get("width", 0)),
        int(window.get("height", 0)),
    )
    if (
        not common.looks_like_wechat(bounds)
        or not bool(window.get("minimized_known"))
        or bool(window.get("minimized"))
        or int(window.get("pid", 0)) <= 0
        or int(window.get("window_id", 0)) <= 0
        or int(window.get("cg_matches", 1)) != 1
    ):
        raise ProbeError("游戏窗不属于 WeChat/WeApp、最小化状态未知/已最小化或没有唯一 CGWindow 映射")
    try:
        common.validate_bounds(bounds, allow_mock=False)
    except common.ClickError as exc:
        raise ProbeError(f"游戏窗口几何不符合校准要求：{exc}") from exc
    return window


def _ensure_native_helper() -> Path:
    """首次运行时编译只读枚举和按 PID 投递助手，不执行窗口激活。"""
    if not NATIVE_BINARY.is_file() or NATIVE_BINARY.stat().st_mtime < NATIVE_SOURCE_PATH.stat().st_mtime:
        NATIVE_BINARY.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        try:
            result = subprocess.run(
                [
                    "clang",
                    "-fobjc-arc",
                    "-Wall",
                    "-Wextra",
                    str(NATIVE_SOURCE_PATH),
                    "-framework",
                    "AppKit",
                    "-framework",
                    "ApplicationServices",
                    "-o",
                    str(NATIVE_BINARY),
                ],
                text=True,
                capture_output=True,
                check=False,
                timeout=30,
            )
        except subprocess.TimeoutExpired as exc:
            raise ProbeError("编译后台输入探针超过 30 秒") from exc
        if result.returncode:
            raise ProbeError(result.stderr.strip() or "编译后台输入探针失败")
    return NATIVE_BINARY


def _run_native(*arguments: object) -> dict[str, Any]:
    """调用本机探针并解析结构化窗口或点击证据。"""
    binary = _ensure_native_helper()
    try:
        result = subprocess.run(
            [str(binary), *(str(value) for value in arguments)],
            text=True,
            capture_output=True,
            check=False,
            timeout=NATIVE_TIMEOUT_SECONDS,
        )
    except subprocess.TimeoutExpired as exc:
        raise ProbeError("本机探针超过 8 秒；若命令是 click，请将结果视为未知，不能自动重试") from exc
    try:
        payload = json.loads(result.stdout)
    except json.JSONDecodeError as exc:
        raise ProbeError(result.stderr.strip() or result.stdout.strip() or "探针未返回有效 JSON") from exc
    is_nsevent_self_test_failure = (
        arguments == ("self-test-nsevent",)
        and result.returncode == 1
        and payload.get("mode") == "self-test-nsevent"
        and payload.get("passed") is False
        and payload.get("posted") is False
    )
    is_windowlocal_self_test_failure = (
        arguments == ("self-test-windowlocal",)
        and result.returncode == 1
        and payload.get("mode") == "self-test-windowlocal"
        and payload.get("passed") is False
        and payload.get("posted") is False
    )
    is_synthetic_activation_abort = (
        bool(arguments)
        and arguments[0] == "click-activated-nsevent"
        and result.returncode == 1
        and payload.get("mode") == "click-activated-nsevent"
        and payload.get("click_post_called") is False
        and bool(payload.get("error"))
    )
    is_windowlocal_click_abort = (
        bool(arguments)
        and arguments[0] == "click-windowlocal"
        and result.returncode == 1
        and payload.get("mode") == "click-windowlocal"
        and payload.get("click_post_called") is False
        and bool(payload.get("error"))
    )
    if result.returncode and not (
        is_nsevent_self_test_failure or is_windowlocal_self_test_failure
        or is_synthetic_activation_abort or is_windowlocal_click_abort
    ):
        raise ProbeError(str(payload.get("error") or result.stderr.strip() or "探针拒绝操作"))
    return payload


def _inspect() -> dict[str, Any]:
    """枚举 WeChat/WeApp 的 AX 游戏窗及对应的 CGWindow ID。"""
    return _run_native("inspect")


def _patrol_target() -> tuple[dict[str, Any], common.Bounds, tuple[int, int]]:
    """读取唯一游戏窗并计算首页巡逻入口点，不执行任何输入。"""
    snapshot = _inspect()
    window = select_game_window(snapshot.get("windows", []))
    bounds = common.Bounds(
        str(window["name"]),
        str(window["bundle"]),
        int(window["x"]),
        int(window["y"]),
        int(window["width"]),
        int(window["height"]),
    )
    action = common.scale_point(ACTIONS["patrol_truck"], bounds)
    return window, bounds, action


def _patrol_arguments(window: dict[str, Any], bounds: common.Bounds, point: tuple[int, int]) -> tuple[int, ...]:
    """把当前运行中复核过的窗口身份和点击点转换为 native CLI 参数。"""
    return (
        int(window["pid"]),
        int(window["window_id"]),
        point[0],
        point[1],
        bounds.x,
        bounds.y,
        bounds.width,
        bounds.height,
    )


def _click_patrol_truck() -> dict[str, Any]:
    """单次按 PID 点击首页巡逻入口，不移动光标、不切换前台且不重试。"""
    window, bounds, point = _patrol_target()
    return _run_native("click", *_patrol_arguments(window, bounds, point))


def _check_nsevent_window() -> dict[str, Any]:
    """只构造 AppKit 鼠标事件并读回 windowNumber，不投递事件。"""
    window, bounds, point = _patrol_target()
    return _run_native("check-nsevent", *_patrol_arguments(window, bounds, point))


def _click_patrol_truck_nsevent() -> dict[str, Any]:
    """单次投递带 AppKit windowNumber 的巡逻入口事件，不重试或回退。"""
    window, bounds, point = _patrol_target()
    return _run_native(
        "click-nsevent",
        *_patrol_arguments(window, bounds, point),
    )


def _click_patrol_truck_synthetic_activation() -> dict[str, Any]:
    """单次发送合成应用激活通知后再按 PID 点击，不调用真实激活或全局输入。"""
    window, bounds, point = _patrol_target()
    return _run_native(
        "click-activated-nsevent",
        *_patrol_arguments(window, bounds, point),
    )


def _self_test_nsevent() -> dict[str, Any]:
    """用虚构窗口号和固定坐标离线验证 AppKit 到 CGEvent 的字段转换。"""
    return _run_native("self-test-nsevent")


def _click_patrol_truck_windowlocal() -> dict[str, Any]:
    """单次投递窗口局部坐标候选，解析 SPI 失败时拒绝且不回退。"""
    window, bounds, point = _patrol_target()
    return _run_native("click-windowlocal", *_patrol_arguments(window, bounds, point))


def _self_test_windowlocal() -> dict[str, Any]:
    """离线检查窗口局部 SPI 与事件字段，不查询窗口或投递输入。"""
    return _run_native("self-test-windowlocal")


def main(argv: list[str] | None = None) -> int:
    """CLI 入口：区分纯离线构造检查、只读窗口检查和单次点击。"""
    import argparse

    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("inspect", help="只读列出游戏 PID、AX/CGWindow 映射、前台应用和光标")
    commands.add_parser("click-patrol", help="单次后台点击首页巡逻入口并采样前台/光标")
    commands.add_parser("check-nsevent", help="只构造 AppKit 事件并检查 windowNumber 往返，不点击")
    commands.add_parser("click-patrol-nsevent", help="单次投递带 AppKit windowNumber 的巡逻点击")
    commands.add_parser("click-patrol-synthetic-activation", help="显式先发合成激活通知，再按 PID 单次点击并采样")
    commands.add_parser("click-patrol-windowlocal", help="单次投递带窗口局部坐标的显式候选并采样，不回退")
    commands.add_parser("self-test-nsevent", help="离线构造 AppKit 事件并检查转换字段，不枚举窗口或投递")
    commands.add_parser("self-test-windowlocal", help="离线检查窗口局部 SPI 和事件字段，不枚举窗口或投递")
    args = parser.parse_args(argv)
    try:
        payload = {
            "inspect": _inspect,
            "click-patrol": _click_patrol_truck,
            "check-nsevent": _check_nsevent_window,
            "click-patrol-nsevent": _click_patrol_truck_nsevent,
            "click-patrol-synthetic-activation": _click_patrol_truck_synthetic_activation,
            "click-patrol-windowlocal": _click_patrol_truck_windowlocal,
            "self-test-nsevent": _self_test_nsevent,
            "self-test-windowlocal": _self_test_windowlocal,
        }[args.command]()
    except (ProbeError, common.ClickError, OSError) as exc:
        print(json.dumps({"error": str(exc)}, ensure_ascii=False), file=sys.stderr)
        return 2
    print(json.dumps(payload, ensure_ascii=False, indent=2))
    if args.command == "self-test-nsevent" and not payload.get("passed"):
        return 1
    if args.command == "self-test-windowlocal" and not payload.get("passed"):
        return 1
    if args.command in ("click-patrol-synthetic-activation", "click-patrol-windowlocal") and not payload.get("click_post_called"):
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
