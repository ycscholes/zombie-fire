"""通行证状态处理回归测试；不发送真实输入。"""
import argparse
import unittest
from unittest.mock import patch
from scripts.zombie_tasks import battle_pass


class CardSeaTests(unittest.TestCase):
    def test_no_available_rewards_does_not_open_window(self):
        for state in (None, "claimed"):
            args = argparse.Namespace(dry_run=False, backend="auto", free_claim_state=state, work_plan_sign_state=state, card_sea_claim_state=state)
            with self.subTest(state=state), patch.object(battle_pass, "prepare_command_bounds", side_effect=AssertionError("unexpected window access")), patch.object(battle_pass, "report_desktop_task"):
                self.assertEqual(battle_pass.command_battle_pass_daily(args), 0)

    def test_unknown_card_state_does_not_open_card_tab(self):
        args = argparse.Namespace(dry_run=False, backend="auto", free_claim_state="available", work_plan_sign_state="claimed", card_sea_claim_state=None)
        events = []
        with patch.object(battle_pass, "prepare_command_bounds", return_value=object()), patch.object(battle_pass, "scaled_points", side_effect=lambda bounds, *names: {n: (n, 0) for n in names}), patch.object(battle_pass, "perform_click"), patch.object(battle_pass, "perform_tab_click", side_effect=lambda name, *a: events.append(name)), patch.object(battle_pass, "run_reward_claim_cycle"), patch.object(battle_pass, "sleep_between"), patch.object(battle_pass, "set_phase_state"), patch.object(battle_pass, "report_desktop_task"):
            battle_pass.command_battle_pass_daily(args)
        self.assertNotIn("card_sea_tab", events)
