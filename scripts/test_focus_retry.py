"""后台窗口绑定失败或几何不一致时立即停止，不触发前台聚焦重试。"""
import unittest
from types import SimpleNamespace
from unittest.mock import patch
from scripts import zombie_common as common


class FocusRetryTests(unittest.TestCase):
    def test_binding_error_is_not_retried(self):
        with patch.object(common, 'prepare_input_target', side_effect=common.ClickError('binding failed')) as prepare:
            with self.assertRaises(common.ClickError):
                common.focus_game_window_at_start()
            prepare.assert_called_once_with()

    def test_geometry_mismatch_is_not_retried(self):
        actual = common.Bounds('WeChat', 'test', 2, 33, 508, 949)
        expected = common.Bounds('WeChat', 'test', 3, 33, 508, 949)
        with patch.object(common, 'prepare_input_target', return_value=SimpleNamespace(bounds=actual)) as prepare:
            with self.assertRaises(common.WindowStateError):
                common.focus_game_window_at_start(expected)
            prepare.assert_called_once_with()
