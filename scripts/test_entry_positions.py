import contextlib
import io
import unittest

from scripts import zombie_actions, zombie_click, desktop_worker
from scripts.zombie_common import Bounds, home_entry_point


class EntryPositionTests(unittest.TestCase):
    def test_four_positions_scale_and_preserve_x(self):
        bounds = Bounds("test", "test", 2, 33, 508, 949)
        for position, y in enumerate((169, 230, 292, 354), 1):
            self.assertEqual(home_entry_point("armed_descent_entry", position, bounds), (79, y + 33))

    def test_bottom_positions_map_to_observed_eight_entry_layout(self):
        bounds = Bounds("test", "test", 2, 33, 508, 949)
        for position, y in enumerate((306, 366, 425), 6):
            self.assertEqual(home_entry_point("auction_entry", position, bounds), (79, y + 33))

    def test_fifth_position_is_clicked_without_scrolling(self):
        from unittest.mock import patch
        from scripts.zombie_common import prepare_home_entry
        bounds = Bounds("test", "test", 2, 33, 508, 949)
        self.assertEqual(home_entry_point("auction_entry", 5, bounds), (79, 423))
        with patch("scripts.zombie_common.perform_drag") as drag:
            prepare_home_entry(5, bounds)
        drag.assert_not_called()

    def test_scrolling_returns_to_top_before_going_to_bottom(self):
        from unittest.mock import patch, call
        from scripts.zombie_common import prepare_home_entry
        bounds = Bounds("test", "test", 2, 33, 508, 949)
        with patch("scripts.zombie_common.perform_drag") as drag, patch("scripts.zombie_common.sleep_between"):
            prepare_home_entry(8, bounds)
        self.assertEqual(drag.call_args_list, [call(79, 253, 79, 468, bounds), call(79, 468, 79, 253, bounds)])

    def test_commands_expose_position_defaults_and_shared_keys(self):
        commands = {c["id"]: c for c in desktop_worker.build_catalog()["commands"]}
        for command, name, default in (("armed-descent", "armed_entry_position", 1), ("mechanical-shock", "mechanical_shock_entry_position", None), ("mimic-card-library", "mimic_entry_position", 4)):
            field = next(a for a in commands[command]["args"] if a["name"] == name)
            self.assertEqual(field["default"], default)
            self.assertEqual(field["choices"], list(range(1, 9)))
            self.assertTrue(field.get("shared_key"))
            self.assertEqual(getattr(zombie_click.build_parser().parse_args([command]), name), default)

    def test_standalone_dry_runs_apply_selected_position(self):
        cases = (
            ("armed-descent", "--armed-entry-position", "armed_descent_entry", ["--skip-animation-state", "checked", "--free-draw-state", "claimed", "--task-claims", "0"]),
            ("mimic-card-library", "--mimic-entry-position", "mimic_card_library_entry", ["--mimic-skip-animation-state", "checked", "--mimic-free-draw-state", "claimed", "--mimic-task-claims", "0", "--mimic-one-click-claim-state", "claimed"]),
        )
        for command, flag, entry, extra in cases:
            with self.subTest(command=command), contextlib.redirect_stdout(io.StringIO()) as output:
                self.assertEqual(zombie_click.main(["--mock-bounds", "2,33,508,949", command, flag, "4", *extra, "--dry-run"]), 0)
                self.assertIn(f"'{entry}': (79, 387)", output.getvalue())

