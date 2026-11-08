#!/usr/bin/env python3
"""为指定的 WeChatAppEx PID 做只读身份预检，或显式请求一次 Frida attach/detach。"""

from __future__ import annotations

import argparse
import ctypes
import hashlib
import importlib
import json
import os
import plistlib
import shlex
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any


ALLOWED_WECHAT_APP_ROOT = Path("/Applications/微信.app")
ALLOWED_EXECUTABLE_SUFFIX = (
    "WeChatAppEx.app",
    "Contents",
    "MacOS",
    "WeChatAppEx",
)
PROCESS_PATH_BUFFER_SIZE = 4096
PS_TIMEOUT_SECONDS = 2
SHA256_LENGTH = 64


class ProbeError(ValueError):
    """身份不满足限制或只读系统信息不可用。"""


@dataclass(frozen=True)
class ProbeConfig:
    """保存用户明确指定的 PID 与可执行文件身份期望值。"""

    expected_pid: int
    expected_executable: Path
    expected_version: str
    expected_binary_sha256: str


def _canonical_allowed_executable(path: Path) -> Path:
    """只接受微信主 app 包内 WeChatAppEx 子 app 的标准可执行文件路径。"""
    if not path.is_absolute():
        raise ProbeError("期望的运行时可执行文件必须是绝对路径")
    try:
        canonical = path.resolve(strict=False)
        app_root = ALLOWED_WECHAT_APP_ROOT.resolve(strict=False)
        relative = canonical.relative_to(app_root)
    except (OSError, RuntimeError, ValueError) as error:
        raise ProbeError("期望路径不在 /Applications/微信.app 内") from error
    if len(relative.parts) < len(ALLOWED_EXECUTABLE_SUFFIX) or tuple(
        relative.parts[-len(ALLOWED_EXECUTABLE_SUFFIX):]
    ) != ALLOWED_EXECUTABLE_SUFFIX:
        raise ProbeError("只允许 WeChatAppEx.app/Contents/MacOS/WeChatAppEx")
    return canonical


def _validate_config(config: ProbeConfig) -> tuple[Path, str]:
    """检查显式期望值格式，避免在身份条件不完整时读取或附加进程。"""
    if config.expected_pid <= 0:
        raise ProbeError("expected PID 必须是正整数")
    if not config.expected_version:
        raise ProbeError("expected version 不能为空")
    digest = config.expected_binary_sha256.lower()
    if len(digest) != SHA256_LENGTH or any(character not in "0123456789abcdef" for character in digest):
        raise ProbeError("expected binary SHA-256 必须是 64 位十六进制值")
    return _canonical_allowed_executable(config.expected_executable), digest


def _run_ps_identity(pid: int) -> str:
    """用 macOS 自带 ps 一次读取 PID、启动时间和 argv，只读且限时。"""
    command = [
        "/bin/ps", "-ww", "-p", str(pid),
        "-o", "pid=", "-o", "lstart=", "-o", "command=",
    ]
    environment = os.environ.copy()
    # 使用 UTF-8 locale 保留中文可执行路径，同时让 lstart 的英文格式保持稳定。
    environment["LC_ALL"] = "en_US.UTF-8"
    try:
        completed = subprocess.run(
            command,
            check=True,
            capture_output=True,
            text=True,
            encoding="utf-8",
            timeout=PS_TIMEOUT_SECONDS,
            env=environment,
        )
    except (OSError, subprocess.SubprocessError) as error:
        raise ProbeError(f"读取 PID {pid} 的 ps 信息失败：{error}") from error
    value = completed.stdout.strip()
    if not value:
        raise ProbeError(f"ps 未返回 PID {pid} 的身份信息")
    return value


def _parse_ps_identity(pid: int, value: str) -> dict[str, Any]:
    """解析 LC_ALL=C 的 ps pid/lstart/command 单行结果并核对 PID。"""
    fields = value.split(maxsplit=6)
    if len(fields) != 7:
        raise ProbeError("ps PID/start-time/command 输出格式不完整")
    try:
        reported_pid = int(fields[0])
    except ValueError as error:
        raise ProbeError("ps 返回的 PID 不是整数") from error
    if reported_pid != pid:
        raise ProbeError("ps 返回的 PID 与 expected PID 不匹配")
    return {
        "pid": reported_pid,
        "start_time": " ".join(fields[1:6]),
        "command": fields[6],
    }


def _proc_pidpath(pid: int) -> Path:
    """通过 macOS libproc 的 proc_pidpath 读取 PID 当前可执行文件路径。"""
    if sys.platform != "darwin":
        raise ProbeError("此探针只支持 macOS")
    try:
        library = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
        proc_pidpath = library.proc_pidpath
        proc_pidpath.argtypes = (ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32)
        proc_pidpath.restype = ctypes.c_int
        buffer = ctypes.create_string_buffer(PROCESS_PATH_BUFFER_SIZE)
        result = proc_pidpath(pid, buffer, len(buffer))
    except (AttributeError, OSError) as error:
        raise ProbeError(f"proc_pidpath 不可用：{error}") from error
    if result <= 0:
        error_number = ctypes.get_errno()
        reason = os.strerror(error_number) if error_number else "未返回路径"
        raise ProbeError(f"proc_pidpath 无法读取 PID {pid}：{reason}")
    try:
        return Path(os.fsdecode(buffer.value)).resolve(strict=False)
    except (OSError, RuntimeError) as error:
        raise ProbeError(f"PID {pid} 的可执行路径无法规范化：{error}") from error


def read_process_info(pid: int) -> dict[str, Any]:
    """采集 PID、proc_pidpath、进程启动时间和 argv，只读且不附加进程。"""
    executable = _proc_pidpath(pid)
    ps_info = _parse_ps_identity(pid, _run_ps_identity(pid))
    return {
        "pid": ps_info["pid"],
        "executable": str(executable),
        "start_time": ps_info["start_time"],
        "command": ps_info["command"],
    }


def _parse_process_command(command: str) -> dict[str, Any]:
    """仅提取 argv0 和 --type 角色，避免把完整进程参数写入 JSON。"""
    try:
        arguments = shlex.split(command)
    except ValueError as error:
        raise ProbeError(f"进程命令行无法解析：{error}") from error
    if not arguments:
        raise ProbeError("进程命令行为空")
    process_type = None
    has_type_flag = False
    for index, argument in enumerate(arguments[1:], start=1):
        if argument == "--type":
            has_type_flag = True
            process_type = arguments[index + 1] if index + 1 < len(arguments) else ""
            break
        if argument.startswith("--type="):
            has_type_flag = True
            process_type = argument.partition("=")[2]
            break
    return {
        "argv0": str(Path(arguments[0]).resolve(strict=False)),
        "has_type_flag": has_type_flag,
        "process_type": process_type,
    }


def read_runtime_bundle_info(executable: Path) -> dict[str, Any]:
    """只读 WeChatAppEx.app 自身 Contents/Info.plist 中的身份和版本字段。"""
    plist_path = executable.parent.parent / "Info.plist"
    try:
        with plist_path.open("rb") as stream:
            info = plistlib.load(stream)
    except (OSError, plistlib.InvalidFileException) as error:
        raise ProbeError(f"读取运行时 app Info.plist 失败：{error}") from error
    if not isinstance(info, dict):
        raise ProbeError("运行时 app Info.plist 格式无效")
    return {
        "path": str(plist_path),
        "bundle_id": info.get("CFBundleIdentifier"),
        "executable": info.get("CFBundleExecutable"),
        "short_version": info.get("CFBundleShortVersionString"),
        "bundle_version": info.get("CFBundleVersion"),
    }


def sha256_file(path: Path) -> str:
    """分块计算指定 app 可执行文件的 SHA-256，不执行或修改该文件。"""
    digest = hashlib.sha256()
    try:
        with path.open("rb") as stream:
            while True:
                chunk = stream.read(4 * 1024 * 1024)
                if not chunk:
                    break
                digest.update(chunk)
    except OSError as error:
        raise ProbeError(f"读取运行时可执行文件摘要失败：{error}") from error
    return digest.hexdigest()


def _capture_snapshot(pid: int, executable: Path) -> dict[str, Any]:
    """组合单次进程与 app 文件身份快照；不读取窗口、游戏或用户数据。"""
    process = read_process_info(pid)
    bundle = read_runtime_bundle_info(executable)
    command_identity = _parse_process_command(process["command"])
    return {
        "pid": process["pid"],
        "process_executable": process["executable"],
        "process_start_time": process["start_time"],
        "process_argv0": command_identity["argv0"],
        "process_type_flag_present": command_identity["has_type_flag"],
        "process_type": command_identity["process_type"],
        "runtime_bundle": bundle,
        "binary_sha256": sha256_file(executable),
    }


def _validate_snapshot(
    snapshot: dict[str, Any], config: ProbeConfig, expected_executable: Path, expected_digest: str
) -> None:
    """拒绝 PID 路径、进程角色、app 版本或二进制摘要与显式期望不符的目标。"""
    if snapshot["pid"] != config.expected_pid:
        raise ProbeError("读取到的 PID 与 expected PID 不匹配")
    process_executable = Path(snapshot["process_executable"]).resolve(strict=False)
    if process_executable != expected_executable:
        raise ProbeError("PID 实际可执行路径与 expected runtime executable 不匹配")
    if not snapshot["process_start_time"]:
        raise ProbeError("无法读取进程启动时间，拒绝继续")
    if Path(snapshot["process_argv0"]).resolve(strict=False) != expected_executable:
        raise ProbeError("ps 命令行可执行文件与 proc_pidpath 不匹配")
    if snapshot["process_type_flag_present"]:
        raise ProbeError("拒绝 WeChatAppEx renderer/子进程角色 (--type=*)")

    bundle = snapshot["runtime_bundle"]
    expected_plist = expected_executable.parent.parent / "Info.plist"
    if Path(bundle["path"]).resolve(strict=False) != expected_plist.resolve(strict=False):
        raise ProbeError("runtime app plist 不属于 expected WeChatAppEx.app")
    if bundle["executable"] != "WeChatAppEx":
        raise ProbeError("runtime app plist 的 CFBundleExecutable 不是 WeChatAppEx")
    if not isinstance(bundle["bundle_id"], str) or not bundle["bundle_id"]:
        raise ProbeError("runtime app Info.plist 缺少 CFBundleIdentifier")
    if bundle["bundle_version"] != config.expected_version:
        raise ProbeError("runtime app CFBundleVersion 与 expected version 不匹配")
    if snapshot["binary_sha256"].lower() != expected_digest:
        raise ProbeError("runtime binary SHA-256 与 expected digest 不匹配")


def _load_frida() -> Any:
    """仅在显式 attach-once 路径中懒加载 Frida Python 包。"""
    return importlib.import_module("frida")


def _new_result(config: ProbeConfig, attach_once: bool) -> dict[str, Any]:
    """构造 JSON 结果并如实声明 Frida attach 的 agent 风险和未做操作。"""
    return {
        "schema": "zombie-wmpf-attach-probe-v1",
        "status": "not_started",
        "expected_identity": {
            "pid": config.expected_pid,
            "runtime_executable": str(config.expected_executable),
            "runtime_bundle_version": config.expected_version,
            "binary_sha256": config.expected_binary_sha256.lower(),
        },
        "observed_identity": None,
        "pre_attach_identity": None,
        "identity_unchanged_across_checks": None,
        "attach_requested": attach_once,
        "frida_import_attempted": False,
        "frida_module_loaded": False,
        "attach_attempted": False,
        "attached": False,
        "detached": False,
        "frida_agent_may_be_loaded": False,
        "rejection_reason": None,
        "attach_error": None,
        "detach_error": None,
        "frida_notice": (
            "显式 attach 会向目标进程加载 Frida agent；本探针不创建或加载自定义 Hook 脚本。"
        ),
        "unchanged": {
            "app_files_or_config_modified": False,
            "signature_or_sip_modified": False,
            "process_restarted": False,
            "cdp_connected": False,
            "user_data_read": False,
            "custom_hook_script_created_or_loaded": False,
        },
        "bounded_execution_note": (
            "attach 调用没有内部超时；外层负责限制运行时长，只有 detach 成功才报告 detached=true。"
        ),
    }


def run_probe(config: ProbeConfig, *, attach_once: bool = False) -> dict[str, Any]:
    """执行首次只读预检；仅显式 attach_once 时再复核 PID 后做一次 attach/detach。"""
    result = _new_result(config, attach_once)
    try:
        expected_executable, expected_digest = _validate_config(config)
        first_snapshot = _capture_snapshot(config.expected_pid, expected_executable)
        result["observed_identity"] = first_snapshot
        _validate_snapshot(first_snapshot, config, expected_executable, expected_digest)
    except Exception as error:
        result["status"] = "rejected"
        result["rejection_reason"] = str(error)
        return result

    if not attach_once:
        result["status"] = "preflight_ok"
        return result

    # 先加载 Frida 并取得本机 device，再紧邻 attach 重新采样 PID，缩短身份检查的竞态窗口。
    try:
        result["frida_import_attempted"] = True
        frida_module = _load_frida()
        result["frida_module_loaded"] = True
        device = frida_module.get_local_device()
    except Exception as error:
        result["status"] = "attach_failed"
        result["attach_error"] = f"准备 Frida 本机 device 失败：{error}"
        return result

    try:
        second_snapshot = _capture_snapshot(config.expected_pid, expected_executable)
        result["pre_attach_identity"] = second_snapshot
        _validate_snapshot(second_snapshot, config, expected_executable, expected_digest)
        if second_snapshot != first_snapshot:
            raise ProbeError("前后身份快照不同，拒绝 attach，可能发生 PID 替换或文件变化")
        result["identity_unchanged_across_checks"] = True
    except Exception as error:
        result["status"] = "rejected"
        result["rejection_reason"] = str(error)
        return result

    # 唯一 live 动作为单次 local-device attach；finally 中立即 detach，不创建脚本、不重试或回退。
    session = None
    result["attach_attempted"] = True
    result["frida_agent_may_be_loaded"] = True
    try:
        session = device.attach(config.expected_pid)
        if session is None:
            raise RuntimeError("Frida attach 未返回 session")
        result["attached"] = True
    except Exception as error:
        result["attach_error"] = str(error)
    finally:
        if session is not None:
            try:
                session.detach()
                result["detached"] = True
            except Exception as error:
                result["detach_error"] = str(error)

    if result["detach_error"]:
        result["status"] = "detach_failed"
    elif result["attached"] and result["detached"]:
        result["status"] = "attached_detached"
    else:
        result["status"] = "attach_failed"
    return result


def _cli() -> argparse.ArgumentParser:
    """声明必须手工提供的身份期望值；attach-once 默认关闭。"""
    parser = argparse.ArgumentParser(
        description="只读核验指定 WeChatAppEx PID；默认不附加进程。"
    )
    parser.add_argument("--expected-pid", required=True, type=int, help="人工核验的 WeChatAppEx PID")
    parser.add_argument(
        "--expected-runtime-executable", required=True, type=Path,
        help="完整运行时路径，限 /Applications/微信.app 内 WeChatAppEx.app/Contents/MacOS/WeChatAppEx",
    )
    parser.add_argument(
        "--expected-version", required=True,
        help="必须匹配运行时 app Info.plist 的 CFBundleVersion",
    )
    parser.add_argument(
        "--expected-binary-sha256", required=True,
        help="运行时 WeChatAppEx 可执行文件的 64 位 SHA-256",
    )
    parser.add_argument(
        "--attach-once", action="store_true",
        help="明确请求单次 Frida attach 后立即 detach；attach 会向目标加载 Frida agent",
    )
    return parser


# 中文 CLI 入口：输出 JSON 身份预检；仅 --attach-once 会尝试一次本机 Frida attach/detach。
def main() -> int:
    args = _cli().parse_args()
    config = ProbeConfig(
        args.expected_pid,
        args.expected_runtime_executable,
        args.expected_version,
        args.expected_binary_sha256,
    )
    result = run_probe(config, attach_once=args.attach_once)
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0 if result["status"] in ("preflight_ok", "attached_detached") else 1


if __name__ == "__main__":
    raise SystemExit(main())
