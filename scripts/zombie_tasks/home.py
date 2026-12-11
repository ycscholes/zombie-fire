"""首页邮件、日历与福利任务。"""

from __future__ import annotations

from ..zombie_common import *
from ..zombie_actions import *
from ..zombie_waits import load_wait_group
from . import base

BUSINESS_WAITS = load_wait_group("home")

def command_mail_claim(args: argparse.Namespace) -> int:
    """邮件：打开右上角菜单，一键领取邮件奖励后关闭邮件和菜单。"""
    bounds = prepare_command_bounds(args)
    points = scaled_points(
        bounds,
        "right_menu",
        "mail_entry",
        "mail_claim_all",
        "mail_reward_popup_dismiss",
        "mail_close",
        "mail_menu_dismiss",
    )
    if args.dry_run:
        print(
            "mail claim dry-run: "
            f"event_waits={BUSINESS_WAITS}, points={points}"
        )
        return 0
    backend = perform_action("right_menu", *points["right_menu"], args.backend, bounds, BUSINESS_WAITS)
    set_phase_state(args, "mail_menu_opened")
    print(f"mail claim: clicked top-right menu via {backend}", flush=True)
    backend = perform_action("mail_entry", *points["mail_entry"], args.backend, bounds, BUSINESS_WAITS)
    set_phase_state(args, "mail_opened")
    print(f"mail claim: clicked mail entry via {backend}", flush=True)
    backend = perform_action("mail_claim_all", *points["mail_claim_all"], args.backend, bounds, BUSINESS_WAITS)
    print(f"mail claim: clicked one-click claim via {backend}", flush=True)
    backend = perform_action("mail_reward_popup_dismiss", *points["mail_reward_popup_dismiss"], args.backend, bounds, BUSINESS_WAITS, kind="dismiss")
    print(f"mail claim: clicked reward-dismiss via {backend}", flush=True)
    backend = perform_action("mail_close", *points["mail_close"], args.backend, bounds, BUSINESS_WAITS)
    print(f"mail claim: clicked close via {backend}", flush=True)
    backend = perform_action("mail_menu_dismiss", *points["mail_menu_dismiss"], args.backend, bounds, BUSINESS_WAITS)
    print(f"mail claim complete: dismissed menu via {backend}")
    return 0
def command_calendar_claim(args: argparse.Namespace) -> int:
    """日历：领取当前可见的免费礼包后返回首页。"""
    bounds = prepare_command_bounds(args)
    points = scaled_points(
        bounds,
        "calendar_top",
        "calendar_gift",
        "reward_dismiss",
        "calendar_close",
    )
    if args.dry_run:
        print(
            "calendar claim dry-run: "
            f"event_waits={BUSINESS_WAITS}, points={points}"
        )
        return 0

    backend = perform_action("calendar_top", *points["calendar_top"], args.backend, bounds, BUSINESS_WAITS)
    set_phase_state(args, "calendar_opened")
    print(f"calendar claim: opened calendar via {backend}", flush=True)
    backend = perform_action("calendar_gift", *points["calendar_gift"], args.backend, bounds, BUSINESS_WAITS)
    print(f"calendar claim: clicked visible free gift via {backend}", flush=True)
    backend = perform_action("reward_dismiss", *points["reward_dismiss"], args.backend, bounds, BUSINESS_WAITS, kind="dismiss")
    print(f"calendar claim: dismissed reward via {backend}", flush=True)
    backend = perform_action("calendar_close", *points["calendar_close"], args.backend, bounds, BUSINESS_WAITS)
    print(f"calendar claim complete: closed calendar via {backend}")
    return 0

def command_welfare_claim(args: argparse.Namespace) -> int:
    """福利：拖动右侧菜单进入福利页，关闭自动免费奖励弹窗后返回。"""
    bounds = prepare_command_bounds(args)
    points = scaled_points(
        bounds,
        "welfare_menu_drag_start",
        "welfare_menu_drag_end",
        "welfare_entry",
        "welfare_reward_popup_dismiss",
        "back_bottom_left",
    )
    if args.dry_run:
        print(
            "welfare claim dry-run: "
            f"event_waits={BUSINESS_WAITS}, points={points}"
        )
        return 0

    perform_drag(
        *points["welfare_menu_drag_start"],
        *points["welfare_menu_drag_end"],
        bounds,
    )
    backend = perform_action(
        "welfare_entry",
        *points["welfare_entry"],
        args.backend,
        bounds,
        BUSINESS_WAITS,
        pre_wait_seconds=BUSINESS_WAITS["welfare_menu_drag"],
    )
    set_phase_state(args, "welfare_opened")
    print(f"welfare claim: dragged right-side menu and opened welfare via {backend}", flush=True)
    backend = perform_action(
        "welfare_reward_popup_dismiss",
        *points["welfare_reward_popup_dismiss"],
        args.backend,
        bounds,
        BUSINESS_WAITS,
        kind="dismiss",
    )
    print(f"welfare claim: dismissed automatic free reward via {backend}", flush=True)
    backend = perform_action("back_bottom_left", *points["back_bottom_left"], args.backend, bounds, BUSINESS_WAITS)
    print(f"welfare claim complete: returned without visiting recharge tabs via {backend}")
    return 0



def command_home_elite(args: argparse.Namespace) -> int:
    """从战斗首页选择精英，开局并退出两次，最后停在战斗首页。"""
    bounds = prepare_command_bounds(args)
    points = scaled_points(
        bounds, "elite_select", "elite_start", "reward_dismiss",
        "abyss_pause", "abyss_pause_exit", "abyss_fail_return",
    )
    if args.dry_run:
        print(f"home elite dry-run: select elite, start and exit twice, return to battle page; points={points}")
        return 0

    # 开局后若输入失败，当前画面可能是加载、战斗或结算，交由日常流程停止。
    set_phase_state(args, "elite_battle_in_progress")
    base._click_action(args, points, "elite_select", bounds)
    for _ in range(2):
        base._click_action(
            args, points, "elite_start", bounds,
            business_wait_seconds=base.BUSINESS_WAITS["abyss_challenge"],
        )
        base.exit_challenge(args, points, bounds)
    print("home elite: two start-and-exit rounds attempted", flush=True)
    return 0
