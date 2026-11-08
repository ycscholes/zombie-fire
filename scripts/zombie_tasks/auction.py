"""竞拍之王任务与金币商品购买。"""
from __future__ import annotations

import argparse
from ..zombie_common import *
from .resume import report_desktop_task
from .base import _purchase_play_shop_item


def command_auction_king(args: argparse.Namespace) -> int:
    """从首页进入竞拍之王，先一键领奖，再购买首行天庭御符并返回。"""
    position = getattr(args, 'auction_entry_position', None)
    bounds = prepare_command_bounds(args)
    actions = ('auction_entry', 'auction_tasks', 'auction_claim', 'reward_dismiss',
               'auction_tasks_close', 'auction_shop', 'auction_purchase', 'play_shop_max',
               'play_shop_buy', 'play_shop_reward_dismiss', 'play_shop_modal_close',
               'auction_shop_close', 'back_bottom_left')
    points = scaled_points(bounds, *actions)
    points['auction_entry'] = home_entry_point('auction_entry', position, bounds)
    report_desktop_task(args, 'auction.king', 'started')
    if args.dry_run:
        print(f'auction-king dry-run: actions={actions}, points={points}')
        report_desktop_task(args, 'auction.king', 'completed')
        return 0
    prepare_home_entry(position, bounds)
    # 先领取任务奖励，再复用购买弹窗的最大数量、确认和关闭流程。
    for action in ('auction_entry', 'auction_tasks', 'auction_claim', 'reward_dismiss', 'auction_tasks_close', 'auction_shop'):
        kind = 'dismiss' if action == 'reward_dismiss' else 'reward' if action == 'auction_claim' else None
        perform_action(action, *points[action], args.backend, bounds, kind=kind)
        print(f'auction-king: {action}', flush=True)
    _purchase_play_shop_item(args, points, 'auction_purchase', bounds)
    # 关闭商城并返回首页。
    for action in ('auction_shop_close', 'back_bottom_left'):
        perform_action(action, *points[action], args.backend, bounds)
        print(f'auction-king: {action}', flush=True)
    report_desktop_task(args, 'auction.king', 'completed')
    return 0
