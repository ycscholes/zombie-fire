import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "scripts" / "zombie_annotated_probe.m"


class AnnotatedSessionProbeTests(unittest.TestCase):
    def test_standalone_probe_has_exactly_one_annotated_post_route(self):
        source = SOURCE.read_text(encoding="utf-8")
        self.assertIn('#define main zombie_background_input_embedded_main', source)
        self.assertIn('#include "zombie_background_input.m"', source)
        self.assertIn("CGEventPost(kCGAnnotatedSessionEventTap, event)", source)
        self.assertEqual(source.count("CGEventPost(kCGAnnotatedSessionEventTap, event)"), 1)
        self.assertNotRegex(source, r"(?m)^\s*CGEventPost\((?!kCGAnnotatedSessionEventTap)")
        for forbidden in (
            "kCGHIDEventTap", "kCGSessionEventTap", "CGEventPostToPid(",
            "CGEventPostToPSN(", "CGWarpMouseCursorPosition(",
            ".activate(", "activateWithOptions(",
        ):
            self.assertNotIn(forbidden, source)

    def test_drag_preflight_owner_check_and_cursor_front_abort_are_explicit(self):
        source = SOURCE.read_text(encoding="utf-8")
        self.assertIn("ValidateTarget(pid, windowID", source)
        self.assertIn("ResolveWindowOwner(windowID)", source)
        self.assertIn("owner_pid", source)
        self.assertIn("FrontOrCursorChanged", source)
        self.assertIn("PostAnnotatedEvent", source)
        self.assertIn("left_mouse_up_safety_release", source)
        self.assertIn("kCGAnnotatedSessionEventTap", source)
        self.assertIn("CGEventSetTimestamp", source)
        self.assertIn("post_to_pid_called", source)
        self.assertIn("activation_called", source)
        self.assertIn("physical_cursor_warp_called", source)

    def test_offline_self_test_does_not_discover_windows_sample_or_post(self):
        source = SOURCE.read_text(encoding="utf-8")
        self.assertIn('if (argc == 2 && strcmp(argv[1], "--self-test") == 0)', source)
        start = source.index("static NSDictionary *AnnotatedOfflineSelfTest")
        end = source.index("static NSDictionary *AnnotatedDragProbe", start)
        self_test = source[start:end]
        self.assertIn("CreateHIDMirrorWindowMouseEvent", self_test)
        self.assertIn("CGEventSetTimestamp", self_test)
        for marker in (
            '"window_discovery_called": @NO', '"screen_sampling_called": @NO',
            '"post_called": @NO', '"input_post_called": @NO',
        ):
            self.assertIn(marker, self_test)
        for forbidden in (
            "ValidateTarget(", "DiscoverGameWindows(", "Sample(",
            "CGEventPostToPid(",
        ):
            self.assertNotIn(forbidden, self_test)
        self.assertNotRegex(self_test, r"(?m)^\s*CGEventPost\(")


if __name__ == "__main__":
    unittest.main()
