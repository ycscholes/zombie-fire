import unittest
from unittest.mock import patch

from scripts import zombie_click
from scripts.zombie_tasks import lucky_star


class LuckyStarTests(unittest.TestCase):
    def test_scrolls_then_claims_like_and_chest_on_every_tab(self):
        args = zombie_click.build_parser().parse_args(
            ["--mock-bounds", "2,33,508,949", "lucky-star"]
        )
        bounds = zombie_click.get_bounds(args)
        events = []
        with (
            patch.object(lucky_star, "prepare_home_entry", side_effect=lambda *args: events.append("scroll")),
            patch.object(lucky_star, "perform_action", side_effect=lambda name, *args: events.append(name)),
            patch.object(lucky_star, "run_reward_claim_cycle", side_effect=lambda **kwargs: events.append(kwargs["claim_point"])),
        ):
            self.assertEqual(lucky_star.command_lucky_star(args), 0)

        points = zombie_click.scaled_points(bounds, "lucky_star_like", "lucky_star_chest")
        like, chest = points.values()
        self.assertEqual(events, [
            "scroll", "lucky_star_entry",
            "lucky_star_diamond", like, chest,
            "lucky_star_reagent", like, chest,
            "lucky_star_gold", like, chest,
            "lucky_star_close",
        ])
