import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "scripts" / "zombie_key_focus_probe.m"


class KeyFocusProbeTests(unittest.TestCase):
    def read_source(self):
        self.assertTrue(SOURCE.exists(), "readonly key-focus probe must exist")
        return SOURCE.read_text(encoding="utf-8")

    def source_region(self, source, start, end):
        self.assertIn(start, source)
        self.assertIn(end, source)
        return source[source.index(start):source.index(end, source.index(start))]

    def test_inspect_mode_reads_global_focus_and_reports_errors_without_mutation(self):
        source = self.read_source()
        inspect_helpers = source[:source.index("static NSDictionary *FocusOnly")]
        inspect_mode = self.source_region(source, "static NSDictionary *InspectFocus", "// 中文 CLI")
        inspect = inspect_helpers + inspect_mode
        for required in (
            'strcmp(argv[1], "--inspect-focus") == 0',
            "AXUIElementCreateSystemWide()",
            "kAXFocusedApplicationAttribute",
            "kAXFocusedUIElementAttribute",
            "kAXWindowAttribute",
            "kAXRoleAttribute",
            "kAXSubroleAttribute",
            "AXUIElementGetPid",
            "attribute_errors",
        ):
            if required.startswith('strcmp('):
                self.assertIn(required, source)
            else:
                self.assertIn(required, inspect)
        for forbidden in (
            "AXUIElementSetAttributeValue(", "SLPSPostEventRecordTo(",
            "SLPSSetFrontProcessWithOptions(", "PostSkyLightEvent(",
            "CGEventPost(", "CGEventPostToPid(", "CGWarpMouseCursorPosition(",
            "NSRunningApplication activate", ".activate(",
            "kAXValueAttribute", "kAXTitleAttribute",
        ):
            self.assertNotIn(forbidden, inspect)

    def test_focus_summary_contains_identity_metadata_not_ui_content(self):
        source = self.read_source()
        for key in (
            '@"pid"', '@"window_id"', '@"role"', '@"subrole"',
            '@"attribute_errors"', '@"focused_element_window_matches_application_focused_window"',
        ):
            self.assertIn(key, source)
        for forbidden in (
            '@"value"', '@"title"', '@"description"', '@"text"',
            "kAXValueAttribute", "kAXTitleAttribute",
        ):
            self.assertNotIn(forbidden, source)

    def test_offline_self_test_cannot_discover_windows_or_sample_desktop(self):
        source = self.read_source()
        start = source.index("static NSDictionary *OfflineSelfTest")
        end = source.index("static NSDictionary *InspectFocus", start)
        body = source[start:end]
        for required in (
            '@"offline": @YES', '@"window_discovery_called": @NO',
            '@"screen_sampling_called": @NO', '@"input_post_called": @NO',
        ):
            self.assertIn(required, body)
        for forbidden in (
            "DiscoverGameWindows(", "ValidateTarget(", "Sample(",
            "AXUIElementCreateSystemWide(",
        ):
            self.assertNotIn(forbidden, body)

    def test_focus_only_posts_one_target_record_after_strict_readonly_gates(self):
        source = self.read_source()
        mode = self.source_region(source, "static NSDictionary *FocusOnly", "// 离线自测")
        for required in (
            "ValidateTarget(pid, windowID, x, y, width, height)",
            "ResolveWindowOwner(windowID)",
            "owner_pid",
            "GetProcessForPID(pid, &processSerialNumber)",
            "GetProcessPID(&processSerialNumber, &roundtripPID)",
            "GlobalFocusSnapshotIsCoherent",
            "focused_window_matches_target",
            "usleep(50000)",
            "postFunction((const void *)&processSerialNumber, record)",
            'focused_ui_element_present',
            "left_button_hid_system_state_read_only",
            "left_button_combined_session_state_read_only",
            "immediately_before_post_sample",
            'dlsym(skyLight, "SLPSPostEventRecordTo")',
            "dlclose(skyLight)",
            "GlobalFocusSnapshotIsCoherent(afterSample, afterGlobalFocus)",
        ):
            self.assertIn(required, mode)
        self.assertIn("typedef OSStatus (*SLPSPostEventRecordToFunction)", source)
        self.assertIn("CFEqual((__bridge CFTypeRef)beforeAppElement", source)
        self.assertEqual(mode.count("postFunction((const void *)&processSerialNumber, record)"), 1)
        for forbidden in (
            "CGEventPost(", "CGEventPostToPid(", "PostSkyLightEvent(",
            "SLEventPostToPid(", "CGWarpMouseCursorPosition(",
            "SLPSSetFrontProcessWithOptions(", "AXUIElementSetAttributeValue(",
            "record[0x8A] = 0x02",
        ):
            self.assertNotIn(forbidden, mode)
        self.assertLess(mode.index("ValidateTarget("), mode.index("postFunction("))
        self.assertLess(mode.index("GlobalFocusSnapshotIsCoherent"), mode.index("postFunction("))
        self.assertLess(mode.index("immediatelyBeforePostSample"), mode.index("postFunction("))
        self.assertIn("if (!beforeGlobalCoherent || !beforeButtonsClear || !beforeTargetWindowMatches)", mode)
        self.assertIn("if (!freshButtonsClear || !freshFrontmostMatchesBaseline)", mode)

    def test_focus_record_layout_is_offline_and_target_only(self):
        source = self.read_source()
        self.assertIn('strcmp(argv[1], "--self-test") == 0', source)
        self.assertIn("FocusRecordLayoutSelfTest()", source)
        self.assertIn("BuildTargetFocusRecord", source)
        self.assertIn("record[0x04] = 0xF8", source)
        self.assertIn("record[0x08] = 0x0D", source)
        self.assertIn("record[0x8A] = 0x01", source)
        self.assertIn('@"record_length": @(sizeof(record))', source)
        self.assertIn('@"post_to_psn_called": @NO', source)

    def test_focus_identity_comparison_does_not_capture_ui_content(self):
        source = self.read_source()
        mode = self.source_region(source, "static NSDictionary *FocusOnly", "// 离线自测")
        comparison = self.source_region(source, "static NSDictionary *SameGlobalFocusIdentity", "typedef OSStatus")
        for required in (
            "SameGlobalFocusIdentity",
            "afterTargetFocus",
            "target_focused_ui_element_present",
            "target_focused_ui_element_error",
        ):
            self.assertIn(required, mode)
        for required in (
            'beforeFocus[@"focused_application"]',
            'beforeFocus[@"focused_element"]',
            "user_global_focus_unchanged",
        ):
            self.assertIn(required, comparison)
        for forbidden in (
            "kAXValueAttribute", "kAXTitleAttribute", '@"value"', '@"text"',
            "AXUIElementSetAttributeValue(",
        ):
            self.assertNotIn(forbidden, mode)


if __name__ == "__main__":
    unittest.main()
