"""验证业务等待配置默认值、覆盖和异常拦截。"""

from __future__ import annotations

import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from scripts import zombie_waits


class BusinessWaitConfigTests(unittest.TestCase):
    def write_override(self, directory: str, content: str) -> Path:
        path = Path(directory) / "business_waits.json"
        path.write_text(content, encoding="utf-8")
        return path

    def test_defaults_keep_existing_task_wait_values_and_include_inline_pauses(self) -> None:
        armed = zombie_waits.load_wait_group("armed")
        base = zombie_waits.load_wait_group("base")
        legion_gifts = zombie_waits.load_wait_group("legion_journey_gifts")

        self.assertEqual(armed["entry"], 0.5)
        self.assertEqual(armed["ad"], 33.0)
        self.assertEqual(base["core_trial"], 1.5)
        self.assertEqual(base["list_scroll"], 1.5)
        self.assertEqual(base["abyss_reward_dismiss"], 1.0)
        self.assertEqual(legion_gifts["legion_journey_base_entry"], 1.0)

    def test_partial_override_keeps_other_defaults_and_accepts_zero(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            path = self.write_override(
                directory,
                '{"schema_version":1,"waits":{"patrol":{"patrol_ad_start":17.5},'
                '"base":{"core_trial":0}}}',
            )

            patrol = zombie_waits.load_wait_group("patrol", path)
            base = zombie_waits.load_wait_group("base", path)

        self.assertEqual(patrol["patrol_ad_start"], 17.5)
        self.assertEqual(patrol["patrol_claim"], 1.5)
        self.assertEqual(base["core_trial"], 0.0)
        self.assertEqual(base["battle_challenge"], 1.0)

    def test_bad_schema_unknown_ids_and_invalid_values_fail_closed(self) -> None:
        cases = (
            '{"schema_version":2,"waits":{}}',
            '{"schema_version":1,"waits":{"unknown":{"x":1}}}',
            '{"schema_version":1,"waits":{"patrol":{"unknown":1}}}',
            '{"schema_version":1,"waits":{"patrol":[]}}',
            '{"schema_version":1,"waits":{"armed":{"entry":true}}}',
            '{"schema_version":1,"waits":{"armed":{"entry":-0.1}}}',
            '{"schema_version":1,"waits":{"armed":{"entry":300.1}}}',
            '{"schema_version":1,"waits":{"armed":{"entry":NaN}}}',
            '{"schema_version":1,"waits":{},"unexpected":true}',
        )
        for content in cases:
            with self.subTest(content=content), tempfile.TemporaryDirectory() as directory:
                path = self.write_override(directory, content)
                with self.assertRaises(ValueError):
                    zombie_waits.load_wait_group("armed", path)

    def test_missing_external_file_and_unknown_requested_group_fail(self) -> None:
        with self.assertRaises(ValueError):
            zombie_waits.load_wait_group("not-a-task-group")
        with tempfile.TemporaryDirectory() as directory:
            missing = Path(directory) / "missing.json"
            with self.assertRaises(ValueError):
                zombie_waits.load_wait_group("armed", missing)

    def test_pyinstaller_default_path_uses_bundled_data_directory(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            bundled_default = Path(directory) / "data" / "business_waits.json"
            bundled_default.parent.mkdir()
            bundled_default.write_text(
                Path(__file__).resolve().parents[1].joinpath("data/business_waits.json").read_text(encoding="utf-8"),
                encoding="utf-8",
            )
            with patch.object(zombie_waits.sys, "_MEIPASS", directory, create=True), patch.dict(
                os.environ, {zombie_waits.CONFIG_ENV: ""}
            ):
                self.assertEqual(zombie_waits.load_wait_group("journey")["journey_tab"], 3.5)


if __name__ == "__main__":
    unittest.main()
