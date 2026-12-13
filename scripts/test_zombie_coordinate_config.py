"""验证配置化坐标在后台点击和冻结包中的读取边界；不发送任何输入。"""
import json
import argparse
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from scripts import zombie_actions as actions
from scripts import zombie_common as common
from scripts import zombie_click as cli


class CoordinateConfigTests(unittest.TestCase):
    def test_partial_override_keeps_other_actions_and_rejects_invalid_points(self):
        """只覆盖已知动作；错误坐标必须拒绝，不能沿用旧值继续点击。"""
        with tempfile.TemporaryDirectory() as directory:
            config = Path(directory) / 'coordinates.json'
            config.write_text(json.dumps({'schema_version': 1, 'actions': {'battle_tab': {'x': 20, 'y': 30}}}))
            loaded = actions.load_actions(config)
            self.assertEqual((loaded['battle_tab'].x, loaded['battle_tab'].y), (20, 30))
            self.assertEqual(loaded['journey_tab'], actions.ACTIONS['journey_tab'])
            for name, point in [('battle_tab', {'x': -1, 'y': 30}), ('missing', {'x': 20, 'y': 30})]:
                config.write_text(json.dumps({'schema_version': 1, 'actions': {name: point}}))
                with self.assertRaises(ValueError):
                    actions.load_actions(config)

    def test_disabled_action_is_rejected_before_cli_dispatch(self):
        """配置禁用的命令动作不能进入输入会话。"""
        with patch.dict(cli.ACTIONS, {'battle_tab': actions.Action(20, 30, 'test', enabled=False)}):
            with self.assertRaisesRegex(cli.ClickError, 'disabled'):
                cli.resolve_action('battle_tab')

    def test_frozen_coordinates_load_and_scale_without_global_input(self):
        """冻结包加载同一默认坐标；后台缩放仍使用508×949点基准。"""
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / 'data' / 'coordinates.json'
            target.parent.mkdir()
            target.write_bytes(actions._default_coordinates_path().read_bytes())
            with patch.object(actions.sys, '_MEIPASS', directory, create=True), patch.dict(actions.os.environ, {'ZOMBIE_COORDINATES_FILE': ''}):
                loaded = actions.load_actions()
            self.assertIn('journey_library_entry', loaded)
            self.assertIn('character_synthesize', loaded)
            self.assertIn('auction_entry', loaded)
            bounds = common.Bounds('MOCK', 'mock', 10, 20, 1016, 1898)
            a = loaded['battle_tab']
            self.assertEqual(common.scale_point(a, bounds), (10 + 2 * a.x, 20 + 2 * a.y))

    def test_disabled_task_skips_before_window_preparation(self):
        """默认禁用的机械震荡必须在窗口准备前跳过，不能继续使用坐标。"""
        from scripts.zombie_tasks import mechanical_shock
        args = argparse.Namespace(dry_run=False)
        with patch.object(mechanical_shock, 'prepare_command_bounds', side_effect=AssertionError('unexpected preparation')), patch.object(mechanical_shock, 'report_desktop_task'):
            self.assertEqual(mechanical_shock.command_mechanical_shock(args), 0)
        self.assertTrue(args.task_skipped_reason)
