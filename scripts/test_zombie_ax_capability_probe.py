import json
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "scripts" / "zombie_ax_capability_probe.m"


class AXCapabilityProbeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # 从当前源码构建临时探针；仅运行离线自测，不依赖旧 /tmp 产物。
        directory = tempfile.TemporaryDirectory(prefix="zombie-ax-capability-")
        cls.addClassCleanup(directory.cleanup)
        cls.probe = Path(directory.name) / "zombie_ax_capability_probe"
        subprocess.run(
            ["clang", "-fobjc-arc", "-O2", str(SOURCE),
             "-framework", "AppKit", "-framework", "ApplicationServices",
             "-o", str(cls.probe)],
            check=True, capture_output=True, text=True,
        )
        result = subprocess.run(
            [str(cls.probe), "--self-test"], check=True, capture_output=True, text=True
        )
        cls.report = json.loads(result.stdout)

    def test_fixture_self_test_is_offline_and_enforces_tree_limits(self):
        report = self.report
        self.assertTrue(report["offline"])
        self.assertTrue(report["passed"])
        self.assertEqual(report["fixture_max_nodes"], 32)
        self.assertEqual(report["fixture_max_depth"], 3)
        self.assertEqual(report["fixture_nodes_reported"], 32)
        self.assertLessEqual(report["fixture_deepest_depth"], 3)
        self.assertTrue(report["node_limit_reached"])

    def test_fixture_reports_only_metadata_and_never_content(self):
        report_text = json.dumps(self.report, ensure_ascii=False)
        self.assertIn("AXScrollArea", report_text)
        self.assertIn("AXScrollDown", report_text)
        for forbidden in ("PRIVATE_FIXTURE_TITLE", "PRIVATE_FIXTURE_TEXT", "PRIVATE_FIXTURE_VALUE"):
            self.assertNotIn(forbidden, report_text)
        self.assertFalse(self.report["ax_queries_called"])
        self.assertFalse(self.report["actions_performed"])
        self.assertFalse(self.report["attributes_written"])
        self.assertFalse(self.report["input_posted"])

    def test_source_has_only_read_only_ax_api_calls_and_explicit_live_cli(self):
        source = SOURCE.read_text(encoding="utf-8")
        for required in (
            "AXUIElementCopyAttributeNames(",
            "AXUIElementCopyAttributeValue(",
            "AXUIElementCopyActionNames(",
            "AXUIElementIsAttributeSettable(",
            "AXManualAccessibility",
            "AXEnhancedUserInterface",
            "--self-test",
            "inspect currentWeChat pid window_id bounds_x bounds_y bounds_width bounds_height",
            "AXUIElementGetAttributeValueCount(",
            "AXUIElementCopyAttributeValues(",
            "_AXUIElementGetWindow",
            'com.tencent.xinWeChat',
        ):
            self.assertIn(required, source)
        for forbidden in (
            "AXUIElementSetAttributeValue(",
            "AXUIElementPerformAction(",
            "CGEventPost(",
            "CGEventPostToPid(",
            "SLEventPostToPid(",
            "CGWarpMouseCursorPosition(",
            ".activate(",
            "activateWithOptions(",
        ):
            self.assertNotIn(forbidden, source)

    def test_child_walk_reads_only_a_bounded_prefix_per_ax_call(self):
        source = SOURCE.read_text(encoding="utf-8")
        child_reader = source[source.index("// 对一个子节点属性"):source.index("// 只读取角色")]
        tree_reader = source[source.index("static NSDictionary *ReadAXTreeNode"):source.index("static NSDictionary *SummarizeFixtureNode")]
        self.assertIn("AXUIElementGetAttributeValueCount(element, attribute", child_reader)
        self.assertIn("AXUIElementCopyAttributeValues(element, attribute, index, 1", child_reader)
        self.assertIn("kNavigationChildrenAttribute", tree_reader)
        self.assertIn("[attributeNames containsObject:kNavigationChildrenAttribute]", tree_reader)
        self.assertIn('limits[@"budget_used"]', child_reader)

    def test_hit_test_metadata_is_read_only_and_identity_gated(self):
        source = SOURCE.read_text(encoding="utf-8")
        self.assertIn("AXUIElementCopyElementAtPosition(application", source)
        self.assertIn("AXUIElementGetPid(hitElement, &hitPID)", source)
        self.assertIn("getWindow(hitElement, &hitWindowID)", source)
        self.assertIn("hitPID == pid && hitWindowID == (CGWindowID)windowID", source)
        self.assertIn("hitIdentityVerified ? ReadAXTreeNode(hitElement", source)

    def test_runtime_hit_mode_requires_path_ancestry_window_owner_and_ax_id_match(self):
        source = SOURCE.read_text(encoding="utf-8")
        self.assertIn('runtime-hit currentWeChat outer_pid outer_window_id', source)
        self.assertIn('proc_pidpath(runtimePID, processPath', source)
        self.assertIn('"/Applications/微信.app/Contents/MacOS/WeChatAppEx.app/Contents/MacOS/WeChatAppEx"', source)
        self.assertIn('proc_pidinfo(currentPID, PROC_PIDTBSDINFO', source)
        self.assertIn('info.pbi_ppid', source)
        self.assertIn('CGWindowListCopyWindowInfo(kCGWindowListOptionIncludingWindow', source)
        for diagnostic in (
            '"cg_window_info_is_null"', '"cg_array_total_count"',
            '"cg_target_id_match_count"', '"skylight_owner"',
            '"owner_pid_matches_runtime"', '"window_owner_error"',
            '"connection_pid_error"', '"cg_missing_metadata_supplemented_by_skylight"',
            'dlsym(handle, "SLSMainConnectionID")',
            'dlsym(handle, "SLSGetWindowOwner")',
            'dlsym(handle, "SLSConnectionGetPID")',
        ):
            self.assertIn(diagnostic, source)
        self.assertIn('dlsym(handle, "SLSGetWindowBounds")', source)
        self.assertIn('typedef CGError (*SLSGetWindowBoundsFunction)(int, uint32_t, CGRect *);', source)
        self.assertIn('"window_bounds_error"', source)
        self.assertIn('"window_bounds_valid"', source)
        self.assertIn('"window_bounds_coordinate_semantics": @"unclassified"', source)
        start = source.index("static NSDictionary *InspectRuntimeHit")
        end = source.index("// 自测仅处理内存 fixture", start)
        body = source[start:end]
        self.assertLess(body.index("if (!explicitHitMatch)"), body.index("RuntimeAssociationEvidence("))
        self.assertLess(body.index('if (![evidence[@"verified"] boolValue] || !stableAXIdentity)'), body.index("ReadAXTreeNode(hitElement"))
        failure = body[body.index('if (![evidence[@"verified"] boolValue] || !stableAXIdentity)'):body.index("NSMutableDictionary *limits")]
        self.assertIn('@"association": evidence', failure)
        success_start = body.index('NSDictionary *hitPosition =')
        success = body[success_start:]
        self.assertLess(body.index('if (![evidence[@"verified"] boolValue] || !stableAXIdentity)'), success_start)
        self.assertIn('ReadAXGeometryAttribute(hitElement, kAXPositionAttribute, kAXValueCGPointType)', success)
        self.assertIn('ReadAXGeometryAttribute(hitElement, kAXSizeAttribute, kAXValueCGSizeType)', success)
        self.assertIn('ReadRuntimeAXWindowEvidence(hitElement', success)
        self.assertIn('@"hit_element_position": hitPosition', success)
        self.assertIn('@"hit_element_size": hitSize', success)
        self.assertIn('@"ax_window": axWindowEvidence', success)
        self.assertIn('"tree_read": @NO', body)

    def test_runtime_axwindow_geometry_is_read_only_and_identity_gated(self):
        source = SOURCE.read_text(encoding="utf-8")
        start = source.index("static NSDictionary *ReadRuntimeAXWindowEvidence")
        end = source.index("// 比对 runtime 路径", start)
        body = source[start:end]
        self.assertIn("CopyTargetValidationValue(hitElement, kAXWindowAttribute", body)
        self.assertIn("windowPID == expectedPID && windowID == (CGWindowID)expectedWindowID", body)
        self.assertLess(body.index("if (!identityMatches) return report;"), body.index('report[@"position"]'))
        self.assertIn("kAXMinimizedAttribute", body)
        self.assertIn("CFBooleanGetTypeID()", body)
        for forbidden in ("kAXTitleAttribute", "kAXValueAttribute", "AXUIElementSetAttributeValue(", "AXUIElementPerformAction("):
            self.assertNotIn(forbidden, body)

    def test_runtime_hit_reads_app_flags_and_contents_only_after_identity_gate(self):
        source = SOURCE.read_text(encoding="utf-8")
        start = source.index("static NSDictionary *InspectRuntimeHit")
        end = source.index("// 自测仅处理内存 fixture", start)
        body = source[start:end]
        identity_gate = body.index('if (![evidence[@"verified"] boolValue] || !stableAXIdentity)')
        runtime_app_read = body.index("AXUIElementCreateApplication(expectedRuntimePID)")
        self.assertLess(identity_gate, runtime_app_read)
        self.assertIn("CopyAttributeNames(runtimeApplication, &runtimeNamesError)", body)
        self.assertIn("ReadBooleanCapability(runtimeApplication, flag, runtimeApplicationNames)", body)
        self.assertIn('runtimeApplicationEvidence[@"accessibility_flags"]', body)
        self.assertNotIn("ReadAXTreeNode(runtimeApplication", body)

        tree_read = body.index("NSDictionary *tree = ReadAXTreeNode(hitElement, 0, limits, NO)")
        contents_read = body.index("ReadAXChildList(hitElement, (__bridge CFStringRef)kContentsAttribute")
        self.assertLess(tree_read, contents_read)
        self.assertIn('[tree[@"attribute_names"] containsObject:kContentsAttribute]', body)
        self.assertIn('limits, contentsAdvertised)', body)
        self.assertIn('@"ax_contents": contents', body)
        self.assertNotIn("CopyTargetValidationValue(hitElement, (__bridge CFStringRef)kContentsAttribute", body)
        self.assertNotIn("kAXValueAttribute", body)

    def test_offline_self_test_does_not_enter_desktop_or_ax_inspection(self):
        source = SOURCE.read_text(encoding="utf-8")
        start = source.index("static NSDictionary *RunOfflineSelfTest")
        end = source.index("static NSDictionary *InspectTarget", start)
        body = source[start:end]
        for forbidden in (
            "AXUIElement", "CGWindowList", "NSWorkspace", "InspectTarget(",
            "ValidateTargetReadOnly(",
        ):
            self.assertNotIn(forbidden, body)

    def test_runtime_references_mode_filters_refs_before_geometry_or_tree_reads(self):
        source = SOURCE.read_text(encoding="utf-8")
        self.assertIn("runtime-references currentWeChat", source)
        host_start = source.index("static ValidatedTarget ValidateTargetReadOnly")
        host_end = source.index("// 读取属性名数组", host_start)
        host_binding = source[host_start:host_end]
        for required in (
            "kAXFocusedWindowAttribute",
            "kAXMainWindowAttribute",
            "AddUniqueAXWindow(",
            "getWindow(window, &actualWindowID)",
            "actualWindowID != (CGWindowID)windowID",
            "ax_game_window_matches",
        ):
            self.assertIn(required, host_binding)

        reference_start = source.index("static NSDictionary *ReadRuntimeReferenceMetadata")
        reference_end = source.index("static NSDictionary *InspectRuntimeReferences", reference_start)
        reference_reader = source[reference_start:reference_end]
        gate = reference_reader.index("if (!identityMatches || !identityGateRechecked)")
        self.assertLess(gate, reference_reader.index("ReadAXGeometryAttribute(element"))
        self.assertLess(gate, reference_reader.index("ReadRuntimeAXWindowEvidence(element"))
        self.assertLess(gate, reference_reader.index("ReadAXTreeNode(element"))
        for forbidden in ("kAXTitleAttribute", "kAXValueAttribute", "AXUIElementSetAttributeValue(", "AXUIElementPerformAction("):
            self.assertNotIn(forbidden, reference_reader)

        start = source.index("static NSDictionary *InspectRuntimeReferences")
        end = source.index("// 自测仅处理内存 fixture", start)
        inspect = source[start:end]
        self.assertLess(inspect.index("ValidateTargetReadOnly("), inspect.index("RuntimeAssociationEvidence("))
        self.assertLess(inspect.index("RuntimeAssociationEvidence("), inspect.index("AXUIElementCreateApplication(expectedRuntimePID)"))
        self.assertIn("kAXFocusedUIElementAttribute", inspect)
        self.assertIn("kAXFocusedWindowAttribute", inspect)
        self.assertIn("kAXMainWindowAttribute", inspect)
        self.assertIn("CopyLimitedAttributeValues(runtimeApplication, kAXWindowsAttribute", inspect)
        self.assertIn("AXUIElementCopyElementAtPosition(runtimeApplication", inspect)
        self.assertIn("expectedRuntimePID, expectedRuntimeWindowID", inspect)
        self.assertIn("AXReferenceIdentityMatches", source)

    def test_runtime_reference_offline_fixture_rejects_host_identity_without_reading_tree(self):
        gate = self.report["runtime_reference_gate_fixture"]
        self.assertTrue(gate["expected_runtime_identity_matches"])
        self.assertFalse(gate["outer_host_identity_matches"])
        self.assertFalse(gate["outer_host_geometry_read"])
        self.assertFalse(gate["outer_host_tree_read"])

    def test_activation_point_fixture_uses_real_axvalue_validation_for_all_cases(self):
        fixture = self.report["activation_point_fixture"]
        self.assertTrue(fixture["passed"])
        cases = fixture["cases"]

        self.assertEqual(cases["missing"]["read_error"], -25212)
        self.assertFalse(cases["missing"]["is_ax_value"])
        self.assertFalse(cases["missing"]["is_cgpoint_type"])
        self.assertFalse(cases["missing"]["point_finite"])
        self.assertFalse(cases["missing"]["inside_explicit_window_bounds"])

        self.assertTrue(cases["wrong_type"]["is_ax_value"])
        self.assertFalse(cases["wrong_type"]["is_cgpoint_type"])
        self.assertFalse(cases["wrong_type"]["point_finite"])
        self.assertFalse(cases["wrong_type"]["inside_explicit_window_bounds"])

        self.assertTrue(cases["nonfinite"]["is_ax_value"])
        self.assertTrue(cases["nonfinite"]["is_cgpoint_type"])
        self.assertFalse(cases["nonfinite"]["point_finite"])
        self.assertFalse(cases["nonfinite"]["inside_explicit_window_bounds"])

        self.assertTrue(cases["outside"]["point_finite"])
        self.assertFalse(cases["outside"]["inside_explicit_window_bounds"])
        self.assertEqual(cases["outside"]["point"], {"x": 700, "y": 800})

        self.assertTrue(cases["in_bounds"]["point_finite"])
        self.assertTrue(cases["in_bounds"]["inside_explicit_window_bounds"])
        self.assertEqual(cases["in_bounds"]["point"], {"x": 250, "y": 300})

    def test_activation_point_is_attached_only_after_explicit_window_identity_gates(self):
        source = SOURCE.read_text(encoding="utf-8")
        self.assertIn('NSString *const kActivationPointAttribute = @"AXActivationPoint"', source)

        runtime_start = source.index("static NSDictionary *ReadRuntimeAXWindowEvidence")
        runtime_end = source.index("// 比对 runtime 路径", runtime_start)
        runtime_body = source[runtime_start:runtime_end]
        self.assertLess(runtime_body.index("if (!identityMatches) return report;"),
                        runtime_body.index("ReadAXActivationPoint"))
        self.assertIn('report[@"activation_point"]', runtime_body)

        host_start = source.index("static NSDictionary *InspectTarget")
        host_end = source.index("// 中文 CLI", host_start)
        host_body = source[host_start:host_end]
        self.assertLess(host_body.index("ValidateTargetReadOnly("),
                        host_body.index("ReadAXActivationPoint"))
        self.assertIn('@"activation_point": activationPoint', host_body)


if __name__ == "__main__":
    unittest.main()
