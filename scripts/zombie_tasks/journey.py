"""征途资源领取与净化者招募任务。"""

from __future__ import annotations

from ..zombie_common import *
from ..zombie_actions import *
from ..zombie_waits import load_wait_group
from .resume import (
    LOCAL_TASK_IDS,
    print_task_selection,
    report_desktop_task,
    select_enabled_task_suffix,
)


BUSINESS_WAITS = load_wait_group("journey")

def command_journey_resource_claim(args: argparse.Namespace) -> int:
    """征途资源：进入征途，只领取金币并关闭奖励弹窗。"""
    bounds = prepare_command_bounds(args)
    points = scaled_points(
        bounds,
        "journey_tab",
        "journey_gold_claim",
        "journey_wood_claim",
        "reward_dismiss",
    )
    if args.dry_run:
        print(f"journey resource claim dry-run: points={points}")
        return 0

    backend = perform_action(
        "journey_tab",
        *points["journey_tab"],
        args.backend,
        bounds,
        BUSINESS_WAITS,
    )
    print(f"journey resource claim: opened journey tab via {backend}", flush=True)
    backend = perform_reward_click(*points["journey_gold_claim"], args.backend, bounds)
    print(f"journey resource claim: collected gold resource via {backend}", flush=True)
    backend = perform_dismiss_click(*points["reward_dismiss"], args.backend, bounds)
    print(f"journey resource claim: dismissed gold reward popup via {backend}", flush=True)
    # 暂停木材领取和对应弹窗关闭；恢复时一并取消下面代码块的注释。
    # backend = perform_reward_click(*points["journey_wood_claim"], args.backend, bounds)
    # print(f"journey resource claim: collected wood resource via {backend}", flush=True)
    # 当前只领取金币，避免误关征途页面，暂停关闭木材奖励弹窗。
    # backend = perform_dismiss_click(*points["reward_dismiss"], args.backend, bounds)
    # print(f"journey resource claim: dismissed wood reward popup via {backend}")
    return 0


def command_journey_purifier_recruit(args: argparse.Namespace) -> int:
    """净化者招募：进入征途招募页面，执行一键招募并领取奖励。"""
    bounds = prepare_command_bounds(args)
    points = scaled_points(
        bounds,
        "journey_tab",
        "journey_purifier_entry",
        "journey_purifier_recruit",
        "journey_purifier_claim",
        "reward_dismiss",
    )
    if args.dry_run:
        print(f"journey purifier recruit dry-run: points={points}")
        return 0

    for action in ("journey_tab", "journey_purifier_entry", "journey_purifier_recruit"):
        backend = perform_action(action, *points[action], args.backend, bounds, BUSINESS_WAITS)
        print(f"journey purifier recruit: {action} via {backend}", flush=True)
    set_phase_state(args, "journey_purifier_opened")
    backend = perform_reward_click(*points["journey_purifier_claim"], args.backend, bounds)
    print(f"journey purifier recruit: claimed via {backend}", flush=True)
    backend = perform_dismiss_click(*points["reward_dismiss"], args.backend, bounds)
    print(f"journey purifier recruit: dismissed reward via {backend}", flush=True)

    return 0


def command_journey_library(args: argparse.Namespace) -> int:
    """霍尔的藏书馆：进入任务窗口，一键领奖并关闭窗口，返回征途；不点击抽取。"""
    bounds = prepare_command_bounds(args)
    actions = ("journey_tab", "journey_library_entry", "journey_library_tasks",
               "journey_library_claim", "reward_dismiss", "journey_library_close", "back_bottom_left")
    points = scaled_points(bounds, *actions)
    if args.dry_run:
        print(f"journey library dry-run: points={points}")
        return 0
    for action in actions:
        if action == "journey_library_claim":
            backend = perform_reward_click(*points[action], args.backend, bounds)
        elif action == "reward_dismiss":
            backend = perform_dismiss_click(*points[action], args.backend, bounds)
        else:
            backend = perform_action(action, *points[action], args.backend, bounds, BUSINESS_WAITS)
        print(f"journey library: {action} via {backend}", flush=True)
    return 0


def command_character_synthesize(args: argparse.Namespace) -> int:
    """角色一键合成：进入角色页、打开一键合成、确认合成并关闭结果弹窗。"""
    bounds = prepare_command_bounds(args)
    actions = ("character_tab", "character_synthesize_entry", "character_synthesize", "reward_dismiss")
    points = scaled_points(bounds, *actions)
    if args.dry_run:
        print(f"character synthesis dry-run: points={points}")
        return 0

    for action in actions:
        if action == "character_synthesize":
            backend = perform_reward_click(*points[action], args.backend, bounds)
        elif action == "reward_dismiss":
            backend = perform_dismiss_click(*points[action], args.backend, bounds)
        else:
            backend = perform_action(action, *points[action], args.backend, bounds, BUSINESS_WAITS)
        print(f"character synthesis: {action} via {backend}", flush=True)
    return 0


def command_journey_daily_rewards(args: argparse.Namespace) -> int:
    """征途每日任务：依次领取资源、招募净化者，最后领取霍尔的藏书馆任务奖励。"""
    selection = select_enabled_task_suffix(
        LOCAL_TASK_IDS["journey-daily-rewards"],
        getattr(args, "from_task", None),
        "journey-daily-rewards",
        getattr(args, "desktop_task_ids", None),
    )
    print_task_selection("journey-daily-rewards", selection, dry_run=args.dry_run)
    for task_id, handler in (
        ("resources", command_journey_resource_claim),
        ("purifier", command_journey_purifier_recruit),
        # 征途最后执行藏书馆，领奖后返回征途页。
        ("library", command_journey_library),
    ):
        if task_id in selection.remaining:
            report_desktop_task(args, task_id, "started")
            child_args = argparse.Namespace(**vars(args))
            child_args.from_task = None
            child_args.desktop_task_ids = None
            child_args.desktop_task_event = None
            result = handler(child_args)
            if result not in (None, 0):
                raise ClickError(f"journey daily subtask {task_id} exited with status {result}")
            report_desktop_task(args, task_id, "completed")
    return 0


def command_journey_library(args: argparse.Namespace) -> int:
    """霍尔的藏书馆：进入任务窗口，一键领奖并关闭窗口，返回征途；不点击抽取。"""
    bounds = prepare_command_bounds(args)
    actions = ("journey_tab", "journey_library_entry", "journey_library_tasks",
               "journey_library_claim", "reward_dismiss", "journey_library_close", "back_bottom_left")
    points = scaled_points(bounds, *actions)
    if args.dry_run:
        print(f"journey library dry-run: points={points}")
        return 0
    for action in actions:
        if action == "journey_library_claim":
            backend = perform_reward_click(*points[action], args.backend, bounds)
        elif action == "reward_dismiss":
            backend = perform_dismiss_click(*points[action], args.backend, bounds)
        else:
            backend = perform_action(action, *points[action], args.backend, bounds, BUSINESS_WAITS)
        print(f"journey library: {action} via {backend}", flush=True)
    return 0


def command_character_synthesize(args: argparse.Namespace) -> int:
    """角色一键合成：进入角色页、打开一键合成、确认合成并关闭结果弹窗。"""
    bounds = prepare_command_bounds(args)
    actions = ("character_tab", "character_synthesize_entry", "character_synthesize", "reward_dismiss")
    points = scaled_points(bounds, *actions)
    if args.dry_run:
        print(f"character synthesis dry-run: points={points}")
        return 0

    for action in actions:
        if action == "character_synthesize":
            backend = perform_reward_click(*points[action], args.backend, bounds)
        elif action == "reward_dismiss":
            backend = perform_dismiss_click(*points[action], args.backend, bounds)
        else:
            backend = perform_action(action, *points[action], args.backend, bounds, BUSINESS_WAITS)
        print(f"character synthesis: {action} via {backend}", flush=True)
    return 0
