"""前台并发验收不得把拖动前后的鼠标事件计入手势。"""
import unittest
from scripts.verify_pointer_overlap import overlap, endpoint


class PointerOverlapTests(unittest.TestCase):
    routes = [{"timestamp_ns": n} for n in range(100, 240, 10)]

    def test_excludes_edges_duplicates_and_partial_click(self):
        self.assertFalse(overlap(self.routes, [(100, 1), (230, 2), (109, 1)] + [(111, 5)] * 4)["concurrent"])
        self.assertFalse(overlap(self.routes, [(101, 2), (121, 1)])["complete_click"])
        self.assertTrue(overlap(self.routes, [(101, 1), (121, 2)])["complete_click"])

    def test_movement_and_timing(self):
        self.assertTrue(overlap(self.routes, [(101, 5), (110, 5), (120, 5)])["concurrent"])
        with self.assertRaises(ValueError):
            overlap(self.routes[::-1], [])
        with self.assertRaises(ValueError):
            overlap(self.routes[:-1], [])

    def test_hall_gate_rejects_partial_scroll(self):
        self.assertFalse(endpoint({"跨服战场争霸": .494, "元素试炼": .838}, False))
        self.assertTrue(endpoint({"跨服战场争霸": .407, "元素试炼": .751}, False))
