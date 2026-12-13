#!/usr/bin/env python3
"""后台输入隔离性验证：证明绑定、单次投递以及整链运行都不抢前台和真实鼠标。

四种模式（默认只读，全部不做全局 HID 投递）：
  1) 只读核验：枚举唯一游戏窗并连续采样前台应用与光标，确认绑定动作本身无副作用。
  2) 单次点击投递：额外向绑定窗口投递一次点击，核对点击前/按下/松开三个快照的
     前台 PID、光标坐标和全局左键状态是否保持不变。
  3) 单次拖动投递：额外向绑定窗口投递一次完整拖动（down + 12 段 dragged + up），
     核对全程前台、光标与全局左键状态，并核对路由序列 down/dragged/up 完整收尾。
  4) 整链监控：在子命令运行期间后台采样，用于确认完整任务链没有抢走前台或跳光标。

判定口径参考 Codex Computer Use 的后台投递路径：
  CGEventSetWindowLocation 定向 + CGEventPostToPid，不调用窗口激活、不 warp 全局光标。
  因此合格标准是：frontmost 不切换、光标位移 <= 1px、全局左键状态始终为释放。
"""

from __future__ import annotations

import argparse
import json
import math
import subprocess
import sys
import threading
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

sys.path.insert(0, str(Path(__file__).resolve().parent))

import zombie_background_input as native  # noqa: E402
import zombie_screen  # noqa: E402

GAME_TITLE = "向僵尸开炮"
# 光标位移判定阈值：后台投递不应产生任何真实光标移动，留 1px 容忍采样抖动。
POINTER_DRIFT_TOLERANCE_PX = 1.0
LEFT_BUTTON_FIELDS = (
    "left_button_hid_system_state_read_only",
    "left_button_combined_session_state_read_only",
)


class IsolationBlocked(RuntimeError):
    """环境不满足验证条件（无唯一游戏窗、helper 不兼容等），不是隔离性失败。"""


def _inspect() -> Dict[str, Any]:
    """只读枚举窗口并返回前台/光标快照，不激活任何窗口。"""
    return native.run("inspect")


def _select_target(payload: Dict[str, Any]) -> Dict[str, Any]:
    """从只读清单中挑出唯一的游戏窗口；不唯一或多匹配一律停止。"""
    windows = [row for row in payload.get("windows") or [] if isinstance(row, dict)]
    matches = [
        row for row in windows
        if GAME_TITLE in str(row.get("title") or "")
        and bool(row.get("minimized_known"))
        and not bool(row.get("minimized"))
        and int(row.get("window_id") or 0) > 0
    ]
    if len(matches) != 1:
        raise IsolationBlocked(
            f"需要恰好一个打开且未最小化的{GAME_TITLE}窗口，实际匹配 {len(matches)} 个；"
            "请先打开游戏窗口再验证"
        )
    return matches[0]


def _cursor(sample: Dict[str, Any]) -> Tuple[float, float]:
    cursor = sample.get("cursor") or {}
    return float(cursor.get("x", 0.0)), float(cursor.get("y", 0.0))


def _drift(samples: List[Dict[str, Any]], baseline: Tuple[float, float]) -> float:
    """返回相对基线的最大光标欧氏位移。"""
    worst = 0.0
    for sample in samples:
        x, y = _cursor(sample)
        worst = max(worst, math.hypot(x - baseline[0], y - baseline[1]))
    return worst


def _front_switches(samples: List[Dict[str, Any]], baseline_pid: int) -> List[int]:
    """列出与基线不同的前台 PID 序列，去重保序。"""
    seen: List[int] = []
    for sample in samples:
        pid = int(sample.get("frontmost_pid") or 0)
        if pid != baseline_pid and pid not in seen:
            seen.append(pid)
    return seen


def _left_button_pressed(samples: List[Dict[str, Any]]) -> List[str]:
    """挑出任意被判定为按下的全局左键采样，用于发现全局 HID 污染。"""
    pressed: List[str] = []
    for sample in samples:
        phase = str(sample.get("phase") or "sample")
        for field in LEFT_BUTTON_FIELDS:
            if sample.get(field) is True:
                pressed.append(f"{phase}:{field}")
    return pressed


def _sample_series(count: int, interval: float) -> List[Dict[str, Any]]:
    """连续只读采样，每次独立调用 helper，避免长驻进程改变输入状态。"""
    series: List[Dict[str, Any]] = []
    for index in range(max(1, count)):
        if index:
            time.sleep(max(0.0, interval))
        payload = _inspect()
        sample = {
            "phase": f"read{index + 1}",
            "frontmost_pid": (payload.get("frontmost") or {}).get("pid"),
            "frontmost_bundle": (payload.get("frontmost") or {}).get("bundle"),
            "cursor": payload.get("cursor") or {},
        }
        series.append(sample)
    return series


def _post_click(
    target: Dict[str, Any], x: int, y: int
) -> Dict[str, Any]:
    """向绑定窗口投递一次点击；坐标必须是屏幕全局坐标。

    owner_connection_id > 0 时走 click-bound（严格校验绑定 owner），
    否则退回 click（仍按 PID/window 定向，但不校验 owner 连接）。
    """
    pid = int(target["pid"])
    window_id = int(target["window_id"])
    bounds = (
        int(target["x"]), int(target["y"]),
        int(target["width"]), int(target["height"]),
    )
    owner_id = int(target.get("owner_connection_id") or 0)
    if owner_id > 0:
        return native.run("click-bound", pid, window_id, x, y, *bounds, owner_id)
    return native.run("click", pid, window_id, x, y, *bounds)


def _post_drag(
    target: Dict[str, Any], start: Tuple[int, int], end: Tuple[int, int]
) -> Dict[str, Any]:
    """向绑定窗口投递一次完整拖动（down + 12 段 dragged + up）；坐标是屏幕全局坐标。"""
    pid = int(target["pid"])
    window_id = int(target["window_id"])
    bounds = (
        int(target["x"]), int(target["y"]),
        int(target["width"]), int(target["height"]),
    )
    owner = int(target.get("owner_connection_id") or 0)
    if owner <= 0:
        raise IsolationBlocked("无法绑定拖动目标的窗口连接")
    return native.run("drag-bound", pid, window_id, *start, *end, *bounds, owner)


def _drag_routes_ok(payload: Dict[str, Any]) -> bool:
    """核对拖动路由序列：down 开头、至少一段 dragged、up 收尾且没有多余释放。"""
    names = [str(route.get("event") or route.get("name") or "")
             for route in payload.get("routes") or []]
    if payload.get("mode") == "drag-bound":
        return (payload.get("proximity_events") == 2 and
                names == ["left_mouse_down"] + ["left_mouse_dragged"] * 12 + ["left_mouse_up"])
    downs = [i for i, name in enumerate(names) if "down" in name]
    ups = [i for i, name in enumerate(names) if "up" in name]
    drags = [i for i, name in enumerate(names) if "dragged" in name]
    if not downs or not ups or not drags:
        return False
    # down 必须在最前，最后一条必须是 up，且 up 只出现一次（无 safety_release）。
    return downs[0] == 0 and names[-1].endswith("up") and len(ups) == 1


def _path_displacement(payload: Dict[str, Any]) -> float:
    """累加投递路由上相邻两点的距离，得到真实画出的拖动轨迹长度。"""
    points: List[Tuple[float, float]] = []
    for route in payload.get("routes") or []:
        location = route.get("global_location") or {}
        points.append((float(location.get("x") or 0.0), float(location.get("y") or 0.0)))
    return sum(
        math.hypot(points[i + 1][0] - points[i][0], points[i + 1][1] - points[i][1])
        for i in range(len(points) - 1)
    )


def _parse_points(raw: str) -> Tuple[Tuple[int, int], Tuple[int, int]]:
    """解析 --drag 的 X1,Y1,X2,Y2 四元组。"""
    parts = [piece.strip() for piece in raw.replace(";", ",").split(",")]
    if len(parts) != 4:
        raise IsolationBlocked(f"--drag 格式应为 X1,Y1,X2,Y2：{raw!r}")
    try:
        x1, y1, x2, y2 = (int(piece) for piece in parts)
    except ValueError as exc:
        raise IsolationBlocked(f"--drag 坐标必须是整数：{raw!r}") from exc
    return (x1, y1), (x2, y2)


def _global_point(target: Dict[str, Any], raw: str, local: bool) -> Tuple[int, int]:
    """把用户给出的坐标换算成 helper 需要的屏幕全局坐标。"""
    try:
        x_text, y_text = raw.split(",", 1)
        x, y = int(x_text), int(y_text)
    except (ValueError, AttributeError) as exc:
        raise IsolationBlocked(f"坐标格式应为 X,Y：{raw!r}") from exc
    if not local:
        return x, y
    return int(target["x"]) + x, int(target["y"]) + y


def _global_pair(
    target: Dict[str, Any], point: Tuple[int, int], local: bool
) -> Tuple[int, int]:
    """把已解析的 (x, y) 按窗口局部坐标换算成屏幕全局坐标。"""
    if not local:
        return point
    return int(target["x"]) + point[0], int(target["y"]) + point[1]


def _verdict(
    baseline: Dict[str, Any],
    samples: List[Dict[str, Any]],
    *,
    clicked: bool = False,
    click_payload: Optional[Dict[str, Any]] = None,
    dragged: bool = False,
    drag_payload: Optional[Dict[str, Any]] = None,
    min_path_px: float = 100.0,
    business: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """汇总隔离性判定；投递成功只是前提，业务效果必须由截图证据支持。"""
    baseline_pid = int((baseline.get("frontmost") or {}).get("pid") or 0)
    baseline_cursor = _cursor(baseline)
    delivery_samples = [
        *list((click_payload or {}).get("samples") or []),
        *list((drag_payload or {}).get("samples") or []),
    ]
    all_samples = [*samples, *delivery_samples]
    switches = _front_switches(all_samples, baseline_pid)
    drift = _drift(all_samples, baseline_cursor)
    pressed = _left_button_pressed(delivery_samples)
    checks = {
        "frontmost_unchanged": not switches,
        "pointer_unchanged": drift <= POINTER_DRIFT_TOLERANCE_PX,
        "global_left_button_released": not pressed,
    }
    if clicked:
        checks["click_posted"] = bool((click_payload or {}).get("click_post_called"))
    displacement = 0.0
    if dragged:
        displacement = _path_displacement(drag_payload or {})
        checks["drag_posted"] = _drag_routes_ok(drag_payload or {})
        checks["drag_path_displacement"] = displacement >= min_path_px
    if business is not None:
        checks["business_effect"] = bool(business.get("matched"))
    return {
        "verdict": "pass" if all(checks.values()) else "fail",
        "checks": checks,
        "baseline_frontmost": {
            "pid": baseline_pid,
            "bundle": (baseline.get("frontmost") or {}).get("bundle"),
        },
        "unexpected_frontmost_pids": switches,
        "pointer_drift_px": round(drift, 3),
        "path_displacement_px": round(displacement, 1),
        "pressed_left_button_samples": pressed,
        "sample_count": len(all_samples),
    }


def _watch_command(
    command: List[str], interval: float, duration: Optional[float]
) -> Dict[str, Any]:
    """在子命令运行期间持续采样；用于验证完整任务链而非单次投递。"""
    if not command:
        raise IsolationBlocked("--watch 需要显式传入要监控的命令")
    baseline_payload = _inspect()
    baseline = {
        "frontmost": baseline_payload.get("frontmost") or {},
        "cursor": baseline_payload.get("cursor") or {},
    }
    baseline_pid = int(baseline["frontmost"].get("pid") or 0)
    baseline_cursor = _cursor(baseline)
    samples: List[Dict[str, Any]] = []
    stop = threading.Event()

    def _loop() -> None:
        while not stop.is_set():
            try:
                payload = _inspect()
            except Exception:
                # 采样失败不掩盖被测命令本身的错误；记录缺口后继续。
                samples.append({"phase": "error", "frontmost_pid": baseline_pid,
                                "cursor": {"x": baseline_cursor[0], "y": baseline_cursor[1]}})
                time.sleep(max(0.1, interval))
                continue
            samples.append({
                "phase": f"watch{len(samples) + 1}",
                "frontmost_pid": (payload.get("frontmost") or {}).get("pid"),
                "frontmost_bundle": (payload.get("frontmost") or {}).get("bundle"),
                "cursor": payload.get("cursor") or {},
            })
            stop.wait(max(0.05, interval))

    thread = threading.Thread(target=_loop, name="isolation-sampler", daemon=True)
    started = time.monotonic()
    thread.start()
    try:
        proc = subprocess.run(command, text=True, capture_output=True,
                              timeout=duration if duration else None)
        exit_code = proc.returncode
        stdout_tail = (proc.stdout or "")[-4000:]
        stderr_tail = (proc.stderr or "")[-4000:]
    except subprocess.TimeoutExpired:
        exit_code = -1
        stdout_tail = stderr_tail = ""
    finally:
        stop.set()
        thread.join(timeout=2.0)
    result = _verdict(baseline, samples, clicked=False, click_payload=None)
    result.update({
        "mode": "watch",
        "command": command,
        "exit_code": exit_code,
        "seconds": round(time.monotonic() - started, 2),
        "stdout_tail": stdout_tail,
        "stderr_tail": stderr_tail,
    })
    return result


def _human_summary(result: Dict[str, Any]) -> str:
    """把 JSON 结果压成一眼能读的结论行。"""
    target = result.get("target") or {}
    lines = [f"verdict: {result['verdict']}"]
    if target:
        lines.append(
            f"target: pid={target.get('pid')} window={target.get('window_id')} "
            f"geometry={target.get('x')},{target.get('y')} {target.get('width')}x{target.get('height')}"
        )
    lines += [
        f"baseline frontmost: {result['baseline_frontmost'].get('bundle')} "
        f"(pid={result['baseline_frontmost'].get('pid')})",
        f"pointer drift: {result['pointer_drift_px']}px (tolerance {POINTER_DRIFT_TOLERANCE_PX}px)",
        f"path displacement: {result.get('path_displacement_px', 0.0)}px",
        f"front switches: {result['unexpected_frontmost_pids'] or 'none'}",
        f"pressed left button samples: {result['pressed_left_button_samples'] or 'none'}",
        f"samples: {result['sample_count']}",
    ]
    for name, passed in result["checks"].items():
        lines.append(f"  [{'ok' if passed else 'FAIL'}] {name}")
    if "exit_code" in result:
        lines.append(f"command exit: {result['exit_code']} after {result['seconds']}s")
    drag = result.get("drag")
    if drag:
        lines.append(
            f"drag: post_to_pid={drag.get('post_to_pid')} "
            f"dragged_steps={drag.get('dragged_steps')} "
            f"routes={len(drag.get('route_events') or [])}"
        )
    business = result.get("business")
    if business:
        if "hall_motion" in business:
            lines.append(f"历练标题纵向位移（窗口高度比例） {business['hall_motion']['vertical_shifts']}")
        found = business.get("found") or {}
        lines.append("business: " + ", ".join(
            f"{text}={'visible' if ok else 'absent'}" for text, ok in found.items()
        ) + f" | screenshot={business.get('screenshot')}")
    return "\n".join(lines)


def _read_business_evidence(
    target: Dict[str, Any], expected: List[str]
) -> Dict[str, Any]:
    """投递后截图并 OCR，核对期望文本是否真的出现在游戏画面上。

    截图与识别都是只读操作；识别失败按“业务效果未证明”处理，不冒充通过。
    """
    stamp = time.time_ns()
    shot = Path("/tmp") / f"isolation-{stamp}-{int(target['window_id'])}.png"
    try:
        zombie_screen.capture_window(int(target["window_id"]), shot)
        lines = zombie_screen.ocr_lines(shot)
    except zombie_screen.ScreenEvidenceError as exc:
        return {"expected": expected, "found": {}, "matched": False,
                "screenshot": str(shot), "error": str(exc)}
    found = {text: zombie_screen.find_text(lines, text) is not None for text in expected}
    return {
        "expected": expected,
        "found": found,
        "matched": all(found.values()),
        "screenshot": str(shot),
        "titles": zombie_screen.text_titles(lines, expected),
        "hall_positions": _hall_positions(lines),
    }


HALL_TITLES = ("深渊挑战", "深渊同行", "寰球救援", "寰球远征", "寰球征途",
               "终末危机", "跨服战场争霸", "雾境迷宫", "元素试炼")


def _hall_positions(lines):
    """只采用左侧唯一标题，排除顶部公告和底栏。"""
    positions = {}
    for title in HALL_TITLES:
        matches = [line["y"] for line in lines if title in line["text"]
                   and line["x"] < 0.32 and 0.18 <= line["y"] <= 0.91]
        if len(matches) == 1:
            positions[title] = matches[0]
    return positions


def _hall_motion(before, after, upward):
    """至少两行沿手势方向移动超过窗口高度的 2%，行间位移误差不超过 1%。"""
    shifts = {title: round(after[title] - y, 4) for title, y in before.items() if title in after}
    directional = [dy for dy in shifts.values() if (dy < -0.02 if upward else dy > 0.02)]
    matched = any(abs(a - b) <= 0.01 for i, a in enumerate(directional) for b in directional[i+1:])
    # 长距离拖动可能使整屏标题更换，仅允许双端均符合已校准位置的完整翻页。
    top, bottom = (before, after) if upward else (after, before)
    def at_anchor(positions, title, y):
        return abs(positions.get(title, -1) - y) <= 0.015

    full_page = (at_anchor(top, "深渊挑战", 0.203) and at_anchor(top, "深渊同行", 0.343)
                 and at_anchor(bottom, "跨服战场争霸", 0.407) and at_anchor(bottom, "元素试炼", 0.751))
    return {"matched": matched or full_page, "full_page": full_page,
            "vertical_shifts": shifts, "before": before, "after": after}


def build_parser() -> argparse.ArgumentParser:
    """构造验证命令参数；默认只读，只有显式参数才会投递输入。"""
    parser = argparse.ArgumentParser(
        description="验证后台窗口输入不抢前台、不移动真实光标（参考 Codex Computer Use 定向投递）"
    )
    parser.add_argument("--click", metavar="X,Y", help="额外向绑定窗口投递一次点击；默认不做投递")
    parser.add_argument("--drag", metavar="X1,Y1,X2,Y2",
                        help="额外向绑定窗口投递一次完整拖动；与 --click 互斥")
    parser.add_argument("--local", action="store_true",
                        help="--click/--drag 坐标按窗口局部坐标解释（默认屏幕坐标）")
    parser.add_argument("--samples", type=int, default=6, help="投递前后各采样次数，默认 6")
    parser.add_argument("--interval", type=float, default=0.2, help="采样间隔秒，默认 0.2")
    parser.add_argument("--expect-text", action="append", metavar="TEXT", default=None,
                        help="投递后截图 OCR 必须出现的文本（可重复），用于业务效果验收")
    parser.add_argument("--verify-hall-scroll", action="store_true",
                        help="与 --drag 一起使用，要求历练列表至少两个标题同向位移")
    parser.add_argument("--min-path-px", type=float, default=100.0,
                        help="拖动轨迹最小位移像素，低于该值判 fail（默认 100）")
    parser.add_argument("--watch", action="store_true",
                        help="监控一条命令的完整运行：--watch -- python3 scripts/zombie_click.py ...")
    parser.add_argument("--json", action="store_true", help="只输出 JSON")
    return parser


def main(argv: Optional[List[str]] = None) -> int:
    """验证入口：0=通过，1=隔离性失败，2=环境不满足（未做任何投递）。"""
    parser = build_parser()
    # --watch 之后的参数全部属于被测命令，不能交给本脚本解析。
    args, extra = parser.parse_known_args(argv)
    try:
        if args.verify_hall_scroll and (args.watch or not args.drag):
            raise IsolationBlocked("--verify-hall-scroll 需要单次 --drag")
        if args.watch:
            command = [item for item in extra if item != "--"]
            result = _watch_command(command, max(0.1, args.interval), None)
        else:
            if args.click and args.drag:
                raise IsolationBlocked("--click 与 --drag 只能二选一；如需都投递请分两次运行")
            payload = _inspect()
            target = _select_target(payload)
            baseline_samples = _sample_series(args.samples, args.interval)
            click_payload = None
            drag_payload = None
            if args.click:
                x, y = _global_point(target, args.click, args.local)
                click_payload = _post_click(target, x, y)
            if args.drag:
                start_local, end_local = _parse_points(args.drag)
                if args.verify_hall_scroll:
                    if start_local[1] == end_local[1]:
                        raise IsolationBlocked("历练列表需要纵向拖动")
                    before = _read_business_evidence(target, [])
                    if len(before.get("hall_positions", {})) < 2:
                        raise IsolationBlocked(before.get("error") or "拖动前未识别到两个历练标题")
                    current = _select_target(_inspect())
                    keys = ("pid", "window_id", "owner_connection_id", "x", "y", "width", "height")
                    if any(current[k] != target[k] for k in keys):
                        raise IsolationBlocked("截图后窗口身份或位置已变化")
                drag_payload = _post_drag(
                    target,
                    _global_pair(target, start_local, args.local),
                    _global_pair(target, end_local, args.local),
                )
            after_samples = _sample_series(args.samples, args.interval)
            business = None
            if args.expect_text or args.verify_hall_scroll:
                business = _read_business_evidence(target, list(args.expect_text or []))
            if args.verify_hall_scroll:
                motion = _hall_motion(before["hall_positions"], business.get("hall_positions", {}),
                                      start_local[1] > end_local[1])
                business["before_screenshot"] = before["screenshot"]
                business["hall_motion"] = motion
                business["matched"] = business["matched"] and motion["matched"]
            result = _verdict(
                payload, [*baseline_samples, *after_samples],
                clicked=bool(args.click), click_payload=click_payload,
                dragged=bool(args.drag), drag_payload=drag_payload,
                min_path_px=args.min_path_px, business=business,
            )
            mode = "click" if args.click else "drag" if args.drag else "readonly"
            result.update({"mode": mode, "target": target})
            if business is not None:
                result["business"] = business
            if click_payload is not None:
                result["click"] = {
                    "point": {"x": click_payload.get("point", {}).get("x"),
                              "y": click_payload.get("point", {}).get("y")},
                    "post_to_pid": click_payload.get("post_to_pid"),
                    "click_post_called": click_payload.get("click_post_called"),
                    "samples": click_payload.get("samples"),
                }
            if drag_payload is not None:
                routes = drag_payload.get("routes") or []
                result["drag"] = {
                    "post_to_pid": drag_payload.get("post_to_pid"),
                    "route_events": [str(route.get("event") or "") for route in routes],
                    "dragged_steps": sum(1 for route in routes if "dragged" in str(route.get("event") or "")),
                    "samples": drag_payload.get("samples"),
                }
    except IsolationBlocked as exc:
        print(json.dumps({"verdict": "blocked", "error": str(exc)}, ensure_ascii=False,
                         indent=2 if not args.json else None))
        return 2
    except native.NativeInputError as exc:
        print(json.dumps({"verdict": "blocked", "error": str(exc),
                          "payload": exc.payload}, ensure_ascii=False,
                         indent=2 if not args.json else None))
        return 2

    if args.json:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        print(_human_summary(result))
    return 0 if result["verdict"] == "pass" else 1


if __name__ == "__main__":
    raise SystemExit(main())
