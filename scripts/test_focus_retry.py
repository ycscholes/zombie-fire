import unittest
from unittest.mock import patch

from scripts import zombie_common as common


class FocusRetryTests(unittest.TestCase):
    def test_mismatch_retries_once(self):
        bounds = common.Bounds("WeChat", "test", 2, 33, 508, 949)
        with patch.object(common, "_focus_game_window_at_start_once", side_effect=[common.ClickError("focused game window does not match selected target"), bounds]) as focus:
            self.assertEqual(common.focus_game_window_at_start(), bounds)
            self.assertEqual(focus.call_count, 2)

    def test_repeated_mismatch_stops_after_second_attempt(self):
        with patch.object(common, "_focus_game_window_at_start_once", side_effect=common.ClickError("focused game window does not match selected target")) as focus:
            with self.assertRaises(common.ClickError):
                common.focus_game_window_at_start()
            self.assertEqual(focus.call_count, 2)
