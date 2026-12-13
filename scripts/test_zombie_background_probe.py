import io
import json
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

from scripts import zombie_background_probe as probe
from scripts.zombie_background_probe import NATIVE_SOURCE, ProbeError, select_game_window


class SelectGameWindowTests(unittest.TestCase):
    def test_selects_one_visible_calibrated_game_window(self):
        windows = [
            {
                "pid": 42,
                "bundle": "com.tencent.xinWeChat",
                "title": "向僵尸开炮",
                "x": 2,
                "y": 33,
                "width": 508,
                "height": 949,
                "window_id": 812,
                "onscreen": True,
                "minimized_known": True,
                "minimized": False,
            }
        ]

        self.assertEqual(select_game_window(windows), windows[0])

    def test_rejects_missing_or_ambiguous_game_window(self):
        candidate = {
            "pid": 42,
            "bundle": "com.tencent.xinWeChat",
            "title": "向僵尸开炮",
            "x": 2,
            "y": 33,
            "width": 508,
            "height": 949,
            "window_id": 812,
            "onscreen": True,
            "minimized_known": True,
            "minimized": False,
        }

        with self.assertRaises(ProbeError):
            select_game_window([])
        with self.assertRaises(ProbeError):
            select_game_window([candidate, {**candidate, "window_id": 813}])
        with self.assertRaises(ProbeError):
            select_game_window([candidate, {**candidate, "window_id": 0}])

    def test_rejects_bad_geometry_unmatched_window_and_minimized_target(self):
        candidate = {
            "pid": 42,
            "bundle": "com.tencent.xinWeChat",
            "title": "向僵尸开炮",
            "x": 2,
            "y": 33,
            "width": 508,
            "height": 949,
            "window_id": 812,
            "onscreen": True,
            "minimized_known": True,
            "minimized": False,
        }

        for changes in (
            {"width": 100},
            {"window_id": 0},
            {"minimized": True},
            {"minimized_known": False, "minimized": None},
            {"minimized_known": False},
            {"bundle": "com.example.other"},
            {"title": "微信"},
        ):
            with self.subTest(changes=changes), self.assertRaises(ProbeError):
                select_game_window([{**candidate, **changes}])

    def test_accepts_offscreen_window_only_when_ax_confirms_not_minimized(self):
        candidate = {
            "pid": 42,
            "bundle": "com.tencent.xinWeChat",
            "title": "向僵尸开炮",
            "x": 2,
            "y": 33,
            "width": 508,
            "height": 949,
            "window_id": 812,
            "cg_matches": 1,
            "onscreen": False,
            "minimized_known": True,
            "minimized": False,
        }
        self.assertEqual(select_game_window([candidate]), candidate)

    def test_native_probe_posts_only_to_pid_without_global_mouse_or_focus_calls(self):
        self.assertIn("CGEventPostToPid", NATIVE_SOURCE)
        self.assertNotRegex(NATIVE_SOURCE, r"\bCGEventPost\s*\(")
        self.assertNotIn("kCGHIDEventTap", NATIVE_SOURCE)
        self.assertNotIn("CGWarpMouseCursorPosition", NATIVE_SOURCE)
        self.assertNotIn("AXRaise", NATIVE_SOURCE)
        self.assertNotRegex(
            NATIVE_SOURCE,
            r"(?<![A-Za-z])activate(?:WithOptions|IgnoringOtherApps)?(?=\s*(?:\(|:|\]))",
        )
        self.assertNotIn("kAXFrontmostAttribute", NATIVE_SOURCE)

    def test_nsevent_variant_has_readback_and_click_routes_separately(self):
        self.assertIn("mouseEventWithType:NSEventTypeLeftMouseDown", NATIVE_SOURCE)
        self.assertIn("mouseEventWithType:NSEventTypeLeftMouseUp", NATIVE_SOURCE)
        self.assertIn("eventWithCGEvent", NATIVE_SOURCE)
        bounds = probe.common.Bounds("微信", "com.tencent.xinWeChat", 49, 39, 508, 949)
        window = {"pid": 42, "window_id": 812}
        with (
            patch.object(probe, "_patrol_target", return_value=(window, bounds, (131, 777))),
            patch.object(probe, "_run_native", return_value={"mode": "click"}) as run_native,
        ):
            probe._click_patrol_truck_nsevent()
        run_native.assert_called_once_with("click-nsevent", 42, 812, 131, 777, 49, 39, 508, 949)

    def test_nsevent_check_is_read_only_and_native_ax_calls_have_timeouts(self):
        start = NATIVE_SOURCE.index("static NSDictionary *CheckNSEventWindow")
        end = NATIVE_SOURCE.index("// 汇总合成激活候选", start)
        self.assertNotIn("CGEventPostToPid", NATIVE_SOURCE[start:end])
        self.assertIn("AXUIElementSetMessagingTimeout(application, 0.75f)", NATIVE_SOURCE)
        self.assertIn("AXUIElementSetMessagingTimeout(window, 0.75f)", NATIVE_SOURCE)
        bounds = probe.common.Bounds("微信", "com.tencent.xinWeChat", 49, 39, 508, 949)
        window = {"pid": 42, "window_id": 812}
        with (
            patch.object(probe, "_patrol_target", return_value=(window, bounds, (131, 777))),
            patch.object(probe, "_run_native", return_value={"mode": "check-nsevent"}) as run_native,
        ):
            probe._check_nsevent_window()
        run_native.assert_called_once_with("check-nsevent", 42, 812, 131, 777, 49, 39, 508, 949)

    def test_inspect_reports_process_ax_and_cg_windows_without_relaxing_match(self):
        start = NATIVE_SOURCE.index("static NSArray<NSDictionary *> *GameWindows")
        end = NATIVE_SOURCE.index("static NSDictionary *Inspect", start)
        inspect_source = NATIVE_SOURCE[start:end]
        for field in (
            "ax_windows_query_error",
            "ax_windows",
            "focused_window",
            "main_window",
            "kAXFocusedWindowAttribute",
            "kAXMainWindowAttribute",
            "seenCGWindowIDs",
            "window_candidates",
            "cg_windows",
            "window_id",
            "kCGWindowIsOnscreen",
            "kCGWindowBounds",
            "containsString:kGameTitle",
            "geometry_valid",
        ):
            self.assertIn(field, inspect_source)
        self.assertNotIn("CGEventPostToPid", inspect_source)
        for field in (
            "kAXMinimizedAttribute",
            "minimized_error",
            "minimized_known",
            "AddUniqueAXWindow",
            "CFEqual",
            "deduplicated_cg_window_ids",
        ):
            self.assertIn(field, NATIVE_SOURCE)

    def test_native_click_and_check_do_not_treat_offscreen_as_minimized(self):
        self.assertNotIn('!target[@"onscreen"]', NATIVE_SOURCE)
        self.assertNotIn('!window[@"onscreen"]', NATIVE_SOURCE)
        self.assertGreaterEqual(NATIVE_SOURCE.count('[@"minimized_known"] boolValue'), 3)

    def test_selects_unique_focused_window_fallback_even_when_offscreen(self):
        candidate = {
            "pid": 42,
            "bundle": "com.tencent.xinWeChat",
            "title": "向僵尸开炮",
            "x": 2,
            "y": 33,
            "width": 508,
            "height": 949,
            "window_id": 812,
            "cg_matches": 1,
            "onscreen": False,
            "minimized_known": True,
            "minimized": False,
            "ax_sources": ["focused_window", "main_window"],
        }
        self.assertEqual(select_game_window([candidate]), candidate)
        with self.assertRaises(ProbeError):
            select_game_window([candidate, {**candidate, "window_id": 813}])

    def test_offline_nsevent_self_test_routes_without_window_discovery(self):
        start = NATIVE_SOURCE.index("static NSDictionary *SelfTestNSEvent")
        end = NATIVE_SOURCE.index("// 把探针结果写成 JSON", start)
        self_test_source = NATIVE_SOURCE[start:end]
        for forbidden in (
            "Inspect(", "GameWindows(", "AXUIElement", "NSWorkspace", "CGEventPostToPid", "Sample("
        ):
            self.assertNotIn(forbidden, self_test_source)
        with (
            patch.object(probe, "_run_native", return_value={"mode": "self-test-nsevent", "passed": True}) as run_native,
            patch.object(probe, "_inspect") as inspect,
            patch.object(probe, "_patrol_target") as target,
        ):
            self.assertEqual(probe.main(["self-test-nsevent"]), 0)
        run_native.assert_called_once_with("self-test-nsevent")
        inspect.assert_not_called()
        target.assert_not_called()

    def test_offline_nsevent_self_test_checks_converted_fields(self):
        start = NATIVE_SOURCE.index("static NSDictionary *SelfTestNSEvent")
        end = NATIVE_SOURCE.index("// 把探针结果写成 JSON", start)
        self_test_source = NATIVE_SOURCE[start:end]
        for field in (
            "kCGEventLeftMouseDown",
            "kCGEventLeftMouseUp",
            "kCGMouseEventClickState",
            "CGEventGetLocation",
            "roundtrip_down_window_number",
            "roundtrip_up_window_number",
            "locationInWindow",
            "NSEventSubtypeApplicationActivated",
            "NSEventTypeAppKitDefined",
            "NSEventTypeMouseMoved",
        ):
            self.assertIn(field, self_test_source)

    def test_offline_nsevent_failure_keeps_diagnostics_and_exits_nonzero(self):
        failure = {
            "mode": "self-test-nsevent",
            "passed": False,
            "posted": False,
            "synthetic_window_number": 424242,
            "roundtrip_down_window_number": 17,
            "diagnostic": "windowNumber was not preserved",
        }
        completed = probe.subprocess.CompletedProcess(
            args=["probe", "self-test-nsevent"], returncode=1,
            stdout=json.dumps(failure), stderr=""
        )
        output = io.StringIO()
        with (
            patch.object(probe, "_ensure_native_helper", return_value=Path("/tmp/probe")),
            patch.object(probe.subprocess, "run", return_value=completed),
            redirect_stdout(output),
        ):
            self.assertEqual(probe.main(["self-test-nsevent"]), 1)
        self.assertEqual(json.loads(output.getvalue()), failure)

    def test_synthetic_activation_variant_is_explicit_and_uses_ordered_pid_route(self):
        self.assertIn("NSEventTypeAppKitDefined", NATIVE_SOURCE)
        self.assertIn("NSEventSubtypeApplicationActivated", NATIVE_SOURCE)
        start = NATIVE_SOURCE.index("static NSDictionary *ClickWithSyntheticActivation")
        end = NATIVE_SOURCE.index("// 唯一窗口复核", start)
        route = NATIVE_SOURCE[start:end]
        ordered_steps = (
            "CGEventPostToPid(pid, activation)",
            "afterActivationImmediate = SampleWithPhase",
            "usleep(150000)",
            "afterActivation150ms = SampleWithPhase",
            "CGEventPostToPid(pid, move)",
            "usleep(30000)",
            "CGEventPostToPid(pid, down)",
            "usleep(40000)",
            "mouse_down_held_40ms",
            "CGEventPostToPid(pid, up)",
        )
        offsets = [route.index(step) for step in ordered_steps]
        offsets.insert(-1, route.index("usleep(40000)", offsets[-2] + 1))
        self.assertEqual(offsets, sorted(offsets))
        activation_guard = route.index("SamplesStable(before, activationSamples)")
        self.assertLess(activation_guard, route.index("CGEventPostToPid(pid, move)"))
        self.assertNotRegex(route, r"\bCGEventPost\s*\(")

    def test_synthetic_activation_observed_focus_change_stops_click(self):
        start = NATIVE_SOURCE.index("static NSDictionary *ClickWithSyntheticActivation")
        end = NATIVE_SOURCE.index("// 唯一窗口复核", start)
        route = NATIVE_SOURCE[start:end]
        guard = route.index("if (!SamplesStable(before, activationSamples))")
        abort_return = route.index("激活通知后前台或光标发生变化；已停止", guard)
        mouse_move = route.index("CGEventPostToPid(pid, move)")
        self.assertLess(guard, abort_return)
        self.assertLess(abort_return, mouse_move)
        self.assertIn("不恢复现场也不继续点击", route[guard:mouse_move])

    def test_synthetic_activation_cli_routes_to_its_own_native_mode(self):
        bounds = probe.common.Bounds("微信", "com.tencent.xinWeChat", 1, 33, 508, 949)
        window = {"pid": 42, "window_id": 812}
        with (
            patch.object(probe, "_patrol_target", return_value=(window, bounds, (83, 771))),
            patch.object(probe, "_run_native", return_value={"mode": "click-activated-nsevent", "click_post_called": True}) as run_native,
        ):
            probe._click_patrol_truck_synthetic_activation()
        run_native.assert_called_once_with(
            "click-activated-nsevent", 42, 812, 83, 771, 1, 33, 508, 949
        )
        with (
            patch.object(probe, "_click_patrol_truck_synthetic_activation", return_value={"mode": "explicit", "click_post_called": True}) as click,
            redirect_stdout(io.StringIO()),
        ):
            self.assertEqual(probe.main(["click-patrol-synthetic-activation"]), 0)
        click.assert_called_once_with()

    def test_synthetic_activation_abort_keeps_observations_and_exits_nonzero(self):
        window = {"pid": 42, "window_id": 812}
        bounds = probe.common.Bounds("微信", "com.tencent.xinWeChat", 1, 33, 508, 949)
        failure = {
            "mode": "click-activated-nsevent",
            "click_post_called": False,
            "post_called": True,
            "routes": [{"event": "appkit_defined_application_activated", "post_to_pid": 42}],
            "samples": [{"phase": "before"}, {"phase": "after_activation_immediate"}],
            "error": "激活通知后前台变化",
        }
        completed = probe.subprocess.CompletedProcess(
            args=["probe", "click-activated-nsevent"], returncode=1,
            stdout=json.dumps(failure), stderr=""
        )
        output = io.StringIO()
        with (
            patch.object(probe, "_patrol_target", return_value=(window, bounds, (83, 771))),
            patch.object(probe, "_ensure_native_helper", return_value=Path("/tmp/probe")),
            patch.object(probe.subprocess, "run", return_value=completed) as run,
            redirect_stdout(output),
        ):
            self.assertEqual(probe.main(["click-patrol-synthetic-activation"]), 1)
        self.assertEqual(json.loads(output.getvalue()), failure)
        run.assert_called_once()

    def test_windowlocal_variant_uses_exact_dynamic_spi_and_explicit_fields(self):
        self.assertIn('dlsym(RTLD_DEFAULT, "CGEventSetWindowLocation")', NATIVE_SOURCE)
        start = NATIVE_SOURCE.index("static NSDictionary *Click(int pid")
        end = NATIVE_SOURCE.index("// 仅用虚构窗口号检查 AppKit", start)
        route = NATIVE_SOURCE[start:end]
        self.assertIn("ResolveCGEventSetWindowLocation()", route)
        self.assertIn("if (useWindowLocal && setWindowLocation == NULL)", route)
        self.assertIn("WindowLocalAbort", route)
        self.assertLess(route.index("ResolveCGEventSetWindowLocation()"), route.index("CGEventPostToPid(pid, down)"))
        self.assertIn("ConfigureWindowLocalEvent(down", route)
        self.assertIn("ConfigureWindowLocalEvent(up", route)
        self.assertIn("CGEventSetLocation(event, screenPoint)", NATIVE_SOURCE)
        self.assertIn("setWindowLocation((const void *)event, localPoint)", NATIVE_SOURCE)
        self.assertIn("kCGMouseEventSubtype, 3", NATIVE_SOURCE)
        self.assertIn("kCGMouseEventButtonNumber, 0", NATIVE_SOURCE)
        self.assertIn("NSEventModifierFlagCommand", route)
        self.assertNotRegex(route, r"\bCGEventPost\s*\(")

    def test_windowlocal_python_command_routes_only_to_explicit_native_mode(self):
        bounds = probe.common.Bounds("微信", "com.tencent.xinWeChat", 1, 33, 508, 949)
        window = {"pid": 42, "window_id": 812}
        with (
            patch.object(probe, "_patrol_target", return_value=(window, bounds, (83, 771))),
            patch.object(probe, "_run_native", return_value={"mode": "click-windowlocal"}) as run_native,
        ):
            probe._click_patrol_truck_windowlocal()
        run_native.assert_called_once_with("click-windowlocal", 42, 812, 83, 771, 1, 33, 508, 949)

    def test_windowlocal_self_test_does_not_discover_or_post(self):
        start = NATIVE_SOURCE.index("static NSDictionary *SelfTestWindowLocal")
        end = NATIVE_SOURCE.index("// 把探针结果写成 JSON", start)
        self_test_source = NATIVE_SOURCE[start:end]
        for forbidden in (
            "Inspect(", "GameWindows(", "AXUIElement", "NSWorkspace", "CGEventPostToPid", "Sample("
        ):
            self.assertNotIn(forbidden, self_test_source)
        for required in (
            "ResolveCGEventSetWindowLocation", "CreateNSEventPair", "ConfigureWindowLocalEvent",
            "CGEventGetLocation", "locationInWindow", "kCGMouseEventSubtype",
            "kCGMouseEventButtonNumber", "kCGMouseEventClickState", "local_point_matches_expected",
        ):
            self.assertIn(required, self_test_source)
        with (
            patch.object(probe, "_run_native", return_value={"mode": "self-test-windowlocal", "passed": True}) as run_native,
            patch.object(probe, "_inspect") as inspect,
            patch.object(probe, "_patrol_target") as target,
        ):
            self.assertEqual(probe.main(["self-test-windowlocal"]), 0)
        run_native.assert_called_once_with("self-test-windowlocal")
        inspect.assert_not_called()
        target.assert_not_called()

    def test_windowlocal_self_test_failure_preserves_spi_diagnostics_and_exits_nonzero(self):
        failure = {
            "mode": "self-test-windowlocal", "passed": False, "posted": False,
            "window_local_setter_symbol": "CGEventSetWindowLocation",
            "window_local_setter_resolved": False,
            "synthetic_window_number": 424242,
            "error": "system symbol unavailable",
        }
        completed = probe.subprocess.CompletedProcess(
            args=["probe", "self-test-windowlocal"], returncode=1,
            stdout=json.dumps(failure), stderr=""
        )
        output = io.StringIO()
        with (
            patch.object(probe, "_ensure_native_helper", return_value=Path("/tmp/probe")),
            patch.object(probe.subprocess, "run", return_value=completed),
            redirect_stdout(output),
        ):
            self.assertEqual(probe.main(["self-test-windowlocal"]), 1)
        self.assertEqual(json.loads(output.getvalue()), failure)

    def test_windowlocal_click_abort_preserves_no_post_evidence_and_exits_nonzero(self):
        window = {"pid": 42, "window_id": 812}
        bounds = probe.common.Bounds("微信", "com.tencent.xinWeChat", 1, 33, 508, 949)
        failure = {
            "mode": "click-windowlocal", "click_post_called": False, "post_called": False,
            "window_local_setter_resolved": False, "routes": [],
            "samples": [{"frontmost": {"pid": 77}, "cursor": {"x": 10, "y": 20}}],
            "error": "system symbol unavailable",
        }
        completed = probe.subprocess.CompletedProcess(
            args=["probe", "click-windowlocal"], returncode=1,
            stdout=json.dumps(failure), stderr=""
        )
        output = io.StringIO()
        with (
            patch.object(probe, "_patrol_target", return_value=(window, bounds, (83, 771))),
            patch.object(probe, "_ensure_native_helper", return_value=Path("/tmp/probe")),
            patch.object(probe.subprocess, "run", return_value=completed) as run,
            redirect_stdout(output),
        ):
            self.assertEqual(probe.main(["click-patrol-windowlocal"]), 1)
        self.assertEqual(json.loads(output.getvalue()), failure)
        run.assert_called_once()

    def test_cli_uses_click_post_state_for_exit_without_claiming_business_success(self):
        self.assertIn('@"click_post_called": @(downPosted && upPosted)', NATIVE_SOURCE)
        output = io.StringIO()
        posted = {
            "mode": "click-activated-nsevent", "click_post_called": True,
            "business_result": "需由界面截图确认",
        }
        with (
            patch.object(probe, "_click_patrol_truck_synthetic_activation", return_value=posted),
            redirect_stdout(output),
        ):
            self.assertEqual(probe.main(["click-patrol-synthetic-activation"]), 0)
        self.assertEqual(json.loads(output.getvalue()), posted)

    def test_native_timeout_is_bounded_and_never_retried(self):
        with (
            patch.object(probe, "_ensure_native_helper", return_value=Path("/tmp/probe")),
            patch.object(probe.subprocess, "run", side_effect=probe.subprocess.TimeoutExpired(["probe"], 8)) as run,
            self.assertRaisesRegex(ProbeError, "不能自动重试"),
        ):
            probe._run_native("click", 42)
        run.assert_called_once_with(
            ["/tmp/probe", "click", "42"],
            text=True,
            capture_output=True,
            check=False,
            timeout=8.0,
        )


if __name__ == "__main__":
    unittest.main()
