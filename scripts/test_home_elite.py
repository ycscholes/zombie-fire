import unittest
from unittest.mock import patch

from scripts import zombie_click
from scripts.zombie_tasks import base, home
from scripts.zombie_tasks.resume import DAILY_TASK_IDS


class HomeEliteTest(unittest.TestCase):
    def test_elite_runs_twice_on_the_battle_page(self):
        args = zombie_click.build_parser().parse_args(
            ["--mock-bounds", "2,33,508,949", "home-elite"]
        )
        with patch.object(home, "prepare_command_bounds") as prepare, patch.object(
            base, "_click_action"
        ) as click:
            prepare.return_value = home.Bounds("WeChat", "", 2, 33, 508, 949)
            self.assertEqual(args.func(args), 0)

        round_actions = [
            "elite_start", "reward_dismiss", "abyss_pause", "abyss_pause_exit",
            "abyss_fail_return",
        ]
        self.assertEqual(
            [call.args[2] for call in click.call_args_list],
            ["elite_select", *round_actions, *round_actions],
        )
        index = DAILY_TASK_IDS.index("home.elite")
        self.assertEqual(DAILY_TASK_IDS[index - 1:index + 2], ("mail", "home.elite", "legion.daily_cut"))

    def test_daily_stops_on_failed_elite_input(self):
        args = zombie_click.build_parser().parse_args(
            ["--mock-bounds", "2,33,508,949", "daily-rewards", "--from-task", "home.elite"]
        )
        with patch.object(
            base, "_click_action", side_effect=home.ClickDeliveryError("input failed")
        ), patch.object(zombie_click, "command_legion_daily_rewards") as legion:
            with self.assertRaisesRegex(home.PhaseRecoveryError, "elite_battle_in_progress"):
                args.func(args)
        legion.assert_not_called()
