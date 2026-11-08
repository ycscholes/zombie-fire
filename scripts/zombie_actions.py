"""游戏动作定义与可维护的外部坐标加载。"""

from __future__ import annotations

import json
import os
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, Iterable


@dataclass(frozen=True)
class Action:
    x: int
    y: int
    desc: str
    enabled: bool = True
    position: int | None = None
    position_note: str | None = None
    status_note: str | None = None


def _default_coordinates_path() -> Path:
    """开发时读取仓库数据；PyInstaller 单文件版从解包目录读取随包默认值。"""
    bundle_root = getattr(sys, "_MEIPASS", None)
    if bundle_root:
        return Path(bundle_root) / "data" / "coordinates.json"
    return Path(__file__).resolve().parents[1] / "data" / "coordinates.json"


def _read_coordinate_document(path: Path) -> dict:
    try:
        document = json.loads(path.read_text(encoding="utf-8"))
    except OSError as exc:
        raise ValueError(f"无法读取坐标配置 {path}：{exc}") from exc
    except json.JSONDecodeError as exc:
        raise ValueError(f"坐标配置 {path} 不是有效 JSON：{exc}") from exc
    if (
        not isinstance(document, dict)
        or type(document.get("schema_version")) is not int
        or document["schema_version"] != 1
    ):
        raise ValueError(f"坐标配置 {path} 的 schema_version 必须为 1")
    if not isinstance(document.get("actions"), dict):
        raise ValueError(f"坐标配置 {path} 缺少 actions 对象")
    return document


def _coordinate_size(document: dict, path: Path) -> tuple[int, int]:
    size = document.get("base_size")
    if not isinstance(size, dict):
        raise ValueError(f"坐标配置 {path} 缺少 base_size")
    width, height = size.get("width"), size.get("height")
    if type(width) is not int or type(height) is not int or width < 1 or height < 1:
        raise ValueError(f"坐标配置 {path} 的 base_size 必须是正整数")
    return width, height


def _validated_action(
    name: str,
    raw: object,
    size: tuple[int, int],
    default: Action | None = None,
) -> Action:
    if not isinstance(raw, dict):
        raise ValueError(f"动作 {name!r} 必须是对象")
    x, y = raw.get("x"), raw.get("y")
    width, height = size
    if type(x) is not int or type(y) is not int or not (0 <= x < width and 0 <= y < height):
        raise ValueError(f"动作 {name!r} 的 x/y 必须是窗口范围内的整数坐标")
    description = raw.get("description", default.desc if default else name)
    if not isinstance(description, str):
        raise ValueError(f"动作 {name!r} 的 description 必须是字符串")
    enabled = raw.get("enabled", default.enabled if default else True)
    if type(enabled) is not bool:
        raise ValueError(f"动作 {name!r} 的 enabled 必须是布尔值")
    position = raw.get("position", default.position if default else None)
    if position is not None and (type(position) is not int or position < 1):
        raise ValueError(f"动作 {name!r} 的 position 必须是正整数或 null")
    position_note = raw.get("position_note", default.position_note if default else None)
    status_note = raw.get("status_note", default.status_note if default else None)
    if position_note is not None and not isinstance(position_note, str):
        raise ValueError(f"动作 {name!r} 的 position_note 必须是字符串或 null")
    if status_note is not None and not isinstance(status_note, str):
        raise ValueError(f"动作 {name!r} 的 status_note 必须是字符串或 null")
    return Action(x, y, description, enabled, position, position_note, status_note)


def load_actions(config_path: str | Path | None = None) -> Dict[str, Action]:
    """加载随包完整坐标，并叠加可选 JSON；外部文件损坏时立即报错，避免误点旧坐标。"""
    defaults_path = _default_coordinates_path()
    defaults = _read_coordinate_document(defaults_path)
    base_size = _coordinate_size(defaults, defaults_path)
    if defaults.get("coordinate_space") != "game-window-pixels":
        raise ValueError(f"坐标配置 {defaults_path} 的 coordinate_space 不受支持")

    actions = {
        name: _validated_action(name, raw, base_size)
        for name, raw in defaults["actions"].items()
    }
    configured_path = config_path or os.environ.get("ZOMBIE_COORDINATES_FILE")
    if configured_path:
        override_path = Path(configured_path)
        if override_path.resolve() != defaults_path.resolve():
            override = _read_coordinate_document(override_path)
            if "base_size" in override and _coordinate_size(override, override_path) != base_size:
                raise ValueError(f"坐标配置 {override_path} 的 base_size 与内置坐标不匹配")
            if "coordinate_space" in override and override["coordinate_space"] != "game-window-pixels":
                raise ValueError(f"坐标配置 {override_path} 的 coordinate_space 不受支持")
            for name, raw in override["actions"].items():
                if name not in actions:
                    raise ValueError(f"坐标配置 {override_path} 包含未知动作 ID：{name}")
                actions[name] = _validated_action(name, raw, base_size, actions[name])
    return actions


# 动作 ID 是稳定的字符串键；坐标配置可由本地文件覆盖，无需重新打包 worker。
ACTIONS: Dict[str, Action] = load_actions()

REWARD_ACTION_NAMES = frozenset({
    "patrol_claim", "quick_patrol", "ad_close_top", "ad_close_lower",
    "calendar_gift", "mail_claim_all", "welfare_entry", "pass_free_claim", "card_sea_claim",
    "work_plan_sign", "cafeteria_claim", "global_rescue_free", "global_expedition_free",
    "terminal_crisis_confirm", "abyss_sweep", "battle_sweep_last", "idle_claim",
    "core_sweep_ten", "play_shop_buy", "journey_gold_claim",
    "journey_wood_claim", "legion_cut_once", "legion_sweep_confirm",
    "legion_reward_claim_top", "legion_reward_claim_row1",
    "legion_reward_claim_row2", "legion_reward_claim_row3",
    "legion_reward_claim_row4", "legion_reward_claim_row5",
    "legion_reward_claim_row6", "legion_personal_reward_claim_top",
    "legion_journey_claim_first", "legion_journey_sweep",
    "mechanical_shock_task_claim_first", "mechanical_shock_mech_fight_claim",
    "legion_shop_buy", "shop_resource_gold600_free", "shop_gold_free",
})

BOTTOM_TAB_ACTION_NAMES = frozenset({
    "battle_tab", "legion_tab", "journey_tab", "base_tab", "shop_tab", "character_tab",
})

def action_names() -> Iterable[str]:
    return sorted(ACTIONS)
