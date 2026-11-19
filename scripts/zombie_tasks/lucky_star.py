"""无敌幸运星免费领奖。"""
from __future__ import annotations

import argparse

from ..zombie_common import (
    ACTIONS, ClickDeliveryError, WindowStateError, home_entry_point, perform_action, prepare_command_bounds,
    prepare_home_entry, run_reward_claim_cycle, scaled_points,
)
from .resume import report_desktop_task


def command_lucky_star(args: argparse.Namespace) -> int:
    """滚动首页左栏进入幸运星，逐页处理点赞和宝箱，最后关闭活动。"""
    bounds = prepare_command_bounds(args)
    position = getattr(args, "lucky_star_entry_position", None)
    if position is None:
        position = ACTIONS["lucky_star_entry"].position
    tabs = ("lucky_star_diamond", "lucky_star_reagent", "lucky_star_gold")
    claims = ("lucky_star_like", "lucky_star_chest")
    points = scaled_points(bounds, *tabs, *claims, "lucky_star_dismiss", "lucky_star_close")
    points["lucky_star_entry"] = home_entry_point("lucky_star_entry", position, bounds)

    report_desktop_task(args, "lucky.star", "started")
    if args.dry_run:
        print(f"lucky-star dry-run: scroll to position {position}, enter, {tabs} each with {claims}, close; points={points}")
    else:
        try:
            prepare_home_entry(position, bounds)
            perform_action("lucky_star_entry", *points["lucky_star_entry"], args.backend, bounds)
            for tab in tabs:
                perform_action(tab, *points[tab], args.backend, bounds)
                for claim in claims:
                    # 已领或无人可点赞时没有弹窗，使用活动面板内的空白位置收尾。
                    run_reward_claim_cycle(
                        claim_point=points[claim],
                        dismiss_point=points["lucky_star_dismiss"],
                        bounds=bounds,
                        backend_name=args.backend,
                        claim_wait=0.5,
                    )
            perform_action("lucky_star_close", *points["lucky_star_close"], args.backend, bounds)
        except ClickDeliveryError as exc:
            raise WindowStateError("无敌幸运星点击失败，请确认游戏页面后从该任务重试") from exc
    report_desktop_task(args, "lucky.star", "completed")
    return 0
