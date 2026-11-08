import json
import subprocess
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "scripts" / "zombie_focus_notification_probe.m"
PROBE = Path("/tmp/zombie_focus_notification_probe")


class FocusNotificationProbeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # 先用无降级优化的诊断构建运行真实 AppKit 离线工厂。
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
                str(PROBE),
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        if build.returncode != 0:
            raise AssertionError(f"probe compile failed:\n{build.stderr}")
        if build.stderr:
            raise AssertionError(f"probe compile emitted warnings:\n{build.stderr}")
        cls.default_report = cls.run_report([])
        cls.self_test_report = cls.run_report(["--self-test"])

    @staticmethod
    def run_report(args):
        # 读取子进程 JSON，确保断言来自实际 NSEvent/CGEvent 读回。
        result = subprocess.run([str(PROBE), *args], check=True, capture_output=True, text=True)
        return json.loads(result.stdout)

    def test_default_and_self_test_construct_offline_without_input_or_discovery(self):
        # 默认入口与显式自测只构造内存事件，不访问窗口或投递。
        for report in (self.default_report, self.self_test_report):
            self.assertTrue(report["offline"])
            self.assertTrue(report["nsevent_round_trip_passed"])
            self.assertEqual(report["event_count"], 4)
            self.assertEqual(report["post_count"], 0)
            self.assertFalse(report["input_post_called"])
            self.assertFalse(report["window_discovery_called"])
            self.assertFalse(report["screen_sampling_called"])
            self.assertFalse(report["activation_called"])
            self.assertFalse(report["ax_write_called"])
        self.assertEqual(self.default_report["events"], self.self_test_report["events"])

    def test_all_three_real_nsevent_factories_and_cg_readbacks_are_reported(self):
        # 核对真实工厂类型、子类型和 CGEvent 往返对象，而非源码拼字。
        events = self.self_test_report["events"]
        self.assertEqual(
            [(event["name"], event["nsevent_type"], event["nsevent_subtype"])
             for event in events],
            [
                ("focus_returned", 21, -32768),
                ("focus_removed_taken", 21, 16384),
                ("application_activated", 13, 1),
                ("deactivated_control", 13, 2),
            ],
        )
        self.assertEqual(
            [event["nsevent_subtype_raw16"] for event in events], [0x8000, 0x4000, 1, 2]
        )
        for event in events:
            self.assertTrue(event["nsevent_created"], event)
            self.assertTrue(event["cg_event_nonnull"], event)
            self.assertTrue(event["round_trip_created"], event)
            self.assertEqual(event["round_trip_nsevent_type"], event["nsevent_type"])
            self.assertEqual(event["round_trip_nsevent_subtype"], event["nsevent_subtype"])
            self.assertTrue(event["cg_type_matches_nsevent_type"], event)
            self.assertEqual(event["cg_readback"]["field_7_kCGMouseEventSubtype"], 0)
            self.assertFalse(event["field_7_matches_nsevent_subtype"], event)
            for key in (
                "event_type",
                "field_7_kCGMouseEventSubtype",
                "flags",
                "location",
                "timestamp_ns",
                "target_pid",
                "field_51",
                "field_91",
                "field_92",
            ):
                self.assertIn(key, event["cg_readback"])

    def test_factory_zero_arguments_and_fixture_timestamp_are_measured(self):
        # 对照 Sky 工厂零字段，并单独确认离线假纳秒值可设置和读回。
        report = self.self_test_report
        self.assertEqual(report["timestamp_source"], "offline fixture only; not a delivery timestamp")
        self.assertEqual(report["fixture_timestamp_base_ns"], 9876543210)
        for index, event in enumerate(report["events"]):
            self.assertEqual(event["factory_arguments"]["location"], {"x": 0, "y": 0})
            self.assertEqual(event["factory_arguments"]["modifier_flags"], 0)
            self.assertEqual(event["factory_arguments"]["timestamp_seconds"], 0)
            self.assertEqual(event["factory_arguments"]["window_number"], 0)
            self.assertTrue(event["factory_arguments"]["context_is_nil"])
            self.assertEqual(event["factory_arguments"]["data1"], 0)
            self.assertEqual(event["factory_arguments"]["data2"], 0)
            self.assertEqual(event["nsevent_window_number"], 0)
            self.assertEqual(event["nsevent_location_in_window"], {"x": 0, "y": 0})
            self.assertEqual(event["nsevent_modifier_flags"], 0)
            self.assertEqual(event["nsevent_data1"], 0)
            self.assertEqual(event["nsevent_data2"], 0)
            self.assertEqual(event["round_trip_data1"], 0)
            self.assertEqual(event["round_trip_data2"], 0)
            self.assertEqual(event["cg_readback"]["flags"], 0)
            self.assertEqual(event["cg_readback"]["location"]["x"], 0)
            self.assertIsInstance(event["cg_readback"]["location"]["y"], (int, float))
            self.assertEqual(event["cg_readback"]["timestamp_ns"], 9876543210 + index)
            self.assertEqual(event["cg_readback"]["target_pid"], 0)
            self.assertEqual(event["cg_readback"]["field_51"], 0)
            self.assertEqual(event["cg_readback"]["field_91"], 0)
            self.assertEqual(event["cg_readback"]["field_92"], 0)

    def test_window_activation_fixture_builds_windowed_three_event_sequence(self):
        fixture = self.self_test_report["window_activation_fixture"]
        self.assertTrue(fixture["passed"])
        case = fixture["cases"]["window_nonzero"]
        self.assertEqual(case["route"], "window_activation_point")
        self.assertEqual(case["event_count"], 3)
        self.assertEqual(case["mouse_event_count"], 2)
        self.assertEqual(
            [event["name"] for event in case["events"]],
            ["application_activated_window", "activation_point_mouse_down", "activation_point_mouse_up"],
        )

        activated, down, up = case["events"]
        self.assertEqual(
            (activated["nsevent_readback"]["type"], activated["nsevent_readback"]["subtype"]),
            (13, 1),
        )
        self.assertEqual(activated["nsevent_readback"]["window_number"], 48879)
        self.assertEqual(activated["nsevent_readback"]["modifier_flags"], 0xC0000)
        self.assertEqual(activated["nsevent_readback"]["data1"], 0)
        self.assertEqual(activated["nsevent_readback"]["data2"], 0)
        self.assertEqual(activated["nsevent_readback"]["timestamp_seconds"], 0)
        self.assertTrue(activated["round_trip_created"])
        self.assertEqual(activated["cg_readback"]["event_type"], 13)
        self.assertEqual(activated["cg_readback"]["flags"], 0xC0000)
        self.assertEqual(activated["cg_readback"]["timestamp_ns"], 0)

        for event, event_type, event_number in ((down, 1, 1), (up, 2, 2)):
            native = event["nsevent_readback"]
            round_trip = event["nsevent_round_trip"]
            cg = event["cg_readback"]
            self.assertEqual(native["type"], event_type)
            self.assertEqual(native["location_argument_screen"], {"x": -1, "y": 983})
            self.assertEqual(native["window_number"], 48879)
            self.assertEqual(native["timestamp_seconds"], 0)
            self.assertEqual(native["event_number"], event_number)
            self.assertEqual(native["click_count"], 1)
            self.assertEqual(native["pressure"], 1)
            self.assertTrue(event["round_trip_created"])
            self.assertIn("location_in_window", round_trip)
            self.assertEqual(cg["event_type"], event_type)
            self.assertEqual(cg["flags"], 0)
            self.assertEqual(cg["location"], {"x": -1, "y": 983})
            self.assertEqual(cg["timestamp_ns"], 0)
            self.assertEqual(cg["field_3_button"], 0)
            self.assertEqual(cg["field_7_subtype"], 3)
            self.assertEqual(cg["field_91"], 48879)
            self.assertEqual(cg["field_92"], 48879)
            self.assertEqual(cg["window_location_set_argument"], {"x": -19, "y": 950})
            self.assertEqual(cg["window_location_readback_source"],
                             "NSEvent eventWithCGEvent locationInWindow")
            self.assertEqual(cg["window_location_coordinate_semantics"], "observed_round_trip_only")
            self.assertIn("field_51", cg)
            self.assertIn("field_52", cg)

    def test_window_zero_and_missing_or_nonfinite_point_choose_windowless_notice_without_mouse(self):
        cases = self.self_test_report["window_activation_fixture"]["cases"]
        for name in ("window_zero", "point_missing", "point_nonfinite"):
            with self.subTest(name=name):
                case = cases[name]
                self.assertEqual(case["route"], "windowless_application_activated")
                self.assertEqual(case["event_count"], 1)
                self.assertEqual(case["mouse_event_count"], 0)
                self.assertEqual([event["name"] for event in case["events"]],
                                 ["application_activated_windowless"])
                event = case["events"][0]
                self.assertEqual(event["nsevent_readback"]["type"], 13)
                self.assertEqual(event["nsevent_readback"]["subtype"], 1)
                self.assertEqual(event["nsevent_readback"]["window_number"], 0)
                self.assertEqual(event["nsevent_readback"]["modifier_flags"], 0)
                self.assertEqual(event["nsevent_readback"]["data1"], 0)
                self.assertEqual(event["nsevent_readback"]["data2"], 0)

    def test_any_other_cli_arguments_are_rejected_with_zero_posts(self):
        # 非白名单 CLI 必须在任何构造前拒绝，并明确回报零次投递。
        for args in (["--unknown"], ["--self-test", "extra"], ["42", "51"]):
            result = subprocess.run([str(PROBE), *args], check=False, capture_output=True, text=True)
            self.assertEqual(result.returncode, 2, args)
            report = json.loads(result.stderr)
            self.assertTrue(report["rejected"])
            self.assertEqual(report["post_count"], 0)
            self.assertFalse(report["input_post_called"])
            self.assertEqual(report["event_count"], 0)

    def test_native_source_has_no_input_or_focus_mutation_route(self):
        # 源文件本身不包含可执行的投递、激活、光标移动或 AX 写入路径。
        source = SOURCE.read_text(encoding="utf-8")
        for forbidden in (
            "CGEventPost(", "CGEventPostToPid(", "SLPSPostEventRecordTo(",
            "CGWarpMouseCursorPosition(", "NSRunningApplication", "AXUIElementSetAttributeValue(",
        ):
            self.assertNotIn(forbidden, source)


if __name__ == "__main__":
    unittest.main()
