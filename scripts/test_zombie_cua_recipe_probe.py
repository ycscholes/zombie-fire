import json
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "scripts" / "zombie_cua_recipe_probe.m"
SKY_CAPTURE = ROOT / "docs" / "evidence" / "background-input" / "2026-10-20-real-sky-drag-observer.json"


class CuaRecipeProbeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._build_directory = tempfile.TemporaryDirectory(prefix="zombie-cua-recipe-")
        cls.addClassCleanup(cls._build_directory.cleanup)
        cls.probe = Path(cls._build_directory.name) / "zombie_cua_recipe_probe"
        build = subprocess.run(
            [
                "clang",
                "-fobjc-arc",
                "-O2",
                "-Wall",
                "-Wextra",
                "-framework",
                "AppKit",
                "-framework",
                "ApplicationServices",
                "-framework",
                "CoreGraphics",
                str(SOURCE),
                "-o",
                str(cls.probe),
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        if build.returncode != 0:
            raise AssertionError(
                "probe compile failed:\n"
                f"stdout:\n{build.stdout}\n"
                f"stderr:\n{build.stderr}"
            )
        result = subprocess.run(
            [str(cls.probe), "--self-test"], check=True, capture_output=True, text=True
        )
        cls.report = json.loads(result.stdout)

    def test_offline_plan_matches_the_pinned_drag_recipe(self):
        report = self.report
        self.assertTrue(report["offline"])
        self.assertEqual(report["event_count"], 17)
        self.assertEqual(
            [event["kind"] for event in report["events"]],
            ["move", "primer_down", "primer_up", "down"]
            + ["dragged"] * 12
            + ["up"],
        )
        self.assertEqual(
            [event["delay_after_ms"] for event in report["events"]],
            [15, 1, 100, 30] + [25] * 11 + [50, 100],
        )
        self.assertEqual(report["events"][1]["point"], report["events"][2]["point"])
        self.assertEqual(report["events"][1]["field_7_subtype"], 3)
        self.assertEqual(report["events"][2]["field_7_subtype"], 3)
        self.assertEqual(report["events"][3]["field_7_subtype"], 0)
        self.assertEqual(report["events"][-1]["field_7_subtype"], 0)
        self.assertEqual(report["events"][0]["field_0_phase"], 2)
        self.assertEqual(report["events"][0]["field_1_click_state"], 0)
        self.assertEqual(report["events"][1]["field_0_phase"], 1)
        self.assertEqual(report["events"][2]["field_0_phase"], 2)
        self.assertEqual(report["events"][3]["field_0_phase"], 3)
        self.assertEqual(report["events"][3]["field_1_click_state"], 1)

    def test_primer_point_is_outside_every_negative_or_positive_fixture_display(self):
        report = self.report
        point = report["primer_point"]
        self.assertLess(point["x"], 0)
        self.assertLess(point["y"], 0)
        for display in report["fixture_displays"]:
            self.assertFalse(
                display["x"] <= point["x"] < display["x"] + display["width"]
                and display["y"] <= point["y"] < display["y"] + display["height"]
            )
        self.assertTrue(report["primer_outside_target"])

    def test_post_timing_fixture_separates_real_intervals_from_configured_delay(self):
        fixture = self.report["post_timing_fixture"]
        self.assertTrue(fixture["offline"])
        self.assertFalse(fixture["real_post_called"])
        self.assertEqual(fixture["post_count"], 0)
        self.assertTrue(fixture["passed"])
        records = fixture["records"]
        self.assertEqual(
            [record["event"] for record in records],
            ["application_activated", "dragged", "gesture_safety_release"],
        )
        self.assertEqual(records[0]["post_duration_ns"], 1_000)
        self.assertEqual(records[0]["configured_delay_after_ms"], 50)
        self.assertIsNone(records[0]["interval_from_previous_post_start_ns"])
        self.assertEqual(records[1]["configured_delay_after_ms"], 30)
        self.assertEqual(records[1]["interval_from_previous_post_start_ns"], 31_000_000)
        self.assertEqual(records[1]["gap_since_previous_post_end_ns"], 30_999_000)
        self.assertNotEqual(
            records[0]["configured_delay_after_ms"] * 1_000_000,
            records[1]["interval_from_previous_post_start_ns"],
        )
        self.assertEqual(records[1]["guard_elapsed_ns"], 400)
        self.assertEqual(records[2]["guard_elapsed_ns"], 900)

    def test_notification_mouse_and_safety_senders_share_timing_records(self):
        source = SOURCE.read_text(encoding="utf-8")
        for configured_notification_delay in (
            "context->previousTimestamp, 50, guardElapsedNs",
            "&previousTimestamp, 50, initialPreflightGuardElapsedNs",
            "&previousTimestamp, 50, cleanupGuardElapsedNs",
        ):
            self.assertIn(configured_notification_delay, source)
        self.assertGreaterEqual(source.count("usleep(50000);"), 3)
        for sender, end_marker, fact_recorder in (
            ("static BOOL PostFocusNotification", "static BOOL HostActivatedDragProtectionCheck",
             "RecordFocusNotificationPost"),
            ("static BOOL PostCuaEvent", "static NSDictionary *RecipeFailure",
             "RecordCuaPostFact"),
        ):
            start = source.index(sender)
            end = source.index(end_marker, start)
            body = source[start:end]
            self.assertIn("CurrentMonotonicTimestampNanoseconds()", body)
            self.assertIn("CuaPostTimingFields(routes", body)
            self.assertLess(body.index(fact_recorder), body.index("CuaPostTimingFields(routes"))

    def test_raw_field_58_and_public_timestamp_effects_are_measured_separately(self):
        report = self.report
        self.assertIn("raw_setter_field_58", report["timestamp_measurement"])
        self.assertIn("raw_setter_cg_timestamp", report["timestamp_measurement"])
        self.assertIn("public_setter_field_58", report["timestamp_measurement"])
        self.assertIn("public_setter_cg_timestamp", report["timestamp_measurement"])
        self.assertEqual(report["events"][0]["field_58_readback"], report["field_58_fixture_value"])
        self.assertEqual(report["events"][0]["field_58_source"], "SkyLight SLEventSetIntegerValueField")

    def test_self_test_is_offline_and_prebuilds_every_safety_release(self):
        report = self.report
        for key in (
            "window_discovery_called",
            "target_owner_lookup_called",
            "screen_sampling_called",
            "display_query_called",
            "input_post_called",
            "global_post_called",
            "activation_called",
            "cursor_warp_called",
        ):
            self.assertFalse(report[key], key)
        self.assertEqual(report["prepared_safety_release_count"], 13)
        self.assertTrue(report["release_events_prebuilt"])
        self.assertEqual(report["post_count"], 0)
        native = report["native_recipe"]
        self.assertEqual(native["event_count"], 15)
        self.assertEqual(native["safety_release_count"], 13)
        self.assertEqual(native["route"], "CGEventPostToPid(pid,event)")
        self.assertEqual(native["post_count"], 0)
        self.assertTrue(native["window_and_pid_match"])
        self.assertTrue(native["timestamps_strictly_increasing"])
        self.assertEqual(
            [event["event"] for event in native["events"]],
            ["move", "down"] + ["dragged"] * 12 + ["up"],
        )
        self.assertEqual(
            [event["event_type"] for event in native["events"]],
            [5, 1] + [6] * 12 + [2],
        )
        self.assertTrue(native["uses_nsevent_constructor"])
        expected_release_points = [{"x": 123.0, "y": 456.0}]
        for step in range(1, 13):
            expected_release_points.append(
                {
                    "x": float(123 + int((111 * step / 12) + 0.5)),
                    "y": float(456 + int((111 * step / 12) + 0.5)),
                }
            )
        self.assertEqual(
            [release["global_location"] for release in native["safety_releases"]],
            expected_release_points,
        )

    def test_background_gate_allows_offscreen_unminimized_target_only(self):
        gate = self.report["background_window_gate"]
        self.assertFalse(gate["fixture_target_onscreen"])
        self.assertTrue(gate["offscreen_unminimized_allowed"])
        self.assertTrue(gate["minimized_rejected"])
        self.assertTrue(gate["target_frontmost_rejected"])
        self.assertTrue(gate["runtime_external_app_allowed"])
        self.assertTrue(gate["runtime_outer_wechat_frontmost_rejected"])
        self.assertTrue(gate["runtime_frontmost_rejected"])

    def test_sky_observed_recipe_matches_captured_shape_and_keeps_zero_distance_drag(self):
        self.assertIn("sky_observed_recipe", self.report)
        report = self.report["sky_observed_recipe"]
        capture = json.loads(SKY_CAPTURE.read_text(encoding="utf-8"))
        captured = capture["events"]
        events = report["events"]

        self.assertTrue(report["offline"])
        self.assertEqual(report["event_count"], 8)
        self.assertEqual(report["core_event_count"], 5)
        self.assertEqual(
            [event["event_type"] for event in events],
            [event["event_type"] for event in captured],
        )
        self.assertEqual(events[0]["global_location"], captured[0]["global_location"])
        self.assertEqual(
            [event["global_location"] for event in events[3:]],
            [event["global_location"] for event in captured[3:]],
        )
        self.assertEqual(
            [event["event_number"] for event in events],
            [event["fields_0_to_130"][0] for event in captured],
        )
        self.assertEqual(
            [event["click_state"] for event in events],
            [event["fields_0_to_130"][1] for event in captured],
        )
        self.assertEqual(
            [event["pressure"] for event in events],
            [event["cg_pressure"] for event in captured],
        )
        self.assertEqual(
            [event["subtype"] for event in events],
            [event["fields_0_to_130"][7] for event in captured],
        )
        self.assertEqual([event["flags"] for event in events], [0] * 8)
        self.assertEqual([event["pressure"] for event in events], [1] * 8)
        self.assertEqual([event["subtype"] for event in events], [3] * 8)
        self.assertEqual([event["click_state"] for event in events], [1, 1, 1, 1, 0, 0, 0, 1])
        self.assertEqual([event["event_number"] for event in events], [150, 1, 2, 151, 152, 152, 152, 151])
        self.assertEqual(
            [event["event"] for event in events],
            ["move", "primer_down", "primer_up", "down", "dragged", "dragged", "dragged", "up"],
        )
        self.assertEqual(events[3]["global_location"], events[4]["global_location"])
        self.assertEqual(events[3]["global_location"], events[0]["global_location"])
        self.assertEqual(events[5]["global_location"], {
            "x": (events[3]["global_location"]["x"] + events[6]["global_location"]["x"]) / 2,
            "y": (events[3]["global_location"]["y"] + events[6]["global_location"]["y"]) / 2,
        })
        self.assertEqual(events[6]["global_location"], events[7]["global_location"])
        self.assertTrue(report["zero_distance_drag_preserved"])
        self.assertTrue(all("nsevent_location_in_window" in event for event in events))
        self.assertEqual(
            report["nsevent_location_in_window_semantics"],
            "AppKit eventWithCGEvent readback only; offline fixture does not establish live window mapping",
        )
        self.assertTrue(report["primer_outside_all_displays_and_target"])
        self.assertNotEqual(report["primer_point"], captured[1]["global_location"])
        self.assertIn("not a universal requirement", report["event_number_policy"])
        self.assertIn("not inferred from capture", report["delay_policy"])

    def test_sky_observed_recipe_uses_dynamic_owner_binding_and_five_safe_releases(self):
        report = self.report["sky_observed_recipe"]
        self.assertEqual(report["receiver_pid_fixture"], 424242)
        self.assertEqual(report["receiver_window_fixture"], 525252)
        self.assertEqual(report["owner_connection_fixture"], 616161)
        self.assertEqual(report["prepared_safety_release_count"], 5)
        self.assertEqual(report["core_safety_release_count"], 4)
        self.assertTrue(report["primer_release_reuses_primer_up"])
        self.assertTrue(report["release_events_prebuilt"])
        self.assertEqual(
            [entry["after"] for entry in report["release_mapping"]],
            ["core_down_start", "dragged_start", "dragged_mid", "dragged_end", "primer_down"],
        )
        self.assertEqual(
            [entry["location"] for entry in report["release_mapping"][:4]],
            [
                {"x": 432, "y": 833}, {"x": 432, "y": 833},
                {"x": 432, "y": 583}, {"x": 432, "y": 333},
            ],
        )
        self.assertEqual(report["post_count"], 0)
        self.assertEqual(report["route"], "CGEventPostToPid(pid,event)")
        self.assertTrue(report["timestamps_strictly_increasing"])
        self.assertIn("fixture stamps only", report["timestamp_policy"])
        self.assertIn("current monotonic time immediately before each post", report["timestamp_policy"])
        self.assertEqual(report["delay_between_posts_ms"], 30)
        self.assertEqual(report["settle_after_up_ms"], 300)
        for event in report["events"]:
            self.assertEqual(event["target_pid_field_readback"], 424242)
            self.assertEqual(event["window_51_readback"], 525252)
            self.assertEqual(event["window_91_readback"], 525252)
            self.assertEqual(event["window_92_readback"], 525252)
            self.assertEqual(event["owner_connection_id_field_52"], 616161)
            self.assertEqual(event["target_pid"], 424242)
            self.assertEqual(event["window_id"], 525252)

    def test_sky_observed_cli_is_explicit_and_invalid_or_unknown_forms_post_nothing(self):
        invalid = subprocess.run(
            [
                str(self.probe), "--execute", "runtime-sky-observed", "currentWeChat",
                "0", "0", "2", "33", "508", "949", "0", "0",
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        invalid_report = json.loads(invalid.stdout)
        self.assertNotEqual(invalid.returncode, 0)
        self.assertEqual(invalid_report["post_count"], 0)
        self.assertFalse(invalid_report["input_post_called"])

        unknown = subprocess.run(
            [str(self.probe), "--execute", "runtime-sky-unknown", "currentWeChat"],
            check=False,
            capture_output=True,
            text=True,
        )
        unknown_report = json.loads(unknown.stdout)
        self.assertNotEqual(unknown.returncode, 0)
        self.assertEqual(unknown_report["mode"], "usage")
        self.assertEqual(unknown_report.get("post_count", 0), 0)
        self.assertFalse(unknown_report.get("input_post_called", False))

        without_execute = subprocess.run(
            [str(self.probe), "runtime-sky-observed", "currentWeChat", "424242", "525252",
             "5", "33", "508", "949", "434343", "535353"],
            check=False,
            capture_output=True,
            text=True,
        )
        without_execute_report = json.loads(without_execute.stdout)
        self.assertNotEqual(without_execute.returncode, 0)
        self.assertEqual(without_execute_report["mode"], "usage")
        self.assertEqual(without_execute_report.get("post_count", 0), 0)

    def test_focus_notification_fixture_orders_returned_then_bounded_deactivated_cleanup(self):
        fixture = self.report["focus_notification_fixture"]
        self.assertTrue(fixture["offline"])
        self.assertFalse(fixture["runtime_validation_called"])
        self.assertFalse(fixture["global_ax_query_called"])
        self.assertEqual(fixture["post_count"], 0)
        self.assertEqual(
            [(event["name"], event["nsevent_type"], event["nsevent_subtype"])
             for event in fixture["events"]],
            [("focus_returned", 21, -32768), ("deactivated_cleanup", 13, 2)],
        )
        clean = fixture["decisions"]["clean_external_background"]
        self.assertTrue(clean["returned_allowed"])
        self.assertTrue(clean["cleanup_allowed"])
        self.assertEqual(clean["sequence"], ["focus_returned", "deactivated_cleanup"])
        self.assertEqual(clean["fixture_post_count"], 2)

    def test_focus_notification_fixture_refuses_missing_baseline_and_skips_unsafe_cleanup(self):
        decisions = self.report["focus_notification_fixture"]["decisions"]
        missing = decisions["baseline_missing"]
        self.assertFalse(missing["returned_allowed"])
        self.assertEqual(missing["fixture_post_count"], 0)
        for name in ("host_or_runtime_frontmost", "runtime_binding_changed", "ax_focus_target", "ax_focus_unknown"):
            with self.subTest(name=name):
                decision = decisions[name]
                self.assertTrue(decision["research_stopped"])
                self.assertFalse(decision["cleanup_allowed"])
                self.assertEqual(decision["fixture_post_count"], 1)
        for name in ("cursor_changed_external_focus_same", "external_focus_changed_cursor_same"):
            with self.subTest(name=name):
                decision = decisions[name]
                self.assertTrue(decision["research_stopped"])
                self.assertTrue(decision["cleanup_allowed"])
                self.assertEqual(decision["fixture_post_count"], 2)

    def test_cleanup_preflight_detects_late_protection_change_but_still_cleans_up(self):
        decision = self.report["focus_notification_fixture"]["decisions"][
            "cleanup_preflight_protection_changed_after_return_sample"
        ]
        self.assertTrue(decision["after_returned_sample_unchanged"])
        self.assertTrue(decision["cleanup_preflight_protection_changed"])
        self.assertTrue(decision["research_stopped"])
        self.assertTrue(decision["cleanup_allowed"])
        self.assertEqual(decision["fixture_post_count"], 2)
        self.assertEqual(self.report["focus_notification_fixture"]["exit_status"]["protection_failure"], 1)

    def test_post_callback_status_survives_report_exceptions_and_avoids_duplicate_cleanup(self):
        fixture = self.report["focus_notification_post_exception_fixture"]
        self.assertTrue(fixture["offline"])
        after_returned = fixture["after_returned_report_exception"]
        self.assertTrue(after_returned["returned_posted"])
        self.assertTrue(after_returned["cleanup_required"])
        self.assertEqual(after_returned["post_count"], 1)
        after_deactivated = fixture["after_deactivated_report_exception"]
        self.assertTrue(after_deactivated["deactivated_posted"])
        self.assertFalse(after_deactivated["cleanup_required"])
        self.assertEqual(after_deactivated["post_count"], 2)
        self.assertEqual(fixture["duplicate_post_count"], 0)
        exit_status = self.report["focus_notification_fixture"]["exit_status"]
        self.assertEqual(exit_status["successful_pair"], 0)
        self.assertEqual(exit_status["zero_post_rejection"], 2)
        self.assertEqual(exit_status["partial_post"], 1)
        self.assertEqual(exit_status["cleanup_unverified"], 1)

    def test_app_activation_fixture_uses_exact_appkit_pair_and_selected_receiver(self):
        fixture = self.report["application_activation_notification_fixture"]
        self.assertTrue(fixture["offline"])
        self.assertFalse(fixture["runtime_validation_called"])
        self.assertFalse(fixture["global_ax_query_called"])
        self.assertEqual(fixture["post_count"], 0)
        self.assertEqual(
            [(event["name"], event["nsevent_type"], event["nsevent_subtype"])
             for event in fixture["events"]],
            [("application_activated", 13, 1), ("deactivated_cleanup", 13, 2)],
        )
        self.assertNotIn(21, [event["nsevent_type"] for event in fixture["events"]])
        self.assertNotIn("mouse_event_count", fixture)
        decisions = fixture["decisions"]
        clean = decisions["clean_external_background"]
        self.assertTrue(clean["activated_allowed"])
        self.assertTrue(clean["cleanup_allowed"])
        self.assertEqual(clean["sequence"], ["application_activated", "deactivated_cleanup"])
        self.assertEqual(clean["fixture_post_count"], 2)

        receivers = fixture["receiver_layers"]
        self.assertEqual(receivers["host"], {"pid": 424242, "window_id": 525252})
        self.assertEqual(receivers["runtime"], {"pid": 434343, "window_id": 535353})
        self.assertNotEqual(receivers["host"]["pid"], receivers["runtime"]["pid"])
        self.assertNotEqual(receivers["host"]["window_id"], receivers["runtime"]["window_id"])

    def test_app_activation_fixture_cleans_after_protection_change_and_skips_unsafe_targets(self):
        decisions = self.report["application_activation_notification_fixture"]["decisions"]
        for name in ("after_activation_protection_change", "after_activation_external_app_change"):
            with self.subTest(name=name):
                decision = decisions[name]
                self.assertTrue(decision["research_stopped"])
                self.assertTrue(decision["cleanup_allowed"])
                self.assertEqual(decision["fixture_post_count"], 2)
        for name in (
            "after_activation_target_frontmost",
            "after_activation_ax_focus_target",
            "after_activation_ax_unknown",
        ):
            with self.subTest(name=name):
                decision = decisions[name]
                self.assertTrue(decision["research_stopped"])
                self.assertFalse(decision["cleanup_allowed"])
                self.assertEqual(decision["fixture_post_count"], 1)
        exception = decisions["after_activation_exception"]
        self.assertTrue(exception["cleanup_required"])
        self.assertTrue(exception["activated_posted"])
        self.assertTrue(exception["deactivated_posted"])
        self.assertEqual(exception["post_count"], 2)

    def test_host_activated_sky_drag_fixture_uses_real_builder_and_shared_safety_decisions(self):
        fixture = self.report["host_activated_sky_drag_fixture"]
        self.assertTrue(fixture["offline"])
        self.assertFalse(fixture["runtime_validation_called"])
        self.assertFalse(fixture["global_ax_query_called"])
        self.assertEqual(fixture["post_count"], 0)
        self.assertEqual(fixture["notification_post_count"], 0)
        self.assertEqual(fixture["mouse_post_count"], 0)
        self.assertEqual(fixture["total_post_count"], 0)
        self.assertEqual(fixture["receiver_layer"], "host")
        self.assertEqual(fixture["receiver_layers"]["host"], {"pid": 424242, "window_id": 525252})
        self.assertEqual(fixture["receiver_layers"]["runtime"], {"pid": 434343, "window_id": 535353})
        self.assertEqual(
            [(event["name"], event["nsevent_type"], event["nsevent_subtype"])
             for event in fixture["notifications"]],
            [("application_activated", 13, 1), ("deactivated_cleanup", 13, 2)],
        )
        self.assertEqual(
            [event["event"] for event in fixture["mouse_plan"]],
            ["move", "primer_down", "primer_up", "down", "dragged", "dragged", "dragged", "up"],
        )
        self.assertEqual([event["click_state"] for event in fixture["mouse_plan"]], [1, 1, 1, 1, 0, 0, 0, 1])
        self.assertEqual(fixture["mouse_plan"][1]["global_location"], fixture["primer_point"])
        self.assertTrue(fixture["prebuilt_batch_is_reused_by_execution_path"])
        self.assertEqual(fixture["success"]["notification_post_count"], 2)
        self.assertEqual(fixture["success"]["mouse_post_count"], 8)
        self.assertEqual(fixture["success"]["total_post_count"], 10)
        self.assertEqual(fixture["success"]["exit_status"], 0)
        self.assertEqual(fixture["success"]["post_order"], [
            "application_activated", "move", "primer_down", "primer_up",
            "down", "dragged", "dragged", "dragged", "up", "deactivated_cleanup",
        ])
        decisions = fixture["decisions"]
        activation = decisions["activation_preflight_initial_false"]
        self.assertFalse(activation["activated_already_posted"])
        self.assertTrue(activation["preflight_allowed"])
        self.assertTrue(activation["already_posted_rejected"])
        self.assertTrue(activation["protection_failure_rejected"])
        self.assertTrue(activation["activated_posted"])
        self.assertEqual(activation["notification_post_count"], 1)
        failed_gate = decisions["activation_gate_failed"]
        self.assertFalse(failed_gate["activation_preflight_allowed"])
        self.assertFalse(failed_gate["activated_posted"])
        self.assertEqual(failed_gate["notification_post_count"], 0)
        self.assertEqual(failed_gate["mouse_post_count"], 0)
        held = decisions["mid_held_exception"]
        self.assertTrue(held["safety_up_posted"])
        self.assertTrue(held["deactivated_posted"])
        self.assertEqual(held["safety_up_count"], 1)
        self.assertEqual(held["exit_status"], 1)
        self.assertTrue(decisions["unsafe_target_skips_deactivated"]["cleanup_skipped"])
        self.assertTrue(decisions["global_ax_change_stops_mouse"]["research_stopped"])
        self.assertEqual(decisions["global_ax_change_stops_mouse"]["mouse_post_count"], 0)
        logger = decisions["first_post_logger_exception"]
        self.assertTrue(logger["activated_posted"])
        self.assertTrue(logger["cleanup_required"])
        self.assertTrue(logger["deactivated_posted"])
        self.assertEqual(logger["notification_post_count"], 2)
        mouse_logger = decisions["mouse_post_logger_exception"]
        self.assertEqual(mouse_logger["core_mouse_post_count"], 1)
        self.assertTrue(mouse_logger["safety_up_required"])
        self.assertEqual(mouse_logger["safety_up_count"], 1)
        self.assertTrue(mouse_logger["deactivated_posted"])
        self.assertEqual(mouse_logger["notification_post_count"], 2)
        self.assertEqual(mouse_logger["mouse_post_count"], 2)
        self.assertEqual(mouse_logger["total_post_count"], 4)
        self.assertEqual(mouse_logger["exit_status"], 1)

    def test_host_activated_sky_drag_shared_report_builder_handles_notification_routes(self):
        fixture = self.report["host_activated_sky_drag_report_fixture"]
        self.assertTrue(fixture["offline"])
        self.assertTrue(fixture["normal_report_built"])
        report = fixture["normal_report"]
        self.assertEqual(report["receiver_layer"], "host")
        self.assertEqual(report["event_count"], 8)
        self.assertEqual(report["route_count"], 10)
        self.assertEqual(report["post_order"], [
            "application_activated", "move", "primer_down", "primer_up",
            "down", "dragged", "dragged", "dragged", "up", "deactivated_cleanup",
        ])
        self.assertEqual(report["release_post_count"], 0)
        self.assertTrue(report["global_ax_guard_samples_preserved"])
        self.assertEqual(fixture["post_count"], 0)

    def test_host_activated_sky_drag_cli_rejects_invalid_and_implicit_invocation_offline(self):
        invalid = subprocess.run(
            [
                str(self.probe), "--execute", "host-activated-sky-drag", "currentWeChat",
                "0", "525252", "2", "33", "508", "949", "434343", "535353",
            ],
            check=False, capture_output=True, text=True,
        )
        self.assertEqual(invalid.returncode, 2)
        report = json.loads(invalid.stdout)
        self.assertEqual(report["mode"], "host-activated-sky-drag-live")
        self.assertEqual(report["receiver_layer"], "host")
        self.assertEqual(report["post_count"], 0)
        self.assertEqual(report["exit_status"], 2)
        self.assertFalse(report["activated_post_called"])
        self.assertEqual(report["mouse_post_count"], 0)
        self.assertFalse(report["runtime_validation_called"])
        implicit = subprocess.run(
            [
                str(self.probe), "host-activated-sky-drag", "currentWeChat",
                "424242", "525252", "2", "33", "508", "949", "434343", "535353",
            ],
            check=False, capture_output=True, text=True,
        )
        self.assertEqual(implicit.returncode, 2)
        self.assertEqual(json.loads(implicit.stdout)["mode"], "usage")

    def test_host_window_activated_sky_drag_fixture_uses_shared_window_factory_and_actual_plan(self):
        fixture = self.report["host_window_activated_sky_drag_fixture"]
        self.assertTrue(fixture["offline"])
        self.assertFalse(fixture["runtime_validation_called"])
        self.assertFalse(fixture["global_ax_query_called"])
        self.assertEqual(fixture["post_count"], 0)
        factory = fixture["activation_factory"]
        self.assertEqual(factory["route"], "window_activation_point")
        self.assertEqual(factory["event_count"], 3)
        activated, point_down, point_up = factory["events"]
        self.assertEqual(
            (activated["nsevent_readback"]["type"], activated["nsevent_readback"]["subtype"]),
            (13, 1),
        )
        self.assertEqual(activated["nsevent_readback"]["window_number"], 525252)
        self.assertEqual(activated["nsevent_readback"]["modifier_flags"], 0xC0000)
        self.assertEqual([point_down["nsevent_readback"]["type"], point_up["nsevent_readback"]["type"]], [1, 2])
        self.assertEqual([point_down["nsevent_readback"]["event_number"], point_up["nsevent_readback"]["event_number"]], [1, 2])
        for event in (point_down, point_up):
            self.assertEqual(event["nsevent_readback"]["window_number"], 525252)
            self.assertEqual(event["nsevent_readback"]["click_count"], 1)
            self.assertEqual(event["nsevent_readback"]["pressure"], 1)
            self.assertEqual(event["cg_readback"]["field_3_button"], 0)
            self.assertEqual(event["cg_readback"]["field_7_subtype"], 3)
            self.assertEqual(event["cg_readback"]["field_91"], 525252)
            self.assertEqual(event["cg_readback"]["field_92"], 525252)
            self.assertEqual(event["cg_readback"]["window_location_set_argument"], {"x": -19, "y": 950})
            self.assertEqual(event["cg_readback"]["field_52"], 0)
        self.assertEqual(
            [event["event"] for event in fixture["mouse_plan"]],
            ["move", "activation_point_mouse_down", "activation_point_mouse_up", "down", "dragged", "dragged", "dragged", "up"],
        )
        self.assertEqual(fixture["mouse_plan"][1]["global_location"], fixture["activation_point"])
        self.assertEqual(fixture["mouse_plan"][2]["global_location"], fixture["activation_point"])
        self.assertEqual(fixture["mouse_event_count"], 8)
        self.assertTrue(fixture["prebuilt_batch_is_reused_by_execution_path"])
        coordinate = fixture["coordinate_policy"]
        self.assertEqual(coordinate["name"], "global CG point; local host-window stamp; flipped=false")
        self.assertEqual(coordinate["global_start"], {"x": 432.0, "y": 833.0})
        self.assertEqual(coordinate["local_start"], {"x": 414.0, "y": 800.0})
        self.assertTrue(coordinate["global_and_local_are_distinct"])
        self.assertIn("0x10075dc20", coordinate["evidence"])
        self.assertIn("0x10075e184..0x10075e230", coordinate["evidence"])
        for event in fixture["mouse_plan"]:
            global_point = event["global_location"]
            local_stamp = event["window_location_set_argument"]
            self.assertEqual(local_stamp, {
                "x": global_point["x"] - 18.0,
                "y": global_point["y"] - 33.0,
            })
            self.assertFalse(event["window_uses_flipped_coordinates"])
        self.assertEqual(len(fixture["safety_release_plan"]), fixture["prebuilt_safety_up_count"])
        for release in fixture["safety_release_plan"]:
            global_point = release["global_location"]
            self.assertEqual(release["window_location_set_argument"], {
                "x": global_point["x"] - 18.0,
                "y": global_point["y"] - 33.0,
            })
            self.assertTrue(release["safety_release"])
        self.assertEqual(
            point_down["cg_readback"]["window_location_set_argument"],
            {"x": -19.0, "y": 950.0},
        )
        self.assertEqual(
            point_up["cg_readback"]["window_location_set_argument"],
            {"x": -19.0, "y": 950.0},
        )
        report_fixture = fixture["report_fixture"]
        self.assertTrue(report_fixture["normal_report_built"])
        missing_point_report = report_fixture["missing_point_report"]
        self.assertFalse(missing_point_report["activation_point_known"])
        self.assertIsNone(missing_point_report["activation_point"])
        nonfinite_point_report = report_fixture["nonfinite_point_report"]
        self.assertFalse(nonfinite_point_report["activation_point_known"])
        self.assertIsNone(nonfinite_point_report["activation_point"])

    def test_host_window_activated_sky_drag_shared_gate_fixtures_cover_stop_and_cleanup_paths(self):
        fixture = self.report["host_window_activated_sky_drag_fixture"]
        decisions = fixture["decisions"]
        self.assertFalse(decisions["point_missing"]["preflight_allowed"])
        self.assertFalse(decisions["point_inside_display"]["preflight_allowed"])
        self.assertFalse(decisions["display_layout_changed"]["activation_gate_allowed"])
        typed_point = decisions["typed_point_metadata"]
        self.assertTrue(typed_point["valid_extracted"])
        self.assertEqual(typed_point["extracted_point"], fixture["activation_point"])
        self.assertTrue(typed_point["missing_rejected"])
        self.assertTrue(typed_point["wrong_type_rejected"])
        self.assertTrue(typed_point["nonfinite_rejected"])
        self.assertTrue(decisions["move_before_activation"]["preactivation_guard_allowed"])
        self.assertFalse(decisions["move_before_activation"]["activated_posted"])
        gate_failed = decisions["activation_gate_fails_after_move"]
        self.assertEqual(gate_failed["mouse_post_count"], 1)
        self.assertEqual(gate_failed["notification_post_count"], 0)
        self.assertEqual(gate_failed["exit_status"], 1)
        held = decisions["held_exception_cleanup"]
        self.assertEqual(held["safety_up_count"], 1)
        self.assertTrue(held["deactivated_posted"])
        self.assertEqual(held["exit_status"], 1)
        success = fixture["success"]
        self.assertEqual(success["notification_post_count"], 2)
        self.assertEqual(success["mouse_post_count"], 8)
        self.assertEqual(success["total_post_count"], 10)
        self.assertEqual(success["exit_status"], 0)
        self.assertEqual(success["post_order"], [
            "move", "application_activated", "activation_point_mouse_down",
            "activation_point_mouse_up", "down", "dragged", "dragged", "dragged",
            "up", "deactivated_cleanup",
        ])

    def test_host_window_activated_sky_drag_cli_rejects_bad_or_implicit_forms_offline(self):
        invalid = subprocess.run(
            [str(self.probe), "--execute", "host-window-activated-sky-drag", "currentWeChat",
             "0", "525252", "2", "33", "508", "949", "434343", "535353"],
            check=False, capture_output=True, text=True,
        )
        self.assertEqual(invalid.returncode, 2)
        report = json.loads(invalid.stdout)
        self.assertEqual(report["mode"], "host-window-activated-sky-drag-live")
        self.assertEqual(report["post_count"], 0)
        self.assertEqual(report["exit_status"], 2)
        self.assertFalse(report["activated_post_called"])
        self.assertEqual(report["mouse_post_count"], 0)
        implicit = subprocess.run(
            [str(self.probe), "host-window-activated-sky-drag", "currentWeChat",
             "424242", "525252", "2", "33", "508", "949", "434343", "535353"],
            check=False, capture_output=True, text=True,
        )
        self.assertEqual(implicit.returncode, 2)
        self.assertEqual(json.loads(implicit.stdout)["mode"], "usage")

    def test_global_focus_parent_offline_fixture_accepts_only_equal_app_window(self):
        fixture = self.report["global_focus_parent_fixture"]
        self.assertTrue(fixture["offline"])
        self.assertFalse(fixture["diagnostic_called"])
        self.assertFalse(self.report["global_focus_parent_query_called"])
        cases = fixture["cases"]
        self.assertTrue(cases["ax_window_direct"]["accepted"])
        self.assertEqual(cases["ax_window_direct"]["parent_queries"], 0)
        self.assertTrue(cases["same_pid_parent_chain"]["accepted"])
        self.assertEqual(cases["same_pid_parent_chain"]["accepted_depth"], 2)
        self.assertEqual(cases["same_pid_parent_chain"]["parent_queries"], 2)
        for name, reason, parent_queries in (
            ("cross_pid", "focused_app_pid_changed", 1),
            ("cycle", "cycle_detected", 1),
            ("depth_limit", "max_parent_depth", 16),
            ("no_window", "no_parent", 1),
            ("parent_type_error", "parent_type_invalid", 1),
        ):
            with self.subTest(name=name):
                self.assertFalse(cases[name]["accepted"])
                self.assertEqual(cases[name]["reason"], reason)
                self.assertEqual(cases[name]["parent_queries"], parent_queries)

    def test_global_focus_parent_diagnostic_is_read_only_and_cli_is_separate_from_self_test(self):
        source = SOURCE.read_text(encoding="utf-8")
        self.assertIn('strcmp(argv[1], "--inspect-global-focus-parents") == 0', source)
        start = source.index("static NSDictionary *InspectGlobalFocusParents")
        end = source.index("static NSDictionary *CuaRouteRecord", start)
        diagnostic = source[start:end]
        for forbidden in (
            "CGEventPost", "CGEventCreateMouseEvent", "AXUIElementSetAttributeValue",
            "activateWithOptions", "kAXTitleAttribute", "kAXValueAttribute",
        ):
            self.assertNotIn(forbidden, diagnostic)
        self.assertIn("kAXWindowAttribute", diagnostic)
        self.assertIn("kAXParentAttribute", diagnostic)
        self.assertIn("CFEqual", diagnostic)
        self.assertIn("kCuaFocusParentMaxDepth", diagnostic)
        self.assertIn("global_focus_parent_query_called", source)

    def test_global_focus_parent_samples_frontmost_before_ax_and_requires_pid_agreement(self):
        source = SOURCE.read_text(encoding="utf-8")
        start = source.index("static NSDictionary *InspectGlobalFocusParents")
        end = source.index("static NSDictionary *CuaRouteRecord", start)
        diagnostic = source[start:end]
        self.assertLess(
            diagnostic.index('Sample(@"before_global_focus_parent_query")'),
            diagnostic.index("AXUIElementCreateSystemWide()"),
        )
        self.assertIn("FocusParentPIDsMatchFrontmost", diagnostic)
        self.assertIn('@"before_global_focus_parent_query_sample"', diagnostic)
        fixture = self.report["global_focus_parent_fixture"]["frontmost_consistency"]
        self.assertTrue(fixture["matching_pids"])
        self.assertFalse(fixture["element_pid_mismatch"])
        self.assertFalse(fixture["missing_frontmost_pid"])

    def test_focus_notification_cli_requires_explicit_execute_and_valid_positive_identity(self):
        for identity_args in (
            ("0", "525252", "2", "33", "508", "949", "434343", "535353"),
            ("424242", "0", "2", "33", "508", "949", "434343", "535353"),
            ("424242", "525252", "2", "33", "508", "949", "0", "535353"),
            ("424242", "525252", "2", "33", "508", "949", "434343", "0"),
            ("424242", "525252", "2", "33", "0", "949", "434343", "535353"),
            ("424242", "525252", "2", "33", "508", "949", "424242", "535353"),
        ):
            with self.subTest(identity_args=identity_args):
                for mode, expected_mode, receiver_layer, post_key in (
                    ("runtime-focus-notifications", "runtime-focus-notifications-live", "runtime",
                     "returned_post_called"),
                    ("runtime-app-activation", "runtime-app-activation-live", "runtime",
                     "activated_post_called"),
                    ("host-app-activation", "host-app-activation-live", "host",
                     "activated_post_called"),
                ):
                    with self.subTest(mode=mode):
                        invalid = subprocess.run(
                            [str(self.probe), "--execute", mode, "currentWeChat", *identity_args],
                            check=False, capture_output=True, text=True,
                        )
                        self.assertEqual(invalid.returncode, 2)
                        report = json.loads(invalid.stdout)
                        self.assertEqual(report["mode"], expected_mode)
                        self.assertEqual(report["receiver_layer"], receiver_layer)
                        self.assertEqual(report["post_count"], 0)
                        self.assertEqual(report["exit_status"], 2)
                        self.assertFalse(report[post_key])
                        self.assertFalse(report["global_ax_query_called"])
                        self.assertFalse(report["runtime_validation_called"])

        implicit = subprocess.run(
            [
                str(self.probe), "runtime-focus-notifications", "currentWeChat",
                "424242", "525252", "2", "33", "508", "949", "434343", "535353",
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertEqual(implicit.returncode, 2)
        self.assertEqual(json.loads(implicit.stdout)["mode"], "usage")

        unknown = subprocess.run(
            [str(self.probe), "--execute", "runtime-focus-notification-unknown"],
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertEqual(unknown.returncode, 2)
        unknown_report = json.loads(unknown.stdout)
        self.assertEqual(unknown_report["mode"], "usage")
        self.assertEqual(unknown_report.get("post_count", 0), 0)

    def test_focus_notification_runner_reuses_strict_binding_and_stamps_two_prebuilt_events(self):
        source = SOURCE.read_text(encoding="utf-8")
        self.assertIn('strcmp(argv[2], "runtime-focus-notifications") == 0', source)
        start = source.index("static NSDictionary *RunFocusNotificationPair")
        end = source.index("static NSDictionary *CuaRouteRecord", start)
        runner = source[start:end]
        self.assertIn("ValidateRuntimeCuaTarget(spec)", runner)
        self.assertIn("FocusGlobalAXSnapshot", runner)
        self.assertIn("FocusNotificationPreflightAllowed", runner)
        self.assertIn("FocusNotificationCleanupAllowed", runner)
        self.assertIn("FocusNotificationCleanupRequired(firstEventPosted, deactivatedPosted)", runner)
        self.assertIn("FocusNotificationResearchStopRequired(\n            protectionsUnchanged, externalFrontmost, runtimeUnchanged)", runner)
        self.assertIn("FocusNotificationExitStatus(postCount, firstEventPosted", runner)
        self.assertIn('if (focusOnlyMode) return [result[@"exit_status"] intValue];', source)
        self.assertIn("CreateFocusNotificationEvent", runner)
        self.assertIn("AXUIElementCreateSystemWide()", runner)
        self.assertIn("CaptureFocusGlobalAXSnapshot(systemWide, baselineSample", runner)
        self.assertIn("if (systemWide != NULL) CFRelease(systemWide);", runner)
        self.assertIn("PostFocusNotification(firstEvent, firstEventName", runner)
        self.assertIn('PostFocusNotification(deactivatedEvent, @"deactivated_cleanup"', runner)
        self.assertIn("&firstEventPosted", runner)
        self.assertIn("&deactivatedPosted", runner)
        self.assertIn("FocusNotificationCleanupStateUnchanged(", runner)
        self.assertNotIn("FocusNotificationProtectionsUnchanged(\n              baselineSample, afterCleanupSample", runner)
        self.assertNotIn('@"passed"', runner)
        self.assertIn("usleep(50000)", runner)
        self.assertIn("@finally", runner)
        binding_start = source.index("static BOOL FocusNotificationRuntimeBindingMatches")
        binding_end = source.index("static BOOL PostFocusNotification", binding_start)
        binding_check = source[binding_start:binding_end]
        self.assertIn("runtime_binding_identity", binding_check)
        self.assertIn("owner_pid", binding_check)
        self.assertIn("owner_connection_id", binding_check)
        cleanup_start = source.index("static BOOL FocusNotificationCleanupAllowed")
        cleanup_end = source.index("static NSDictionary *FocusNotificationOfflineFixture", cleanup_start)
        cleanup_gate = source[cleanup_start:cleanup_end]
        self.assertIn("hostAndRuntimeBackground", cleanup_gate)
        self.assertIn("runtimeIdentityUnchanged", cleanup_gate)
        self.assertIn("globalAXKnown", cleanup_gate)
        self.assertIn("globalAXExcludesTarget", cleanup_gate)
        self.assertNotIn("protectionsUnchanged", cleanup_gate)
        stop_start = source.index("static BOOL FocusNotificationResearchStopRequired")
        stop_end = source.index("static BOOL FocusNotificationCleanupAllowed", stop_start)
        stop_gate = source[stop_start:stop_end]
        self.assertIn("!protectionsUnchanged", stop_gate)
        self.assertIn("!hostAndRuntimeBackground", stop_gate)
        self.assertIn("!runtimeIdentityUnchanged", stop_gate)
        route_start = source.index("static BOOL PostFocusNotification")
        route_end = source.index("static NSDictionary *RunFocusNotificationPair", route_start)
        route = source[route_start:route_end]
        self.assertIn("CGEventPostToPid(receiverPID, notification)", route)
        self.assertIn("RecordFocusNotificationPost(postedOut, postCount);", route)
        self.assertLess(
            route.index("CGEventPostToPid(receiverPID, notification)"),
            route.index("RecordFocusNotificationPost(postedOut, postCount);"),
        )
        self.assertIn("StampNativeEventNow(notification, previousTimestamp)", route)
        self.assertIn("CGEventGetIntegerValueField(notification, kCGMouseEventSubtype)", route)
        self.assertNotIn("CGEventSetIntegerValueField(notification", route)
        self.assertNotIn("CGEventPost(", runner)
        self.assertNotIn("SLPSPostEventRecordTo", runner)
        self.assertNotIn("AXUIElementSetAttributeValue(", runner)
        self.assertNotIn("activateWithOptions", runner)

    def test_focus_notification_baseline_compares_all_original_ax_references(self):
        source = SOURCE.read_text(encoding="utf-8")
        start = source.index("static BOOL FocusGlobalAXSnapshotMatches")
        end = source.index("static BOOL FocusGlobalAXSnapshotCoherent", start)
        comparison = source[start:end]
        for reference in (
            "focusedApplication", "applicationWindow", "focusedElement", "elementWindow",
            "CFEqual", "applicationPID", "focusedElementPID",
        ):
            self.assertIn(reference, comparison)
        self.assertNotIn("before->systemWide", comparison)

    def test_sky_observed_branch_uses_shared_binding_and_timestamped_native_route(self):
        source = SOURCE.read_text(encoding="utf-8")
        self.assertIn('strcmp(argv[2], "runtime-sky-observed") == 0', source)
        self.assertIn("ValidateRuntimeCuaTarget(runtimeSpec)", source)
        self.assertIn("CuaRuntimeTargetIsUnminimizedBackgroundWindow", source)
        self.assertIn("CuaLeftButtonActive(baseline)", source)
        self.assertIn("CuaFrontOrCursorChanged(baseline, immediate)", source)
        self.assertIn("CGEventSetTimestamp(event, (CGEventTimestamp)next);", source)
        self.assertIn('"CGEventPostToPid(pid,event)"', source)
        self.assertNotIn("3329387", source)
        self.assertEqual(source.count("CGEventPostToPid(pid, event);"), 1)
        self.assertIn("runtime-sky-observed currentWeChat", source)
        sky_builder_start = source.index("static CGEventRef CreateSkyObservedNativeEvent")
        sky_builder_end = source.index("static BOOL StampNativeEvents", sky_builder_start)
        sky_builder = source[sky_builder_start:sky_builder_end]
        self.assertIn("ownerConnectionID", sky_builder)
        self.assertIn("CGEventSetWindowLocation", source)
        self.assertNotIn("SLEventSetIntegerValueField", sky_builder)

    def test_no_argument_default_is_offline_self_test(self):
        result = subprocess.run([str(self.probe)], check=True, capture_output=True, text=True)
        report = json.loads(result.stdout)
        self.assertEqual(report["mode"], "self-test")
        self.assertTrue(report["offline"])
        self.assertEqual(report["post_count"], 0)
        self.assertFalse(report["runtime_identity_queries_called"])
        self.assertFalse(report["runtime_execute_authorized"])

    def test_source_has_one_pid_route_and_keeps_live_mode_explicit(self):
        source = SOURCE.read_text(encoding="utf-8")
        self.assertEqual(source.count("route->post(pid, event);"), 1)
        for forbidden in (
            "CGEventPost(",
            "kCGHIDEventTap",
            "kCGAnnotatedSessionEventTap",
            "CGWarpMouseCursorPosition(",
            ".activate(",
            "activateWithOptions(",
        ):
            self.assertNotIn(forbidden, source)
        self.assertEqual(source.count("CGEventPostToPid(pid, event);"), 1)
        post_start = source.index("static BOOL PostCuaEvent")
        post_end = source.index("static NSDictionary *RecipeFailure", post_start)
        post_function = source[post_start:post_end]
        self.assertLess(
            post_function.index("StampNativeEventNow(event, previousNativeTimestamp)"),
            post_function.index("CGEventPostToPid(pid, event);"),
        )
        self.assertIn("CGEventSetTimestamp(event, (CGEventTimestamp)next);", source)
        self.assertIn("*previousTimestamp + 1", source)
        self.assertIn('strcmp(argv[2], "runtime-native") == 0', source)
        self.assertIn('"CGEventPostToPid(pid,event)"', source)
        self.assertIn("CreateWindowMouseEvent(", source)
        self.assertIn("BuildNativeCuaRecipe(", source)
        self.assertIn("NSUInteger draggedReleaseIndex = nativeRecipe", source)
        self.assertIn("eventIndex > 0 ? eventIndex - 1 : 0", source)
        self.assertIn("eventIndex >= 3 ? eventIndex - 3 : 0", source)
        self.assertIn("--self-test", source)
        self.assertIn("live currentWeChat pid window_id", source)
        self.assertIn('strcmp(argv[1], "--execute") == 0', source)
        self.assertIn('strcmp(argv[2], "runtime") == 0', source)
        self.assertIn("RunCuaRecipeProbe(spec.runtimePID, spec.runtimeWindowID", source)
        self.assertIn("CurrentMonotonicTimestampNanoseconds()", source)
        self.assertIn('"shared_current_uptime_timestamp"', source)
        self.assertIn('"current_monotonic_timestamp_before_each_post_strictly_increasing"', source)
        self.assertIn("CuaTargetIsUnminimizedBackgroundWindow", source)
        self.assertIn("CuaRuntimeTargetIsUnminimizedBackgroundWindow", source)
        self.assertIn("// 中文 CLI", source)

    def test_native_cli_invalid_identity_is_rejected_without_posts(self):
        result = subprocess.run(
            [
                str(self.probe), "--execute", "runtime-native", "currentWeChat",
                "0", "141260", "2", "33", "508", "949", "13398", "141259",
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        report = json.loads(result.stdout)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(report["mode"], "runtime-native-live")
        self.assertEqual(report["actual_route"], "none")
        self.assertEqual(report["post_count"], 0)
        self.assertFalse(report["input_post_called"])

    def test_runtime_binding_is_strict_and_precedes_shared_recipe_posts(self):
        source = SOURCE.read_text(encoding="utf-8")
        start = source.index("static NSDictionary *ValidateRuntimeCuaTarget")
        end = source.index("static NSDictionary *CuaRouteRecord", start)
        validation = source[start:end]
        for required in (
            "ValidateTarget(spec->outerPID, spec->outerWindowID",
            '[@"bundle"] isEqual:@"com.tencent.xinWeChat"',
            "outer[@\"minimized_known\"]",
            "proc_pidpath(spec->runtimePID",
            "proc_pidinfo(currentPID, PROC_PIDTBSDINFO",
            "parentPID == spec->outerPID",
            "ResolveWindowOwner(spec->runtimeWindowID)",
            "CuaReadRuntimeSLSBounds(spec->runtimeWindowID)",
            "CuaReadRuntimeCGSummary(spec->runtimeWindowID",
            "AXUIElementCopyElementAtPosition(application",
            "hitPID == spec->runtimePID",
            "hitWindowID == (CGWindowID)spec->runtimeWindowID",
            "axWindowPID == spec->outerPID",
            "axWindowID == (CGWindowID)spec->outerWindowID",
            "CuaReadAXGeometry(hitElement, kAXPositionAttribute",
            "CuaReadAXGeometry(hitElement, kAXSizeAttribute",
        ):
            self.assertIn(required, validation)
        declaration = source.index("static NSDictionary *RunCuaRecipeProbe")
        run_start = source.index("static NSDictionary *RunCuaRecipeProbe", declaration + 1)
        run_end = source.index("static BOOL ParseCuaInt", run_start)
        runner = source[run_start:run_end]
        self.assertIn("ValidateRuntimeCuaTarget(runtimeSpec)", runner)
        self.assertIn("latestTarget[@\"runtime_binding_identity\"]", runner)
        self.assertIn("CuaFrontOrCursorChanged(baseline, immediate)", runner)
        self.assertIn("CuaFrontOrCursorChanged(baseline, afterDelay)", runner)
        self.assertIn("? runtimeSpec->outerPID : pid", runner)
        self.assertIn("? runtimeSpec->outerWindowID : windowID", runner)
        self.assertIn('@"receiver_pid": @(receiverPID)', runner)
        self.assertIn('@"receiver_window_id": @(receiverWindowID)', runner)
        self.assertIn('"outer_wechat_pid": runtimeSpec != NULL', runner)


if __name__ == "__main__":
    unittest.main()
