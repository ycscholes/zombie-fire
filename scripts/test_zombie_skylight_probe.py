import re
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "scripts" / "zombie_skylight_probe.m"


class SkyLightProbeTests(unittest.TestCase):
    def read_source(self):
        self.assertTrue(SOURCE.exists(), "standalone SkyLight research probe must exist")
        return SOURCE.read_text(encoding="utf-8")

    def test_probe_is_an_independent_single_sky_light_route(self):
        source = self.read_source()
        self.assertIn('#define main zombie_background_input_embedded_main', source)
        self.assertIn('#include "zombie_background_input.m"', source)
        self.assertIn('dlsym(handle, "SLEventPostToPid")', source)
        self.assertIn("typedef void (*SkyLightPostToPidFunction)(pid_t, CGEventRef);", source)
        self.assertEqual(source.count("postFunction(pid, event);"), 1)
        self.assertNotRegex(source, r"(?m)^\s*CGEventPost(?:ToPid|ToPSN)?\s*\(")
        for forbidden in (
            "kCGHIDEventTap", "kCGSessionEventTap", "kCGAnnotatedSessionEventTap",
            "CGWarpMouseCursorPosition(", ".activate(", "activateWithOptions(",
            "SLEventPostToPSN(",
        ):
            self.assertNotIn(forbidden, source)

    def test_drag_preflights_target_owner_and_button_before_first_post(self):
        source = self.read_source()
        start = source.index("static NSDictionary *SkyLightDragProbe")
        end = source.index("// 中文 CLI", start)
        probe = source[start:end]
        for required in (
            "ValidateTarget(pid, windowID", "ResolveWindowOwner(windowID)",
            "owner_pid", "LeftButtonAlreadyDown(before)",
            "PostSkyLightEvent(pid, windowID, route.post, StoredEvent(events, 0)",
            'Sample(@"after_mouse_moved_prime_30ms")',
            'frontmost application or physical cursor changed after prime; stopped before down',
            "unique_safety_release", "CreateHIDMirrorWindowMouseEvent",
        ):
            self.assertIn(required, probe)
        self.assertLess(probe.index("ValidateTarget(pid, windowID"), probe.index("PostSkyLightEvent("))
        self.assertLess(probe.index("LeftButtonAlreadyDown(before)"), probe.index("PostSkyLightEvent("))
        prime = probe.index("StoredEvent(events, 0)")
        after_prime = probe.index('Sample(@"after_mouse_moved_prime_30ms")')
        down = probe.index("StoredEvent(events, 1)")
        self.assertLess(prime, after_prime)
        self.assertLess(after_prime, down)
        self.assertEqual(probe.count('@"unique_safety_release"'), 2)
        self.assertIn('@"post_route": @"SkyLight SLEventPostToPid(pid, event)', source)

    def test_offline_self_test_only_checks_symbol_and_event_construction(self):
        source = self.read_source()
        start = source.index("static NSDictionary *SkyLightOfflineSelfTest")
        end = source.index("static NSDictionary *SkyLightDragProbe", start)
        body = source[start:end]
        self.assertIn("ResolveSkyLightPost", body)
        for forbidden in (
            "ValidateTarget(", "DiscoverGameWindows(", "Sample(",
            "PostSkyLightEvent(", "postFunction(pid, event);",
        ):
            self.assertNotIn(forbidden, body)
        self.assertIn('@"input_post_called": @NO', body)
        self.assertIn('@"window_discovery_called": @NO', body)

    def test_screen_location_is_an_explicit_probe_only_override_for_every_post(self):
        source = self.read_source()
        self.assertIn('strcmp(argv[argc - 1], "--screen-location") == 0', source)
        self.assertIn("BOOL useScreenSpaceWindowLocation", source)
        self.assertIn("CGEventGetLocation(event)", source)
        self.assertIn("setLocation((const void *)event, globalPoint)", source)
        self.assertIn("window_location_policy", source)
        self.assertEqual(source.count("PostSkyLightEvent(pid, windowID, route.post"), 6)
        start = source.index("static BOOL PostSkyLightEvent")
        end = source.index("static BOOL SkyLightFrontOrCursorChanged", start)
        post = source[start:end]
        self.assertLess(post.index("setLocation((const void *)event, globalPoint)"), post.index("postFunction(pid, event);"))


if __name__ == "__main__":
    unittest.main()
