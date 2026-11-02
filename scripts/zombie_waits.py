"""加载可由桌面 App 用户数据覆盖的任务业务等待时间。"""

from __future__ import annotations

import json
import math
import os
import sys
from pathlib import Path


CONFIG_ENV = "ZOMBIE_BUSINESS_WAITS_FILE"
MAX_WAIT_SECONDS = 300.0


def _default_waits_path() -> Path:
    """开发环境读取仓库默认值，单文件 worker 从 PyInstaller 解包目录读取。"""
    bundle_root = getattr(sys, "_MEIPASS", None)
    if bundle_root:
        return Path(bundle_root) / "data" / "business_waits.json"
    return Path(__file__).resolve().parents[1] / "data" / "business_waits.json"


def _read_document(path: Path) -> dict:
    try:
        document = json.loads(path.read_text(encoding="utf-8"), parse_constant=_reject_json_constant)
    except OSError as exc:
        raise ValueError(f"无法读取业务等待配置 {path}：{exc}") from exc
    except json.JSONDecodeError as exc:
        raise ValueError(f"业务等待配置 {path} 不是有效 JSON：{exc}") from exc
    if (
        not isinstance(document, dict)
        or type(document.get("schema_version")) is not int
        or document["schema_version"] != 1
        or set(document) != {"schema_version", "waits"}
    ):
        raise ValueError(f"业务等待配置 {path} 必须包含 schema_version: 1 和 waits 对象")
    if not isinstance(document.get("waits"), dict):
        raise ValueError(f"业务等待配置 {path} 缺少 waits 对象")
    return document


def _reject_json_constant(value: str):
    raise ValueError(f"业务等待配置包含不支持的数值 {value}")


def _validated_wait(group: str, name: str, value: object, path: Path) -> float:
    if type(value) not in (int, float) or not math.isfinite(value) or not 0 <= value <= MAX_WAIT_SECONDS:
        raise ValueError(
            f"业务等待配置 {path} 中 {group}.{name} 必须是 0 到 {MAX_WAIT_SECONDS:g} 秒的有限数值"
        )
    return float(value)


def _validated_overrides(document: dict, defaults: dict, path: Path) -> dict[str, dict[str, float]]:
    overrides: dict[str, dict[str, float]] = {}
    for group, raw_values in document["waits"].items():
        if group not in defaults:
            raise ValueError(f"业务等待配置 {path} 包含未知任务组：{group}")
        if not isinstance(raw_values, dict):
            raise ValueError(f"业务等待配置 {path} 中任务组 {group} 必须是对象")
        values: dict[str, float] = {}
        for name, value in raw_values.items():
            if name not in defaults[group]:
                raise ValueError(f"业务等待配置 {path} 包含未知等待 ID：{group}.{name}")
            values[name] = _validated_wait(group, name, value, path)
        overrides[group] = values
    return overrides


def load_wait_group(group: str, config_path: str | Path | None = None) -> dict[str, float]:
    """读取一个业务等待组；外部 JSON 只覆盖已知等待项并保留未覆盖默认值。"""
    defaults_path = _default_waits_path()
    default_document = _read_document(defaults_path)
    defaults = default_document["waits"]
    if group not in defaults or not isinstance(defaults[group], dict):
        raise ValueError(f"默认业务等待配置缺少任务组：{group}")

    waits = {
        name: _validated_wait(group, name, value, defaults_path)
        for name, value in defaults[group].items()
    }
    configured_path = config_path or os.environ.get(CONFIG_ENV)
    if configured_path:
        override_path = Path(configured_path)
        if override_path.resolve() != defaults_path.resolve():
            override_document = _read_document(override_path)
            overrides = _validated_overrides(override_document, defaults, override_path)
            waits.update(overrides.get(group, {}))
    return waits

