"""Shared safety boundary and input primitives for the click helper."""

from __future__ import annotations

import argparse
import builtins
import json
import math
import os
import random
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass, replace
from datetime import datetime
from pathlib import Path
from typing import Callable, Dict, Iterable, Tuple

from .zombie_actions import (
    ACTIONS,
    BOTTOM_TAB_ACTION_NAMES,
    REWARD_ACTION_NAMES,
    Action,
)
from . import zombie_background_input as background_input


BASE_WIDTH = 508
BASE_HEIGHT = 949
MIN_WIDTH = 420
MIN_HEIGHT = 760
ASPECT_MIN = 0.43
ASPECT_MAX = 0.68
# Keep a short randomized pause between helper clicks.
POST_CLICK_WAIT_MIN = 0.8
POST_CLICK_WAIT_MAX = 1.0
TAB_POST_CLICK_EXTRA_SECONDS = 0.5
MIN_WAIT_SECONDS = 0.5
REWARD_POST_ACTION_MIN_SECONDS = 0.5
REWARD_DISMISS_INTERVAL_SECONDS = 0.5
DISMISS_POST_ACTION_MIN_SECONDS = 0.2
CLICK_HOLD_SECONDS = 0.08
CLICK_HOLD_MILLISECONDS = 80
WINDOW_FOCUS_TIMEOUT_SECONDS = 8.0
POST_AD_READY_TIMEOUT_SECONDS = 8.0
POST_AD_READY_POLL_SECONDS = 0.4
SESSION_AUDIT_EVERY_OPERATIONS = 3
SESSION_AUDIT_MAX_AGE_SECONDS = 2.0
CLICK_BACKENDS = ("background", "auto", "cgclick", "quartz", "cliclick", "system-events")
NON_OPERATING_COMMANDS = frozenset({"list", "state", "self-test", "dry-run"})
WECHAT_NAMES = {"微信", "WeChat", "Weixin", "WeApp", "小程序"}
WECHAT_BUNDLE_HINTS = ("com.tencent.xin", "com.tencent.wechat", "com.tencent.flue")
SKILL_ROOT = Path(__file__).resolve().parents[1]
_cancel_check: Callable[[], None] | None = None
_cancel_wait: Callable[[float], None] | None = None


def print(*values, sep: str = " ", end: str = "\n", file=None, flush: bool = False) -> None:
    """Print console output with a local HH:MM:SS prefix on every non-empty line."""
    target = sys.stdout if file is None else file
    message = sep.join(str(value) for value in values)
    lines = message.splitlines() or [""]
    timestamped = "\n".join(
        f"{datetime.now():%H:%M:%S} {line}" if line else ""
        for line in lines
    )
    builtins.print(timestamped, end=end, file=target, flush=flush)


def configure_cancellation(
    check: Callable[[], None] | None = None,
    wait: Callable[[float], None] | None = None,
) -> tuple[Callable[[], None] | None, Callable[[float], None] | None]:
    """为桌面 sidecar 设置可选的协作取消钩子，普通 CLI 默认保持原行为。"""
    global _cancel_check, _cancel_wait
    previous = (_cancel_check, _cancel_wait)
    _cancel_check, _cancel_wait = check, wait
    return previous


def _wait(seconds: float) -> None:
    if _cancel_check is not None:
        _cancel_check()
    if _cancel_wait is None:
        time.sleep(seconds)
    else:
        _cancel_wait(seconds)
    if _cancel_check is not None:
        _cancel_check()


@dataclass(frozen=True)
class Bounds:
    app_name: str
    bundle_id: str
    x: int
    y: int
    width: int
    height: int

    @property
    def aspect(self) -> float:
        return self.width / self.height


@dataclass(frozen=True)
class GameWindowTarget:
    """一次只读枚举识别出的 WeChat 游戏窗身份与几何证据。"""

    pid: int
    bundle_id: str
    title: str
    window_id: int
    bounds: Bounds
    minimized: bool
    onscreen: bool
    cg_matches: int
    ax_sources: tuple[str, ...]
    owner_connection_id: int = 0

    @property
    def identity(self) -> tuple[int, str, str, int]:
        return self.pid, self.bundle_id, self.title, self.window_id


class ClickError(RuntimeError):
    pass


class WindowStateError(ClickError):
    pass


class ClickDeliveryError(ClickError):
    pass


class ClickOutcomeUnknown(ClickDeliveryError):
    """输入 helper 结果不确定；禁止任务阶段自动恢复并再投任何输入。"""


class AdReturnError(WindowStateError):
    pass


class PhaseRecoveryError(WindowStateError):
    pass


@dataclass
class InputSession:
    """Per-command window proof that permits a short run of safe inputs."""

    id: str
    bounds: Bounds | None = None
    target: GameWindowTarget | None = None
    operations_since_audit: int = 0
    last_audit_at: float = 0.0


_input_session: InputSession | None = None


def start_input_session() -> None:
    """Enable short-lived verification reuse for one CLI command."""
    global _input_session
    _input_session = InputSession(id=str(os.getpid()))
    print(f"input-session: start id={_input_session.id}", flush=True)


def format_bounds(bounds: Bounds | None) -> str:
    if bounds is None:
        return "none"
    return (
        f"({bounds.app_name},{bounds.bundle_id},{bounds.x},{bounds.y},"
        f"{bounds.width},{bounds.height})"
    )


def bind_input_session(bounds: Bounds, target: GameWindowTarget | None = None) -> None:
    """记录旧式几何绑定；真实输入的身份绑定由 prepare_input_target 完成。"""
    if _input_session is None:
        return
    if _input_session.bounds is not None and _input_session.bounds != bounds:
        raise WindowStateError("当前输入会话已绑定其他窗口几何；必须结束会话后重新定位")
    if target is not None:
        if target.bounds != bounds:
            raise WindowStateError("会话几何与后台目标不一致")
        bind_input_session_target(target)
        return
    _input_session.bounds = bounds
    _input_session.operations_since_audit = 0
    _input_session.last_audit_at = time.monotonic()
    print(
        f"input-session: bind id={_input_session.id} bounds={format_bounds(bounds)}",
        flush=True,
    )


def bind_input_session_target(target: GameWindowTarget) -> None:
    """绑定唯一游戏窗身份；已有目标不能由同名或同几何的新窗替换。"""
    if _input_session is None:
        return
    current = _input_session.target
    if current is not None and current.identity != target.identity:
        raise WindowStateError(
            f"输入会话目标身份已变化：原 PID/window={current.pid}/{current.window_id}，"
            f"当前为 {target.pid}/{target.window_id}；拒绝重新绑定"
        )
    if _input_session.bounds is not None and _input_session.bounds != target.bounds:
        raise WindowStateError("输入会话窗口几何已变化；仅明确 fit 可更新同一窗口几何")
    _input_session.target = target
    _input_session.bounds = target.bounds
    _input_session.operations_since_audit = 0
    _input_session.last_audit_at = time.monotonic()
    print(
        f"input-session: bind-target id={_input_session.id} pid={target.pid} "
        f"window={target.window_id} bounds={format_bounds(target.bounds)}",
        flush=True,
    )


def end_input_session() -> None:
    """Discard command-local window proof so it cannot leak to a later run."""
    global _input_session
    if _input_session is not None:
        print(f"input-session: end id={_input_session.id}", flush=True)
    _input_session = None


@dataclass
class PhaseProgress:
    name: str
    state: str = "not_entered"


@dataclass(frozen=True)
class PhaseResult:
    name: str
    status: str
    error: str | None = None


def set_phase_state(args: argparse.Namespace, state: str) -> None:
    progress = getattr(args, "phase_progress", None)
    if progress is not None:
        progress.state = state


def game_window_snapshot() -> Dict[str, object]:
    """读取后台游戏目标并输出只读诊断；该函数不依赖前台或 Apple Events。"""
    try:
        payload = background_input.run("inspect")
        rows = payload.get("windows")
        if not isinstance(rows, list):
            raise WindowStateError("native inspect 没有返回窗口列表")
        target = select_game_window(rows)
    except (background_input.NativeInputError, WindowStateError) as exc:
        return {
            "app": "", "bundle": "", "title": "", "x": 0, "y": 0,
            "width": 0, "height": 0, "target_error": str(exc),
        }
    return {
        "app": target.bounds.app_name, "bundle": target.bundle_id, "title": target.title,
        "x": target.bounds.x, "y": target.bounds.y,
        "width": target.bounds.width, "height": target.bounds.height,
        "pid": target.pid, "window_id": target.window_id,
        "minimized": target.minimized, "onscreen": target.onscreen,
        "ax_sources": list(target.ax_sources),
    }


def front_window_snapshot() -> Dict[str, object]:
    """兼容旧函数名，返回后台游戏窗诊断而非当前前台窗口。"""
    return game_window_snapshot()


def classify_snapshot(snapshot: Dict[str, object]) -> str:
    if snapshot.get("target_error"):
        return "not_ready"
    bounds = Bounds(
        str(snapshot["app"]),
        str(snapshot["bundle"]),
        int(snapshot["x"]),
        int(snapshot["y"]),
        int(snapshot["width"]),
        int(snapshot["height"]),
    )
    title = str(snapshot["title"])
    if not looks_like_wechat(bounds):
        return "wrong_app"
    if "向僵尸开炮" not in title:
        return "wechat_not_game"
    try:
        validate_bounds(bounds, allow_mock=False)
    except ClickError:
        return "bad_geometry"
    return "game_ready"


def parse_bounds(raw: str) -> Bounds:
    parts = raw.split("\t")
    if len(parts) != 6:
        raise ClickError(f"could not parse bounds: {raw!r}")
    name, bundle, x, y, width, height = parts
    return Bounds(name, bundle, int(float(x)), int(float(y)), int(float(width)), int(float(height)))



def _window_search_failure(
    operation: str,
    search_error: ClickError,
    *,
    snapshot: Dict[str, object] | None = None,
    snapshot_error: ClickError | None = None,
) -> ClickError:
    """补充窗口查找失败时的前台上下文、权限分类和底层错误。"""
    details = str(search_error).strip() or repr(search_error)
    if snapshot_error is not None:
        front_context = f"当前前台应用或窗口标题无法读取：{snapshot_error}"
        if str(snapshot_error) not in details:
            details = f"{details}; foreground snapshot failed: {snapshot_error}"
    elif snapshot is not None:
        front_context = (
            f"当前前台应用「{snapshot.get('app') or '未知'}」"
            f"窗口标题「{snapshot.get('title') or '空'}」"
        )
    else:
        try:
            snapshot = front_window_snapshot()
        except ClickError as context_error:
            front_context = f"当前前台应用或窗口标题无法读取：{context_error}"
            details = f"{details}; foreground snapshot failed: {context_error}"
        else:
            front_context = (
                f"当前前台应用「{snapshot.get('app') or '未知'}」"
                f"窗口标题「{snapshot.get('title') or '空'}」"
            )

    diagnostic = details.lower()
    permission_denied = any(
        marker in diagnostic
        for marker in (
            "not authorized to send apple events",
            "not permitted to send apple events",
            "not allowed assistive access",
            "assistive access is disabled",
            "not authorized to use accessibility",
            "accessibility api is disabled",
        )
    ) or any(code in diagnostic for code in ("-1743", "-1719", "-25211"))
    if permission_denied:
        guidance = (
            "检测到 macOS 自动化或辅助功能权限拒绝。请在“系统设置 > 隐私与安全性 > 自动化”中允许当前桌面 App 控制 System Events，"
            "并在“辅助功能”中授权当前桌面 App，然后重新尝试。"
        )
    else:
        guidance = "请在微信中打开「向僵尸开炮」，进入界面显示的起始页面，并保持游戏窗口可见后重试。"
    return ClickError(
        f"{operation}失败：未能确认「向僵尸开炮」游戏窗口；{front_context}。{guidance} 底层错误详情：{details}"
    )


def front_window_bounds() -> Bounds:
    """兼容旧调用名，但只返回严格识别出的游戏目标几何，不读取或改变前台。"""
    return prepare_input_target().bounds


def fit_game_window() -> Bounds:
    """保留旧入口名称，按唯一绑定目标执行 AX 校准且绝不激活窗口。"""
    return prepare_input_target(fit=True).bounds


def parse_mock_bounds(value: str) -> Bounds:
    parts = [p.strip() for p in value.split(",")]
    if len(parts) != 4:
        raise argparse.ArgumentTypeError("mock bounds must be x,y,width,height")
    try:
        x, y, width, height = [int(float(p)) for p in parts]
    except ValueError as exc:
        raise argparse.ArgumentTypeError("mock bounds values must be numbers") from exc
    return Bounds("MOCK", "mock", x, y, width, height)


def non_negative_float(value: str) -> float:
    try:
        parsed = float(value)
    except ValueError as exc:
        raise argparse.ArgumentTypeError("value must be a number") from exc
    if not math.isfinite(parsed) or parsed < 0:
        raise argparse.ArgumentTypeError("value must be a finite number >= 0")
    return parsed


def get_bounds(args: argparse.Namespace) -> Bounds:
    mock_bounds = getattr(args, "mock_bounds", None)
    if mock_bounds is not None:
        return mock_bounds
    return prepare_input_target().bounds


def prepare_command_bounds(args: argparse.Namespace) -> Bounds:
    """中文 CLI 入口：读取唯一后台目标，按 --fit 先 AX 校准再绑定身份。"""
    mock_bounds = getattr(args, "mock_bounds", None)
    bounds = mock_bounds if mock_bounds is not None else prepare_input_target(
        fit=bool(getattr(args, "fit", False))
    ).bounds
    if mock_bounds is not None:
        validate_bounds(bounds, allow_mock=True)
        return bounds
    validate_bounds(bounds, allow_mock=False)
    return bounds


def looks_like_wechat(bounds: Bounds) -> bool:
    if bounds.app_name in WECHAT_NAMES:
        return True
    return any(hint in bounds.bundle_id for hint in WECHAT_BUNDLE_HINTS)


def validate_bounds(bounds: Bounds, *, allow_mock: bool = False) -> None:
    if bounds.bundle_id == "mock" and allow_mock:
        return
    if not looks_like_wechat(bounds):
        raise WindowStateError(f"front app is {bounds.app_name!r} ({bounds.bundle_id}), not WeChat/WeApp")
    if bounds.width < MIN_WIDTH or bounds.height < MIN_HEIGHT:
        raise WindowStateError(f"window too small: {bounds.width}x{bounds.height}")
    if not (ASPECT_MIN <= bounds.aspect <= ASPECT_MAX):
        raise WindowStateError(
            f"window aspect {bounds.aspect:.3f} outside expected range "
            f"{ASPECT_MIN:.2f}-{ASPECT_MAX:.2f}"
        )


def select_game_window(
    windows: list[dict[str, object]], *, allow_unfit: bool = False
) -> GameWindowTarget:
    """只接受唯一、未最小化、校准几何正确且能对应单个 CG window ID 的目标。"""
    candidates = [row for row in windows if "向僵尸开炮" in str(row.get("title", ""))]
    if len(candidates) != 1:
        raise WindowStateError(
            f"需要唯一的「向僵尸开炮」后台窗口，实际匹配 {len(candidates)} 个；拒绝猜测目标"
        )
    row = candidates[0]
    name = str(row.get("name") or "WeChat")
    bundle = str(row.get("bundle", ""))
    bounds = Bounds(
        name, bundle,
        int(float(row.get("x", 0))), int(float(row.get("y", 0))),
        int(float(row.get("width", 0))), int(float(row.get("height", 0))),
    )
    pid = int(row.get("pid", 0))
    window_id = int(row.get("window_id", 0))
    minimized_known = bool(row.get("minimized_known", False))
    minimized_value = row.get("minimized")
    if (
        pid <= 0 or window_id <= 0
        or not any(hint in bundle for hint in WECHAT_BUNDLE_HINTS)
        or not minimized_known or not isinstance(minimized_value, bool) or minimized_value
        or int(row.get("cg_matches", 0)) != 1
    ):
        raise WindowStateError(
            "目标不是唯一 WeChat/WeApp 窗口、最小化状态未知/已最小化，或没有唯一 CGWindow 映射；"
            + json.dumps(row, ensure_ascii=False)
        )
    if allow_unfit:
        if bounds.width <= 0 or bounds.height <= 0:
            raise WindowStateError("AX 窗口几何无效，拒绝校准")
    else:
        validate_bounds(bounds, allow_mock=False)
    raw_sources = row.get("ax_sources", ())
    sources = tuple(str(value) for value in raw_sources) if isinstance(raw_sources, (list, tuple)) else ()
    return GameWindowTarget(
        pid=pid, bundle_id=bundle, title=str(row["title"]), window_id=window_id,
        bounds=bounds, minimized=False, onscreen=bool(row.get("onscreen", False)),
        cg_matches=1, ax_sources=sources, owner_connection_id=int(row.get("owner_connection_id", 0)),
    )


def discover_game_target(*, allow_unfit: bool = False) -> GameWindowTarget:
    """只读枚举；仅对映射暂缺或AX最小化读取失败重采样，绝不重发输入。"""
    observed_pid = None
    for attempt in range(3):
        try:
            payload = background_input.run("inspect")
        except background_input.NativeInputError as exc:
            raise WindowStateError(f"后台游戏窗枚举失败：{exc}") from exc
        rows = payload.get("windows")
        if not isinstance(rows, list):
            raise WindowStateError("后台游戏窗枚举没有返回窗口列表")
        try:
            target = select_game_window(rows, allow_unfit=allow_unfit)
            if observed_pid is not None and target.pid != observed_pid:
                raise WindowStateError("只读重采样期间游戏PID变化，拒绝继续")
            return target
        except WindowStateError:
            candidates = [r for r in rows if "向僵尸开炮" in str(r.get("title", ""))]
            if len(candidates) != 1:
                raise
            row = candidates[0]
            pid = int(row.get("pid", 0))
            transient = (
                pid > 0 and any(h in str(row.get("bundle", "")) for h in WECHAT_BUNDLE_HINTS)
                and row.get("minimized") is not True
                and int(row.get("cg_matches", 0)) in (0, 1)
                and (int(row.get("cg_matches", 0)) == 0 or not row.get("minimized_known", False))
            )
            if not transient or attempt == 2 or (observed_pid is not None and pid != observed_pid):
                raise
            observed_pid = pid
            time.sleep(0.15)
    raise AssertionError("窗口重采样循环意外结束")


def _fit_native_target(target: GameWindowTarget) -> None:
    """仅对已核对 PID/window ID 的 AX 游戏窗设置校准位置与尺寸。"""
    try:
        payload = background_input.run(
            "fit", target.pid, target.window_id, 2, 33, BASE_WIDTH, BASE_HEIGHT
        )
    except background_input.NativeInputError as exc:
        raise WindowStateError(f"后台 AX 窗口校准失败：{exc}") from exc
    if payload.get("mode") != "fit":
        raise WindowStateError("后台 AX 窗口校准未返回成功结果")


def _target_with_bounds(target: GameWindowTarget, bounds: Bounds) -> GameWindowTarget:
    """在身份不变时只更新绑定目标的校准几何。"""
    return GameWindowTarget(
        pid=target.pid, bundle_id=target.bundle_id, title=target.title,
        window_id=target.window_id, bounds=bounds, minimized=target.minimized,
        onscreen=target.onscreen, cg_matches=target.cg_matches, ax_sources=target.ax_sources, owner_connection_id=target.owner_connection_id,
    )


def prepare_input_target(*, fit: bool = False) -> GameWindowTarget:
    """中文运行前置：发现唯一目标、检查会话身份，必要时 AX 校准后重新绑定。"""
    session = _input_session
    if not fit and session is not None and session.target is not None and session.target.owner_connection_id > 0:
        bound = session.target
        try:
            payload = background_input.run("check-bound", bound.pid, bound.window_id,
                bound.bounds.x, bound.bounds.y, bound.bounds.width, bound.bounds.height, bound.owner_connection_id)
        except background_input.NativeInputError as exc:
            raise WindowStateError(f"跨桌面绑定窗口校验失败：{exc}") from exc
        row = payload.get("target", {})
        if row.get("validation_source") != "bound_cg_owner_geometry" or row.get("pid") != bound.pid or row.get("window_id") != bound.window_id or row.get("owner_connection_id") != bound.owner_connection_id:
            raise WindowStateError("跨桌面绑定校验未返回同一窗口，拒绝输入")
        current = replace(bound, onscreen=bool(row.get("onscreen", False)), ax_sources=tuple(row.get("ax_sources", ())))
        session.target = current
        return current
    target = discover_game_target(allow_unfit=fit)
    if session is not None and session.target is not None:
        bound = session.target
        if target.identity != bound.identity:
            raise WindowStateError(
                f"本次输入会话的目标窗口已被替换：绑定 {bound.pid}/{bound.window_id}，"
                f"当前 {target.pid}/{target.window_id}；必须结束会话后重新定位"
            )
        if fit:
            if target.bounds != Bounds(target.bounds.app_name, target.bounds.bundle_id, 2, 33, BASE_WIDTH, BASE_HEIGHT):
                _fit_native_target(target)
                fitted = discover_game_target()
                if fitted.identity != bound.identity:
                    raise WindowStateError("AX 校准后目标 window ID 已变化；拒绝重新绑定")
                target = fitted
            if target.bounds.x != 2 or target.bounds.y != 33 or target.bounds.width != BASE_WIDTH or target.bounds.height != BASE_HEIGHT:
                raise WindowStateError("AX 校准后游戏窗几何与目标值不符")
            session.target = target
            session.bounds = target.bounds
            session.operations_since_audit = 0
            session.last_audit_at = time.monotonic()
            return target
        if target.bounds != bound.bounds:
            raise WindowStateError(
                "已绑定游戏窗几何发生变化；只有显式 --fit 可调整同一 window ID，拒绝自动重绑"
            )
        session.target = target
        session.bounds = target.bounds
        return target

    if fit:
        is_fitted = target.bounds.x == 2 and target.bounds.y == 33 and target.bounds.width == BASE_WIDTH and target.bounds.height == BASE_HEIGHT
        if not is_fitted:
            _fit_native_target(target)
            fitted = discover_game_target()
            if fitted.identity != target.identity:
                raise WindowStateError("AX 校准后目标 window ID 已变化；拒绝重新绑定")
            target = fitted
        if target.bounds.x != 2 or target.bounds.y != 33 or target.bounds.width != BASE_WIDTH or target.bounds.height != BASE_HEIGHT:
            raise WindowStateError("AX 校准后游戏窗几何与目标值不符")
    if session is not None:
        if session.bounds is not None and session.bounds != target.bounds:
            raise WindowStateError("当前输入会话只绑定了不同几何；拒绝追加新的窗口身份")
        bind_input_session_target(target)
    return target


def normalize_input_backend(value: str | None) -> str:
    """兼容历史 backend 值，但始终把它们规范为唯一 background 路由。"""
    accepted = set(CLICK_BACKENDS)
    if value not in accepted:
        raise ClickError(f"unknown click backend {value!r}")
    return "background"


def ensure_valid_game_bounds(bounds: Bounds) -> Bounds:
    try:
        validate_bounds(bounds, allow_mock=False)
        return bounds
    except ClickError as first_error:
        if bounds.bundle_id == "mock" or not looks_like_wechat(bounds):
            raise
        fitted = fit_game_window()
        try:
            validate_bounds(fitted, allow_mock=False)
        except ClickError as second_error:
            raise ClickError(f"{first_error}; auto-fit also failed: {second_error}") from second_error
        return fitted


def ensure_unchanged_game_window(expected: Bounds) -> None:
    """只读复核已绑定的后台身份和几何；不要求游戏处于前台。"""
    target = prepare_input_target()
    if target.bounds != expected:
        raise WindowStateError(
            "game window geometry changed after calibration: "
            f"expected {expected.x},{expected.y} {expected.width}x{expected.height}; "
            f"got {target.bounds.x},{target.bounds.y} {target.bounds.width}x{target.bounds.height}"
        )


def ensure_game_ready_after_ad(
    expected: Bounds,
    *,
    timeout: float = POST_AD_READY_TIMEOUT_SECONDS,
    interval: float = POST_AD_READY_POLL_SECONDS,
) -> None:
    """Wait briefly for a closed ad to return to the calibrated game window."""
    deadline = time.monotonic() + timeout
    while True:
        try:
            ensure_unchanged_game_window(expected)
            return
        except WindowStateError as exc:
            if time.monotonic() >= deadline:
                raise AdReturnError(
                    "patrol ad did not return to the calibrated game window; "
                    "stop without trying ad_close_lower"
                ) from exc
            _wait(interval)


def scale_point(action: Action, bounds: Bounds) -> Tuple[int, int]:
    sx = bounds.width / BASE_WIDTH
    sy = bounds.height / BASE_HEIGHT
    return bounds.x + round(action.x * sx), bounds.y + round(action.y * sy)


def scaled_points(bounds: Bounds, *names: str) -> Dict[str, Tuple[int, int]]:
    return {name: scale_point(ACTIONS[name], bounds) for name in names}


def home_entry_point(name: str, position: int | None, bounds: Bounds) -> Tuple[int, int]:
    """按首页左侧位置换算入口坐标；未指定时保留配置文件中的坐标。"""
    action = ACTIONS[name]
    if position is None:
        return scale_point(action, bounds)
    if position not in range(1, 9):
        raise ClickError("首页入口位置必须为 1 到 8")
    return scale_point(Action(action.x, (169, 230, 292, 354, 390, 306, 366, 425)[position - 1], action.desc), bounds)


def prepare_home_entry(position: int | None, bounds: Bounds) -> None:
    """首页列表先回到顶部；第 5 位直接点击，第 6–8 位按八个入口的布局滚到底。"""
    if position is None or position in (1, 5):
        return
    start = scale_point(Action(77, 220, "首页列表顶部"), bounds)
    end = scale_point(Action(77, 435, "首页列表底部"), bounds)
    perform_drag(*start, *end, bounds)
    sleep_between(1.0)
    if position >= 6:
        perform_drag(*end, *start, bounds)
        sleep_between(1.0)


def click_quartz(x: int, y: int) -> bool:
    """历史接口保留为拒绝操作；全局 Quartz HID 投递已退役。"""
    raise ClickDeliveryError("旧全局 Quartz 输入已停用；请通过绑定目标窗口的 background 后端操作")


def click_cliclick(x: int, y: int) -> bool:
    """历史接口保留为拒绝操作；不再启动会移动真实鼠标的外部命令。"""
    raise ClickDeliveryError("旧全局 cliclick 输入已停用；请通过绑定目标窗口的 background 后端操作")


def ensure_cgclick() -> bool:
    """兼容性探测恒为失败，避免调用旧全局 CoreGraphics helper。"""
    return False


def read_screen_text(x: int, y: int, width: int, height: int) -> set[str]:
    """只识别当前绑定游戏窗口内的商品卡片，截图或识别失败时跳过领取。"""
    target = prepare_input_target()
    bounds = target.bounds
    left, top = x - bounds.x, y - bounds.y
    if min(left, top) < 0 or width <= 0 or height <= 0 or left + width > bounds.width or top + height > bounds.height:
        return set()
    try:
        with tempfile.TemporaryDirectory(prefix="zombie-card-") as folder:
            image = Path(folder) / "game.png"
            subprocess.run(
                ["/usr/sbin/screencapture", "-x", "-o", "-l", str(target.window_id), str(image)],
                capture_output=True, check=True, timeout=5,
            )
            result = subprocess.run(
                [str(background_input._resolve_helper_path()), "read-text", str(image),
                 *map(str, (left, top, width, height, bounds.width, bounds.height))],
                capture_output=True, text=True, check=True, timeout=10,
            )
    except (OSError, subprocess.SubprocessError):
        return set()
    return {"".join(line.split()) for line in result.stdout.splitlines()}


def click_system_events(x: int, y: int) -> bool:
    """历史 System Events 输入入口明确拒绝，避免改动当前前台应用。"""
    raise ClickDeliveryError("旧 System Events 输入已停用；请通过绑定目标窗口的 background 后端操作")


def wait_after_click() -> None:
    _wait(random.uniform(POST_CLICK_WAIT_MIN, POST_CLICK_WAIT_MAX))


def wait_after_tab_click() -> None:
    _wait(random.uniform(POST_CLICK_WAIT_MIN, POST_CLICK_WAIT_MAX) + TAB_POST_CLICK_EXTRA_SECONDS)


def try_click_backend(name: str, x: int, y: int) -> tuple[bool, str]:
    """兼容旧 backend 选择器；未传入已绑定窗口身份时拒绝发送。"""
    try:
        normalize_input_backend(name)
    except ClickError as exc:
        return False, str(exc)
    return False, "background input requires a bound PID/window identity"


def click_backend_candidates(backend: str) -> tuple[str, ...]:
    """把历史 backend 选项收敛到唯一的后台输入路由。"""
    normalize_input_backend(backend)
    return ("background",)


def log_operation(kind: str, status: str, details: str) -> None:
    """Write an auditable result for one physical input operation."""
    # print(f"operation: {kind} status={status} {details}", flush=True)


def input_preflight(expected_bounds: Bounds, *, retry: bool = False) -> tuple[str, float, str]:
    """中文输入前置：逐次复核 session 绑定身份，不聚焦、不恢复、不允许重试。"""
    if _cancel_check is not None:
        _cancel_check()
    started_at = time.monotonic()
    session = _input_session
    if session is None or session.target is None:
        raise WindowStateError("后台输入需要先 start_input_session 并绑定唯一游戏窗")
    if session.bounds != expected_bounds or session.target.bounds != expected_bounds:
        raise WindowStateError("输入坐标使用的几何与当前会话绑定目标不一致")
    target = prepare_input_target()
    if target.identity != session.target.identity:
        raise WindowStateError("输入前发现会话窗口已被替换；拒绝改绑或重试")
    if target.bounds != expected_bounds:
        raise WindowStateError("输入前发现目标窗口几何已变化；需要显式 fit 后重新校准")
    session.operations_since_audit += 1
    session.last_audit_at = time.monotonic()
    diagnostic = (
        f"session_id={session.id} route=background pid={target.pid} window={target.window_id} "
        f"onscreen={target.onscreen} retry_requested={bool(retry)} bounds={format_bounds(target.bounds)}"
    )
    return "target_checked", (time.monotonic() - started_at) * 1000, diagnostic


def _post_background_click(target: GameWindowTarget, x: int, y: int) -> dict[str, object]:
    """将一次点击投递到绑定 PID/window；失败状态按结果未知处理，不重发。"""
    try:
        payload = background_input.run(
            "click-bound" if target.owner_connection_id > 0 else "click", target.pid, target.window_id, x, y,
            target.bounds.x, target.bounds.y, target.bounds.width, target.bounds.height,
            *([target.owner_connection_id] if target.owner_connection_id > 0 else []),
        )
    except background_input.NativeInputError as exc:
        raise ClickOutcomeUnknown(f"background click outcome unknown; no retry: {exc}") from exc
    if payload.get("click_post_called") is not True:
        raise ClickOutcomeUnknown("background helper did not confirm a completed dispatch; no retry")
    return payload


def perform_click(
    x: int,
    y: int,
    backend: str = "background",
    expected_bounds: Bounds | None = None,
    wait_after: bool = True,
    extra_wait_seconds: float | None = None,
) -> str:
    """单次将点击发给绑定游戏窗；出现不确定结果时不重试、不回退。"""
    if expected_bounds is None:
        raise ClickDeliveryError("real clicks require calibrated game-window bounds")
    normalize_input_backend(backend)
    mode, preflight_ms, session_diagnostic = input_preflight(expected_bounds)
    if _cancel_check is not None:
        _cancel_check()
    target = _input_session.target if _input_session is not None else None
    if target is None:
        raise WindowStateError("后台输入会话没有绑定目标 window ID")
    delivery_started_at = time.monotonic()
    try:
        payload = _post_background_click(target, x, y)
    except Exception as exc:
        reason = str(exc) or exc.__class__.__name__
        log_operation(
            "click", "unknown", f"backend=background point=({x},{y}) mode={mode} "
            f"{session_diagnostic} preflight_ms={preflight_ms:.1f} "
            f"deliver_ms={(time.monotonic() - delivery_started_at) * 1000:.1f} reason={reason}; no retry",
        )
        if isinstance(exc, ClickDeliveryError):
            raise
        raise ClickDeliveryError(f"background click outcome unknown; no retry: {reason}") from exc
    delivery_ms = (time.monotonic() - delivery_started_at) * 1000
    log_operation(
        "click", "posted", f"backend=background point=({x},{y}) mode={mode} {session_diagnostic} "
        f"preflight_ms={preflight_ms:.1f} deliver_ms={delivery_ms:.1f} "
        f"window={target.window_id} route=CGEventPostToPid; result=UI verification required",
    )
    if extra_wait_seconds is not None:
        reward_wait_started_at = time.monotonic()
        _wait(extra_wait_seconds)
        log_operation(
            "reward-wait", "success",
            f"minimum_ms={extra_wait_seconds * 1000:.1f} "
            f"post_reward_wait_actual_ms={(time.monotonic() - reward_wait_started_at) * 1000:.1f}",
        )
    elif wait_after:
        wait_after_click()
    return "background"


def perform_dismiss_click(
    x: int,
    y: int,
    backend: str,
    expected_bounds: Bounds,
) -> str:
    """先点奖励标题下方展开全部奖励，再等 0.5 秒关闭弹窗。"""
    reveal_x, reveal_y = scale_point(ACTIONS["reward_reveal"], expected_bounds)
    perform_click(reveal_x, reveal_y, backend, expected_bounds, False)
    _wait(REWARD_DISMISS_INTERVAL_SECONDS)
    return perform_click(x, y, backend, expected_bounds, False, DISMISS_POST_ACTION_MIN_SECONDS)


def perform_reward_click(
    x: int,
    y: int,
    backend: str,
    expected_bounds: Bounds,
) -> str:
    """Claim a reward and wait project-wide before any later physical input."""
    return perform_click(
        x,
        y,
        backend,
        expected_bounds,
        False,
        REWARD_POST_ACTION_MIN_SECONDS,
    )


def perform_tab_click(
    x: int,
    y: int,
    backend: str,
    expected_bounds: Bounds,
) -> str:
    """Switch a main bottom tab and add the project tab-transition delay."""
    result = perform_click(x, y, backend, expected_bounds, False)
    wait_after_tab_click()
    return result


def perform_drag(
    x1: int,
    y1: int,
    x2: int,
    y2: int,
    expected_bounds: Bounds | None = None,
) -> None:
    """中文输入步骤：一次将拖动序列投递到会话绑定 PID/window，不触碰全局鼠标。"""
    if expected_bounds is None:
        raise ClickDeliveryError("real drags require calibrated game-window bounds")
    mode, preflight_ms, session_diagnostic = input_preflight(expected_bounds)
    if _cancel_check is not None:
        _cancel_check()
    target = _input_session.target if _input_session is not None else None
    if target is None:
        raise WindowStateError("后台拖动会话没有绑定目标 window ID")
    if target.owner_connection_id <= 0:
        raise WindowStateError("后台拖动缺少窗口连接 ID，拒绝投递")
    delivery_started_at = time.monotonic()
    try:
        payload = background_input.run(
            "drag-bound", target.pid, target.window_id, x1, y1, x2, y2,
            target.bounds.x, target.bounds.y, target.bounds.width, target.bounds.height, target.owner_connection_id,
        )
    except background_input.NativeInputError as exc:
        reason = str(exc)
        log_operation(
            "drag",
            "unknown",
            f"backend=background start=({x1},{y1}) end=({x2},{y2}) mode={mode} {session_diagnostic} "
            f"preflight_ms={preflight_ms:.1f} deliver_ms={(time.monotonic() - delivery_started_at) * 1000:.1f} "
            f"reason={reason}; no retry",
        )
        raise ClickOutcomeUnknown(f"background drag outcome unknown; no retry: {reason}") from exc
    log_operation(
        "drag",
        "posted",
        f"backend=background start=({x1},{y1}) end=({x2},{y2}) mode={mode} {session_diagnostic} "
        f"preflight_ms={preflight_ms:.1f} deliver_ms={(time.monotonic() - delivery_started_at) * 1000:.1f} "
        f"result=UI verification required routes={len(payload.get('routes', []))}",
    )


def perform_scroll(x: int, y: int, lines: int, expected_bounds: Bounds | None = None) -> None:
    """中文输入步骤：向绑定目标 PID/window 投递一次滚轮事件，不移动真实光标。"""
    if expected_bounds is None:
        raise ClickDeliveryError("real scrolls require calibrated game-window bounds")
    mode, preflight_ms, session_diagnostic = input_preflight(expected_bounds)
    if _cancel_check is not None:
        _cancel_check()
    target = _input_session.target if _input_session is not None else None
    if target is None:
        raise WindowStateError("后台滚动会话没有绑定目标 window ID")
    delivery_started_at = time.monotonic()
    try:
        payload = background_input.run(
            "scroll", target.pid, target.window_id, x, y, lines,
            target.bounds.x, target.bounds.y, target.bounds.width, target.bounds.height,
        )
    except background_input.NativeInputError as exc:
        raise ClickOutcomeUnknown(f"background scroll outcome unknown; no retry: {exc}") from exc
    log_operation(
        "scroll", "posted", f"backend=background point=({x},{y}) lines={lines} mode={mode} "
        f"{session_diagnostic} preflight_ms={preflight_ms:.1f} "
        f"deliver_ms={(time.monotonic() - delivery_started_at) * 1000:.1f} "
        f"result=UI verification required routes={len(payload.get('routes', []))}",
    )


def sleep_between(seconds: float) -> None:
    _wait(max(MIN_WAIT_SECONDS, seconds - 0.5))


def perform_action(
    action_name: str,
    x: int,
    y: int,
    backend: str,
    expected_bounds: Bounds,
    business_waits: Dict[str, float] | None = None,
    kind: str | None = None,
    pre_wait_seconds: float | None = None,
) -> str:
    """Deliver a named action and its one configured business wait."""
    if pre_wait_seconds is not None:
        sleep_between(pre_wait_seconds)
    if kind == "reward" or (kind is None and action_name in REWARD_ACTION_NAMES):
        return perform_reward_click(x, y, backend, expected_bounds)
    if kind == "dismiss" or (kind is None and (
        action_name.endswith(("reward_dismiss", "reward_popup_dismiss"))
        or action_name == "lucky_star_dismiss"
    )):
        result = perform_dismiss_click(x, y, backend, expected_bounds)
    elif kind == "tab" or action_name in BOTTOM_TAB_ACTION_NAMES:
        result = perform_tab_click(x, y, backend, expected_bounds)
    else:
        result = perform_click(x, y, backend, expected_bounds)
    wait = (business_waits or {}).get(action_name)
    if wait is not None:
        sleep_between(wait)
    return result


def run_repeated_click_flow(
    *,
    points: Dict[str, Tuple[int, int]],
    bounds: Bounds,
    backend_name: str,
    count: int,
    between: float,
    reward_actions: frozenset[str] = frozenset(),
    steps: tuple[tuple[str, str, float], ...],
    click_fn=None,
    reward_click_fn=None,
    dismiss_click_fn=None,
    sleep_fn=None,
) -> str:
    """Run a repeated action flow and return the backend used by its last click."""
    backend = ""
    for index in range(count):
        for action_name, message, wait in steps:
            click = (
                dismiss_click_fn or perform_dismiss_click
                if "dismiss" in action_name
                else reward_click_fn or perform_reward_click
                if action_name in REWARD_ACTION_NAMES or action_name in reward_actions
                else click_fn or perform_click
            )
            backend = click(*points[action_name], backend_name, bounds)
            print(
                message.format(index=index + 1, count=count, backend=backend),
                flush=True,
            )
            if wait > 0:
                (sleep_fn or sleep_between)(wait)
        if index + 1 < count:
            (sleep_fn or sleep_between)(between)
    return backend


def run_ad_reward_cycle(
    *,
    start_point: tuple[int, int],
    close_point: tuple[int, int],
    dismiss_point: tuple[int, int],
    bounds: Bounds,
    backend_name: str,
    ad_wait: float,
    ensure_ready: bool = False,
    start_click=None,
    close_click=None,
    dismiss_click=None,
    sleep_fn=None,
    readiness_fn=None,
) -> str:
    """共享广告奖励原语：观看一次、关闭广告、可选检查回到游戏、关闭奖励，绝不重试。"""
    start = start_click or perform_click
    close = close_click or perform_reward_click
    dismiss = dismiss_click or perform_dismiss_click
    wait = sleep_fn or sleep_between
    ready = readiness_fn or ensure_game_ready_after_ad
    start(start_point[0], start_point[1], backend_name, bounds)
    if ad_wait > 0:
        wait(ad_wait)
    backend = close(close_point[0], close_point[1], backend_name, bounds)
    if ensure_ready:
        ready(bounds)
    return dismiss(dismiss_point[0], dismiss_point[1], backend_name, bounds)


def run_reward_claim_cycle(
    *,
    claim_point: tuple[int, int] | None,
    dismiss_point: tuple[int, int],
    bounds: Bounds,
    backend_name: str,
    dismiss_wait: float = 0,
    claim_click=None,
    dismiss_click=None,
    sleep_fn=None,
) -> str:
    """共享领奖原语：至多领取一次，等待 0.5 秒后展开全部奖励，再等 0.5 秒关闭。"""
    if claim_point is not None:
        print("reward claim: clicking claim button", flush=True)
        (claim_click or perform_reward_click)(claim_point[0], claim_point[1], backend_name, bounds)
        print("reward claim: claim click completed", flush=True)
    print("reward claim: clicking reward dismissal", flush=True)
    result = (dismiss_click or perform_dismiss_click)(
        dismiss_point[0], dismiss_point[1], backend_name, bounds
    )
    print("reward claim: dismissal click completed", flush=True)
    if dismiss_wait > 0:
        (sleep_fn or sleep_between)(dismiss_wait)
    return result


def focus_game_window(bounds: Bounds) -> None:
    """兼容旧名字的只读目标校验；不会尝试改变前台或窗口层级。"""
    target = prepare_input_target()
    if target.bounds != bounds:
        raise WindowStateError("后台目标几何与调用方期望不一致")


def focus_game_window_at_start(expected_bounds: Bounds | None = None) -> Bounds:
    """兼容旧启动入口，只读绑定后台目标并返回几何；不会抢前台。"""
    target = prepare_input_target()
    if expected_bounds is not None and target.bounds != expected_bounds:
        raise WindowStateError("后台目标几何与启动期望不一致")
    return target.bounds


def click_cgclick_bin(x: int, y: int) -> bool:
    """旧 helper 入口明确拒绝输入，防止被旧调用方触发全局 HID 事件。"""
    raise ClickDeliveryError("旧全局输入 helper 已停用；请传入绑定的后台窗口目标")


def scroll_cgclick_bin(x: int, y: int, lines: int) -> bool:
    """旧滚动入口明确拒绝输入，避免无目标 PID 的滚轮事件。"""
    raise ClickDeliveryError("旧全局滚动 helper 已停用；请传入绑定的后台窗口目标")


def drag_cgclick_bin(x1: int, y1: int, x2: int, y2: int) -> bool:
    """旧拖动入口明确拒绝输入，避免移动真实鼠标或投递全局 HID 事件。"""
    raise ClickDeliveryError("旧全局拖动 helper 已停用；请传入绑定的后台窗口目标")


def home_entry_point(name: str, position: int | None, bounds: Bounds) -> Tuple[int, int]:
    """按首页左侧位置换算入口坐标；未指定时保留配置文件中的坐标。"""
    action = ACTIONS[name]
    if position is None:
        return scale_point(action, bounds)
    if position not in range(1, 9):
        raise ClickError("首页入口位置必须为 1 到 8")
    return scale_point(Action(action.x, (169, 230, 292, 354, 390, 306, 366, 425)[position - 1], action.desc), bounds)


def prepare_home_entry(position: int | None, bounds: Bounds) -> None:
    """首页列表先回到顶部；第 5 位直接点击，第 6–8 位按八个入口的布局滚到底。"""
    if position is None or position in (1, 5):
        return
    start = scale_point(Action(77, 220, "首页列表顶部"), bounds)
    end = scale_point(Action(77, 435, "首页列表底部"), bounds)
    perform_drag(*start, *end, bounds)
    sleep_between(1.0)
    if position >= 6:
        perform_drag(*end, *start, bounds)
        sleep_between(1.0)
