"""验证同步任务的后台CLI、业务顺序与离线输入边界。"""
import argparse
import contextlib
import io
import unittest
from unittest.mock import patch
from scripts import zombie_click as cli
from scripts import zombie_common as common
from scripts.zombie_tasks import journey, auction


class SyncedTaskCliTests(unittest.TestCase):
    def test_three_cli_commands_default_to_background_and_dry_run_without_input(self):
        """三个新入口只预演业务步骤；不得准备真实窗口或调用输入。"""
        for name in ('auction-king', 'journey-library', 'character-synthesize'):
            with self.subTest(name=name), patch.object(common.background_input, 'run', side_effect=AssertionError('unexpected native call')), contextlib.redirect_stdout(io.StringIO()) as output:
                args = cli.build_parser().parse_args([name, '--dry-run'])
                self.assertEqual(args.backend, 'background')
                self.assertEqual(cli.main(['--mock-bounds', '2,33,508,949', name, '--dry-run']), 0)
                self.assertIn('dry-run', output.getvalue())

    def test_library_and_character_preserve_business_order(self):
        """领奖及合成顺序必须与原业务一致，不增加抽取或其他步骤。"""
        cases = ((journey.command_journey_library, ['journey_tab', 'journey_library_entry', 'journey_library_tasks', 'journey_library_claim', 'reward_dismiss', 'journey_library_close', 'back_bottom_left']), (journey.command_character_synthesize, ['character_tab', 'character_synthesize_entry', 'character_synthesize', 'reward_dismiss']))
        for handler, expected in cases:
            recorded = []
            with patch.object(journey, 'prepare_command_bounds', return_value=object()), patch.object(journey, 'scaled_points', side_effect=lambda bounds, *names: {n: (n, 0) for n in names}), patch.object(journey, 'perform_action', side_effect=lambda n, *a: recorded.append(n)), patch.object(journey, 'perform_reward_click', side_effect=lambda n, *a: recorded.append(n)), patch.object(journey, 'perform_dismiss_click', side_effect=lambda n, *a: recorded.append(n)), contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(handler(argparse.Namespace(backend='background', dry_run=False)), 0)
            self.assertEqual(recorded, expected)

    def test_auction_entry_scroll_precedes_reward_and_purchase(self):
        """首页位置准备先于领奖，购物复用现有购买函数；不执行真实事件。"""
        bounds = common.Bounds('mock', 'mock', 2, 33, 508, 949)
        args = cli.build_parser().parse_args(['auction-king', '--auction-entry-position', '8'])
        sequence = []
        with patch.object(auction, 'prepare_command_bounds', return_value=bounds), patch.object(auction, 'prepare_home_entry', side_effect=lambda *a: sequence.append('prepare')), patch.object(auction, 'perform_action', side_effect=lambda n, *a, **k: sequence.append(n)), patch.object(auction, '_purchase_play_shop_item', side_effect=lambda *a: sequence.append('purchase')), contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(auction.command_auction_king(args), 0)
        self.assertEqual(sequence, ['prepare', 'auction_entry', 'auction_tasks', 'auction_claim', 'reward_dismiss', 'auction_tasks_close', 'auction_shop', 'purchase', 'auction_shop_close', 'back_bottom_left'])

    def test_home_entry_preparation_uses_shared_drag_and_validates_position(self):
        """首页滚动只能调用共享后台拖动；拖动实机能力仍待TODO验收。"""
        bounds = common.Bounds('mock', 'mock', 2, 33, 508, 949)
        with patch.object(common, 'perform_drag') as drag, patch.object(common, 'sleep_between'):
            common.prepare_home_entry(8, bounds)
            self.assertEqual(drag.call_count, 2)
            for call in drag.call_args_list:
                self.assertEqual(call.args[-1], bounds)
        with self.assertRaises(common.ClickError):
            common.home_entry_point('auction_entry', 9, bounds)

    def test_worker_catalog_and_dry_run_preserve_new_commands(self):
        """桌面目录暴露中文业务和后台参数，运行复用CLI且只产生模拟事件。"""
        from scripts import desktop_worker
        catalog = {c['id']: c for c in desktop_worker.build_catalog()['commands']}
        for command in ('auction-king', 'journey-library', 'character-synthesize'):
            backend = next(a for a in catalog[command]['args'] if a['name'] == 'backend')
            self.assertEqual(backend['choices'], ['background'])
            events = []
            with patch.object(common.background_input, 'run', side_effect=AssertionError('unexpected native input')):
                status = desktop_worker.run_request({'mode': 'command', 'command': command, 'args': [], 'dry_run': True}, events.append)
            self.assertEqual(status, 'dry_run_completed')
            self.assertEqual(events[-1], {'type': 'run_finished', 'status': 'dry_run_completed'})

    def test_daily_selected_new_tasks_report_each_once_in_business_order(self):
        """三项新每日任务必须按竞拍、藏书馆、角色顺序各报告一次。"""
        from scripts import desktop_worker
        events = []
        chosen = ['character.role', 'journey.library', 'auction.king']
        with patch.object(common.background_input, 'run', side_effect=AssertionError('unexpected native input')):
            status = desktop_worker.run_request({'mode': 'daily', 'task_ids': chosen, 'args': [], 'dry_run': True}, events.append)
        self.assertEqual(status, 'dry_run_completed')
        expected = ['auction.king', 'journey.library', 'character.role']
        self.assertEqual([e['task_id'] for e in events if e['type'] == 'task_started'], expected)
        self.assertEqual([e['task_id'] for e in events if e['type'] == 'task_finished'], expected)

    def test_character_is_last_and_cli_can_resume_directly_there(self):
        """角色合成位于29项任务末尾；CLI从该起点不能重新执行较早任务。"""
        from scripts.zombie_tasks.resume import DAILY_TASK_IDS
        self.assertEqual(len(DAILY_TASK_IDS), 29)
        self.assertEqual(DAILY_TASK_IDS[-1], 'character.role')
        self.assertLess(DAILY_TASK_IDS.index('auction.king'), DAILY_TASK_IDS.index('mechanical.shock'))
        self.assertLess(DAILY_TASK_IDS.index('mimic.card_library'), DAILY_TASK_IDS.index('pass.daily'))
        with contextlib.redirect_stdout(io.StringIO()) as output, patch.object(common.background_input, 'run', side_effect=AssertionError('unexpected native input')):
            self.assertEqual(cli.main(['--mock-bounds', '2,33,508,949', 'daily-rewards', '--from-task', 'character.role', '--dry-run']), 0)
        text = output.getvalue()
        self.assertIn('starting step 14 character', text)
        self.assertNotIn('auction-king dry-run', text)

    def test_daily_auction_explicit_position_overrides_command_default(self):
        """日常的显式位置必须传入竞拍处理器，不能被单命令默认值覆盖。"""
        from scripts import desktop_worker
        events = []
        with patch.object(common.background_input, 'run', side_effect=AssertionError('unexpected native input')):
            status = desktop_worker.run_request({'mode': 'daily', 'task_ids': ['auction.king'], 'args': ['--auction-entry-position', '8'], 'dry_run': True}, events.append)
        self.assertEqual(status, 'dry_run_completed')
        self.assertTrue(any("'auction_entry': (79, 458)" in e.get('message', '') for e in events))
