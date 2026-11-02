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

    def test_commands_expose_position_defaults_and_shared_keys(self):
        commands = {c["id"]: c for c in desktop_worker.build_catalog()["commands"]}
        for command, name, default in (("armed-descent", "armed_entry_position", 1), ("mechanical-shock", "mechanical_shock_entry_position", 3), ("mimic-card-library", "mimic_entry_position", 3)):
            field = next(a for a in commands[command]["args"] if a["name"] == name)
            self.assertEqual(field["default"], default)
            self.assertEqual(field["choices"], [1, 2, 3, 4])
            self.assertTrue(field.get("shared_key"))
            self.assertEqual(getattr(zombie_click.build_parser().parse_args([command]), name), default)

    def test_standalone_dry_runs_apply_selected_position(self):
        cases = (
            ("armed-descent", "--armed-entry-position", "armed_descent_entry", []),
            ("mechanical-shock", "--mechanical-shock-entry-position", "mechanical_shock_entry", []),
            ("mimic-card-library", "--mimic-entry-position", "mimic_card_library_entry", ["--mimic-skip-animation-state", "checked", "--mimic-free-draw-state", "claimed", "--mimic-task-claims", "0", "--mimic-one-click-claim-state", "claimed"]),
        )
        for command, flag, entry, extra in cases:
            with self.subTest(command=command), contextlib.redirect_stdout(io.StringIO()) as output:
                self.assertEqual(zombie_click.main(["--mock-bounds", "2,33,508,949", command, flag, "4", *extra, "--dry-run"]), 0)
                self.assertIn(f"'{entry}': (79, 387)", output.getvalue())

