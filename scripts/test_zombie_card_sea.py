"""牌海列阵与通行证状态的本次确认、调用顺序与参数传递测试；无真实输入。"""
import argparse
import contextlib
import io
import unittest
from unittest.mock import patch

from scripts import zombie_click as cli, desktop_worker
from scripts.zombie_tasks import battle_pass


class CardSeaTests(unittest.TestCase):
    def test_no_available_rewards_does_not_open_window(self):
        """无可领取项目时不打开窗口。"""
        for state in (None, "claimed"):
            args = argparse.Namespace(dry_run=False, backend="background", free_claim_state=state, work_plan_sign_state=state, card_sea_claim_state=state)
            with self.subTest(state=state), patch.object(battle_pass, "prepare_command_bounds", side_effect=AssertionError("unexpected window access")), patch.object(battle_pass, "report_desktop_task"):
                self.assertEqual(battle_pass.command_battle_pass_daily(args), 0)

    def test_unknown_card_state_does_not_open_card_tab(self):
        """未知牌海状态时不切到牌海页签。"""
        args = argparse.Namespace(dry_run=False, backend="background", free_claim_state="available", work_plan_sign_state="claimed", card_sea_claim_state=None)
        events = []
        with patch.object(battle_pass, "prepare_command_bounds", return_value=object()), patch.object(battle_pass, "scaled_points", side_effect=lambda bounds, *names: {n: (n, 0) for n in names}), patch.object(battle_pass, "perform_click"), patch.object(battle_pass, "perform_tab_click", side_effect=lambda name, *a: events.append(name)), patch.object(battle_pass, "run_reward_claim_cycle"), patch.object(battle_pass, "sleep_between"), patch.object(battle_pass, "set_phase_state"), patch.object(battle_pass, "report_desktop_task"):
            battle_pass.command_battle_pass_daily(args)
        self.assertNotIn("card_sea_tab", events)

    def test_no_confirmation_never_prepares_window_or_posts_input(self):
        """缺失本次确认时不能准备窗口或发送鼠标事件。"""
        args = argparse.Namespace(dry_run=False, backend='background')
        with patch.object(battle_pass, 'prepare_command_bounds', side_effect=AssertionError('unexpected window access')), patch.object(battle_pass, 'report_desktop_task'), contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(battle_pass.command_battle_pass_daily(args), 0)
        self.assertIn('--card-sea-claim-state', args.task_skipped_reason)

    def test_confirmed_card_reward_uses_own_dismiss_and_returns_home(self):
        """本次可领取才进入牌海领奖，关闭专用弹窗后返回。"""
        args = argparse.Namespace(dry_run=False, backend='background', free_claim_state='claimed', work_plan_sign_state='claimed', card_sea_claim_state='available')
        events = []
        with patch.object(battle_pass, 'prepare_command_bounds', return_value=object()), patch.object(battle_pass, 'scaled_points', side_effect=lambda bounds, *names: {n: (n, 0) for n in names}), patch.object(battle_pass, 'perform_click', side_effect=lambda name, *a: events.append(name)), patch.object(battle_pass, 'perform_tab_click', side_effect=lambda name, *a: events.append(name)), patch.object(battle_pass, 'run_reward_claim_cycle', side_effect=lambda **kw: events.extend([kw['claim_point'][0], kw['dismiss_point'][0]])), patch.object(battle_pass, 'sleep_between'), contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(battle_pass.command_battle_pass_daily(args), 0)
        self.assertEqual(events, ['pass_entry', 'card_sea_tab', 'card_sea_claim', 'card_sea_reward_dismiss', 'back_bottom_left'])
        self.assertIsNone(args.task_skipped_reason)

    def test_catalog_has_no_assumed_card_state_and_daily_forwards_explicit_value(self):
        """单命令采用主分支默认值，日常仍需显式传入牌海状态。"""
        commands = {c['id']: c for c in desktop_worker.build_catalog()['commands']}
        for command, argument in [('battle-pass-daily', 'card_sea_claim_state'), ('daily-rewards', 'pass_card_sea_claim_state')]:
            field = next(a for a in commands[command]['args'] if a['name'] == argument)
            self.assertEqual(field['default'], "available" if command == "battle-pass-daily" else None)
            self.assertEqual(field['shared_key'], 'battle_pass.card_sea_claim_state')
        events = []
        status = desktop_worker.run_request({'mode': 'daily', 'task_ids': ['pass.daily'], 'args': ['--pass-free-claim-state', 'claimed', '--pass-work-plan-sign-state', 'claimed', '--pass-card-sea-claim-state', 'available'], 'dry_run': True}, events.append)
        self.assertEqual(status, 'dry_run_completed')
        self.assertTrue(any('card_sea_claim=available' in e.get('message', '') for e in events))
        self.assertEqual(cli.build_parser().parse_args(['battle-pass-daily']).card_sea_claim_state, 'available')


if __name__ == "__main__":
    unittest.main()
