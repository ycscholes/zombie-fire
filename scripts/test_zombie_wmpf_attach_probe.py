import contextlib
import io
import json
import unittest
from dataclasses import replace
from pathlib import Path
from unittest.mock import Mock, patch

from scripts import zombie_wmpf_attach_probe as probe


EXPECTED_EXE = Path(
    "/Applications/微信.app/Contents/MacOS/WeChatAppEx.app/Contents/MacOS/WeChatAppEx"
)
EXPECTED_DIGEST = "70957141f4359aa4814a0c23160b5c8ef6b560337e043e0452157995ae023b70"
CONFIG = probe.ProbeConfig(13398, EXPECTED_EXE, "269602", EXPECTED_DIGEST)
PROCESS_INFO = {
    "pid": 13398,
    "executable": str(EXPECTED_EXE),
    "command": str(EXPECTED_EXE),
    "start_time": "Mon Oct 20 12:00:00 2026",
}
BUNDLE_INFO = {
    "path": str(EXPECTED_EXE.parent.parent / "Info.plist"),
    "bundle_id": "com.tencent.WeChatAppEx.fixture",
    "executable": "WeChatAppEx",
    "short_version": "4.1.13",
    "bundle_version": "269602",
}


class AttachProbeTests(unittest.TestCase):
    def _valid_system(self, *, process_info=PROCESS_INFO):
        return (
            patch.object(probe, "read_process_info", side_effect=[process_info, process_info]),
            patch.object(probe, "read_runtime_bundle_info", return_value=BUNDLE_INFO),
            patch.object(probe, "sha256_file", return_value=EXPECTED_DIGEST),
        )

    def test_default_mode_is_readonly_and_does_not_load_frida(self):
        process_patch, bundle_patch, digest_patch = self._valid_system()
        with process_patch, bundle_patch, digest_patch, patch.object(probe, "_load_frida") as load_frida:
            result = probe.run_probe(CONFIG)

        self.assertEqual(result["status"], "preflight_ok")
        self.assertFalse(result["attach_attempted"])
        self.assertFalse(result["attached"])
        self.assertFalse(result["detached"])
        self.assertNotIn("process_command", result["observed_identity"])
        load_frida.assert_not_called()

    def test_cli_default_emits_json_readonly_preflight(self):
        process_patch, bundle_patch, digest_patch = self._valid_system()
        argv = [
            "probe",
            "--expected-pid", "13398",
            "--expected-runtime-executable", str(EXPECTED_EXE),
            "--expected-version", "269602",
            "--expected-binary-sha256", EXPECTED_DIGEST,
        ]
        output = io.StringIO()
        with process_patch, bundle_patch, digest_patch, \
             patch.object(probe, "_load_frida") as load_frida, \
             patch("sys.argv", argv), contextlib.redirect_stdout(output):
            exit_code = probe.main()

        report = json.loads(output.getvalue())
        self.assertEqual(exit_code, 0)
        self.assertEqual(report["status"], "preflight_ok")
        self.assertFalse(report["attach_requested"])
        self.assertIn("Frida agent", report["frida_notice"])
        load_frida.assert_not_called()

    def test_ps_parser_checks_pid_and_preserves_command_arguments(self):
        parsed = probe._parse_ps_identity(
            13398,
            "13398 Mon Oct 20 12:00:00 2026 /Applications/微信.app/WeChatAppEx --flag a",
        )

        self.assertEqual(parsed["pid"], 13398)
        self.assertEqual(parsed["start_time"], "Mon Oct 20 12:00:00 2026")
        self.assertEqual(parsed["command"], "/Applications/微信.app/WeChatAppEx --flag a")
        with self.assertRaisesRegex(probe.ProbeError, "PID"):
            probe._parse_ps_identity(13398, "42 Mon Oct 20 12:00:00 2026 /path/app")

    def test_ps_uses_utf8_locale_for_chinese_executable_paths(self):
        completed = Mock(stdout="13398 Mon Oct 20 12:00:00 2026 /Applications/微信.app/WeChatAppEx")
        with patch.object(probe.subprocess, "run", return_value=completed) as run:
            output = probe._run_ps_identity(13398)

        self.assertIn("/Applications/微信.app/WeChatAppEx", output)
        self.assertEqual(run.call_args.kwargs["env"]["LC_ALL"], "en_US.UTF-8")
        self.assertEqual(run.call_args.kwargs["encoding"], "utf-8")

    def test_identity_mismatch_rejects_before_attach(self):
        process_patch, bundle_patch, digest_patch = self._valid_system()
        bad_config = replace(CONFIG, expected_version="wrong-build")
        with process_patch, bundle_patch, digest_patch, patch.object(probe, "_load_frida") as load_frida:
            result = probe.run_probe(bad_config, attach_once=True)

        self.assertEqual(result["status"], "rejected")
        self.assertIn("CFBundleVersion", result["rejection_reason"])
        self.assertFalse(result["attach_attempted"])
        load_frida.assert_not_called()

    def test_main_wechat_process_is_rejected(self):
        main_process = {
            **PROCESS_INFO,
            "executable": "/Applications/微信.app/Contents/MacOS/WeChat",
            "command": "/Applications/微信.app/Contents/MacOS/WeChat",
        }
        with patch.object(probe, "read_process_info", return_value=main_process), \
             patch.object(probe, "read_runtime_bundle_info", return_value=BUNDLE_INFO), \
             patch.object(probe, "sha256_file", return_value=EXPECTED_DIGEST):
            result = probe.run_probe(CONFIG)

        self.assertEqual(result["status"], "rejected")
        self.assertIn("实际可执行路径", result["rejection_reason"])

    def test_binary_digest_mismatch_is_rejected(self):
        process_patch, bundle_patch, _digest_patch = self._valid_system()
        with process_patch, bundle_patch, patch.object(probe, "sha256_file", return_value="0" * 64):
            result = probe.run_probe(CONFIG)

        self.assertEqual(result["status"], "rejected")
        self.assertIn("SHA-256", result["rejection_reason"])

    def test_renderer_process_is_rejected(self):
        renderer = {**PROCESS_INFO, "command": f"{EXPECTED_EXE} --type=renderer"}
        with patch.object(probe, "read_process_info", return_value=renderer), \
             patch.object(probe, "read_runtime_bundle_info", return_value=BUNDLE_INFO), \
             patch.object(probe, "sha256_file", return_value=EXPECTED_DIGEST):
            result = probe.run_probe(CONFIG)

        self.assertEqual(result["status"], "rejected")
        self.assertIn("renderer", result["rejection_reason"])

    def test_attach_success_detaches_immediately_without_custom_script(self):
        events = []

        class Session:
            def detach(self):
                events.append("detach")

            def create_script(self, *_args, **_kwargs):
                raise AssertionError("不得创建或加载自定义 Frida 脚本")

        class Device:
            def attach(self, pid):
                events.append(("attach", pid))
                return Session()

        fake_frida = Mock()
        fake_frida.get_local_device.side_effect = lambda: (events.append("device"), Device())[1]
        process_patch, bundle_patch, digest_patch = self._valid_system()
        with process_patch, bundle_patch, digest_patch, patch.object(
            probe, "_load_frida", return_value=fake_frida
        ):
            result = probe.run_probe(CONFIG, attach_once=True)

        self.assertEqual(result["status"], "attached_detached")
        self.assertTrue(result["attached"])
        self.assertTrue(result["detached"])
        self.assertEqual(events, ["device", ("attach", 13398), "detach"])

    def test_attach_failure_has_no_fallback(self):
        class Device:
            def __init__(self):
                self.calls = 0

            def attach(self, _pid):
                self.calls += 1
                raise RuntimeError("fixture attach failure")

        device = Device()
        fake_frida = Mock()
        fake_frida.get_local_device.return_value = device
        fake_frida.attach = Mock(side_effect=AssertionError("不得使用其他 attach 路径"))
        process_patch, bundle_patch, digest_patch = self._valid_system()
        with process_patch, bundle_patch, digest_patch, patch.object(
            probe, "_load_frida", return_value=fake_frida
        ):
            result = probe.run_probe(CONFIG, attach_once=True)

        self.assertEqual(result["status"], "attach_failed")
        self.assertTrue(result["attach_attempted"])
        self.assertFalse(result["attached"])
        self.assertFalse(result["detached"])
        self.assertEqual(device.calls, 1)
        fake_frida.attach.assert_not_called()

    def test_changed_process_identity_between_checks_prevents_attach(self):
        changed = {**PROCESS_INFO, "start_time": "Mon Oct 20 12:01:00 2026"}
        reads = Mock(side_effect=[PROCESS_INFO, changed])
        fake_frida = Mock()
        fake_frida.get_local_device.return_value = Mock()
        with patch.object(probe, "read_process_info", reads), \
             patch.object(probe, "read_runtime_bundle_info", return_value=BUNDLE_INFO), \
             patch.object(probe, "sha256_file", return_value=EXPECTED_DIGEST), \
             patch.object(probe, "_load_frida", return_value=fake_frida):
            result = probe.run_probe(CONFIG, attach_once=True)

        self.assertEqual(result["status"], "rejected")
        self.assertIn("前后身份", result["rejection_reason"])
        self.assertFalse(result["attach_attempted"])
        fake_frida.get_local_device.return_value.attach.assert_not_called()

    def test_detach_failure_is_reported_without_retry(self):
        session = Mock()
        session.detach.side_effect = RuntimeError("fixture detach failure")
        device = Mock()
        device.attach.return_value = session
        fake_frida = Mock()
        fake_frida.get_local_device.return_value = device
        process_patch, bundle_patch, digest_patch = self._valid_system()
        with process_patch, bundle_patch, digest_patch, patch.object(
            probe, "_load_frida", return_value=fake_frida
        ):
            result = probe.run_probe(CONFIG, attach_once=True)

        self.assertEqual(result["status"], "detach_failed")
        self.assertTrue(result["attached"])
        self.assertFalse(result["detached"])
        self.assertIn("fixture detach failure", result["detach_error"])
        session.detach.assert_called_once_with()


if __name__ == "__main__":
    unittest.main()
