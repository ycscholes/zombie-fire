import io
import argparse
import importlib.util
import os
import pathlib
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from unittest.mock import Mock, call, patch

from scripts import zombie_actions


SCRIPT = pathlib.Path(__file__).with_name("zombie_click.py")
SPEC = importlib.util.spec_from_file_location("zombie_click", SCRIPT)
assert SPEC is not None
assert SPEC.loader is not None
zombie_click = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = zombie_click
SPEC.loader.exec_module(zombie_click)


class CoordinateConfigTests(unittest.TestCase):
    def test_external_coordinates_override_only_named_actions(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            config_path = pathlib.Path(directory) / "coordinates.json"
            config_path.write_text(
                '{"schema_version":1,"actions":{"armed_descent_entry":{"x":79,"y":212}}}',
                encoding="utf-8",
            )

            with patch.dict(os.environ, {"ZOMBIE_COORDINATES_FILE": str(config_path)}):
                configured = zombie_actions.load_actions()

        self.assertEqual(
            (configured["armed_descent_entry"].x, configured["armed_descent_entry"].y),
            (79, 212),
        )
        self.assertEqual(
            (configured["mimic_card_library_entry"].x, configured["mimic_card_library_entry"].y),
            (77, 292),
        )

    def test_left_entry_positions_keep_user_mapping_and_mark_inferred_mapping(self) -> None:
        self.assertEqual(zombie_actions.ACTIONS["armed_descent_entry"].position, 1)
        self.assertEqual(
            (zombie_actions.ACTIONS["armed_descent_entry"].x, zombie_actions.ACTIONS["armed_descent_entry"].y),
            (77, 169),
        )
        self.assertEqual(zombie_actions.ACTIONS["mimic_card_library_entry"].position, 4)
        self.assertEqual(
            (zombie_actions.ACTIONS["mimic_card_library_entry"].x, zombie_actions.ACTIONS["mimic_card_library_entry"].y),
            (77, 292),
        )
        self.assertIn("推断", zombie_actions.ACTIONS["mimic_card_library_entry"].position_note)
        self.assertFalse(zombie_actions.ACTIONS["mechanical_shock_entry"].enabled)
        self.assertIsNone(zombie_actions.ACTIONS["mechanical_shock_entry"].position)

    def test_disabled_mechanical_shock_action_cannot_be_selected_for_clicking(self) -> None:
        with self.assertRaisesRegex(zombie_click.ClickError, "disabled"):
            zombie_click.resolve_action("mechanical_shock_entry")

    def test_mechanical_shock_skips_before_window_preparation_when_entry_is_disabled(self) -> None:
        args = argparse.Namespace(
            mechanical_shock_skip_animation_state="checked",
            mechanical_shock_task_claims=0,
            mechanical_shock_mech_fight_claim_state="claimed",
            dry_run=False,
            backend="cgclick",
        )
        with (
            patch.object(
                zombie_click._mechanical_shock,
                "prepare_command_bounds",
                side_effect=AssertionError("disabled entry should skip before window preparation"),
            ) as prepare,
            patch.object(zombie_click._mechanical_shock, "perform_click") as click,
            patch.object(zombie_click._mechanical_shock, "report_desktop_task") as report,
            redirect_stdout(io.StringIO()),
        ):
            self.assertEqual(zombie_click._mechanical_shock.command_mechanical_shock(args), 0)

        prepare.assert_not_called()
        click.assert_not_called()
        self.assertIn("暂时跳过自动点击", args.task_skipped_reason)
        self.assertEqual(
            [call.args[2] for call in report.call_args_list],
            ["started", "skipped"],
        )


class BattlePassDefaultsTests(unittest.TestCase):
    def test_card_sea_follows_work_plan_and_precedes_return(self) -> None:
        from scripts.zombie_tasks import battle_pass

        args = argparse.Namespace(free_claim_state="claimed", work_plan_sign_state="available", card_sea_claim_state="available", dry_run=False, backend="auto")
        bounds = zombie_click.Bounds("mock", "mock", 2, 33, 508, 949)
        events = []
        with patch.object(battle_pass, "prepare_command_bounds", return_value=bounds), \
             patch.object(battle_pass, "perform_click", side_effect=lambda x, y, *_: events.append(("click", x, y))), \
             patch.object(battle_pass, "perform_tab_click", side_effect=lambda x, y, *_: events.append(("tab", x, y))), \
             patch.object(battle_pass, "scroll_to_bottom"), patch.object(battle_pass, "sleep_between"), \
             patch.object(battle_pass, "run_reward_claim_cycle", side_effect=lambda **kw: events.append(("claim", kw["claim_point"], kw["dismiss_point"]))):
            battle_pass.command_battle_pass_daily(args)

        card_tab = events.index(("tab", 420, 942))
        card_claim = events.index(("claim", (125, 856), (47, 843)))
        self.assertEqual(events[1][0], "tab")
        self.assertEqual(events[2][0], "claim")
        self.assertLess(2, card_tab)
        self.assertLess(card_tab, card_claim)
        self.assertEqual(events[-1], ("click", 86, 947))

    def test_card_sea_skips_unconfirmed_claim_without_dismissal(self) -> None:
        from scripts.zombie_tasks import battle_pass

        args = argparse.Namespace(free_claim_state="claimed", work_plan_sign_state="claimed", dry_run=False, backend="auto")
        bounds = zombie_click.Bounds("mock", "mock", 2, 33, 508, 949)
        with patch.object(battle_pass, "prepare_command_bounds", return_value=bounds), \
             patch.object(battle_pass, "perform_click"), patch.object(battle_pass, "perform_tab_click"), \
             patch.object(battle_pass, "sleep_between"), patch.object(battle_pass, "run_reward_claim_cycle") as claim:
            battle_pass.command_battle_pass_daily(args)
        claim.assert_not_called()
        self.assertIn("--card-sea-claim-state", args.task_skipped_reason)

    def test_card_sea_runs_after_claimed_pass_and_sign_in(self) -> None:
        from scripts.zombie_tasks import battle_pass

        args = argparse.Namespace(free_claim_state="claimed", work_plan_sign_state="claimed", card_sea_claim_state="available", dry_run=False, backend="auto")
        bounds = zombie_click.Bounds("mock", "mock", 2, 33, 508, 949)
        events = []
        with patch.object(battle_pass, "prepare_command_bounds", return_value=bounds), \
             patch.object(battle_pass, "perform_click", side_effect=lambda x, y, *_: events.append(("click", x, y))), \
             patch.object(battle_pass, "perform_tab_click", side_effect=lambda x, y, *_: events.append(("tab", x, y))), \
             patch.object(battle_pass, "sleep_between", side_effect=lambda seconds: events.append(("wait", seconds))), \
             patch.object(battle_pass, "run_reward_claim_cycle", side_effect=lambda **kw: events.append(("claim", kw["claim_point"]))):
            battle_pass.command_battle_pass_daily(args)

        self.assertEqual(events, [
            ("click", 432, 365), ("wait", battle_pass.PASS_WAITS["entry"]),
            ("tab", 420, 942), ("wait", 1.0), ("claim", (125, 856)),
            ("click", 86, 947),
        ])

    def test_standalone_defaults_and_overrides_leave_daily_gates_unset(self) -> None:
        parser = zombie_click.build_parser()
        args = parser.parse_args(["battle-pass-daily"])
        self.assertEqual((args.free_claim_state, args.work_plan_sign_state), ("available", "available"))
        self.assertEqual(args.card_sea_claim_state, "available")
        self.assertEqual(parser.parse_args(["battle-pass-daily", "--card-sea-claim-state", "claimed"]).card_sea_claim_state, "claimed")
        args = parser.parse_args(["battle-pass-daily", "--free-claim-state", "claimed", "--work-plan-sign-state", "claimed"])
        self.assertEqual((args.free_claim_state, args.work_plan_sign_state), ("claimed", "claimed"))
        daily = parser.parse_args(["daily-rewards"])
        self.assertEqual((daily.pass_free_claim_state, daily.pass_work_plan_sign_state), ("available", "available"))


class MechanicalShockTests(unittest.TestCase):
    def test_standalone_command_uses_documented_gate_defaults(self) -> None:
        args = zombie_click.build_parser().parse_args(["mechanical-shock"])

        self.assertEqual(args.mechanical_shock_skip_animation_state, "checked")
        self.assertEqual(args.mechanical_shock_task_claims, 3)
        self.assertEqual(args.mechanical_shock_mech_fight_claim_state, "available")

    def test_standalone_defaults_can_be_overridden_and_daily_gates_stay_unset(self) -> None:
        standalone = zombie_click.build_parser().parse_args(
            [
                "mechanical-shock",
                "--mechanical-shock-skip-animation-state", "unchecked",
                "--mechanical-shock-task-claims", "1",
                "--mechanical-shock-mech-fight-claim-state", "claimed",
            ]
        )
        daily = zombie_click.build_parser().parse_args(["daily-rewards"])

        self.assertEqual(standalone.mechanical_shock_skip_animation_state, "unchecked")
        self.assertEqual(standalone.mechanical_shock_task_claims, 1)
        self.assertEqual(standalone.mechanical_shock_mech_fight_claim_state, "claimed")
        self.assertIsNone(daily.mechanical_shock_skip_animation_state)
        self.assertIsNone(daily.mechanical_shock_task_claims)
        self.assertIsNone(daily.mechanical_shock_mech_fight_claim_state)


class LegionJourneyGiftsTests(unittest.TestCase):
    def test_gift_claim_waits_without_disabled_expedition(self):
        args = zombie_click.build_parser().parse_args(["legion-journey-gifts"])
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        names = zombie_click._legion.JOURNEY_GIFT_ACTIONS
        fixture = {name: zombie_click.Action(20 + i, 100 + i, "test fixture") for i, name in enumerate(names)}
        events = []
        with patch.dict(zombie_click.ACTIONS, fixture), patch.object(zombie_click, "prepare_command_bounds", return_value=bounds), patch.object(zombie_click, "perform_click", side_effect=lambda x,y,*_: events.append((x,y)) or "mock"), patch.object(zombie_click, "perform_tab_click", side_effect=lambda x,y,*_: events.append((x,y)) or "mock"), patch.object(zombie_click, "perform_reward_click", side_effect=lambda x,y,*_: events.append((x,y)) or "mock"), patch.object(zombie_click, "perform_dismiss_click", side_effect=lambda x,y,*_: events.append((x,y)) or "mock"), patch.object(zombie_click, "sleep_between", side_effect=lambda value: events.append(("wait", value))):
            self.assertEqual(zombie_click.command_legion_journey_gifts(args), 0)
            point = lambda name: zombie_click.scale_point(fixture[name], bounds)
            self.assertEqual(
                events,
                [
                    point(names[0]), ("wait", .5), point(names[1]), ("wait", .5),
                    point(names[2]), point(names[3]), point("back_bottom_left"),
                ],
            )


class ArmedDescentTests(unittest.TestCase):
    def test_standalone_defaults_and_overrides_leave_daily_gates_unset(self) -> None:
        parser = zombie_click.build_parser()
        args = parser.parse_args(["armed-descent"])
        self.assertEqual((args.skip_animation_state, args.free_draw_state, args.task_claims), ("checked", "available", 3))
        override = parser.parse_args(["armed-descent", "--skip-animation-state", "unchecked", "--free-draw-state", "claimed", "--task-claims", "0"])
        self.assertEqual((override.skip_animation_state, override.free_draw_state, override.task_claims), ("unchecked", "claimed", 0))
        daily = parser.parse_args(["daily-rewards"])
        self.assertEqual((daily.armed_skip_animation_state, daily.armed_free_draw_state, daily.armed_task_claims), (None, None, None))

    def test_armed_descent_uses_only_the_confirmed_task_claim_count(self) -> None:
        args = zombie_click.build_parser().parse_args(
            ["--mock-bounds", "2,33,508,949", "armed-descent", "--skip-animation-state", "checked", "--free-draw-state", "claimed", "--task-claims", "2"]
        )
        bounds = zombie_click.Bounds("mock", "mock", 2, 33, 508, 949)
        events = []
        with (
            patch.object(zombie_click._armed, "prepare_command_bounds", return_value=bounds),
            patch.object(zombie_click._armed, "perform_click", side_effect=lambda x, y, *_: events.append((x, y)) or "mock"),
            patch.object(zombie_click._armed, "perform_tab_click", side_effect=lambda x, y, *_: events.append((x, y)) or "mock"),
            patch.object(zombie_click._armed, "perform_reward_click", side_effect=lambda x, y, *_: events.append((x, y)) or "mock"),
            patch.object(zombie_click._armed, "perform_dismiss_click", side_effect=lambda x, y, *_: events.append((x, y)) or "mock"),
            patch.object(zombie_click._armed, "sleep_between", side_effect=lambda _: None),
        ):
            self.assertEqual(zombie_click._armed.command_armed_descent(args), 0)
        first_claim_point = zombie_click.scale_point(zombie_click.ACTIONS["armed_task_claim_first"], bounds)
        self.assertEqual(events.count(first_claim_point), 2)
        self.assertNotIn(zombie_click.scale_point(zombie_click.ACTIONS["armed_skip_animation"], bounds), events)
        self.assertNotIn(zombie_click.scale_point(zombie_click.ACTIONS["armed_free_draw_ad"], bounds), events)

    def test_failed_ad_return_stops_before_reward_dismiss_or_task_claims(self) -> None:
        args = zombie_click.build_parser().parse_args(
            ["--mock-bounds", "2,33,508,949", "armed-descent", "--skip-animation-state", "checked", "--free-draw-state", "available", "--task-claims", "1"]
        )
        bounds = zombie_click.Bounds("mock", "mock", 2, 33, 508, 949)
        events = []
        with (
            patch.object(zombie_click._armed, "prepare_command_bounds", return_value=bounds),
            patch.object(zombie_click._armed, "perform_click", side_effect=lambda x, y, *_: events.append((x, y)) or "mock"),
            patch.object(zombie_click._armed, "perform_reward_click", side_effect=lambda x, y, *_: events.append((x, y)) or "mock"),
            patch.object(zombie_click._armed, "perform_dismiss_click") as dismiss,
            patch.object(zombie_click._armed, "sleep_between"),
            patch.object(zombie_click._armed, "ensure_game_ready_after_ad", side_effect=zombie_click.AdReturnError("ad did not return")),
        ):
            with self.assertRaisesRegex(zombie_click.AdReturnError, "ad did not return"):
                zombie_click._armed.command_armed_descent(args)
        dismiss.assert_not_called()
        self.assertNotIn(zombie_click.scale_point(zombie_click.ACTIONS["armed_tasks"], bounds), events)

    def test_confirmed_unchecked_available_flow_clicks_in_seven_step_order_once(self) -> None:
        args = zombie_click.build_parser().parse_args(
            ["--mock-bounds", "2,33,508,949", "armed-descent", "--skip-animation-state", "unchecked", "--free-draw-state", "available", "--task-claims", "1"]
        )
        bounds = zombie_click.Bounds("mock", "mock", 2, 33, 508, 949)
        events = []
        def record(kind):
            return lambda x, y, *_: events.append((kind, (x, y))) or "mock"
        with (
            patch.object(zombie_click._armed, "prepare_command_bounds", return_value=bounds),
            patch.object(zombie_click._armed, "perform_click", side_effect=record("click")),
            patch.object(zombie_click._armed, "perform_tab_click", side_effect=record("tab")),
            patch.object(zombie_click._armed, "perform_reward_click", side_effect=record("reward")),
            patch.object(zombie_click._armed, "perform_dismiss_click", side_effect=record("dismiss")),
            patch.object(zombie_click._armed, "sleep_between"),
            patch.object(zombie_click._armed, "ensure_game_ready_after_ad"),
        ):
            self.assertEqual(zombie_click._armed.command_armed_descent(args), 0)
        p = lambda name: zombie_click.scale_point(zombie_click.ACTIONS[name], bounds)
        self.assertEqual(
            events,
            [
                ("click", p("armed_descent_entry")), ("click", p("armed_skip_animation")),
                ("click", p("armed_free_draw_ad")), ("reward", p("ad_close_top")),
                ("dismiss", p("reward_dismiss")), ("click", p("armed_tasks")),
                ("reward", p("armed_task_claim_first")), ("dismiss", p("reward_dismiss")),
                ("click", p("armed_tasks_close")), ("tab", p("armed_arsenal_tab")),
                ("reward", p("armed_arsenal_claim")), ("dismiss", p("reward_dismiss")),
                ("click", p("back_bottom_left")),
            ],
        )

    def test_daily_keeps_legacy_step_two_on_calendar_and_skips_unconfigured_armed_phase(self) -> None:
        args = zombie_click.build_parser().parse_args(
            ["--mock-bounds", "2,33,508,949", "daily-rewards", "--from-step", "2", "--dry-run"]
        )
        phases = []
        with (
            patch.object(zombie_click, "command_patrol_full_from_home") as patrol,
            patch.object(zombie_click, "command_calendar_claim", side_effect=lambda _: phases.append("calendar")),
            patch.object(zombie_click, "command_welfare_claim", side_effect=lambda _: phases.append("welfare")),
            patch("builtins.print") as output,
        ):
            self.assertEqual(zombie_click.command_daily_rewards(args), 0)
        patrol.assert_not_called()
        self.assertEqual(phases, ["calendar", "welfare"])
        self.assertIn("armed_descent=skipped", "\n".join(str(call.args[0]) for call in output.call_args_list))

    def test_daily_runs_mechanical_shock_then_pass_and_gated_rewards_after_patrol(self) -> None:
        args = zombie_click.build_parser().parse_args(
            ["--mock-bounds", "2,33,508,949", "daily-rewards", "--mechanical-shock-skip-animation-state", "checked", "--mechanical-shock-task-claims", "0", "--mechanical-shock-mech-fight-claim-state", "claimed", "--pass-free-claim-state", "claimed", "--pass-work-plan-sign-state", "claimed", "--armed-skip-animation-state", "checked", "--armed-free-draw-state", "claimed", "--armed-task-claims", "0", "--mimic-skip-animation-state", "checked", "--mimic-free-draw-state", "claimed", "--mimic-task-claims", "0", "--mimic-one-click-claim-state", "claimed", "--dry-run"]
        )
        phases = []
        handlers = (
            ("command_patrol_full_from_home", "patrol"), ("command_mechanical_shock", "mechanical_shock"),
            ("command_battle_pass_daily", "battle_pass"),
            ("command_armed_descent", "armed_descent"),
            ("command_mimic_card_library", "mimic_card_library"),
            ("command_calendar_claim", "calendar"), ("command_welfare_claim", "welfare"),
            ("command_mail_claim", "mail"), ("command_legion_daily_rewards", "legion"),
            ("command_journey_daily_rewards", "journey"), ("command_base_training_hall", "base"),
            ("command_shop_training_hall", "shop"),
        )
        patches = [patch.object(zombie_click, name, side_effect=lambda _, value=value: phases.append(value)) for name, value in handlers]
        for item in patches:
            item.start()
        try:
            self.assertEqual(zombie_click.command_daily_rewards(args), 0)
        finally:
            for item in reversed(patches):
                item.stop()
        self.assertEqual(
            phases[:6],
            ["patrol", "mechanical_shock", "armed_descent", "mimic_card_library", "battle_pass", "calendar"],
        )


class BaseTrainingHallTests(unittest.TestCase):
    def test_task_compat_does_not_replace_base_scroll_with_entry_wrapper(self) -> None:
        original = zombie_click._base.scroll_to_bottom
        zombie_click._sync_task_compat(zombie_click._base)
        self.assertIs(zombie_click._base.scroll_to_bottom, original)

    def test_scroll_helper_emits_a_coregraphics_scroll_event(self) -> None:
        self.assertIn("CGEventCreateScrollWheelEvent", zombie_click.CGCLICK_SOURCE)
        self.assertIn('strcmp(argv[1], "scroll")', zombie_click.CGCLICK_SOURCE)
        self.assertIn("zombie_cgclick scroll x y lines", zombie_click.CGCLICK_SOURCE)

    def test_scroll_helper_emits_a_drag_gesture_for_canvas_lists(self) -> None:
        self.assertIn("kCGEventLeftMouseDragged", zombie_click.CGCLICK_SOURCE)
        self.assertIn('strcmp(argv[1], "drag")', zombie_click.CGCLICK_SOURCE)
        self.assertIn("step <= 12", zombie_click.CGCLICK_SOURCE)

    def test_base_training_hall_parser_defaults_to_five_battle_sweeps(self) -> None:
        args = zombie_click.build_parser().parse_args(["base-training-hall"])
        self.assertEqual(args.battle_times, 5)

    def test_core_trial_has_a_one_and_a_half_second_business_wait(self) -> None:
        self.assertEqual(zombie_click._base.BUSINESS_WAITS["core_trial"], 1.5)

    def test_battle_challenge_has_a_one_second_business_wait(self) -> None:
        self.assertEqual(zombie_click._base.BUSINESS_WAITS["battle_challenge"], 1.0)

    def test_core_trial_routes_through_its_module_business_waits(self) -> None:
        args = argparse.Namespace(backend="cgclick")
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        with patch.object(zombie_click._base, "perform_action", return_value="cgclick") as action:
            self.assertEqual(
                zombie_click._base._click_action(args, {"core_trial": (10, 20)}, "core_trial", bounds),
                "cgclick",
            )

        action.assert_called_once_with(
            "core_trial", 10, 20, "cgclick", bounds, zombie_click._base.BUSINESS_WAITS
        )

    def test_battlefield_contest_targets_bottom_list_row(self) -> None:
        self.assertEqual((zombie_click.ACTIONS["battle_modal_drag_start"].x, zombie_click.ACTIONS["battle_modal_drag_start"].y), (250, 580))
        self.assertEqual((zombie_click.ACTIONS["battle_modal_drag_end"].x, zombie_click.ACTIONS["battle_modal_drag_end"].y), (250, 330))
        self.assertEqual((zombie_click.ACTIONS["battle_sweep_last"].x, zombie_click.ACTIONS["battle_sweep_last"].y), (375, 578))

    def test_base_training_hall_dry_run_is_registered(self) -> None:
        with patch.object(zombie_click, "focus_game_window_at_start") as focus:
            self.assertEqual(
                zombie_click.main(["--mock-bounds", "2,33,508,949", "base-training-hall", "--dry-run"]),
                0,
            )
        focus.assert_not_called()

    def test_base_training_hall_route_uses_new_base_tasks_then_battle_and_element_trial(self) -> None:
        args = zombie_click.build_parser().parse_args(["base-training-hall", "--battle-times", "2"])
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        events: list[str] = []
        with (
            patch.object(zombie_click, "prepare_command_bounds", return_value=bounds),
            patch.object(zombie_click, "perform_click", side_effect=lambda x, y, *_, **kwargs: (events.append((x, y)), "cgclick")[1]),
            patch.object(zombie_click, "perform_dismiss_click", side_effect=lambda x, y, *_, **kwargs: (events.append((x, y)), "cgclick")[1]),
            patch.object(zombie_click, "sleep_between"),
            patch.object(zombie_click.time, "sleep"),
            patch.object(zombie_click, "scroll_to_bottom", side_effect=lambda *_: events.append("scroll")),
            patch.object(zombie_click._base, "command_base_training_hall_shop", return_value=0) as play_shop,
        ):
            output = io.StringIO()
            with redirect_stdout(output):
                self.assertEqual(zombie_click.command_base_training_hall(args), 0)

        point = lambda name: zombie_click.scale_point(zombie_click.ACTIONS[name], bounds)
        self.assertEqual(events, [
            point("base_tab"), point("cafeteria"), point("cafeteria_claim"),
            point("training_reward_dismiss"), point("cafeteria_back"), point("training_hall"),
            point("global_rescue_challenge"), point("global_rescue_free"), point("training_reward_dismiss"), point("training_hall_back"),
            point("global_expedition_challenge"), point("global_expedition_free"), point("reward_dismiss"), point("global_expedition_back"),
            point("abyss_entry"), point("abyss_challenge"), point("reward_dismiss"), point("abyss_pause"),
            point("abyss_pause_exit"), point("abyss_fail_return"),
            point("abyss_sweep"), point("reward_dismiss"), point("abyss_sweep"), point("reward_dismiss"),
            point("abyss_back"), point("base_tab"), point("training_hall"),
            "scroll", point("terminal_crisis_challenge"), point("terminal_crisis_sweep"), point("terminal_crisis_confirm"),
            point("training_reward_dismiss"), point("training_hall_back"),
            point("battle_challenge"), point("battle_castle"), point("reward_dismiss"), point("battle_modal_challenge"), "scroll",
            point("battle_sweep_last"), point("battle_reward_dismiss"), point("battle_sweep_last"), point("battle_reward_dismiss"),
            point("battle_modal_close"), point("training_hall_back"),
            point("element_challenge"), point("core_trial"), point("idle_button"), point("idle_claim"), point("reward_dismiss"),
            point("idle_cancel"), point("core_sweep"), point("core_sweep_ten"), point("reward_dismiss"), point("core_sweep_close"), point("core_trial_back"), point("element_back"), point("training_hall_back"),
        ])
        log = output.getvalue()
        play_shop.assert_called_once()
        for action in (
            "base_tab", "cafeteria", "cafeteria_claim", "training_reward_dismiss", "cafeteria_back", "training_hall",
            "global_rescue_challenge", "global_rescue_free", "training_hall_back", "scroll_to_bottom",
            "terminal_crisis_challenge", "terminal_crisis_sweep", "terminal_crisis_confirm",
            "battle_challenge", "battle_castle",
            "battle_modal_challenge", "battle_modal_scroll_to_bottom", "battle_sweep_last", "reward_dismiss", "battle_modal_close",
            "training_hall_back", "element_challenge", "core_trial", "idle_button", "idle_claim",
            "idle_cancel", "core_sweep", "core_sweep_ten", "core_sweep_close", "core_trial_back", "element_back",
        ):
            self.assertIn(f"base training hall: {action}", log)

    def test_base_training_hall_route_includes_cafeteria_and_training_hall_tasks(self) -> None:
        args = zombie_click.build_parser().parse_args(["base-training-hall", "--battle-times", "1"])
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        events: list[object] = []
        with (
            patch.object(zombie_click, "prepare_command_bounds", return_value=bounds),
            patch.object(zombie_click, "perform_click", side_effect=lambda x, y, *_, **kwargs: (events.append((x, y)), "cgclick")[1]),
            patch.object(zombie_click, "perform_dismiss_click", side_effect=lambda x, y, *_, **kwargs: (events.append((x, y, "dismiss")), "cgclick")[1]),
            patch.object(zombie_click, "sleep_between"),
            patch.object(zombie_click.time, "sleep"),
            patch.object(zombie_click, "scroll_to_bottom", side_effect=lambda *_: events.append("scroll")),
            patch.object(zombie_click._base, "command_base_training_hall_shop", return_value=0) as play_shop,
        ):
            self.assertEqual(zombie_click.command_base_training_hall(args), 0)

        play_shop.assert_called_once()
        point = lambda name: zombie_click.scale_point(zombie_click.ACTIONS[name], bounds)
        self.assertEqual(events[:10], [
            point("base_tab"), point("cafeteria"), point("cafeteria_claim"),
            (point("training_reward_dismiss")[0], point("training_reward_dismiss")[1], "dismiss"),
            point("cafeteria_back"), point("training_hall"),
            point("global_rescue_challenge"), point("global_rescue_free"),
            (point("training_reward_dismiss")[0], point("training_reward_dismiss")[1], "dismiss"),
            point("training_hall_back"),
        ])
        self.assertEqual(events[27:33], [
            "scroll", point("terminal_crisis_challenge"), point("terminal_crisis_sweep"),
            point("terminal_crisis_confirm"),
            (point("training_reward_dismiss")[0], point("training_reward_dismiss")[1], "dismiss"),
            point("training_hall_back"),
        ])


class ShopTrainingHallTests(unittest.TestCase):
    def test_shop_training_hall_parser_is_registered(self) -> None:
        args = zombie_click.build_parser().parse_args(["shop-training-hall"])
        self.assertEqual(args.command, "shop-training-hall")

    def test_shop_training_hall_route_claims_resource_and_special_pack_gold(self) -> None:
        args = zombie_click.build_parser().parse_args(["shop-training-hall"])
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        events: list[object] = []
        with (
            patch.object(zombie_click, "prepare_command_bounds", return_value=bounds),
            patch.object(zombie_click._shop, "ensure_unchanged_game_window"),
            patch.object(zombie_click._shop, "read_screen_text", return_value={"金币", "免费"}),
            patch.object(
                zombie_click,
                "perform_click",
                side_effect=lambda x, y, *_: (events.append((x, y)), "cgclick")[1],
            ),
            patch.object(
                zombie_click,
                "perform_dismiss_click",
                side_effect=lambda x, y, *_: (events.append((x, y, "dismiss")), "cgclick")[1],
            ),
            patch.object(zombie_click._shop, "_base_scroll_to_bottom", side_effect=lambda *_: events.append("scroll")),
            patch.object(zombie_click, "sleep_between"),
        ):
            self.assertEqual(zombie_click.command_shop_training_hall(args), 0)

        point = lambda name: zombie_click.scale_point(zombie_click.ACTIONS[name], bounds)
        self.assertEqual(
            events,
            [
                point("shop_tab"), point("shop_resource_tab"), "scroll", "scroll", point("shop_resource_gold600_free"),
                (point("reward_dismiss")[0], point("reward_dismiss")[1], "dismiss"),
                point("shop_special_pack_tab"), point("shop_gold_free"),
                (point("reward_dismiss")[0], point("reward_dismiss")[1], "dismiss"),
            ],
        )

    def test_shop_special_pack_never_clicks_the_replacement_paid_card(self) -> None:
        args = zombie_click.build_parser().parse_args(["shop-training-hall", "--from-task", "special_pack_gold"])
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        for labels in ({"体力", "60"}, {"体力", "免费"}, {"金币", "60"}, set()):
            with (
                self.subTest(labels=labels),
                patch.object(zombie_click, "prepare_command_bounds", return_value=bounds),
                patch.object(zombie_click._shop, "ensure_unchanged_game_window"),
                patch.object(zombie_click._shop, "read_screen_text", return_value=labels),
                patch.object(zombie_click, "perform_reward_click") as claim,
                patch.object(zombie_click, "perform_dismiss_click") as dismiss,
            ):
                self.assertEqual(zombie_click.command_shop_training_hall(args), 0)
                claim.assert_not_called()
                dismiss.assert_not_called()

    def test_shop_resource_scroll_and_gold600_coordinates_are_calibrated(self) -> None:
        self.assertEqual(
            (zombie_click.ACTIONS["shop_resource_drag_start"].x, zombie_click.ACTIONS["shop_resource_drag_start"].y),
            (252, 760),
        )
        self.assertEqual(
            (zombie_click.ACTIONS["shop_resource_drag_end"].x, zombie_click.ACTIONS["shop_resource_drag_end"].y),
            (252, 120),
        )
        self.assertEqual(
            (zombie_click.ACTIONS["shop_resource_gold600_free"].x, zombie_click.ACTIONS["shop_resource_gold600_free"].y),
            (255, 605),
        )


class BaseTrainingHallShopTests(unittest.TestCase):
    def test_play_shop_parser_is_registered(self) -> None:
        args = zombie_click.build_parser().parse_args(["base-training-hall-shop"])
        self.assertEqual(args.command, "base-training-hall-shop")

    def test_play_shop_route_completes_four_purchases_including_skill_manual(self) -> None:
        args = zombie_click.build_parser().parse_args(["base-training-hall-shop"])
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        events: list[object] = []
        with (
            patch.object(zombie_click, "prepare_command_bounds", return_value=bounds),
            patch.object(zombie_click, "perform_click", side_effect=lambda x, y, *_: (events.append((x, y)), "cgclick")[1]),
            patch.object(zombie_click, "perform_dismiss_click", side_effect=lambda x, y, *_: (events.append((x, y, "dismiss")), "cgclick")[1]),
            patch.object(zombie_click, "scroll_to_bottom", side_effect=lambda _args, *names: events.append(("drag", *names))),
            patch.object(zombie_click, "sleep_between"),
        ):
            self.assertEqual(zombie_click.command_base_training_hall_shop(args), 0)

        point = lambda name: zombie_click.scale_point(zombie_click.ACTIONS[name], bounds)
        dismiss = lambda name: (point(name)[0], point(name)[1], "dismiss")
        self.assertEqual(events, [
            point("play_shop"),
            point("play_shop_enhancer"), point("play_shop_max"), point("play_shop_buy"),
            dismiss("play_shop_reward_dismiss"), point("play_shop_modal_close"),
            point("play_shop_battle_tab"), ("drag", "play_shop_battle_drag_start", "play_shop_battle_drag_end"),
            point("play_shop_gun_blueprint"), point("play_shop_max"), point("play_shop_buy"),
            dismiss("play_shop_reward_dismiss"), point("play_shop_modal_close"),
            ("drag", "play_shop_tabs_drag_start", "play_shop_tabs_drag_end"), point("play_shop_element_tab"),
            point("play_shop_base_material"), point("play_shop_max"), point("play_shop_buy"),
            dismiss("play_shop_reward_dismiss"), point("play_shop_modal_close"),
            point("play_shop_legion_tab"), point("play_shop_skill_manual"),
            point("play_shop_max"), point("play_shop_buy"),
            dismiss("play_shop_reward_dismiss"), point("play_shop_modal_close"),
            point("play_shop_close"),
        ])

    def test_play_shop_dry_run_does_not_scroll_or_click(self) -> None:
        with (
            patch.object(zombie_click, "focus_game_window_at_start") as focus,
            patch.object(zombie_click, "perform_click") as click,
            patch.object(zombie_click, "scroll_to_bottom") as drag,
        ):
            self.assertEqual(
                zombie_click.main(["--mock-bounds", "2,33,508,949", "base-training-hall-shop", "--dry-run"]),
                0,
            )
        focus.assert_not_called()
        click.assert_not_called()
        drag.assert_not_called()

    def test_play_shop_coordinates_match_the_verified_content_space(self) -> None:
        expected = {
            "play_shop": (407, 145),
            "play_shop_enhancer": (358, 513),
            "play_shop_battle_tab": (215, 798),
            "play_shop_gun_blueprint": (358, 641),
            "play_shop_tabs_drag_start": (345, 798),
            "play_shop_tabs_drag_end": (145, 798),
            "play_shop_element_tab": (280, 798),
            "play_shop_base_material": (358, 644),
            "play_shop_legion_tab": (390, 798),
            "play_shop_skill_manual": (358, 500),
            "play_shop_max": (345, 566),
            "play_shop_buy": (252, 616),
            "play_shop_modal_close": (401, 350),
            "play_shop_close": (426, 214),
        }
        for name, point in expected.items():
            self.assertEqual((zombie_click.ACTIONS[name].x, zombie_click.ACTIONS[name].y), point, name)
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        self.assertEqual(zombie_click.scale_point(zombie_click.ACTIONS["play_shop_enhancer"], bounds), (360, 546))
        self.assertEqual((zombie_click.ACTIONS["play_shop_battle_drag_start"].x, zombie_click.ACTIONS["play_shop_battle_drag_start"].y), (252, 733))
        self.assertEqual((zombie_click.ACTIONS["play_shop_battle_drag_end"].x, zombie_click.ACTIONS["play_shop_battle_drag_end"].y), (252, 283))


class LegionShopTests(unittest.TestCase):
    def test_legion_shop_parser_is_registered(self) -> None:
        args = zombie_click.build_parser().parse_args(["legion-shop-purchases"])
        self.assertEqual(args.command, "legion-shop-purchases")

    def test_legion_shop_route_reuses_one_segmented_bottom_drag_and_completes_purchases(self) -> None:
        args = zombie_click.build_parser().parse_args(["legion-shop-purchases"])
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        events: list[object] = []
        with (
            patch.object(zombie_click, "prepare_command_bounds", return_value=bounds),
            patch.object(zombie_click, "perform_click", side_effect=lambda x, y, *_: (events.append((x, y)), "cgclick")[1]),
            patch.object(zombie_click, "perform_dismiss_click", side_effect=lambda x, y, *_: (events.append((x, y, "dismiss")), "cgclick")[1]),
            patch.object(zombie_click._legion, "_base_scroll_to_bottom", side_effect=lambda *_: events.append("drag")),
            patch.object(zombie_click, "sleep_between"),
        ):
            self.assertEqual(zombie_click.command_legion_shop_purchases(args), 0)

        self.assertEqual(events.count("drag"), 1)
        point = lambda name: zombie_click.scale_point(zombie_click.ACTIONS[name], bounds)
        self.assertEqual(
            events,
            [
                point("legion_shop"),
                "drag",
                point("legion_shop_gun_blueprint"),
                point("legion_shop_max"),
                point("legion_shop_buy"),
                (point("legion_shop_reward_dismiss")[0], point("legion_shop_reward_dismiss")[1], "dismiss"),
                point("legion_shop_modal_close"),
                point("legion_shop_base_powder"),
                point("legion_shop_max"),
                point("legion_shop_buy"),
                (point("legion_shop_reward_dismiss")[0], point("legion_shop_reward_dismiss")[1], "dismiss"),
                point("legion_shop_modal_close"),
                point("legion_shop_enhancer"),
                point("legion_shop_max"),
                point("legion_shop_buy"),
                (point("legion_shop_reward_dismiss")[0], point("legion_shop_reward_dismiss")[1], "dismiss"),
                point("legion_shop_modal_close"),
                point("legion_shop_close"),
            ],
        )

    def test_legion_shop_drag_coordinates_match_existing_canvas_drag(self) -> None:
        self.assertEqual(
            (zombie_click.ACTIONS["legion_shop_drag_start"].x, zombie_click.ACTIONS["legion_shop_drag_start"].y),
            (252, 760),
        )
        self.assertEqual(
            (zombie_click.ACTIONS["legion_shop_drag_end"].x, zombie_click.ACTIONS["legion_shop_drag_end"].y),
            (252, 120),
        )

    def test_legion_shop_purchase_coordinates_are_calibrated(self) -> None:
        self.assertEqual((zombie_click.ACTIONS["legion_shop_gun_blueprint"].x, zombie_click.ACTIONS["legion_shop_gun_blueprint"].y), (356, 436))
        self.assertEqual((zombie_click.ACTIONS["legion_shop_base_powder"].x, zombie_click.ACTIONS["legion_shop_base_powder"].y), (356, 581))
        self.assertEqual((zombie_click.ACTIONS["legion_shop_enhancer"].x, zombie_click.ACTIONS["legion_shop_enhancer"].y), (356, 726))


class FocusEligibilityTests(unittest.TestCase):
    @staticmethod
    def game_snapshot(
        title: str,
        *,
        width: int = 508,
        height: int = 949,
    ) -> dict[str, object]:
        return {
            "app": "WeChat",
            "bundle": "com.tencent.xinWeChat",
            "title": title,
            "x": 2,
            "y": 33,
            "width": width,
            "height": height,
        }

    def test_non_operating_commands_do_not_focus(self) -> None:
        for command in ("list", "state", "self-test", "dry-run"):
            with self.subTest(command=command):
                self.assertFalse(zombie_click.command_requires_focus(command))

    def test_operating_commands_focus(self) -> None:
        for command in ("bounds", "fit-window", "click", "seq", "mail-claim"):
            with self.subTest(command=command):
                self.assertTrue(zombie_click.command_requires_focus(command))

    def test_main_focuses_before_dispatching_an_operating_command(self) -> None:
        events: list[str] = []

        def record_focus() -> None:
            events.append("focus")

        def record_dispatch(args: object) -> int:
            events.append("dispatch")
            return 0

        with (
            patch.object(
                zombie_click,
                "focus_game_window_at_start",
                side_effect=record_focus,
            ) as focus,
            patch.object(zombie_click, "command_click", side_effect=record_dispatch) as command_click,
        ):
            self.assertEqual(zombie_click.main(["click", "patrol_truck"]), 0)

        focus.assert_called_once_with()
        command_click.assert_called_once()
        self.assertEqual(events, ["focus", "dispatch"])

    def test_main_does_not_focus_before_dispatching_an_exempt_command(self) -> None:
        with patch.object(zombie_click, "focus_game_window_at_start") as focus:
            self.assertEqual(zombie_click.main(["self-test"]), 0)

        focus.assert_not_called()

    def test_main_mock_patrol_dry_run_does_not_focus(self) -> None:
        with patch.object(zombie_click, "focus_game_window_at_start") as focus:
            self.assertEqual(
                zombie_click.main(
                    [
                        "--mock-bounds",
                        "2,33,508,949",
                        "patrol-full-from-home",
                        "--dry-run",
                    ]
                ),
                0,
            )

        focus.assert_not_called()

    def test_main_mock_legion_daily_rewards_dry_run_does_not_focus(self) -> None:
        with patch.object(zombie_click, "focus_game_window_at_start") as focus:
            self.assertEqual(
                zombie_click.main(
                    [
                        "--mock-bounds",
                        "2,33,508,949",
                        "legion-daily-rewards",
                        "--dry-run",
                    ]
                ),
                0,
            )

        focus.assert_not_called()

    def test_auto_backend_uses_cgclick(self) -> None:
        self.assertEqual(zombie_click.click_backend_candidates("auto"), ("cgclick",))

    def test_legion_daily_cut_modal_close_uses_the_verified_popup_close_point(self) -> None:
        self.assertEqual(zombie_click.ACTIONS["legion_modal_close"].x, 425)
        self.assertEqual(zombie_click.ACTIONS["legion_modal_close"].y, 228)

    def test_journey_resource_claim_opens_journey_then_claims_gold_once(self) -> None:
        args = zombie_click.build_parser().parse_args(["journey-resource-claim"])
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        clicks: list[tuple[int, int]] = []
        with (
            patch.object(zombie_click, "prepare_command_bounds", return_value=bounds),
            patch.object(
                zombie_click,
                "perform_click",
                side_effect=lambda x, y, *_: (clicks.append((x, y)), "cgclick")[1],
            ),
            patch.object(
                zombie_click,
                "perform_tab_click",
                side_effect=lambda x, y, *_: (clicks.append((x, y)), "cgclick")[1],
            ),
            patch.object(
                zombie_click._common,
                "perform_click",
                side_effect=lambda x, y, *_: (clicks.append((x, y)), "cgclick")[1],
            ),
            patch.object(zombie_click, "sleep_between"),
        ):
            self.assertEqual(zombie_click.command_journey_resource_claim(args), 0)

        point = lambda name: zombie_click.scale_point(zombie_click.ACTIONS[name], bounds)
        self.assertEqual(
            clicks,
            [
                point("journey_tab"),
                point("journey_gold_claim"),
                point("reward_reveal"),
                point("reward_dismiss"),
            ],
        )

    def test_journey_claims_use_project_reward_interval(self) -> None:
        args = zombie_click.build_parser().parse_args(["journey-resource-claim"])
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        with (
            patch.object(zombie_click, "prepare_command_bounds", return_value=bounds),
            patch.object(zombie_click, "perform_click", return_value="cgclick"),
            patch.object(zombie_click, "perform_reward_click", return_value="cgclick") as reward_click,
            patch.object(zombie_click, "perform_dismiss_click", return_value="cgclick"),
        ):
            self.assertEqual(zombie_click.command_journey_resource_claim(args), 0)

        point = lambda name: zombie_click.scale_point(zombie_click.ACTIONS[name], bounds)
        self.assertEqual(
            reward_click.call_args_list,
            [
                (( *point("journey_gold_claim"), args.backend, bounds), {}),
            ],
        )

    def test_journey_tab_has_the_calibrated_business_wait(self) -> None:
        self.assertEqual(zombie_click._journey.BUSINESS_WAITS["journey_tab"], 3.5)

    def test_journey_resource_targets_remain_at_the_visible_bubble_centers(self) -> None:
        self.assertEqual(zombie_click.ACTIONS["journey_gold_claim"].x, 229)
        self.assertEqual(zombie_click.ACTIONS["journey_wood_claim"].x, 229)

    def test_journey_purifier_recruit_uses_one_recruit_click_without_drag(self) -> None:
        args = zombie_click.build_parser().parse_args(["journey-purifier-recruit"])
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        events: list[tuple[str, str]] = []
        with (
            patch.object(zombie_click, "prepare_command_bounds", return_value=bounds),
            patch.object(
                zombie_click,
                "perform_action",
                side_effect=lambda name, *_: (events.append(("action", name)), "cgclick")[1],
            ),
            patch.object(zombie_click, "perform_drag") as drag,
            patch.object(zombie_click, "perform_reward_click") as reward_click,
            patch.object(zombie_click, "perform_dismiss_click") as dismiss_click,
        ):
            self.assertEqual(zombie_click.command_journey_purifier_recruit(args), 0)

        self.assertEqual(
            events,
            [
                ("action", "journey_tab"),
                ("action", "journey_purifier_entry"),
                ("action", "journey_purifier_recruit"),
            ],
        )
        drag.assert_not_called()
        reward_click.assert_called_once_with(
            *zombie_click.scale_point(zombie_click.ACTIONS["journey_purifier_claim"], bounds),
            args.backend, bounds,
        )
        dismiss_click.assert_called_once_with(
            *zombie_click.scale_point(zombie_click.ACTIONS["reward_dismiss"], bounds),
            args.backend, bounds,
        )
        self.assertEqual(zombie_click.ACTIONS["journey_purifier_recruit"].x, 254)
        self.assertEqual(zombie_click.ACTIONS["journey_purifier_recruit"].y, 716)

    def test_journey_daily_rewards_runs_resources_then_purifier(self) -> None:
        args = zombie_click.build_parser().parse_args(["journey-resource-claim"])
        calls: list[str] = []
        with (
            patch.object(zombie_click, "command_journey_resource_claim", side_effect=lambda _: (calls.append("resources"), 0)[1]),
            patch.object(zombie_click, "command_journey_purifier_recruit", side_effect=lambda _: (calls.append("purifier"), 0)[1]),
            patch.object(zombie_click, "command_journey_library", side_effect=lambda _: (calls.append("library"), 0)[1]),
        ):
            self.assertEqual(zombie_click.command_journey_daily_rewards(args), 0)
        self.assertEqual(calls, ["resources", "purifier", "library"])

    def test_journey_purifier_dry_run_sends_no_input(self) -> None:
        with (
            patch.object(zombie_click, "perform_action") as action,
            patch.object(zombie_click, "perform_drag") as drag,
            patch.object(zombie_click, "perform_reward_click") as reward,
            patch.object(zombie_click, "perform_dismiss_click") as dismiss,
        ):
            self.assertEqual(zombie_click.main([
                "--mock-bounds", "2,33,508,949", "journey-purifier-recruit", "--dry-run",
            ]), 0)
        action.assert_not_called()
        drag.assert_not_called()
        reward.assert_not_called()
        dismiss.assert_not_called()

    def test_cgclick_emits_a_complete_tap_sequence(self) -> None:
        self.assertIn("kCGEventMouseMoved", zombie_click.CGCLICK_SOURCE)
        self.assertIn("kCGMouseEventClickState", zombie_click.CGCLICK_SOURCE)
        self.assertIn("usleep(80000)", zombie_click.CGCLICK_SOURCE)

    def test_legion_sweep_confirmation_uses_the_verified_confirm_and_cancel_points(self) -> None:
        self.assertEqual((zombie_click.ACTIONS["legion_sweep_cancel"].x, zombie_click.ACTIONS["legion_sweep_cancel"].y), (187, 579))
        self.assertEqual((zombie_click.ACTIONS["legion_sweep_confirm"].x, zombie_click.ACTIONS["legion_sweep_confirm"].y), (321, 579))
        self.assertEqual((zombie_click.ACTIONS["legion_reward_popup_dismiss"].x, zombie_click.ACTIONS["legion_reward_popup_dismiss"].y), (250, 600))

    def test_quartz_emits_the_complete_tap_sequence(self) -> None:
        quartz = Mock(
            kCGEventSourceStateHIDSystemState="source-state",
            kCGEventMouseMoved="move",
            kCGEventLeftMouseDown="down",
            kCGEventLeftMouseUp="up",
            kCGMouseButtonLeft="left",
            kCGMouseEventClickState="click-state",
            kCGHIDEventTap="hid-tap",
        )
        quartz.CGEventCreateMouseEvent.side_effect = ["move-event", "down-event", "up-event"]
        with patch.dict(sys.modules, {"Quartz": quartz}), patch.object(zombie_click.time, "sleep") as sleep:
            self.assertTrue(zombie_click.click_quartz(10, 20))

        self.assertEqual(quartz.CGEventPost.call_args_list[0].args, ("hid-tap", "move-event"))
        self.assertEqual(quartz.CGEventPost.call_args_list[1].args, ("hid-tap", "down-event"))
        self.assertEqual(quartz.CGEventPost.call_args_list[2].args, ("hid-tap", "up-event"))
        self.assertEqual(sleep.call_args.args, (zombie_click.CLICK_HOLD_SECONDS,))

    def test_cliclick_emits_the_complete_tap_sequence(self) -> None:
        with (
            patch.object(zombie_click.shutil, "which", return_value="/usr/local/bin/cliclick"),
            patch.object(zombie_click.subprocess, "run") as run,
        ):
            self.assertTrue(zombie_click.click_cliclick(10, 20))

        self.assertEqual(
            run.call_args.args[0],
            ["/usr/local/bin/cliclick", "m:10,20", "dd:10,20", "w:80", "du:10,20"],
        )

    def test_system_events_backend_uses_the_complete_cgclick_tap(self) -> None:
        with patch.object(zombie_click, "click_cgclick_bin", return_value=True) as click:
            self.assertTrue(zombie_click.click_system_events(10, 20))

        click.assert_called_once_with(10, 20)

    def test_window_focus_osascript_times_out_instead_of_hanging(self) -> None:
        with patch.object(
            zombie_click.subprocess,
            "run",
            side_effect=subprocess.TimeoutExpired(["osascript"], 8.0),
        ):
            with self.assertRaisesRegex(zombie_click.ClickError, "window-focus osascript timed out"):
                zombie_click.run_osascript('tell application "System Events" to return "ok"')

    def test_auto_does_not_try_system_events_after_cgclick_failure(self) -> None:
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        with (
            patch.object(zombie_click, "focus_game_window"),
            patch.object(zombie_click, "ensure_unchanged_game_window"),
            patch.object(zombie_click, "wait_after_click"),
            patch.object(
                zombie_click,
                "try_click_backend",
                return_value=(False, "unavailable"),
            ) as attempt,
        ):
            with self.assertRaisesRegex(zombie_click.ClickError, "cgclick: unavailable"):
                zombie_click.perform_click(10, 20, "auto", bounds)

        self.assertEqual(
            [call.args[0] for call in attempt.call_args_list],
            ["cgclick", "cgclick"],
        )

    def test_perform_click_retries_one_delivery_failure_after_revalidating(self) -> None:
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        with (
            patch.object(zombie_click, "focus_game_window") as focus,
            patch.object(zombie_click, "ensure_unchanged_game_window") as verify,
            patch.object(
                zombie_click,
                "try_click_backend",
                side_effect=[(False, "unavailable"), (True, "")],
            ) as dispatch,
            patch.object(zombie_click, "wait_after_click"),
        ):
            self.assertEqual(zombie_click.perform_click(10, 20, "cgclick", bounds), "cgclick")

        self.assertEqual(dispatch.call_count, 2)
        self.assertEqual(focus.call_count, 2)
        self.assertEqual(verify.call_count, 2)

    def test_retry_refocuses_and_revalidates_before_its_second_dispatch(self) -> None:
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        events: list[str] = []
        with (
            patch.object(
                zombie_click,
                "focus_game_window",
                side_effect=lambda _: events.append("focus"),
            ),
            patch.object(
                zombie_click,
                "ensure_unchanged_game_window",
                side_effect=lambda _: events.append("verify"),
            ),
            patch.object(
                zombie_click,
                "try_click_backend",
                side_effect=[(False, "unavailable"), (True, "")],
            ),
            patch.object(zombie_click, "wait_after_click"),
        ):
            zombie_click.perform_click(10, 20, "cgclick", bounds)

        self.assertEqual(events, ["focus", "verify", "focus", "verify"])

    def test_perform_click_does_not_repeat_a_successful_dispatch(self) -> None:
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        with (
            patch.object(zombie_click, "focus_game_window"),
            patch.object(zombie_click, "ensure_unchanged_game_window"),
            patch.object(zombie_click, "try_click_backend", return_value=(True, "")) as dispatch,
            patch.object(zombie_click, "wait_after_click"),
        ):
            zombie_click.perform_click(10, 20, "cgclick", bounds)

        dispatch.assert_called_once_with("cgclick", 10, 20)


    def test_json_output_remains_unprefixed_for_machine_parsing(self) -> None:
        output = io.StringIO()
        with redirect_stdout(output):
            zombie_click.print_json({"ready": True}, True)

        self.assertEqual(output.getvalue(), '{"ready": true}\n')

    def test_each_line_of_console_output_gets_an_hh_mm_ss_prefix(self) -> None:
        output = io.StringIO()
        with redirect_stdout(output):
            zombie_click.print("first line\nsecond line")

        self.assertRegex(
            output.getvalue(),
            r"^\d{2}:\d{2}:\d{2} first line\n\d{2}:\d{2}:\d{2} second line\n$",
        )


    def test_perform_dismiss_click_waits_half_a_second_between_taps(self) -> None:
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        with (
            patch.object(zombie_click, "perform_click", return_value="cgclick") as click,
            patch.object(zombie_click.time, "sleep") as sleep,
        ):
            self.assertEqual(zombie_click.perform_dismiss_click(10, 20, "cgclick", bounds), "cgclick")

        self.assertEqual(click.call_args_list, [
            call(256, 454, "cgclick", bounds, False),
            call(10, 20, "cgclick", bounds, False, zombie_click.DISMISS_POST_ACTION_MIN_SECONDS),
        ])
        sleep.assert_called_once_with(0.5)

    def test_perform_reward_click_waits_half_a_second(self) -> None:
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        with (
            patch.object(zombie_click, "perform_click", return_value="cgclick") as click,
            patch.object(zombie_click.time, "sleep") as sleep,
        ):
            self.assertEqual(zombie_click.perform_reward_click(10, 20, "cgclick", bounds), "cgclick")

        click.assert_called_once_with(10, 20, "cgclick", bounds, False, 0.5)
        sleep.assert_not_called()


    def test_generic_reward_actions_use_the_project_reward_interval(self) -> None:
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        click_args = zombie_click.build_parser().parse_args(["click", "patrol_claim"])
        seq_args = zombie_click.build_parser().parse_args(["seq", "patrol_claim", "--times", "2", "--interval", "0"])
        with (
            patch.object(zombie_click, "prepare_command_bounds", return_value=bounds),
            patch.object(zombie_click, "perform_reward_click", return_value="cgclick") as reward_click,
            patch.object(zombie_click, "perform_click", return_value="cgclick") as click,
            patch.object(zombie_click, "sleep_between"),
        ):
            self.assertEqual(zombie_click.command_click(click_args), 0)
            self.assertEqual(zombie_click.command_seq(seq_args), 0)

        self.assertEqual(reward_click.call_count, 3)
        click.assert_not_called()
        self.assertTrue(
            {"patrol_claim", "quick_patrol", "ad_close_top", "journey_gold_claim", "shop_gold_free"}
            <= zombie_click.REWARD_ACTION_NAMES
        )

    def test_generic_bottom_tabs_use_the_extended_tab_interval(self) -> None:
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        args = zombie_click.build_parser().parse_args(["click", "journey_tab"])
        with (
            patch.object(zombie_click, "prepare_command_bounds", return_value=bounds),
            patch.object(zombie_click, "perform_tab_click", return_value="cgclick") as tab_click,
            patch.object(zombie_click, "perform_click", return_value="cgclick") as click,
        ):
            self.assertEqual(zombie_click.command_click(args), 0)

        tab_click.assert_called_once()
        click.assert_not_called()
        self.assertIn("journey_tab", zombie_click.BOTTOM_TAB_ACTION_NAMES)

    def test_perform_tab_click_adds_half_second_after_normal_click_wait(self) -> None:
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        with (
            patch.object(zombie_click, "perform_click", return_value="cgclick") as click,
            patch.object(zombie_click.random, "uniform", return_value=zombie_click.POST_CLICK_WAIT_MIN),
            patch.object(zombie_click.time, "sleep") as sleep,
        ):
            self.assertEqual(zombie_click.perform_tab_click(10, 20, "cgclick", bounds), "cgclick")

        click.assert_called_once_with(10, 20, "cgclick", bounds, False)
        sleep.assert_called_once_with(zombie_click.POST_CLICK_WAIT_MIN + zombie_click.TAB_POST_CLICK_EXTRA_SECONDS)

    def test_named_action_applies_only_its_configured_business_wait(self) -> None:
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        with (
            patch.object(zombie_click, "perform_click", return_value="cgclick"),
            patch.object(zombie_click, "sleep_between") as wait,
        ):
            zombie_click.perform_action("mail_entry", 10, 20, "cgclick", bounds, {"mail_entry": 0.3})
            zombie_click.perform_action("mail_menu_dismiss", 10, 20, "cgclick", bounds, {"mail_entry": 0.3})

        wait.assert_called_once_with(0.3)

    def test_waits_reduce_configured_intervals_and_click_pacing(self) -> None:
        with patch.object(zombie_click.time, "sleep") as sleep:
            zombie_click.sleep_between(3.0)
            zombie_click.sleep_between(1.0)
            zombie_click.sleep_between(0.3)
            zombie_click.wait_after_click()

        self.assertEqual(sleep.call_args_list[0].args, (2.5,))
        self.assertEqual(sleep.call_args_list[1].args, (0.5,))
        self.assertEqual(sleep.call_args_list[2].args, (0.5,))
        post_click_wait = sleep.call_args_list[3].args[0]
        self.assertGreaterEqual(post_click_wait, 0.8)
        self.assertLessEqual(post_click_wait, 1.0)

    def test_business_wait_defaults_are_capped_except_ad_wait(self) -> None:
        parser = zombie_click.build_parser()
        expected = {
            "patrol-ads-batch": {"ad_wait": 33.0, "reward_wait": 0.5},
            "patrol-full-from-home": {
                "panel_wait": 0.3, "claim_wait": 0.3, "dismiss_wait": 0.3,
                "quick_reward_wait": 0.3, "quick_between": 0.3, "ad_wait": 33.0,
                "ad_close_wait": 0.5, "ad_between": 0.5, "close_wait": 0.3,
            },
            "patrol-ads-from-home": {"panel_wait": 0.3, "ad_wait": 33.0, "reward_wait": 0.5},
            "patrol-quick-batch": {"reward_wait": 0.3},
            "mail-claim": {"reward_wait": 0.3},
            "calendar-claim": {"reward_wait": 0.3},
            "welfare-claim": {"reward_wait": 0.3},
            "legion-daily-rewards": {"sweep_reward_wait": 0.3, "reward_page_wait": 0.3},
            "legion-reward-claims": {"sweep_reward_wait": 0.3, "reward_page_wait": 0.3},
            "legion-sweep-batch": {"reward_wait": 0.3},
        }
        for command, values in expected.items():
            required_times = {"patrol-quick-batch", "legion-sweep-batch"}
            args = parser.parse_args([command] + (["--times", "1"] if command in required_times else []))
            for name, value in values.items():
                self.assertEqual(getattr(args, name), value, (command, name))

    def test_default_patrol_ad_wait_is_33_seconds(self) -> None:
        parser = zombie_click.build_parser()
        for command in ("patrol-ads-batch", "patrol-full-from-home", "patrol-ads-from-home"):
            args = parser.parse_args([command])
            self.assertEqual(args.ad_wait, 33.0)

    def test_reward_cycle_dispatches_claim_and_two_dismissals_in_order(self) -> None:
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        events = []
        common = zombie_click._common

        def deliver(_backend, x, y):
            events.append(("click", x, y))
            return True, ""

        with (
            patch.object(common, "input_preflight", return_value=("session", 0, "")),
            patch.object(common, "try_click_backend", side_effect=deliver),
            patch.object(common, "_wait", side_effect=lambda seconds: events.append(("wait", seconds))),
        ):
            common.run_reward_claim_cycle(
                claim_point=(340, 500),
                dismiss_point=(252, 853),
                bounds=bounds,
                backend_name="cgclick",
            )

        self.assertEqual(events, [
            ("click", 340, 500), ("wait", 0.5),
            ("click", 256, 454), ("wait", 0.5),
            ("click", 252, 853), ("wait", 0.2),
        ])

    def test_each_real_click_refocuses_before_verifying_and_dispatching(self) -> None:
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        events: list[str] = []
        with (
            patch.object(
                zombie_click,
                "focus_game_window",
                side_effect=lambda _: events.append("focus"),
            ),
            patch.object(
                zombie_click,
                "ensure_unchanged_game_window",
                side_effect=lambda _: events.append("verify"),
            ),
            patch.object(
                zombie_click,
                "try_click_backend",
                side_effect=lambda *_: (events.append("click"), (True, ""))[1],
            ),
            patch.object(zombie_click, "wait_after_click"),
        ):
            zombie_click.perform_click(10, 20, "cgclick", bounds)

        self.assertEqual(events, ["focus", "verify", "click"])

    def test_session_reuses_a_verified_window_for_three_safe_clicks_then_audits(self) -> None:
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        zombie_click.start_input_session()
        zombie_click.bind_input_session(bounds)
        try:
            with (
                patch.object(zombie_click, "focus_game_window") as focus,
                patch.object(zombie_click, "ensure_unchanged_game_window") as verify,
                patch.object(zombie_click, "try_click_backend", return_value=(True, "")),
                patch.object(zombie_click, "wait_after_click"),
            ):
                for _ in range(3):
                    zombie_click.perform_click(10, 20, "cgclick", bounds)
                zombie_click.perform_click(10, 20, "cgclick", bounds)
        finally:
            zombie_click.end_input_session()

        focus.assert_not_called()
        verify.assert_called_once_with(bounds)


    def test_input_session_logs_lifecycle_and_bound_identity(self) -> None:
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        output = io.StringIO()
        with redirect_stdout(output):
            zombie_click.start_input_session()
            zombie_click.bind_input_session(bounds)
            try:
                with (
                    patch.object(zombie_click, "try_click_backend", return_value=(True, "")),
                    patch.object(zombie_click, "wait_after_click"),
                ):
                    zombie_click.perform_click(10, 20, "cgclick", bounds)
            finally:
                zombie_click.end_input_session()

        log = output.getvalue()
        session_id = str(os.getpid())
        self.assertIn(f"input-session: start id={session_id}", log)
        self.assertIn(
            f"input-session: bind id={session_id} bounds=(WeChat,com.tencent.xinWeChat,2,33,508,949)",
            log,
        )
        self.assertIn(f"input-session: end id={session_id}", log)

    def test_legion_reward_claims_runs_the_full_foreign_challenge_route(self) -> None:
        args = zombie_click.build_parser().parse_args(["legion-reward-claims"])
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        clicks: list[tuple[int, int]] = []
        waits: list[float] = []
        with (
            patch.object(zombie_click, "prepare_command_bounds", return_value=bounds),
            patch.object(
                zombie_click,
                "perform_click",
                side_effect=lambda x, y, *_: (clicks.append((x, y)), "cgclick")[1],
            ),
            patch.object(zombie_click, "sleep_between", side_effect=waits.append),
        ):
            self.assertEqual(zombie_click.command_legion_reward_claims(args), 0)

        self.assertEqual(
            clicks,
            [
                zombie_click.scale_point(zombie_click.ACTIONS["legion_tab"], bounds),
                zombie_click.scale_point(zombie_click.ACTIONS["legion_foreign_challenge"], bounds),
                zombie_click.scale_point(zombie_click.ACTIONS["legion_sweep"], bounds),
                zombie_click.scale_point(zombie_click.ACTIONS["legion_sweep_confirm"], bounds),
                zombie_click.scale_point(zombie_click.ACTIONS["reward_reveal"], bounds),
                zombie_click.scale_point(zombie_click.ACTIONS["legion_reward_popup_dismiss"], bounds),
                zombie_click.scale_point(zombie_click.ACTIONS["legion_sweep"], bounds),
                zombie_click.scale_point(zombie_click.ACTIONS["legion_sweep_confirm"], bounds),
                zombie_click.scale_point(zombie_click.ACTIONS["reward_reveal"], bounds),
                zombie_click.scale_point(zombie_click.ACTIONS["legion_reward_popup_dismiss"], bounds),
                zombie_click.scale_point(zombie_click.ACTIONS["legion_reward_left"], bounds),
                zombie_click.scale_point(zombie_click.ACTIONS["legion_reward_claim_top"], bounds),
                zombie_click.scale_point(zombie_click.ACTIONS["reward_reveal"], bounds),
                zombie_click.scale_point(zombie_click.ACTIONS["reward_dismiss"], bounds),
                zombie_click.scale_point(zombie_click.ACTIONS["legion_personal_reward_tab"], bounds),
                zombie_click.scale_point(zombie_click.ACTIONS["legion_personal_reward_claim_top"], bounds),
                zombie_click.scale_point(zombie_click.ACTIONS["reward_reveal"], bounds),
                zombie_click.scale_point(zombie_click.ACTIONS["reward_dismiss"], bounds),
                zombie_click.scale_point(zombie_click.ACTIONS["legion_reward_panel_close"], bounds),
                zombie_click.scale_point(zombie_click.ACTIONS["legion_foreign_challenge_back"], bounds),
            ],
        )
        self.assertEqual(waits, [0.3, 0.3, 0.3, 0.3, 0.3])

    def test_legion_reward_claims_rejects_row_selection_flags(self) -> None:
        with self.assertRaises(SystemExit):
            zombie_click.build_parser().parse_args(["legion-reward-claims", "--rows", "1"])

    def test_legion_daily_rewards_delegates_full_foreign_challenge_route_after_daily_cut(self) -> None:
        args = zombie_click.build_parser().parse_args(["legion-daily-rewards"])
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        clicks: list[tuple[int, int]] = []
        with (
            patch.object(zombie_click, "prepare_command_bounds", return_value=bounds),
            patch.object(
                zombie_click,
                "perform_click",
                side_effect=lambda x, y, *_: (clicks.append((x, y)), "cgclick")[1],
            ),
            patch.object(zombie_click, "sleep_between"),
            patch.object(zombie_click, "command_legion_reward_claims", return_value=0) as claims,
            patch.object(zombie_click._legion, "command_legion_shop_purchases", return_value=0) as shop,
            patch.object(zombie_click._legion, "command_legion_journey_gifts", return_value=0) as gifts,
            patch.object(zombie_click._legion, "command_legion_glory_battlefield", return_value=0),
            patch.object(zombie_click._legion, "command_legion_beast_hunt", return_value=0),
        ):
            self.assertEqual(zombie_click.command_legion_daily_rewards(args), 0)

        point = lambda name: zombie_click.scale_point(zombie_click.ACTIONS[name], bounds)
        self.assertEqual(
            clicks,
            [
                point("legion_tab"),
                point("legion_daily_cut"),
                point("legion_cut_once"),
                point("reward_reveal"),
                point("reward_dismiss"),
                point("legion_modal_close"),
            ],
        )
        delegated = claims.call_args.args[0]
        self.assertIs(delegated.mock_bounds, bounds)
        self.assertEqual(delegated.sweep_times, args.sweep_times)
        self.assertIsNone(delegated.from_task)
        self.assertFalse(delegated.fit)
        self.assertEqual(delegated.confirm_wait, args.confirm_wait)
        gifts.assert_called_once()
        self.assertIs(gifts.call_args.args[0].mock_bounds, bounds)
        shop.assert_called_once()
        self.assertIs(shop.call_args.args[0].mock_bounds, bounds)

    def test_cgclick_cache_paths_are_stable(self) -> None:
        self.assertEqual(zombie_click.CGCLICK_BIN_PATH.parent, zombie_click.CGCLICK_CACHE_DIR)
        self.assertEqual(zombie_click.CGCLICK_BIN_PATH.name, "zombie_cgclick")

    def test_patrol_ad_waits_before_reward_dismiss(self) -> None:
        args = zombie_click.build_parser().parse_args(
            [
                "patrol-full-from-home",
                "--quick-times",
                "0",
                "--ad-times",
                "1",
                "--no-fit",
                "--panel-wait",
                "0",
                "--claim-wait",
                "0",
                "--dismiss-wait",
                "0",
                "--quick-between",
                "0",
                "--ad-wait",
                "0",
                "--ad-close-wait",
                "1.25",
                "--ad-reward-wait",
                "2.5",
                "--ad-between",
                "0",
                "--close-wait",
                "0",
            ]
        )
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        events: list[object] = []
        with (
            patch.object(zombie_click, "get_bounds", return_value=bounds),
            patch.object(
                zombie_click,
                "front_window_snapshot",
                return_value=self.game_snapshot("向僵尸开炮"),
            ),
            patch.object(
                zombie_click,
                "perform_click",
                side_effect=lambda x, y, *_: (events.append(("click", x, y)), "system-events")[1],
            ) as click,
            patch.object(
                zombie_click,
                "sleep_between",
                side_effect=lambda value: events.append(("sleep", value)),
            ),
            patch.object(
                zombie_click,
                "ensure_game_ready_after_ad",
                side_effect=lambda _: events.append("ready"),
            ),
        ):
            self.assertEqual(zombie_click.command_patrol_full_from_home(args), 0)

        ad_closed = events.index(("click", *zombie_click.scale_point(zombie_click.ACTIONS["ad_close_top"], bounds)))
        ready = events.index("ready")
        self.assertLess(ad_closed, ready)
        first_reward_dismiss_after_ready = next(
            index
            for index, event in enumerate(events[ready + 1 :], start=ready + 1)
            if event == ("click", *zombie_click.scale_point(zombie_click.ACTIONS["reward_dismiss"], bounds))
        )
        self.assertLess(ready, first_reward_dismiss_after_ready)
        self.assertEqual(click.call_count, 9)

    def test_patrol_ad_readiness_failure_stops_before_reward_dismiss(self) -> None:
        args = zombie_click.build_parser().parse_args(
            [
                "patrol-full-from-home",
                "--quick-times",
                "0",
                "--ad-times",
                "1",
                "--no-fit",
                "--panel-wait",
                "0",
                "--claim-wait",
                "0",
                "--dismiss-wait",
                "0",
                "--quick-between",
                "0",
                "--ad-wait",
                "0",
                "--ad-close-wait",
                "0",
                "--ad-reward-wait",
                "0",
                "--ad-between",
                "0",
                "--close-wait",
                "0",
            ]
        )
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        clicks: list[tuple[int, int]] = []
        with (
            patch.object(zombie_click, "get_bounds", return_value=bounds),
            patch.object(
                zombie_click,
                "front_window_snapshot",
                return_value=self.game_snapshot("向僵尸开炮"),
            ),
            patch.object(
                zombie_click,
                "perform_click",
                side_effect=lambda x, y, *_: (clicks.append((x, y)), "system-events")[1],
            ),
            patch.object(zombie_click, "sleep_between"),
            patch.object(
                zombie_click,
                "ensure_game_ready_after_ad",
                side_effect=zombie_click.ClickError("ad still open"),
            ),
        ):
            with self.assertRaisesRegex(zombie_click.ClickError, "ad still open"):
                zombie_click.command_patrol_full_from_home(args)

        reward_dismiss = zombie_click.scale_point(zombie_click.ACTIONS["reward_dismiss"], bounds)
        ad_close_lower = zombie_click.scale_point(zombie_click.ACTIONS["ad_close_lower"], bounds)
        self.assertEqual(clicks.count(reward_dismiss), 1)
        self.assertNotIn(ad_close_lower, clicks)

    def test_post_ad_readiness_polls_until_the_calibrated_game_returns(self) -> None:
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        with (
            patch.object(
                zombie_click,
                "front_window_snapshot",
                side_effect=[
                    self.game_snapshot("广告"),
                    self.game_snapshot("向僵尸开炮"),
                ],
            ),
            patch.object(zombie_click.time, "monotonic", side_effect=[0.0, 0.2]),
            patch.object(zombie_click.time, "sleep") as sleep,
        ):
            zombie_click.ensure_game_ready_after_ad(bounds, timeout=2.0, interval=0.2)

        sleep.assert_called_once_with(0.2)

    def test_post_ad_readiness_waits_for_calibrated_geometry_to_return(self) -> None:
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        restored = self.game_snapshot("向僵尸开炮")
        shifted = dict(restored, x=1)
        with (
            patch.object(zombie_click, "front_window_snapshot", side_effect=[shifted, restored]),
            patch.object(zombie_click.time, "monotonic", side_effect=[0.0, 0.2]),
            patch.object(zombie_click.time, "sleep") as sleep,
        ):
            zombie_click.ensure_game_ready_after_ad(bounds, timeout=2.0, interval=0.2)

        sleep.assert_called_once_with(0.2)

    def test_post_ad_readiness_raises_typed_error_after_deadline(self) -> None:
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        with (
            patch.object(zombie_click, "front_window_snapshot", return_value=self.game_snapshot("广告")),
            patch.object(zombie_click.time, "monotonic", side_effect=[0.0, 2.1]),
            patch.object(zombie_click.time, "sleep"),
        ):
            with self.assertRaises(zombie_click.AdReturnError):
                zombie_click.ensure_game_ready_after_ad(bounds, timeout=2.0, interval=0.2)

    def test_focus_raises_and_accepts_the_game_window(self) -> None:
        with (
            patch.object(
                zombie_click,
                "run_osascript",
                return_value="WeChat\tcom.tencent.xinWeChat\t2\t33\t508\t949",
            ) as osascript,
            patch.object(
                zombie_click,
                "front_window_snapshot",
                return_value=self.game_snapshot("向僵尸开炮"),
            ),
        ):
            self.assertEqual(zombie_click.focus_game_window_at_start().width, 508)

        self.assertIn('perform action "AXRaise"', osascript.call_args.args[0])
        self.assertIn('attribute "AXMain"', osascript.call_args.args[0])

    def test_each_click_focuses_only_the_calibrated_game_window(self) -> None:
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        with (
            patch.object(
                zombie_click,
                "run_osascript",
                return_value="WeChat\tcom.tencent.xinWeChat\t2\t33\t508\t949",
            ) as osascript,
            patch.object(
                zombie_click,
                "front_window_snapshot",
                return_value=self.game_snapshot("向僵尸开炮"),
            ),
        ):
            zombie_click.focus_game_window(bounds)

        self.assertIn("((item 1 of p) as integer) = 2", osascript.call_args.args[0])

    def test_focus_rejects_a_normal_wechat_window(self) -> None:
        with (
            patch.object(
                zombie_click,
                "run_osascript",
                return_value="WeChat\tcom.tencent.xinWeChat\t2\t33\t508\t949",
            ),
            patch.object(
                zombie_click,
                "front_window_snapshot",
                return_value=self.game_snapshot("微信"),
            ),
        ):
            with self.assertRaisesRegex(zombie_click.ClickError, "did not become frontmost"):
                zombie_click.focus_game_window_at_start()

    def test_focus_accepts_the_game_window_before_a_later_geometry_fit(self) -> None:
        with (
            patch.object(
                zombie_click,
                "run_osascript",
                return_value="WeChat\tcom.tencent.xinWeChat\t2\t33\t690\t600",
            ),
            patch.object(
                zombie_click,
                "front_window_snapshot",
                return_value=self.game_snapshot("向僵尸开炮", width=690, height=600),
            ),
        ):
            bounds = zombie_click.focus_game_window_at_start()

        self.assertEqual((bounds.width, bounds.height), (690, 600))

    def test_daily_rewards_command_handler_is_available(self) -> None:
        self.assertTrue(hasattr(zombie_click, "command_daily_rewards"))

    def test_calendar_claim_clicks_entry_gift_dismiss_and_close(self) -> None:
        args = zombie_click.build_parser().parse_args(["calendar-claim"])
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        clicks: list[tuple[int, int]] = []
        with (
            patch.object(zombie_click, "prepare_command_bounds", return_value=bounds),
            patch.object(
                zombie_click,
                "perform_click",
                side_effect=lambda x, y, *_: (clicks.append((x, y)), "cgclick")[1],
            ),
            patch.object(zombie_click, "sleep_between"),
        ):
            self.assertEqual(zombie_click.command_calendar_claim(args), 0)

        point = lambda name: zombie_click.scale_point(zombie_click.ACTIONS[name], bounds)
        self.assertEqual(clicks, [point("calendar_top"), point("calendar_gift"), point("reward_reveal"), point("reward_dismiss"), point("calendar_close")])

    def test_welfare_claim_drags_menu_then_clicks_free_popup_and_back(self) -> None:
        args = zombie_click.build_parser().parse_args(["welfare-claim"])
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        clicks: list[tuple[int, int]] = []
        with (
            patch.object(zombie_click, "prepare_command_bounds", return_value=bounds),
            patch.object(
                zombie_click,
                "perform_click",
                side_effect=lambda x, y, *_: (clicks.append((x, y)), "cgclick")[1],
            ),
            patch.object(zombie_click, "focus_game_window"),
            patch.object(zombie_click, "ensure_unchanged_game_window"),
            patch.object(zombie_click, "drag_cgclick_bin") as drag,
            patch.object(zombie_click, "sleep_between"),
        ):
            self.assertEqual(zombie_click.command_welfare_claim(args), 0)

        point = lambda name: zombie_click.scale_point(zombie_click.ACTIONS[name], bounds)
        drag.assert_called_once_with(
            *point("welfare_menu_drag_start"),
            *point("welfare_menu_drag_end"),
        )
        self.assertEqual(
            clicks,
            [point("welfare_entry"), point("reward_reveal"), point("welfare_reward_popup_dismiss"), point("back_bottom_left")],
        )

    def test_daily_rewards_runs_all_phases_in_order_with_shared_bounds(self) -> None:
        args = argparse.Namespace(
            mock_bounds=None,
            fit=True,
            dry_run=False,
            backend="cgclick",
            mechanical_shock_skip_animation_state="checked",
            mechanical_shock_task_claims=0,
            mechanical_shock_mech_fight_claim_state="claimed",
            pass_free_claim_state="claimed",
            pass_work_plan_sign_state="claimed",
            armed_skip_animation_state="checked",
            armed_free_draw_state="claimed",
            armed_task_claims=0,
            mimic_skip_animation_state="checked",
            mimic_free_draw_state="claimed",
            mimic_task_claims=0,
            mimic_one_click_claim_state="claimed",
        )
        bounds = zombie_click.Bounds("WeChat", "com.tencent.xinWeChat", 2, 33, 508, 949)
        phases: list[tuple[str, zombie_click.Bounds]] = []
        with (
            patch.object(zombie_click, "command_lucky_star", side_effect=lambda args: phases.append(("lucky_star", args.mock_bounds))),
            patch.object(zombie_click, "command_auction_king", side_effect=lambda args: phases.append(("auction_king", args.mock_bounds))),
            patch.object(zombie_click, "front_window_snapshot", return_value=self.game_snapshot("向僵尸开炮")),
            patch.object(zombie_click, "fit_game_window", return_value=bounds),
            patch.object(zombie_click._daily, "bind_input_session") as bind_session,
            patch.object(
                zombie_click,
                "command_patrol_full_from_home",
                side_effect=lambda phase_args: phases.append(("patrol", phase_args.mock_bounds)),
            ),
            patch.object(
                zombie_click,
                "command_battle_pass_daily",
                side_effect=lambda phase_args: phases.append(("battle_pass", phase_args.mock_bounds)),
            ),
            patch.object(
                zombie_click,
                "command_mechanical_shock",
                side_effect=lambda phase_args: phases.append(("mechanical_shock", phase_args.mock_bounds)),
            ),
            patch.object(
                zombie_click,
                "command_armed_descent",
                side_effect=lambda phase_args: phases.append(("armed_descent", phase_args.mock_bounds)),
            ),
            patch.object(
                zombie_click,
                "command_mimic_card_library",
                side_effect=lambda phase_args: phases.append(("mimic_card_library", phase_args.mock_bounds)),
            ),
            patch.object(
                zombie_click,
                "command_calendar_claim",
                side_effect=lambda phase_args: phases.append(("calendar", phase_args.mock_bounds)),
            ),
            patch.object(
                zombie_click,
                "command_welfare_claim",
                side_effect=lambda phase_args: phases.append(("welfare", phase_args.mock_bounds)),
            ),
            patch.object(
                zombie_click,
                "command_mail_claim",
                side_effect=lambda phase_args: phases.append(("mail", phase_args.mock_bounds)),
            ),
            patch.object(
                zombie_click,
                "command_home_elite",
                side_effect=lambda phase_args: phases.append(("home_elite", phase_args.mock_bounds)),
            ),
            patch.object(
                zombie_click,
                "command_legion_daily_rewards",
                side_effect=lambda phase_args: phases.append(("legion", phase_args.mock_bounds)),
            ),
            patch.object(
                zombie_click,
                "command_journey_daily_rewards",
                side_effect=lambda phase_args: phases.append(("journey", phase_args.mock_bounds)),
            ),
            patch.object(
                zombie_click,
                "command_base_training_hall",
                side_effect=lambda phase_args: phases.append(("base", phase_args.mock_bounds)),
            ),
            patch.object(
                zombie_click,
                "command_shop_training_hall",
                side_effect=lambda phase_args: phases.append(("shop", phase_args.mock_bounds)),
            ),
        ):
            self.assertEqual(zombie_click.command_daily_rewards(args), 0)

        self.assertEqual(
            phases,
            [
                ("patrol", bounds), ("lucky_star", bounds), ("auction_king", bounds), ("mechanical_shock", bounds), ("armed_descent", bounds),
                ("mimic_card_library", bounds), ("battle_pass", bounds), ("calendar", bounds), ("welfare", bounds),
                ("mail", bounds), ("home_elite", bounds), ("legion", bounds), ("journey", bounds),
                ("base", bounds), ("shop", bounds),
            ],
        )
        bind_session.assert_called_once_with(bounds)

    def test_daily_rewards_from_step_three_skips_patrol_and_calendar(self) -> None:
        args = zombie_click.build_parser().parse_args(
            ["--mock-bounds", "2,33,508,949", "daily-rewards", "--from-step", "3", "--dry-run"]
        )
        phases: list[str] = []
        with (
            patch.object(zombie_click, "command_patrol_full_from_home") as patrol,
            patch.object(zombie_click, "command_calendar_claim") as calendar,
            patch.object(
                zombie_click,
                "command_welfare_claim",
                side_effect=lambda _: phases.append("welfare"),
            ),
            patch.object(
                zombie_click,
                "command_mail_claim",
                side_effect=lambda _: phases.append("mail"),
            ),
            patch.object(
                zombie_click,
                "command_legion_daily_rewards",
                side_effect=lambda _: phases.append("legion"),
            ),
            patch.object(
                zombie_click,
                "command_journey_daily_rewards",
                side_effect=lambda _: phases.append("journey"),
            ),
            patch.object(
                zombie_click,
                "command_base_training_hall",
                side_effect=lambda _: phases.append("base"),
            ),
            patch.object(
                zombie_click,
                "command_shop_training_hall",
                side_effect=lambda _: phases.append("shop"),
            ),
            patch("builtins.print") as print_mock,
        ):
            self.assertEqual(zombie_click.command_daily_rewards(args), 0)

        patrol.assert_not_called()
        calendar.assert_not_called()
        self.assertEqual(phases, ["welfare", "mail", "legion", "journey", "base", "shop"])
        summary = "\n".join(str(call.args[0]) for call in print_mock.call_args_list)
        self.assertIn("patrol=skipped", summary)
        self.assertIn("calendar=skipped", summary)

    def test_daily_rewards_from_step_defaults_to_one(self) -> None:
        args = zombie_click.build_parser().parse_args(["daily-rewards"])
        self.assertEqual(args.from_step, 1)

    def test_daily_rewards_from_step_rejects_out_of_range_values(self) -> None:
        for value in ("0", "9"):
            with self.subTest(value=value), self.assertRaises(SystemExit):
                zombie_click.build_parser().parse_args(["daily-rewards", "--from-step", value])

    def test_daily_rewards_continues_after_a_recovered_calendar_failure(self) -> None:
        args = argparse.Namespace(
            mock_bounds=zombie_click.Bounds("MOCK", "mock", 2, 33, 508, 949),
            dry_run=True,
            backend="cgclick",
        )
        with (
            patch.object(zombie_click, "command_patrol_full_from_home", return_value=0),
            patch.object(
                zombie_click,
                "command_calendar_claim",
                side_effect=zombie_click.ClickDeliveryError("calendar delivery failed"),
            ),
            patch.object(zombie_click, "recover_phase", return_value=None, create=True) as recover,
            patch.object(zombie_click, "command_welfare_claim", return_value=0) as welfare,
            patch.object(zombie_click, "command_mail_claim", return_value=0),
            patch.object(zombie_click, "command_legion_daily_rewards", return_value=0),
        ):
            self.assertEqual(zombie_click.command_daily_rewards(args), 0)

        recover.assert_called_once()
        welfare.assert_called_once()

    def test_daily_rewards_stops_after_window_state_failure(self) -> None:
        args = argparse.Namespace(
            mock_bounds=zombie_click.Bounds("MOCK", "mock", 2, 33, 508, 949),
            dry_run=True,
            backend="cgclick",
        )
        with (
            patch.object(
                zombie_click,
                "command_patrol_full_from_home",
                side_effect=zombie_click.WindowStateError("wrong app"),
            ),
            patch.object(zombie_click, "command_calendar_claim") as calendar,
        ):
            with self.assertRaisesRegex(zombie_click.WindowStateError, "wrong app"):
                zombie_click.command_daily_rewards(args)

        calendar.assert_not_called()

    def test_daily_rewards_reports_completed_and_skipped_phases_before_reraising_fatal_error(self) -> None:
        args = argparse.Namespace(
            mock_bounds=zombie_click.Bounds("MOCK", "mock", 2, 33, 508, 949),
            dry_run=True,
            backend="cgclick",
        )
        with (
            patch.object(zombie_click, "command_patrol_full_from_home", return_value=0),
            patch.object(
                zombie_click,
                "command_calendar_claim",
                side_effect=zombie_click.WindowStateError("wrong app"),
            ),
            patch.object(zombie_click, "command_welfare_claim"),
            patch.object(zombie_click, "command_mail_claim"),
            patch.object(zombie_click, "command_legion_daily_rewards"),
            patch("builtins.print") as print_mock,
        ):
            with self.assertRaisesRegex(zombie_click.WindowStateError, "wrong app"):
                zombie_click.command_daily_rewards(args)

        printed = "\n".join(str(call.args[0]) for call in print_mock.call_args_list)
        self.assertIn("patrol=completed", printed)
        self.assertIn("calendar=fatal_failure", printed)
        self.assertIn("welfare=skipped", printed)

    def test_daily_rewards_prints_partial_when_a_phase_recovers(self) -> None:
        args = argparse.Namespace(
            mock_bounds=zombie_click.Bounds("MOCK", "mock", 2, 33, 508, 949),
            dry_run=True,
            backend="cgclick",
        )
        with (
            patch.object(
                zombie_click,
                "command_patrol_full_from_home",
                side_effect=zombie_click.ClickDeliveryError("delivery failed"),
            ),
            patch.object(zombie_click, "recover_phase", return_value=None),
            patch.object(zombie_click, "command_calendar_claim", return_value=0),
            patch.object(zombie_click, "command_welfare_claim", return_value=0),
            patch.object(zombie_click, "command_mail_claim", return_value=0),
            patch.object(zombie_click, "command_legion_daily_rewards", return_value=0),
            patch("builtins.print") as print_mock,
        ):
            self.assertEqual(zombie_click.command_daily_rewards(args), 0)

        self.assertTrue(any("daily rewards partial" in str(call.args[0]) for call in print_mock.call_args_list))
