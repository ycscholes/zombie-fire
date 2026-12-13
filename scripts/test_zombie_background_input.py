import io
import json
import os
import tempfile
import unittest
from contextlib import redirect_stdout, redirect_stderr
from pathlib import Path
from unittest.mock import patch

from scripts import zombie_background_input as native
from scripts import zombie_common as common


class BackgroundTargetTests(unittest.TestCase):
    def test_bound_session_checks_id_without_ax_rediscovery(self):
        """跨桌面只检查已绑定owner，不按AX窗口重新选目标。"""
        target = common.select_game_window([self.target_row(owner_connection_id=77)])
        common.start_input_session()
        try:
            common.bind_input_session(target.bounds, target)
            row = {**self.target_row(owner_connection_id=77), 'validation_source': 'bound_cg_owner_geometry'}
            with patch.object(native, 'run', return_value={'target': row}) as run, patch.object(common, 'discover_game_target') as discover:
                self.assertEqual(common.prepare_input_target().identity, target.identity)
                self.assertEqual(run.call_args.args, ('check-bound',42,812,1,33,508,949,77))
                discover.assert_not_called()
            with patch.object(native, 'run', return_value={'target': {**row, 'owner_connection_id': 78}}):
                with self.assertRaises(common.WindowStateError):
                    common.prepare_input_target()
        finally:
            common.end_input_session()

    def test_discovery_caps_read_retries_and_reports_snapshot(self):
        """持续读取失败最多三次，错误保留实际映射字段。"""
        with patch.object(native, 'run', return_value={'windows': [self.target_row(window_id=0, cg_matches=0)]}) as run, patch.object(common.time, 'sleep'):
            with self.assertRaisesRegex(common.WindowStateError, '"cg_matches": 0'):
                common.discover_game_target()
            self.assertEqual(run.call_count, 3)

    def test_discovery_resamples_only_transient_snapshot_without_input(self):
        """映射瞬时缺失只重读窗口，不重放巡逻点击。"""
        bad = self.target_row(window_id=0, cg_matches=0)
        with patch.object(native, 'run', side_effect=[{'windows': [bad]}, {'windows': [self.target_row()]}]) as run, patch.object(common.time, 'sleep'):
            self.assertEqual(common.discover_game_target().window_id, 812)
            self.assertEqual([c.args for c in run.call_args_list], [('inspect',), ('inspect',)])

    def test_discovery_does_not_retry_minimized_or_ambiguous_windows(self):
        """最小化和歧义仍立即拒绝。"""
        for rows in ([self.target_row(minimized=True)], [self.target_row(cg_matches=2)], [self.target_row(), self.target_row(window_id=813)]):
            with patch.object(native, 'run', return_value={'windows': rows}) as run:
                with self.assertRaises(common.WindowStateError):
                    common.discover_game_target()
                self.assertEqual(run.call_count, 1)

    def target_row(self, **changes):
        row = {
            "pid": 42,
            "bundle": "com.tencent.xinWeChat",
            "title": "向僵尸开炮",
            "x": 1,
            "y": 33,
            "width": 508,
            "height": 949,
            "window_id": 812,
            "cg_matches": 1,
            "onscreen": False,
            "minimized_known": True,
            "minimized": False,
        }
        return {**row, **changes}

    def test_target_selection_accepts_offspace_only_when_unique_and_not_minimized(self):
        target = common.select_game_window([self.target_row()])
        self.assertEqual((target.pid, target.window_id), (42, 812))
        self.assertFalse(target.onscreen)
        for candidates in (
            [],
            [self.target_row(), self.target_row(window_id=813)],
            [self.target_row(minimized=True)],
            [self.target_row(minimized_known=False)],
            [self.target_row(cg_matches=2)],
            [self.target_row(bundle="com.example.other")],
            [self.target_row(title="微信")],
            [self.target_row(width=100)],
        ):
            with self.subTest(candidates=candidates), self.assertRaises(common.WindowStateError):
                common.select_game_window(candidates)

    def test_legacy_backend_strings_normalize_to_only_background_route(self):
        for value in ("auto", "cgclick", "quartz", "cliclick", "system-events", "background"):
            with self.subTest(value=value):
                self.assertEqual(common.normalize_input_backend(value), "background")
        with self.assertRaises(common.ClickError):
            common.normalize_input_backend("unknown-backend")

    def test_prepare_target_fit_rescans_and_binds_final_geometry(self):
        before = common.select_game_window([self.target_row(width=480, height=900)])
        after = common.select_game_window([self.target_row(x=2, width=508, height=949, onscreen=True)])
        common.start_input_session()
        try:
            with (
                patch.object(common, "discover_game_target", side_effect=[before, after]) as discover,
                patch.object(common, "_fit_native_target", return_value=None) as fit,
            ):
                result = common.prepare_input_target(fit=True)
            fit.assert_called_once_with(before)
            self.assertEqual(discover.call_count, 2)
            self.assertEqual(result, after)
            self.assertEqual(common._input_session.target, after)
        finally:
            common.end_input_session()

    def test_live_input_preflight_uses_target_identity_and_never_focuses(self):
        target = common.select_game_window([self.target_row()])
        common.start_input_session()
        try:
            common.bind_input_session(target.bounds, target)
            with (
                patch.object(common, "discover_game_target", return_value=target) as discover,
                patch.object(common, "focus_game_window") as focus,
                patch.object(common, "focus_game_window_at_start") as focus_start,
            ):
                common.input_preflight(target.bounds)
            discover.assert_called_once()
            focus.assert_not_called()
            focus_start.assert_not_called()
        finally:
            common.end_input_session()

    def test_bound_session_rejects_same_title_and_geometry_with_replaced_window_id(self):
        original = common.select_game_window([self.target_row()])
        replacement = common.select_game_window([self.target_row(window_id=913)])
        common.start_input_session()
        try:
            common.bind_input_session(original.bounds, original)
            with patch.object(common, "discover_game_target", return_value=replacement):
                with self.assertRaisesRegex(common.WindowStateError, "identity|window|会话"):
                    common.prepare_input_target()
            self.assertEqual(common._input_session.target, original)
        finally:
            common.end_input_session()

    def test_repeat_prepare_never_rebinds_new_window_even_after_fit_discovery(self):
        original = common.select_game_window([self.target_row()])
        replacement = common.select_game_window([self.target_row(window_id=913, x=2)])
        common.start_input_session()
        try:
            common.bind_input_session(original.bounds, original)
            with (
                patch.object(common, "discover_game_target", side_effect=[original, replacement]),
                patch.object(common, "_fit_native_target") as fit,
            ):
                with self.assertRaises(common.WindowStateError):
                    common.prepare_input_target(fit=True)
            fit.assert_called_once_with(original)
            self.assertEqual(common._input_session.target, original)
        finally:
            common.end_input_session()

    def test_geometry_change_requires_explicit_fit_even_for_same_window_identity(self):
        original = common.select_game_window([self.target_row()])
        moved = common.select_game_window([self.target_row(x=2)])
        common.start_input_session()
        try:
            common.bind_input_session(original.bounds, original)
            with patch.object(common, "discover_game_target", return_value=moved):
                with self.assertRaisesRegex(common.WindowStateError, "--fit|显式 fit"):
                    common.prepare_input_target()
            with patch.object(common, "discover_game_target", return_value=moved):
                result = common.prepare_input_target(fit=True)
            self.assertEqual(result.identity, original.identity)
            self.assertEqual(common._input_session.bounds, moved.bounds)
        finally:
            common.end_input_session()

    def test_user_frontmost_or_cursor_changes_are_observation_only(self):
        target = common.select_game_window([self.target_row()])
        common.start_input_session()
        try:
            common.bind_input_session(target.bounds, target)
            with (
                patch.object(common, "input_preflight", return_value=("target_checked", 0.1, "sample")),
                patch.object(common, "_post_background_click", return_value={"click_post_called": True}) as click,
                patch.object(common, "wait_after_click"),
            ):
                self.assertEqual(common.perform_click(83, 771, "background", target.bounds), "background")
            click.assert_called_once_with(target, 83, 771)
        finally:
            common.end_input_session()

    def test_click_dispatch_is_one_pid_window_call_without_retry_or_fallback(self):
        target = common.select_game_window([self.target_row()])
        common.start_input_session()
        try:
            common.bind_input_session(target.bounds, target)
            with (
                patch.object(common, "input_preflight", return_value=("full", 0.1, "test")),
                patch.object(common, "_post_background_click", side_effect=common.ClickDeliveryError("unknown dispatch")) as click,
                patch.object(common, "try_click_backend") as fallback,
                self.assertRaisesRegex(common.ClickDeliveryError, "unknown dispatch"),
            ):
                common.perform_click(83, 771, "quartz", target.bounds, wait_after=False)
            click.assert_called_once_with(target, 83, 771)
            fallback.assert_not_called()
        finally:
            common.end_input_session()

    def test_drag_without_connection_never_falls_back(self):
        target = common.select_game_window([self.target_row(owner_connection_id=0)])
        common.start_input_session()
        try:
            common.bind_input_session(target.bounds, target)
            with patch.object(common, "input_preflight", return_value=("checked", 0, "")), patch.object(native, "run") as run:
                with self.assertRaises(common.WindowStateError):
                    common.perform_drag(20, 100, 20, 400, target.bounds)
                run.assert_not_called()
        finally:
            common.end_input_session()

    def test_drag_and_scroll_each_dispatch_once_to_the_bound_window(self):
        target = common.select_game_window([self.target_row(owner_connection_id=77)])
        common.start_input_session()
        common.bind_input_session(target.bounds, target)
        try:
            with (
                patch.object(common, "input_preflight", return_value=("target_checked", 0.1, "test")),
                patch.object(common.background_input, "run", return_value={"routes": [{"event": "posted"}]}) as run,
            ):
                common.perform_drag(20, 100, 20, 400, target.bounds)
                self.assertEqual(run.call_count, 1)
                self.assertEqual(run.call_args.args, (
                    "drag-bound", target.pid, target.window_id, 20, 100, 20, 400,
                    target.bounds.x, target.bounds.y, target.bounds.width, target.bounds.height, 77,
                ))
                common.perform_scroll(20, 400, -4, target.bounds)
                self.assertEqual(run.call_count, 2)
                self.assertEqual(run.call_args.args, (
                    "scroll", target.pid, target.window_id, 20, 400, -4,
                    target.bounds.x, target.bounds.y, target.bounds.width, target.bounds.height,
                ))
        finally:
            common.end_input_session()

    def test_no_old_global_hid_or_real_activation_path_remains_in_common(self):
        source = Path(common.__file__).read_text(encoding="utf-8")
        self.assertNotIn("CGEventPost(kCGHIDEventTap", source)
        self.assertNotIn("CGEventPost(Quartz.kCGHIDEventTap", source)
        self.assertNotIn("cliclick", source[source.index("def click_cgclick_bin"):])
        self.assertNotRegex(source, r"\.activate(?:WithOptions|IgnoringOtherApps)?\s*\(")
        self.assertNotIn("AXRaise", source)


class NativeHelperTests(unittest.TestCase):
    def tearDown(self):
        native.reset_helper_cache()

    @staticmethod
    def completed(payload, returncode=0):
        return native.subprocess.CompletedProcess(
            args=["helper"], returncode=returncode,
            stdout=json.dumps(payload), stderr="",
        )

    def test_helper_requires_exact_capabilities_handshake_before_input(self):
        capabilities = {
            "mode": "capabilities",
            "protocol": "zombie-background-input/v1",
            "resource": "zombie_background_input",
            "operations": ["inspect", "fit", "click", "drag", "scroll", "drag-delta-probe", "drag-source-probe", "scroll-source-probe"],
        }
        result = {"mode": "click", "click_post_called": True}
        with (
            patch.object(native, "_resolve_helper_path", return_value=Path(__file__).resolve()),
            patch.object(native.subprocess, "run", side_effect=[self.completed(capabilities), self.completed(result)]) as run,
        ):
            self.assertEqual(native.run("click", 42, 812, 83, 771), result)
        self.assertEqual(run.call_count, 2)
        helper = str(Path(__file__).resolve())
        self.assertEqual(run.call_args_list[0].args[0], [helper, "capabilities"])
        self.assertEqual(run.call_args_list[1].args[0], [helper, "click", "42", "812", "83", "771"])

    def test_old_override_that_fails_capabilities_is_never_sent_input(self):
        native.reset_helper_cache()
        with tempfile.TemporaryDirectory() as directory:
            old_helper = Path(directory) / "old-cgclick"
            old_helper.write_text("old helper", encoding="utf-8")
            old_helper.chmod(0o700)
            with (
                patch.dict(os.environ, {"ZOMBIE_CGCLICK_BIN": str(old_helper), "ZOMBIE_BACKGROUND_INPUT_BIN": ""}),
                patch.object(native.subprocess, "run", return_value=native.subprocess.CompletedProcess(
                    args=["old-helper"], returncode=2, stdout="usage: zombie_cgclick", stderr=""
                )) as run,
                self.assertRaises(native.NativeInputError),
            ):
                native.run("click", 42, 812, 83, 771)
            self.assertEqual(run.call_count, 1)
            self.assertEqual(run.call_args.args[0], [str(old_helper), "capabilities"])

    def test_wrong_resource_or_protocol_rejects_before_action(self):
        bad = {
            "mode": "capabilities", "protocol": "old", "resource": "zombie_cgclick",
            "operations": ["click", "drag", "scroll"],
        }
        with (
            patch.object(native, "_resolve_helper_path", return_value=Path(__file__).resolve()),
            patch.object(native.subprocess, "run", return_value=self.completed(bad)) as run,
            self.assertRaises(native.NativeInputError),
        ):
            native.run("click", 42, 812)
        self.assertEqual(run.call_count, 1)
        self.assertEqual(run.call_args.args[0], [str(Path(__file__).resolve()), "capabilities"])

    def test_action_timeout_is_not_retried_after_capability_handshake(self):
        capabilities = {
            "mode": "capabilities", "protocol": "zombie-background-input/v1",
            "resource": "zombie_background_input",
            "operations": ["inspect", "fit", "click", "drag", "scroll", "drag-delta-probe", "drag-source-probe", "scroll-source-probe"],
        }
        timeout = native.subprocess.TimeoutExpired(cmd="helper click", timeout=8)
        with (
            patch.object(native, "_resolve_helper_path", return_value=Path(__file__).resolve()),
            patch.object(native.subprocess, "run", side_effect=[self.completed(capabilities), timeout]) as run,
            self.assertRaises(native.NativeInputError),
        ):
            native.run("click", 42, 812, 83, 771)
        self.assertEqual(run.call_count, 2)

    def test_helper_launch_failure_is_normalized_and_never_retried(self):
        capabilities = {
            "mode": "capabilities", "protocol": "zombie-background-input/v1",
            "resource": "zombie_background_input",
            "operations": ["inspect", "fit", "click", "drag", "scroll", "drag-delta-probe", "drag-source-probe", "scroll-source-probe"],
        }
        with (
            patch.object(native, "_resolve_helper_path", return_value=Path(__file__).resolve()),
            patch.object(native.subprocess, "run", side_effect=[
                self.completed(capabilities), FileNotFoundError("helper disappeared"),
            ]) as run,
            self.assertRaisesRegex(native.NativeInputError, "helper 启动失败"),
        ):
            native.run("click", 42, 812, 83, 771)
        self.assertEqual(run.call_count, 2)
        self.assertEqual(run.call_args_list[1].args[0], [str(Path(__file__).resolve()), "click", "42", "812", "83", "771"])

    def test_replaced_helper_file_invalidates_capability_cache_before_input(self):
        capabilities = {
            "mode": "capabilities", "protocol": "zombie-background-input/v1",
            "resource": "zombie_background_input",
            "operations": ["inspect", "fit", "click", "drag", "scroll", "drag-delta-probe", "drag-source-probe", "scroll-source-probe"],
        }
        bad = {"mode": "capabilities", "protocol": "old", "resource": "zombie_cgclick", "operations": []}
        with tempfile.TemporaryDirectory() as directory:
            helper = Path(directory) / "helper"
            helper.write_text("version one", encoding="utf-8")
            helper.chmod(0o700)
            with patch.object(native, "_resolve_helper_path", return_value=helper):
                with patch.object(native.subprocess, "run", side_effect=[self.completed(capabilities), self.completed({"mode": "inspect"})]) as run:
                    native.run("inspect")
                self.assertEqual(run.call_count, 2)
                helper.write_text("replaced helper with a different file identity", encoding="utf-8")
                with (
                    patch.object(native.subprocess, "run", return_value=self.completed(bad)) as replaced_run,
                    self.assertRaises(native.NativeInputError),
                ):
                    native.run("click", 42, 812)
                self.assertEqual(replaced_run.call_count, 1)
                self.assertEqual(replaced_run.call_args.args[0], [str(helper), "capabilities"])

    def test_production_native_source_has_only_pid_window_local_routes(self):
        source = native.NATIVE_SOURCE_PATH.read_text(encoding="utf-8")
        for operation in ("capabilities", "inspect", "fit", "click", "drag", "scroll"):
            self.assertIn(f'@"{operation}"', source)
        self.assertIn('dlsym(RTLD_DEFAULT, "CGEventSetWindowLocation")', source)
        self.assertIn('dlsym(RTLD_DEFAULT, "CGEventGetWindowLocation")', source)
        self.assertIn("typedef CGPoint (*CGEventGetWindowLocationFunction)(CGEventRef event);", source)
        self.assertIn("CGEventPostToPid", source)
        self.assertNotRegex(source, r"\bCGEventPost\s*\(")
        self.assertNotIn("kCGHIDEventTap", source)
        self.assertNotIn("AXRaise", source)
        self.assertNotRegex(source, r"\.activate(?:WithOptions|IgnoringOtherApps)?\s*\(")

    def test_offline_event_diff_self_test_is_isolated_from_window_and_input_routes(self):
        source = native.NATIVE_SOURCE_PATH.read_text(encoding="utf-8")
        self.assertIn("event-diff-self-test", native.PROBE_OPERATIONS)
        start = source.index("static NSDictionary *OfflineEventDiffSelfTest")
        end = source.index("// 单次按下/释放", start)
        self_test_source = source[start:end]
        for token in ("kCGEventSourceStateHIDSystemState", "NSEventTypeLeftMouseDragged"):
            self.assertIn(token, self_test_source)
        self.assertIn("ValidateWindowLocationGetter", self_test_source)
        self.assertIn("cg_event_window_location_getter_validation", self_test_source)
        validator_start = source.index("static NSDictionary *ValidateWindowLocationGetter")
        validator_end = source.index("// 只读采集 CoreGraphics", validator_start)
        validator_source = source[validator_start:validator_end]
        getter_resolver_start = source.index("static CGEventGetWindowLocationFunction ResolveWindowLocationGetter")
        getter_resolver_end = source.index("// 统一输出 JSON", getter_resolver_start)
        getter_resolver_source = source[getter_resolver_start:getter_resolver_end]
        self.assertIn('dlsym(RTLD_DEFAULT, "CGEventGetWindowLocation")', getter_resolver_source)
        for token in (
            "CGPointMake(-12.5, 34.25)", "CGPointMake(56.75, -78.5)",
            "global_location_unchanged",
        ):
            self.assertIn(token, validator_source)
        raw_constructor = source[source.index("static CGEventRef CreateRawHIDMouseEvent"):start]
        self.assertIn("CGEventCreateMouseEvent(source, type", raw_constructor)
        comparison_start = source.index("static NSDictionary *CompareMouseEventFields")
        comparison_source = source[comparison_start:start]
        for token in (
            "for (CGEventField field = 0; field <= 130; field++)",
            "different_fields", "nonzero_fields", "locationInWindow", "windowNumber",
            "CGEventGetTimestamp", "nsevent_timestamp_seconds",
            "timestamp_delta_seconds_approx", "kCGEventFlagMaskNonCoalesced",
            "non_coalesced_flag_mask", "non_coalesced",
        ):
            self.assertIn(token, comparison_source)
        for forbidden in (
            "ValidateTarget(", "DiscoverGameWindows(", "NSWorkspace", "AXUIElement",
            "CGEventPostToPid(", "PostFreshEventToPid(", "CGEventPost(", "Sample(",
        ):
            self.assertNotIn(forbidden, self_test_source)

    def test_offline_event_diff_emits_typed_pressure_and_appkit_mouse_metadata(self):
        # 用真正的离线 native 构造结果验证 double pressure 和 AppKit 鼠标属性读回。
        native._build_native_helper()
        result = native._invoke(native.NATIVE_BINARY_PATH, ("event-diff-self-test",))
        self.assertTrue(result["offline"])
        self.assertFalse(result["post_to_pid_called"])
        self.assertFalse(result["global_post_called"])
        self.assertEqual(len(result["cases"]), 5)

        getter_validation = result["cg_event_window_location_getter_validation"]
        self.assertEqual(getter_validation["source"], "CGEventGetWindowLocation")
        self.assertTrue(getter_validation["symbol_resolved"])
        self.assertTrue(getter_validation["validated"])
        self.assertEqual(getter_validation["status"], "validated")
        self.assertTrue(result["cg_event_window_location_getter_validated"])
        self.assertEqual(len(getter_validation["cases"]), 2)
        observed_coordinates = []
        for fixture in getter_validation["cases"]:
            self.assertTrue(fixture["window_location_finite"])
            self.assertTrue(fixture["readback_matches"])
            self.assertTrue(fixture["global_location_unchanged"])
            self.assertNotEqual(fixture["global_location_before"], fixture["window_location_expected"])
            self.assertEqual(fixture["global_location_after"], fixture["global_location_before"])
            self.assertEqual(fixture["window_location_readback"], fixture["window_location_expected"])
            observed_coordinates.extend(fixture["window_location_readback"].values())
        self.assertTrue(any(value < 0 for value in observed_coordinates))
        self.assertTrue(any(float(value) != int(value) for value in observed_coordinates))

        for case in result["cases"]:
            reported_differences = {
                item["property"]: (item["nsevent"], item["raw_hid"])
                for item in case["different_typed_properties"]
            }
            pressure_supported = case["event"] != "mouse_moved_prime"
            click_count_supported = case["event"] in ("left_mouse_down", "left_mouse_up")
            for route_name in ("nsevent", "raw_hid"):
                with self.subTest(case=case["event"], route=route_name):
                    route = case[route_name]
                    cg_pressure = route["cg_pressure"]
                    appkit_pressure = route["nsevent_pressure"]
                    self.assertIsInstance(cg_pressure, (int, float))
                    self.assertGreaterEqual(cg_pressure, 0.0)
                    self.assertLessEqual(cg_pressure, 1.0)
                    self.assertEqual(route["nsevent_type"], route["event_type"])
                    self.assertEqual(route["nsevent_pressure_supported"], pressure_supported)
                    if pressure_supported:
                        self.assertIsInstance(appkit_pressure, (int, float))
                        self.assertAlmostEqual(cg_pressure, appkit_pressure, places=6)
                    else:
                        self.assertIsNone(appkit_pressure)
                    self.assertTrue(route["nsevent_button_number_supported"])
                    self.assertGreaterEqual(route["nsevent_button_number"], 0)
                    self.assertEqual(route["nsevent_click_count_supported"], click_count_supported)
                    if click_count_supported:
                        self.assertGreaterEqual(route["nsevent_click_count"], 0)
                    else:
                        self.assertIsNone(route["nsevent_click_count"])
            for property_name in (
                "cg_pressure", "nsevent_type", "nsevent_pressure",
                "nsevent_button_number", "nsevent_click_count",
            ):
                nsevent_value = case["nsevent"][property_name]
                raw_value = case["raw_hid"][property_name]
                differs = (
                    abs(float(nsevent_value) - float(raw_value)) > 0.000001
                    if nsevent_value is not None and raw_value is not None
                    else nsevent_value != raw_value
                )
                self.assertEqual(property_name in reported_differences, differs)
                if differs:
                    self.assertEqual(reported_differences[property_name], (nsevent_value, raw_value))

        scroll = result["scroll_metadata_self_test"]
        self.assertEqual(scroll["event_type"], scroll["nsevent_type"])
        self.assertFalse(scroll["nsevent_pressure_supported"])
        self.assertFalse(scroll["nsevent_button_number_supported"])
        self.assertFalse(scroll["nsevent_click_count_supported"])
        self.assertIsNone(scroll["nsevent_pressure"])
        self.assertIsNone(scroll["nsevent_button_number"])
        self.assertIsNone(scroll["nsevent_click_count"])
        self.assertIsInstance(scroll["cg_pressure"], (int, float))

    def test_offline_event_diff_self_test_requires_advertised_capability_and_runs_once(self):
        capabilities = {
            "mode": "capabilities", "protocol": "zombie-background-input/v1",
            "resource": "zombie_background_input",
            "operations": ["inspect", "fit", "click", "drag", "scroll", *native.PROBE_OPERATIONS],
        }
        result = {"mode": "event-diff-self-test", "offline": True, "cases": []}
        helper = Path(__file__).resolve()
        with (
            patch.object(native, "_resolve_helper_path", return_value=helper),
            patch.object(native.subprocess, "run", side_effect=[self.completed(capabilities), self.completed(result)]) as run,
        ):
            self.assertEqual(native.run("event-diff-self-test"), result)
        self.assertEqual(run.call_count, 2)
        self.assertEqual(run.call_args_list[1].args[0], [str(helper), "event-diff-self-test"])

    def test_raw_hid_drag_probe_is_explicit_and_copies_only_measured_metadata(self):
        source = native.NATIVE_SOURCE_PATH.read_text(encoding="utf-8")
        self.assertIn("drag-raw-probe", native.PROBE_OPERATIONS)
        self.assertIn('if ([mode isEqualToString:@"drag-raw-probe"] && argc == 12)', source)
        start = source.index("static NSDictionary *DragRawProbe")
        end = source.index("// 滚动只向已绑定 PID 投递", start)
        raw_probe_source = source[start:end]
        for token in (
            "CreateRawWindowMouseEvent", "CGEventSetIntegerValueField(event, kCGMouseEventDeltaX",
            "CGEventSetIntegerValueField(event, kCGMouseEventDeltaY",
            "PostFreshEventToPid(pid, prime)", "PostFreshEventToPid(pid, down)", "PostFreshEventToPid(pid, moved)",
            "PostFreshEventToPid(pid, up)",
        ):
            self.assertIn(token, raw_probe_source)
        self.assertNotRegex(raw_probe_source, r"\bCGEventPost\s*\(")
        self.assertNotIn("CGEventSetIntegerValueField(moved, kCGMouseEventSubtype, 3)", raw_probe_source)
        raw_constructor_start = source.index("static BOOL CreateRawWindowMouseEvent")
        raw_probe_start = source.index("static NSDictionary *DragRawProbe")
        raw_constructor_source = source[raw_constructor_start:raw_probe_start]
        for token in (
            "CGEventSetLocation(rawEvent", "setLocation((const void *)rawEvent",
            "CopyMeasuredMouseMetadata(templateEvent, rawEvent)",
        ):
            self.assertIn(token, raw_constructor_source)
        metadata_start = source.index("static void CopyMeasuredMouseMetadata")
        metadata_end = source.index("// 构造原始事件后", metadata_start)
        metadata_source = source[metadata_start:metadata_end]
        for token in (
            "kCGEventTargetUnixProcessID", "(CGEventField)51",
            "kCGMouseEventWindowUnderMousePointer",
            "kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent",
        ):
            self.assertIn(token, metadata_source)
        for retained_field in ("kCGMouseEventSubtype", "(CGEventField)55", "(CGEventField)108"):
            self.assertNotIn(retained_field, metadata_source)

    def test_raw_hid_drag_probe_is_invoked_once_after_capability_handshake(self):
        capabilities = {
            "mode": "capabilities", "protocol": "zombie-background-input/v1",
            "resource": "zombie_background_input",
            "operations": ["inspect", "fit", "click", "drag", "scroll", *native.PROBE_OPERATIONS],
        }
        result = {"mode": "drag-raw-probe", "routes": []}
        args = (80645, 139332, 432, 333, 432, 833, 2, 33, 508, 949)
        helper = Path(__file__).resolve()
        with (
            patch.object(native, "_resolve_helper_path", return_value=helper),
            patch.object(native.subprocess, "run", side_effect=[self.completed(capabilities), self.completed(result)]) as run,
        ):
            self.assertEqual(native.run("drag-raw-probe", *args), result)
        self.assertEqual(run.call_count, 2)
        self.assertEqual(run.call_args_list[1].args[0], [
            str(helper), "drag-raw-probe", *map(str, args),
        ])

    def test_scroll_window_probe_changes_only_the_measured_window_number_field(self):
        source = native.NATIVE_SOURCE_PATH.read_text(encoding="utf-8")
        self.assertIn("scroll-window-probe", native.PROBE_OPERATIONS)
        self.assertIn('if ([mode isEqualToString:@"scroll-window-probe"] && argc == 11)', source)
        self.assertIn('ScrollVariant(pid, windowID, x, y, lines, bx, by, bw, bh, YES, YES, @"scroll-window-probe")', source)
        self.assertIn('return ScrollVariant(pid, windowID, x, y, lines, bx, by, bw, bh, NO, NO, @"scroll")', source)
        self.assertIn('return ScrollVariant(pid, windowID, x, y, lines, bx, by, bw, bh, YES, NO, @"scroll-source-probe")', source)
        start = source.index("static NSDictionary *ScrollVariant")
        end = source.index("// 生产滚动保持", start)
        route_source = source[start:end]
        self.assertIn('if (includeWindowNumber) CGEventSetIntegerValueField(event, (CGEventField)51, windowID)', route_source)
        self.assertIn('@"window_field_91"', route_source)
        self.assertIn('@"window_field_92"', route_source)
        self.assertIn("PostFreshEventToPid(pid, event)", route_source)
        self.assertNotRegex(route_source, r"\bCGEventPost\s*\(")

    def test_scroll_window_probe_is_invoked_once_after_capability_handshake(self):
        capabilities = {
            "mode": "capabilities", "protocol": "zombie-background-input/v1",
            "resource": "zombie_background_input",
            "operations": ["inspect", "fit", "click", "drag", "scroll", *native.PROBE_OPERATIONS],
        }
        result = {"mode": "scroll-window-probe", "field_51": 139332}
        args = (80645, 139332, 254, 533, 15, 2, 33, 508, 949)
        helper = Path(__file__).resolve()
        with (
            patch.object(native, "_resolve_helper_path", return_value=helper),
            patch.object(native.subprocess, "run", side_effect=[self.completed(capabilities), self.completed(result)]) as run,
        ):
            self.assertEqual(native.run("scroll-window-probe", *args), result)
        self.assertEqual(run.call_count, 2)
        self.assertEqual(run.call_args_list[1].args[0], [
            str(helper), "scroll-window-probe", *map(str, args),
        ])

    def test_psn_roundtrip_self_test_is_read_only_and_has_no_window_or_post_route(self):
        source = native.NATIVE_SOURCE_PATH.read_text(encoding="utf-8")
        self.assertIn("psn-self-test", native.PROBE_OPERATIONS)
        start = source.index("static NSDictionary *PSNRoundtripSelfTest")
        end = source.index("// 单次按下/释放", start)
        self_test_source = source[start:end]
        for token in ("GetProcessForPID", "GetProcessPID", "getpid()", "roundtrip_pid", "passed"):
            self.assertIn(token, self_test_source)
        for forbidden in (
            "DiscoverGameWindows(", "ValidateTarget(", "AXUIElement", "NSWorkspace",
            "CGEventPostToPSN(", "CGEventPostToPid(", "PostFreshEventToPid(", "CGEventPost(",
        ):
            self.assertNotIn(forbidden, self_test_source)
        self.assertIn('if ([mode isEqualToString:@"psn-self-test"] && argc == 2)', source)
        self.assertIn('return [payload[@"passed"] boolValue] ? 0 : 1;', source)

    def test_drag_psn_probe_is_separate_private_source_pid_specific_route(self):
        source = native.NATIVE_SOURCE_PATH.read_text(encoding="utf-8")
        self.assertIn("drag-psn-probe", native.PROBE_OPERATIONS)
        self.assertIn('if ([mode isEqualToString:@"drag-psn-probe"] && argc == 12)', source)
        start = source.index("static NSDictionary *DragPSNProbe")
        end = source.index("// 滚动只向已绑定 PID 投递", start)
        probe_source = source[start:end]
        for token in (
            "GetProcessForPID", "GetProcessPID", "kCGEventSourceStatePrivate",
            "CreateRawWindowMouseEvent", "CGEventPostToPSN",
            "CGEventSetIntegerValueField(event, kCGMouseEventDeltaX",
            "CGEventSetIntegerValueField(event, kCGMouseEventDeltaY",
            "resolvedPID != pid", "post_called",
        ):
            self.assertIn(token, probe_source)
        self.assertNotIn("CGEventPostToPid(", "PostFreshEventToPid(", probe_source)
        self.assertNotRegex(probe_source, r"\bCGEventPost\s*\(")
        self.assertNotIn("NSRunningApplication", probe_source)

    def test_drag_psn_probe_posts_only_after_verified_pid_roundtrip(self):
        source = native.NATIVE_SOURCE_PATH.read_text(encoding="utf-8")
        start = source.index("static NSDictionary *DragPSNProbe")
        end = source.index("// 滚动只向已绑定 PID 投递", start)
        probe_source = source[start:end]
        self.assertLess(probe_source.index("GetProcessForPID(pid"), probe_source.index("CGEventPostToPSN("))
        self.assertLess(probe_source.index("resolvedPID != pid"), probe_source.index("CGEventPostToPSN("))
        self.assertIn("@\"post_route\": @\"CGEventPostToPSN\"", probe_source)
        self.assertIn("@\"global_post_called\": @NO", probe_source)

    def test_window_owner_self_test_is_strictly_read_only(self):
        source = native.NATIVE_SOURCE_PATH.read_text(encoding="utf-8")
        self.assertIn("window-owner-self-test", native.PROBE_OPERATIONS)
        self.assertIn('if ([mode isEqualToString:@"window-owner-self-test"] && argc == 8)', source)
        start = source.index("static NSDictionary *WindowOwnerSelfTest")
        end = source.index("// 单次按下/释放", start)
        diagnostic = source[start:end]
        resolver_start = source.index("static NSDictionary *ResolveWindowOwner")
        resolver_end = source.index("// 只读记录 tap 收到的事件字段", resolver_start)
        resolver = source[resolver_start:resolver_end]
        self.assertIn("ValidateTarget(", diagnostic)
        for token in ("SLSMainConnectionID", "SLSGetWindowOwner", "SLSConnectionGetPID", "owner_pid_matches_target"):
            self.assertIn(token, resolver + diagnostic)
        for forbidden in ("CGEventPostToPid(", "PostFreshEventToPid(", "CGEventPostToPSN(", "CGEventPost(", "NSRunningApplication.activate"):
            self.assertNotIn(forbidden, resolver + diagnostic)

    def test_drag_owner_field_probe_changes_only_dynamic_field_52(self):
        source = native.NATIVE_SOURCE_PATH.read_text(encoding="utf-8")
        self.assertIn("drag-owner-field-probe", native.PROBE_OPERATIONS)
        self.assertIn('if ([mode isEqualToString:@"drag-owner-field-probe"] && argc == 12)', source)
        start = source.index("static NSDictionary *DragWithOwnerField")
        end = source.index("// 显式验证 delta", start)
        probe = source[start:end]
        for token in (
            "ResolveWindowOwner", "CGEventSetIntegerValueField", "(CGEventField)52",
            "CreateWindowMouseEvent", "PostFreshEventToPid", "MouseRoute",
            "dynamic_sls_window_owner_connection", "only_event_field_added",
        ):
            self.assertIn(token, probe)
        self.assertEqual(probe.count("(CGEventField)52"), 3)
        self.assertIn("timestamp:NSProcessInfo.processInfo.systemUptime", source)
        self.assertIn('NO, NO, 0, @"drag")', probe)
        self.assertIn('YES, NO, 0, @"drag-owner-field-probe")', probe)
        self.assertIn("if (includeOpaqueField101)", probe)
        self.assertNotRegex(probe, r"\bCGEventPost\s*\(")
        self.assertNotIn("CGEventPostToPSN(", probe)

    def test_drag_routing_flags_probe_adds_only_the_sampled_opaque_field_101(self):
        source = native.NATIVE_SOURCE_PATH.read_text(encoding="utf-8")
        self.assertIn("drag-routing-flags-probe", native.PROBE_OPERATIONS)
        self.assertIn('if ([mode isEqualToString:@"drag-routing-flags-probe"] && argc == 13)', source)
        start = source.index("static NSDictionary *DragWithOwnerField")
        end = source.index("// 显式验证 delta", start)
        route = source[start:end]
        for token in (
            "ResolveWindowOwner", "(CGEventField)52", "(CGEventField)101",
            "opaqueField101Value", "PostFreshEventToPid", "MouseRoute",
            "current_os_hid_observer_reference", "target-observe-hid-complete.json",
        ):
            self.assertIn(token, route)
        self.assertEqual(route.count("(CGEventField)52"), 3)
        self.assertEqual(route.count("(CGEventField)101"), 3)
        self.assertIn("timestamp:NSProcessInfo.processInfo.systemUptime", source)
        self.assertNotRegex(route, r"\bCGEventPost\s*\(")
        self.assertNotIn("CGEventPostToPSN(", route)
        self.assertNotIn("CGEventSetSource(", route)

    def test_drag_routing_flags_probe_requires_explicit_sampled_value_after_capability_handshake(self):
        capabilities = {
            "mode": "capabilities", "protocol": "zombie-background-input/v1",
            "resource": "zombie_background_input",
            "operations": ["inspect", "fit", "click", "drag", "scroll", *native.PROBE_OPERATIONS],
        }
        result = {
            "mode": "drag-routing-flags-probe", "field_52": 1322955,
            "field_101_value": 60, "field_101_semantics": "opaque",
        }
        args = (80645, 139332, 432, 833, 432, 333, 2, 33, 508, 949, 60)
        helper = Path(__file__).resolve()
        with (
            patch.object(native, "_resolve_helper_path", return_value=helper),
            patch.object(native.subprocess, "run", side_effect=[
                self.completed(capabilities), self.completed(result),
            ]) as run,
        ):
            self.assertEqual(native.run("drag-routing-flags-probe", *args), result)
        self.assertEqual(run.call_count, 2)
        self.assertEqual(run.call_args_list[1].args[0], [
            str(helper), "drag-routing-flags-probe", *map(str, args),
        ])

    def test_raw_timestamp_self_test_is_offline_and_reports_cg_and_nsevent_timestamps(self):
        source = native.NATIVE_SOURCE_PATH.read_text(encoding="utf-8")
        self.assertIn("raw-timestamp-self-test", native.PROBE_OPERATIONS)
        start = source.index("static NSDictionary *RawTimestampSelfTest")
        end = source.index("// 完全离线比较 NSEvent", start)
        self_test = source[start:end]
        for token in (
            "CGEventSetTimestamp", "CGEventGetTimestamp", "(CGEventField)58",
            "[NSEvent eventWithCGEvent:event]", "nsevent_timestamp_seconds",
            "window_discovery_called", "post_to_pid_called", "screen_sampling_called",
        ):
            self.assertIn(token, self_test)
        for forbidden in (
            "ValidateTarget(", "DiscoverGameWindows(", "NSWorkspace", "AXUIElement",
            "CGEventPostToPid(", "PostFreshEventToPid(", "CGEventPost(", "Sample(",
        ):
            self.assertNotIn(forbidden, self_test)
        self.assertIn('if ([mode isEqualToString:@"raw-timestamp-self-test"] && argc == 2)', source)

    def test_drag_hid_mirror_probe_matches_explicit_hid_reference_fields_and_pid_route(self):
        source = native.NATIVE_SOURCE_PATH.read_text(encoding="utf-8")
        self.assertIn("drag-hid-mirror-probe", native.PROBE_OPERATIONS)
        self.assertIn('if ([mode isEqualToString:@"drag-hid-mirror-probe"] && argc == 13)', source)
        start = source.index("static NSDictionary *DragHIDMirrorProbe")
        end = source.index("// 仅验证 PSN 定向候选", start)
        probe = source[start:end]
        for token in (
            "ValidateTarget", "ResolveWindowOwner", "owner_pid", "ownerConnectionID",
            "observedField101Value", "CreateHIDMirrorWindowMouseEvent", "CGEventSetTimestamp",
            "PostFreshEventToPid", "MouseRoute", 'Sample(@"before")',
            'Sample(@"holding")', 'Sample(@"after")',
            "current_os_hid_observer_reference",
        ):
            self.assertIn(token, probe)
        self.assertNotIn("NSEventModifierFlagCommand", probe)
        self.assertNotRegex(probe, r"\bCGEventPost\s*\(")
        self.assertNotIn("CGEventPostToPSN(", probe)
        self.assertNotIn("NSWorkspace.sharedWorkspace.frontmostApplication", probe)
        constructor_start = source.index("static CGEventRef CreateHIDMirrorWindowMouseEvent")
        constructor_end = source.index("// 暂存 CF 鼠标事件", constructor_start)
        constructor = source[constructor_start:constructor_end]
        for token in (
            "(CGEventField)52", "(CGEventField)101", "kCGMouseEventDeltaX, 0",
            "kCGMouseEventDeltaY, 0", "kCGMouseEventSubtype, 0",
            "kCGMouseEventClickState", "kCGMouseEventNumber, 0",
            "CGEventSetFlags(event, 0)", "kCGEventTargetUnixProcessID",
        ):
            self.assertIn(token, constructor)
        self.assertIn("raw-timestamp-self-test", source)

    def test_timestamp_self_test_and_hid_mirror_probe_use_capability_handshake_once(self):
        capabilities = {
            "mode": "capabilities", "protocol": "zombie-background-input/v1",
            "resource": "zombie_background_input",
            "operations": ["inspect", "fit", "click", "drag", "scroll", *native.PROBE_OPERATIONS],
        }
        helper = Path(__file__).resolve()
        cases = (
            ("raw-timestamp-self-test", (), {
                "mode": "raw-timestamp-self-test", "offline": True, "passed": True,
                "window_discovery_called": False, "post_to_pid_called": False,
            }),
            ("drag-hid-mirror-probe", (80645, 139332, 432, 833, 432, 333, 2, 33, 508, 949, 60), {
                "mode": "drag-hid-mirror-probe", "post_to_pid": 80645, "field_101_value": 60,
            }),
        )
        for mode, arguments, result in cases:
            native.reset_helper_cache()
            with (
                patch.object(native, "_resolve_helper_path", return_value=helper),
                patch.object(native.subprocess, "run", side_effect=[
                    self.completed(capabilities), self.completed(result),
                ]) as run,
            ):
                self.assertEqual(native.run(mode, *arguments), result)
            self.assertEqual(run.call_count, 2)
            self.assertEqual(run.call_args_list[1].args[0], [
                str(helper), mode, *map(str, arguments),
            ])

    def test_window_owner_diagnostic_and_drag_probe_use_one_capability_handshake(self):
        capabilities = {
            "mode": "capabilities", "protocol": "zombie-background-input/v1",
            "resource": "zombie_background_input",
            "operations": ["inspect", "fit", "click", "drag", "scroll", *native.PROBE_OPERATIONS],
        }
        diagnostic = {
            "mode": "window-owner-self-test", "owner_connection_id": 1322955,
            "owner_pid": 80645, "owner_pid_matches_target": True,
        }
        drag = {"mode": "drag-owner-field-probe", "field_52": 1322955}
        helper = Path(__file__).resolve()
        args = (80645, 139332, 432, 833, 432, 333, 2, 33, 508, 949)
        with (
            patch.object(native, "_resolve_helper_path", return_value=helper),
            patch.object(native.subprocess, "run", side_effect=[
                self.completed(capabilities), self.completed(diagnostic), self.completed(drag),
            ]) as run,
        ):
            self.assertEqual(native.run("window-owner-self-test", 80645, 139332, 2, 33, 508, 949), diagnostic)
            self.assertEqual(native.run("drag-owner-field-probe", *args), drag)
        self.assertEqual(run.call_count, 3)
        self.assertEqual(run.call_args_list[1].args[0], [
            str(helper), "window-owner-self-test", "80645", "139332", "2", "33", "508", "949",
        ])
        self.assertEqual(run.call_args_list[2].args[0], [
            str(helper), "drag-owner-field-probe", *map(str, args),
        ])

    def test_target_input_observer_is_listen_only_bounded_and_pid_scoped(self):
        source = native.NATIVE_SOURCE_PATH.read_text(encoding="utf-8")
        self.assertIn("observe-target-input", native.PROBE_OPERATIONS)
        self.assertIn('if ([mode isEqualToString:@"observe-target-input"] && argc == 8)', source)
        start = source.index("static CGEventRef ObserveTargetInputCallback")
        end = source.index("// 将 windowNumber、PID、窗口字段", start)
        observer_source = source[start:end]
        self.assertLess(observer_source.index("ValidateTarget("), observer_source.index("CGEventTapCreateForPid("))
        for token in (
            "kCGEventTapOptionListenOnly", "kCGTailAppendEventTap",
            "CGEventMaskBit(kCGEventMouseMoved)", "CGEventMaskBit(kCGEventLeftMouseDown)",
            "CGEventMaskBit(kCGEventLeftMouseDragged)", "CGEventMaskBit(kCGEventLeftMouseUp)",
            "CGEventMaskBit(kCGEventScrollWheel)", "for (CGEventField field = 0; field <= 130; field++)",
            "CGEventGetLocation(event)", "readback.windowNumber", "CGEventGetTimestamp(event)",
            "context->windowLocationGetterValidated", "CGEventGetWindowLocation",
            "cg_event_window_location_finite", "cg_event_window_location_source",
            "MouseEventTypedMetadata(event, readback)",
            "CFRunLoopRunInMode(kCFRunLoopDefaultMode, 8.0, false)",
            "context->records.count >= 128", "return event;",
        ):
            self.assertIn(token, observer_source)
        for forbidden in (
            "CGEventTapCreate(", "CGEventPostToPid(", "PostFreshEventToPid(", "CGEventPostToPSN(",
            "CGEventPost(", "AXMakeProcessTrusted(",
        ):
            self.assertNotIn(forbidden, observer_source)
        self.assertIn("id cgWindowLocationValue = [NSNull null]", observer_source)
        self.assertIn("id cgWindowLocationFiniteValue = [NSNull null]", observer_source)
        self.assertIn("if (windowLocationGetterAvailable)", observer_source)
        self.assertIn('@"cg_event_window_location": cgWindowLocationValue', observer_source)
        self.assertIn('@"cg_event_window_location_finite": cgWindowLocationFiniteValue', observer_source)
        self.assertIn('@"location_in_window": @{ @"x": @(local.x), @"y": @(local.y) }', observer_source)
        observe_start = source.index("static NSDictionary *ObserveTargetInput(")
        observe_end = source.index("// 将 windowNumber、PID、窗口字段", observe_start)
        observer_flow = source[observe_start:observe_end]
        self.assertIn("cg_event_window_location_getter_validation", observer_flow)
        self.assertIn("ValidateWindowLocationGetter(&windowLocationGetter)", observer_flow)
        self.assertLess(
            observer_flow.index("ValidateWindowLocationGetter(&windowLocationGetter)"),
            observer_flow.index("CGEventTapCreateForPid("),
        )

    def test_target_input_observer_emits_ready_only_after_tap_setup_and_before_runloop(self):
        source = native.NATIVE_SOURCE_PATH.read_text(encoding="utf-8")
        observe_start = source.index("static NSDictionary *ObserveTargetInput(")
        observe_end = source.index("static CGEventRef CreateRawHIDMouseEvent", observe_start)
        observer = source[observe_start:observe_end]

        source_create = observer.index("CFMachPortCreateRunLoopSource(")
        source_failure = observer.index("if (source == NULL)")
        add_source = observer.index("CFRunLoopAddSource(runLoop, source, kCFRunLoopDefaultMode)")
        enable_tap = observer.index("CGEventTapEnable(tap, true)")
        ready_sample = observer.index("const CGEventTimestamp observerReadyMonotonicNS = CurrentMonotonicTimestampNanoseconds()")
        ready_log = observer.index('fprintf(stderr, "zombie-observer-ready pid=%d window=%d monotonic_ns=%llu\\n"')
        flush_ready = observer.index("fflush(stderr)", ready_log)
        run_loop = observer.index("CFRunLoopRunInMode(kCFRunLoopDefaultMode, 8.0, false)")
        finished_sample = observer.index("const CGEventTimestamp observationFinishedMonotonicNS = CurrentMonotonicTimestampNanoseconds()")
        self.assertLess(source_create, source_failure)
        self.assertLess(source_failure, add_source)
        self.assertLess(add_source, enable_tap)
        self.assertLess(enable_tap, ready_sample)
        self.assertLess(ready_sample, ready_log)
        self.assertLess(ready_log, flush_ready)
        self.assertLess(flush_ready, run_loop)
        self.assertLess(run_loop, finished_sample)

        failure_paths = observer[observer.index("if (tap == NULL)"):observer.index("CFRunLoopRef runLoop")]
        self.assertNotIn("zombie-observer-ready", failure_paths)
        self.assertNotIn("observer_ready_monotonic_ns", failure_paths)
        self.assertIn('@"observer_ready_monotonic_ns": @(observerReadyMonotonicNS)', observer)
        self.assertIn('@"observation_finished_monotonic_ns": @(observationFinishedMonotonicNS)', observer)
        self.assertIn("fprintf(stderr,", observer)
        self.assertNotIn("stdout", observer)

        cli_start = source.index('if ([mode isEqualToString:@"observe-target-input"] && argc == 8)')
        cli_end = source.index('if ([mode isEqualToString:@"fit"]', cli_start)
        observer_cli = source[cli_start:cli_end]
        self.assertLess(observer_cli.index("ObserveTargetInput("), observer_cli.index("WriteJSON(payload)"))

    def test_button_state_diagnostics_are_read_only_on_samples_and_observed_events(self):
        source = native.NATIVE_SOURCE_PATH.read_text(encoding="utf-8")
        states_start = source.index("static NSDictionary *ReadLeftButtonStatesReadOnly")
        states_end = source.index("// 读取前台 PID", states_start)
        states = source[states_start:states_end]
        self.assertIn("CGEventSourceButtonState(kCGEventSourceStateHIDSystemState, kCGMouseButtonLeft)", states)
        self.assertIn("CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, kCGMouseButtonLeft)", states)
        self.assertIn("left_button_hid_system_state_read_only", states)
        self.assertIn("left_button_combined_session_state_read_only", states)
        self.assertNotIn("if (", states)

        sample_start = source.index("static NSDictionary *Sample")
        sample_end = source.index("// 比较 AX 矩形", sample_start)
        self.assertIn("ReadLeftButtonStatesReadOnly()", source[sample_start:sample_end])

        callback_start = source.index("static CGEventRef ObserveTargetInputCallback")
        callback_end = source.index("// 仅在严格绑定的目标 PID", callback_start)
        callback = source[callback_start:callback_end]
        self.assertIn("CGEventSourceButtonState(kCGEventSourceStateHIDSystemState, kCGMouseButtonLeft)", callback)
        self.assertIn("CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, kCGMouseButtonLeft)", callback)
        self.assertIn("left_button_hid_system_state_read_only", callback)
        self.assertIn("left_button_combined_session_state_read_only", callback)
        for forbidden in ("CGRequestListenEventAccess(", "AXMakeProcessTrusted(", "CGEventPostToPid(", "PostFreshEventToPid(", "CGEventPost("):
            self.assertNotIn(forbidden, callback)

    def test_target_input_observer_separates_callback_entry_from_event_timestamp(self):
        source = native.NATIVE_SOURCE_PATH.read_text(encoding="utf-8")
        callback_start = source.index("static CGEventRef ObserveTargetInputCallback")
        callback_end = source.index("// 仅在严格绑定的目标 PID", callback_start)
        callback = source[callback_start:callback_end]

        event_check = callback.index("if (event == NULL) return event;")
        self.assertIn("CurrentMonotonicTimestampNanoseconds()", callback)
        callback_entry_sample = callback.index("CurrentMonotonicTimestampNanoseconds()")
        record_limit_check = callback.index("if (context->records.count >= 128)")
        objc_allocation = callback.index("@autoreleasepool")
        field_traversal = callback.index("for (CGEventField field = 0; field <= 130; field++)")
        self.assertLess(event_check, callback_entry_sample)
        self.assertLess(callback_entry_sample, record_limit_check)
        self.assertLess(callback_entry_sample, objc_allocation)
        self.assertLess(callback_entry_sample, field_traversal)

        self.assertIn('CGEventTimestamp timestamp = CGEventGetTimestamp(event);', callback)
        self.assertIn('@"cg_timestamp_raw": @(timestamp)', callback)
        self.assertIn(
            '@"observer_callback_entry_monotonic_ns": @(observerCallbackEntryMonotonicNS)',
            callback,
        )
        observe_start = source.index("static NSDictionary *ObserveTargetInput(")
        observe_end = source.index("static CGEventRef CreateRawHIDMouseEvent", observe_start)
        self.assertIn(
            '@"observer_callback_entry_monotonic_ns_semantics": '
            '@"tap callback entry; not actual post time or game processing time"',
            source[observe_start:observe_end],
        )
        self.assertIn(
            '@"cg_timestamp_raw_semantics": '
            '@"CGEvent embedded timestamp; not actual post time or game processing time"',
            source[observe_start:observe_end],
        )

    def test_target_input_observer_has_one_capability_handshake_and_extended_read_timeout(self):
        capabilities = {
            "mode": "capabilities", "protocol": "zombie-background-input/v1",
            "resource": "zombie_background_input",
            "operations": ["inspect", "fit", "click", "drag", "scroll", *native.PROBE_OPERATIONS],
        }
        result = {"mode": "observe-target-input", "listen_only": True, "events": []}
        args = (80645, 139332, 2, 33, 508, 949)
        helper = Path(__file__).resolve()
        with (
            patch.object(native, "_resolve_helper_path", return_value=helper),
            patch.object(native.subprocess, "run", side_effect=[self.completed(capabilities), self.completed(result)]) as run,
        ):
            self.assertEqual(native.run("observe-target-input", *args), result)
        self.assertEqual(run.call_count, 2)
        self.assertEqual(run.call_args_list[0].args[0], [str(helper), "capabilities"])
        self.assertEqual(run.call_args_list[1].args[0], [
            str(helper), "observe-target-input", *map(str, args),
        ])
        self.assertEqual(run.call_args_list[1].kwargs["timeout"], native.OBSERVE_TIMEOUT_SECONDS)

    def test_target_input_observer_preserves_structured_tap_creation_failure(self):
        capabilities = {
            "mode": "capabilities", "protocol": "zombie-background-input/v1",
            "resource": "zombie_background_input",
            "operations": ["inspect", "fit", "click", "drag", "scroll", *native.PROBE_OPERATIONS],
        }
        failure = {
            "mode": "observe-target-input", "tap_created": False,
            "listen_only": True, "input_post_called": False,
            "global_post_called": False, "activation_called": False,
            "error": "CGEventTapCreateForPid 失败；未尝试全局 tap 或其他路由",
        }
        helper = Path(__file__).resolve()
        output = io.StringIO()
        with (
            patch.object(native, "_resolve_helper_path", return_value=helper),
            patch.object(native.subprocess, "run", side_effect=[
                self.completed(capabilities), self.completed(failure, returncode=1),
            ]) as run,
            redirect_stdout(output),
        ):
            self.assertEqual(native.main([
                "observe-target-input", "80645", "139332", "2", "33", "508", "949",
            ]), 1)
        self.assertEqual(run.call_count, 2)
        self.assertEqual(json.loads(output.getvalue()), failure)

    def test_psn_cli_modes_require_capability_handshake_and_single_action_call(self):
        capabilities = {
            "mode": "capabilities", "protocol": "zombie-background-input/v1",
            "resource": "zombie_background_input",
            "operations": ["inspect", "fit", "click", "drag", "scroll", *native.PROBE_OPERATIONS],
        }
        self_test = {"mode": "psn-self-test", "passed": True}
        drag = {"mode": "drag-psn-probe", "post_route": "CGEventPostToPSN"}
        helper = Path(__file__).resolve()
        with (
            patch.object(native, "_resolve_helper_path", return_value=helper),
            patch.object(native.subprocess, "run", side_effect=[
                self.completed(capabilities), self.completed(self_test), self.completed(drag),
            ]) as run,
        ):
            self.assertEqual(native.run("psn-self-test"), self_test)
            self.assertEqual(native.run("drag-psn-probe", 42, 812, 40, 80, 40, 180, 1, 33, 508, 949), drag)
        self.assertEqual(run.call_count, 3)
        self.assertEqual(run.call_args_list[0].args[0], [str(helper), "capabilities"])
        self.assertEqual(run.call_args_list[1].args[0], [str(helper), "psn-self-test"])
        self.assertEqual(run.call_args_list[2].args[0], [
            str(helper), "drag-psn-probe", "42", "812", "40", "80", "40", "180", "1", "33", "508", "949",
        ])

    def test_native_cli_routes_offline_test_and_raw_candidate_once(self):
        offline_result = {"mode": "event-diff-self-test", "offline": True}
        drag_result = {"mode": "drag-raw-probe", "post_to_pid": 42}
        with patch.object(native, "run", side_effect=[offline_result, drag_result]) as run:
            output = io.StringIO()
            with redirect_stdout(output):
                self.assertEqual(native.main(["event-diff-self-test"]), 0)
                self.assertEqual(native.main(["drag-raw-probe", "42", "812", "40", "80", "40", "180", "1", "33", "508", "949"]), 0)
        self.assertEqual(run.call_args_list[0].args, ("event-diff-self-test",))
        self.assertEqual(run.call_args_list[1].args, (
            "drag-raw-probe", "42", "812", "40", "80", "40", "180", "1", "33", "508", "949",
        ))
        self.assertEqual([json.loads(line) for line in output.getvalue().splitlines()], [offline_result, drag_result])

    def test_native_cli_without_arguments_prints_usage_without_running_helper(self):
        output = io.StringIO()
        error = io.StringIO()
        with (
            patch.object(native, "run") as run,
            redirect_stdout(output), redirect_stderr(error),
        ):
            self.assertEqual(native.main([]), 2)
        run.assert_not_called()
        self.assertIn("event-diff-self-test", error.getvalue())

    def test_source_probe_variants_are_separate_pid_only_routes(self):
        source = native.NATIVE_SOURCE_PATH.read_text(encoding="utf-8")
        self.assertIn("drag-source-probe", native.PROBE_OPERATIONS)
        self.assertIn("scroll-source-probe", native.PROBE_OPERATIONS)
        self.assertIn('if ([mode isEqualToString:@"drag-source-probe"] && argc == 12)', source)
        self.assertIn('if ([mode isEqualToString:@"scroll-source-probe"] && argc == 11)', source)
        self.assertIn("CGEventSetSource(prime, source)", source)
        self.assertIn("CGEventSetSource(down, source)", source)
        self.assertIn("CGEventSetSource(up, source)", source)
        self.assertIn("CGEventCreateScrollWheelEvent(source, kCGScrollEventUnitLine, 1, lines)", source)
        self.assertNotRegex(source, r"\bCGEventPost\s*\(")

    def test_source_probe_variant_requires_advertised_capability(self):
        capabilities = {
            "mode": "capabilities", "protocol": "zombie-background-input/v1",
            "resource": "zombie_background_input",
            "operations": ["inspect", "fit", "click", "drag", "scroll"],
        }
        with (
            patch.object(native, "_resolve_helper_path", return_value=Path(__file__).resolve()),
            patch.object(native.subprocess, "run", return_value=self.completed(capabilities)) as run,
            self.assertRaisesRegex(native.NativeInputError, "不支持 drag-source-probe"),
        ):
            native.run("drag-source-probe", 80645, 139332, 432, 333, 432, 833, 2, 33, 508, 949)
        self.assertEqual(run.call_count, 1)
        self.assertEqual(run.call_args.args[0], [str(Path(__file__).resolve()), "capabilities"])

    def test_each_hid_source_probe_is_invoked_once_after_handshake(self):
        capabilities = {
            "mode": "capabilities", "protocol": "zombie-background-input/v1",
            "resource": "zombie_background_input",
            "operations": ["inspect", "fit", "click", "drag", "scroll", *native.PROBE_OPERATIONS],
        }
        helper = Path(__file__).resolve()
        probes = (
            ("drag-source-probe", (80645, 139332, 432, 333, 432, 833, 2, 33, 508, 949)),
            ("scroll-source-probe", (80645, 139332, 254, 533, -10, 2, 33, 508, 949)),
        )
        for mode, args in probes:
            native.reset_helper_cache()
            result = {"mode": mode, "source_variant": "hid_system"}
            with (
                patch.object(native, "_resolve_helper_path", return_value=helper),
                patch.object(native.subprocess, "run", side_effect=[self.completed(capabilities), self.completed(result)]) as run,
            ):
                self.assertEqual(native.run(mode, *args), result)
            self.assertEqual(run.call_count, 2)
            self.assertEqual(run.call_args_list[1].args[0], [
                str(helper), mode, *map(str, args),
            ])

    def test_drag_delta_probe_is_separate_and_reports_event_routing_fields(self):
        source = native.NATIVE_SOURCE_PATH.read_text(encoding="utf-8")
        self.assertIn("drag-delta-probe", native.PROBE_OPERATIONS)
        self.assertIn('if ([mode isEqualToString:@"drag-delta-probe"] && argc == 12)', source)
        self.assertIn("CGEventSetIntegerValueField(moved, kCGMouseEventDeltaX, x - previousX)", source)
        self.assertIn("CGEventSetIntegerValueField(moved, kCGMouseEventDeltaY, y - previousY)", source)
        self.assertIn('PostFreshEventToPid(pid, prime)', source)
        for field in (
            'CGEventGetIntegerValueField(event, kCGMouseEventDeltaX)',
            'CGEventGetIntegerValueField(event, kCGMouseEventDeltaY)',
            'CGEventGetIntegerValueField(event, kCGEventSourceStateID)',
            'CGEventGetIntegerValueField(event, (CGEventField)51)',
            'CGEventGetIntegerValueField(event, (CGEventField)55)',
            'CGEventGetIntegerValueField(event, (CGEventField)108)',
        ):
            self.assertIn(field, source)
        self.assertNotRegex(source, r"\bCGEventPost\s*\(")

    def test_drag_delta_probe_is_invokable_after_capability_handshake(self):
        capabilities = {
            "mode": "capabilities", "protocol": "zombie-background-input/v1",
            "resource": "zombie_background_input",
            "operations": ["inspect", "fit", "click", "drag", "scroll", "drag-delta-probe"],
        }
        result = {"mode": "drag-delta-probe", "routes": []}
        args = (80645, 139332, 432, 333, 432, 833, 2, 33, 508, 949)
        with (
            patch.object(native, "_resolve_helper_path", return_value=Path(__file__).resolve()),
            patch.object(native.subprocess, "run", side_effect=[self.completed(capabilities), self.completed(result)]) as run,
        ):
            self.assertEqual(native.run("drag-delta-probe", *args), result)
        self.assertEqual(run.call_count, 2)
        self.assertEqual(run.call_args_list[1].args[0], [
            str(Path(__file__).resolve()), "drag-delta-probe", *map(str, args),
        ])

    def test_old_helper_without_optional_drag_probe_rejects_before_input(self):
        capabilities = {
            "mode": "capabilities", "protocol": "zombie-background-input/v1",
            "resource": "zombie_background_input",
            "operations": ["inspect", "fit", "click", "drag", "scroll"],
        }
        with (
            patch.object(native, "_resolve_helper_path", return_value=Path(__file__).resolve()),
            patch.object(native.subprocess, "run", return_value=self.completed(capabilities)) as run,
            self.assertRaisesRegex(native.NativeInputError, "不支持 drag-delta-probe"),
        ):
            native.run("drag-delta-probe", 80645, 139332, 432, 333, 432, 833, 2, 33, 508, 949)
        self.assertEqual(run.call_count, 1)
        self.assertEqual(run.call_args.args[0], [str(Path(__file__).resolve()), "capabilities"])


if __name__ == "__main__":
    unittest.main()
