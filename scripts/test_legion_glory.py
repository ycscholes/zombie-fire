"""荣耀战场层级、两轮顺序及共用深渊退出流程的离线验证。"""
import io
import unittest
from contextlib import redirect_stdout
from unittest.mock import patch

from scripts import zombie_click, desktop_worker
from scripts.zombie_tasks import base, legion
from scripts.zombie_tasks.resume import DAILY_TASK_IDS


class GloryBattlefieldTests(unittest.TestCase):
    def test_route_reenters_advanced_each_round_and_returns_twice(self):
        args = zombie_click.build_parser().parse_args([
            '--mock-bounds', '2,33,508,949', 'legion-glory-battlefield'])
        events = []
        with (patch.object(legion, 'perform_action', side_effect=lambda name, *a: events.append(name)),
              patch.object(base, 'exit_challenge', side_effect=lambda *a: events.append('shared_exit')) as shared_exit,
              patch.object(legion, 'perform_click', side_effect=lambda *a: events.append('back')),
              redirect_stdout(io.StringIO())):
            legion.command_legion_glory_battlefield(args)
        self.assertEqual(events, ['legion_play_hall', 'legion_glory_entry'] +
                         ['legion_glory_advanced', 'legion_glory_boss_24', 'legion_glory_start', 'shared_exit'] * 2 +
                         ['back', 'back'])
        self.assertEqual(shared_exit.call_count, 2)

    def test_shared_exit_preserves_abyss_actions_and_wait(self):
        args = zombie_click.build_parser().parse_args(['legion-glory-battlefield'])
        with patch.object(base, '_click_action') as click:
            base.exit_challenge(args, {}, None)
        self.assertEqual([c.args[2] for c in click.call_args_list],
                         ['reward_dismiss', 'abyss_pause', 'abyss_pause_exit', 'abyss_fail_return'])
        self.assertEqual(click.call_args_list[0].kwargs,
                         {'business_wait_seconds': base.BUSINESS_WAITS['abyss_reward_dismiss']})

    def test_catalog_hierarchy_and_order(self):
        catalog = desktop_worker.build_catalog()
        task = next(t for t in catalog['daily_tasks'] if t['id'] == 'legion.glory_battlefield')
        self.assertEqual((task['tab'], task['module'], task['name']), ('军团', '玩法大厅', '荣耀战场'))
        self.assertLess(DAILY_TASK_IDS.index(task['id']), DAILY_TASK_IDS.index('legion.journey_gifts'))

    def test_daily_subset_enters_legion_after_previous_home_task(self):
        phase = desktop_worker.build_daily_plan(['legion.glory_battlefield'])[0]
        args = desktop_worker._phase_args(
            phase, zombie_click.Bounds('mock', 'mock', 2, 33, 508, 949),
            backend='auto', dry_run=True, explicit_from_task=None,
            has_previous_task=True, task_event=lambda *_: None)
        self.assertTrue(args.desktop_navigate_legion)
        self.assertEqual(args.from_task, 'glory_battlefield')

    def test_dry_run_does_not_click_or_sleep(self):
        args = zombie_click.build_parser().parse_args([
            '--mock-bounds', '2,33,508,949', 'legion-glory-battlefield', '--dry-run'])
        with (patch.object(legion, 'perform_action') as click,
              patch.object(legion, 'perform_click') as back,
              patch.object(base, 'exit_challenge') as exit_battle,
              redirect_stdout(io.StringIO())):
            self.assertEqual(legion.command_legion_glory_battlefield(args), 0)
        click.assert_not_called()
        back.assert_not_called()
        exit_battle.assert_not_called()


if __name__ == '__main__':
    unittest.main()
