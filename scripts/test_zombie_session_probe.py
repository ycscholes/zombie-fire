import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "scripts" / "zombie_session_probe.m"


class SessionTapProbeTests(unittest.TestCase):
    def test_probe_is_standalone_and_has_only_session_post_route(self):
        source = SOURCE.read_text(encoding="utf-8")
        self.assertIn('#define main zombie_background_input_embedded_main', source)
        self.assertIn('#include "zombie_background_input.m"', source)
        self.assertIn("CGEventPost(kCGSessionEventTap, event)", source)
        self.assertEqual(source.count("CGEventPost(kCGSessionEventTap, event)"), 1)
        self.assertNotIn("CGEventPost(kCGAnnotatedSessionEventTap", source)
        self.assertNotRegex(source, r"(?m)^\s*CGEventPost\((?!kCGSessionEventTap)")
        for forbidden in (
            "kCGHIDEventTap", "CGEventPostToPid(", "CGEventPostToPSN(",
            "CGWarpMouseCursorPosition(", ".activate(", "activateWithOptions(",
        ):
            self.assertNotIn(forbidden, source)

    def test_session_probe_refuses_existing_button_state_and_checks_prime_before_down(self):
        source = SOURCE.read_text(encoding="utf-8")
        start = source.index("static NSDictionary *SessionDragProbe")
        end = source.index("// 中文 CLI", start)
        probe = source[start:end]
        self.assertIn("left_button_hid_system_state_read_only", source)
        self.assertIn("left_button_combined_session_state_read_only", source)
        self.assertIn("user input is already active", source)
        self.assertIn("usleep(30000)", source)
        self.assertIn('Sample(@"after_mouse_moved_prime_30ms")', source)
        self.assertLess(
            probe.index("LeftButtonAlreadyDown(before)"),
            probe.index("PostSessionEvent(pid, windowID, StoredEvent(events, 0)"),
        )
        self.assertLess(
            source.index('Sample(@"after_mouse_moved_prime_30ms")'),
            source.index('names[1]'),
        )

    def test_each_post_is_observed_immediately_and_after_16ms_with_one_safety_up(self):
        source = SOURCE.read_text(encoding="utf-8")
        self.assertIn("ObserveSessionEvent", source)
        self.assertIn("usleep(16000)", source)
        self.assertIn("after_16ms", source)
        self.assertIn("button_down_posted", source)
        self.assertIn("unique_safety_release", source)
        self.assertIn('post_route": @"CGEventPost(kCGSessionEventTap)"', source)

    def test_offline_self_test_does_not_discover_sample_or_post(self):
        source = SOURCE.read_text(encoding="utf-8")
        start = source.index("static NSDictionary *SessionOfflineSelfTest")
        end = source.index("static NSDictionary *SessionDragProbe", start)
        body = source[start:end]
        self.assertIn("CreateHIDMirrorWindowMouseEvent", body)
        for marker in (
            '"window_discovery_called": @NO', '"screen_sampling_called": @NO',
            '"post_called": @NO', '"input_post_called": @NO',
        ):
            self.assertIn(marker, body)
        for forbidden in (
            "ValidateTarget(", "DiscoverGameWindows(", "Sample(",
            "CGEventPostToPid(",
        ):
            self.assertNotIn(forbidden, body)
        self.assertNotRegex(body, r"(?m)^\s*CGEventPost\(")


if __name__ == "__main__":
    unittest.main()
