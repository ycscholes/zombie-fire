"""藏书馆领奖顺序与征途末尾接入的离线验证。"""
import argparse
import unittest
from unittest.mock import patch
from scripts.zombie_tasks import journey
from scripts.zombie_tasks.resume import DAILY_TASK_IDS, LOCAL_TASK_IDS


class LibraryTests(unittest.TestCase):
    def test_reward_flow_and_return_order(self):
        actions = []
        args = argparse.Namespace(dry_run=False, backend='auto')
        with patch.object(journey, 'prepare_command_bounds', return_value=object()), patch.object(journey, 'scaled_points', side_effect=lambda bounds, *names: {n: (n, 0) for n in names}), patch.object(journey, 'perform_action', side_effect=lambda name, *a: actions.append(name)), patch.object(journey, 'perform_reward_click', side_effect=lambda name, *a: actions.append(name)), patch.object(journey, 'perform_dismiss_click', side_effect=lambda name, *a: actions.append(name)):
            self.assertEqual(journey.command_journey_library(args), 0)
        self.assertEqual(actions, ['journey_tab', 'journey_library_entry', 'journey_library_tasks', 'journey_library_claim', 'reward_dismiss', 'journey_library_close', 'back_bottom_left'])

    def test_library_is_last_journey_task(self):
        self.assertEqual(LOCAL_TASK_IDS['journey-daily-rewards'], ('resources', 'purifier', 'library'))
        self.assertEqual([t for t in DAILY_TASK_IDS if t.startswith('journey.')][-1], 'journey.library')
