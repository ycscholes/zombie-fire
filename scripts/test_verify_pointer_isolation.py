"""后台拖动需要同时验证手势完整性和标题位移。"""
import unittest

from scripts import verify_pointer_isolation as verify


class HallDragTests(unittest.TestCase):
    def test_both_directions_and_static_or_inconsistent_rows(self):
        before = {"寰球远征": 0.65, "寰球征途": 0.79}
        after = {"寰球远征": 0.32, "寰球征途": 0.46}
        self.assertTrue(verify._hall_motion(before, after, True)["matched"])
        self.assertTrue(verify._hall_motion(after, before, False)["matched"])
        for other in (before, {"寰球远征": 0.32}, dict(after, 寰球征途=0.60)):
            self.assertFalse(verify._hall_motion(before, other, True)["matched"])
        self.assertFalse(verify._hall_motion(before, after, False)["matched"])

    def test_pen_route_requires_both_proximity_edges_and_every_step(self):
        events = ["left_mouse_down"] + ["left_mouse_dragged"] * 12 + ["left_mouse_up"]
        payload = dict(mode="drag-bound", proximity_events=2, routes=[{"event": e} for e in events])
        self.assertTrue(verify._drag_routes_ok(payload))
        self.assertFalse(verify._drag_routes_ok(dict(payload, proximity_events=1)))
        for index in range(len(events)):
            routes = payload["routes"][:index] + payload["routes"][index+1:]
            self.assertFalse(verify._drag_routes_ok(dict(payload, routes=routes)))

    def test_full_page_requires_calibrated_anchors_at_both_ends(self):
        top = {"深渊挑战": 0.203, "深渊同行": 0.343}
        bottom = {"跨服战场争霸": 0.407, "元素试炼": 0.751}
        self.assertTrue(verify._hall_motion(top, bottom, True)["full_page"])
        self.assertTrue(verify._hall_motion(bottom, top, False)["full_page"])
        self.assertFalse(verify._hall_motion(top, bottom, False)["matched"])
        self.assertFalse(verify._hall_motion(top, dict(bottom, 元素试炼=0.838), True)["matched"])

    def test_hall_scroll_must_reach_bottom_before_business_clicks(self):
        from argparse import Namespace
        from unittest.mock import patch
        from scripts.zombie_tasks import base

        bounds = base.Bounds("微信", "com.tencent.xinWeChat", 3, 33, 508, 949)
        args = Namespace(active_bounds=bounds)
        with (patch.object(base, "perform_drag") as drag,
              patch.object(base, "sleep_between"),
              patch.object(base, "read_screen_text", side_effect=[set(), {"雾境迷宫"}, {"元素试炼?"}]) as read):
            for _ in range(2):
                with self.assertRaises(base.WindowStateError):
                    base.scroll_to_bottom(args)
            base.scroll_to_bottom(args)
            self.assertEqual(drag.call_count, 3)
            drag.assert_called_with(428, 878, 428, 238, bounds)
            read.assert_called_with(68, 719, 185, 69)
            base.scroll_to_bottom(args, "play_shop_tabs_drag_start", "play_shop_tabs_drag_end")
            self.assertEqual(read.call_count, 3)
