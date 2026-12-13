#!/usr/bin/env python3
"""只读扫描指定 Mach-O ARM64 slice 中的 WMPF 标记及有限 ADRP+ADD 引用。"""

from __future__ import annotations

import argparse
import bisect
import hashlib
import json
import mmap
import plistlib
import struct
from dataclasses import dataclass
from pathlib import Path
from typing import Any


MH_MAGIC_64 = 0xFEEDFACF
FAT_MAGIC = 0xCAFEBABE
FAT_MAGIC_64 = 0xCAFEBABF
CPU_TYPE_ARM64 = 0x0100000C
LC_SEGMENT_64 = 0x19
LC_FUNCTION_STARTS = 0x26
SECTION_TYPE_MASK = 0xFF
S_CSTRING_LITERALS = 0x2
MARKERS = (
    b"OnLoadStart",
    b"SendToClientFilter",
    b"devtools_message_filter_applet_webview.cc",
)
MAX_ULEB_BYTES = 10


@dataclass(frozen=True)
class Slice:
    offset: int
    size: int
    cputype: int
    cpusubtype: int
    is_fat: bool


@dataclass(frozen=True)
class Section:
    segment: str
    name: str
    vmaddr: int
    size: int
    fileoff: int
    flags: int


@dataclass(frozen=True)
class Segment:
    name: str
    vmaddr: int
    vmsize: int
    fileoff: int
    filesize: int


@dataclass(frozen=True)
class ImageInfo:
    slice: Slice
    segments: tuple[Segment, ...]
    sections: tuple[Section, ...]
    text_vmaddr: int
    function_starts: tuple[int, ...]
    function_starts_present: bool


class ScanError(ValueError):
    """输入不是可安全解释的 64 位 ARM64 Mach-O。"""


def _unpack(fmt: str, data: Any, offset: int, limit: int) -> tuple[Any, ...]:
    size = struct.calcsize(fmt)
    if offset < 0 or offset + size > limit:
        raise ScanError("Mach-O 数据越界")
    return struct.unpack_from(fmt, data, offset)


def select_arm64_slice(data: Any) -> Slice:
    """从 fat 文件选择唯一 arm64 slice；thin 文件只接受 arm64 Mach-O。"""
    if len(data) < 4:
        raise ScanError("文件过短")
    magic_be = struct.unpack_from(">I", data, 0)[0]
    magic_le = struct.unpack_from("<I", data, 0)[0]
    if magic_be in (FAT_MAGIC, FAT_MAGIC_64):
        endian = ">"
        fat64 = magic_be == FAT_MAGIC_64
    elif magic_le in (FAT_MAGIC, FAT_MAGIC_64):
        endian = "<"
        fat64 = magic_le == FAT_MAGIC_64
    else:
        _, cputype, cpusubtype, *_ = _unpack("<IiiIIIII", data, 0, len(data))
        if cputype != CPU_TYPE_ARM64:
            raise ScanError(f"thin Mach-O 不是 ARM64 (cputype={cputype})")
        return Slice(0, len(data), cputype, cpusubtype, False)

    _, count = _unpack(f"{endian}II", data, 0, len(data))
    if count == 0 or count > 64:
        raise ScanError("fat slice 数量无效")
    entries: list[Slice] = []
    cursor = 8
    for _ in range(count):
        if fat64:
            cputype, cpusubtype, offset, size, _align, _reserved = _unpack(
                f"{endian}iiQQII", data, cursor, len(data)
            )
            cursor += 32
        else:
            cputype, cpusubtype, offset, size, _align = _unpack(
                f"{endian}iiIII", data, cursor, len(data)
            )
            cursor += 20
        if offset > len(data) or size > len(data) - offset:
            raise ScanError("fat slice 越过文件范围")
        if cputype == CPU_TYPE_ARM64:
            entries.append(Slice(offset, size, cputype, cpusubtype, True))
    if not entries:
        raise ScanError("fat 文件中没有 ARM64 slice")
    if len(entries) == 1:
        return entries[0]
    arm64_all = [entry for entry in entries if (entry.cpusubtype & 0x00FFFFFF) == 0]
    if len(arm64_all) == 1:
        return arm64_all[0]
    raise ScanError("存在多个 ARM64 slice，无法唯一选择")


def _decode_uleb(data: Any, offset: int, limit: int) -> tuple[int, int]:
    value = 0
    shift = 0
    for _ in range(MAX_ULEB_BYTES):
        if offset >= limit:
            raise ScanError("LC_FUNCTION_STARTS ULEB 越界")
        byte = data[offset]
        offset += 1
        value |= (byte & 0x7F) << shift
        if byte < 0x80:
            return value, offset
        shift += 7
    raise ScanError("LC_FUNCTION_STARTS ULEB 过长")


def parse_image(data: Any, selected: Slice) -> ImageInfo:
    """解析 ARM64 Mach-O load commands、text section 和 LC_FUNCTION_STARTS。"""
    base, end = selected.offset, selected.offset + selected.size
    magic, cputype, _subtype, _filetype, ncmds, sizeofcmds, *_ = _unpack(
        "<IiiIIIII", data, base, end
    )
    if magic != MH_MAGIC_64 or cputype != CPU_TYPE_ARM64:
        raise ScanError("slice 不是 little-endian 64 位 ARM64 Mach-O")
    command_end = base + 32 + sizeofcmds
    if command_end > end or ncmds > 100000:
        raise ScanError("Mach-O load command 范围无效")

    segments: list[Segment] = []
    sections: list[Section] = []
    function_blob: tuple[int, int] | None = None
    cursor = base + 32
    for _ in range(ncmds):
        cmd, cmdsize = _unpack("<II", data, cursor, command_end)
        if cmdsize < 8 or cursor + cmdsize > command_end:
            raise ScanError("Mach-O load command 长度无效")
        if cmd == LC_SEGMENT_64:
            if cmdsize < 72:
                raise ScanError("LC_SEGMENT_64 长度不足")
            (_cmd, _size, raw_name, vmaddr, vmsize, fileoff, filesize,
             _maxprot, _initprot, nsects, _flags) = _unpack(
                "<II16sQQQQiiII", data, cursor, cursor + cmdsize
            )
            name = raw_name.split(b"\0", 1)[0].decode("ascii", "replace")
            if fileoff > selected.size or filesize > selected.size - fileoff:
                raise ScanError("segment 文件范围越过 ARM64 slice")
            segments.append(Segment(name, vmaddr, vmsize, fileoff, filesize))
            section_cursor = cursor + 72
            if 72 + nsects * 80 > cmdsize:
                raise ScanError("LC_SEGMENT_64 section 列表越界")
            for _section_index in range(nsects):
                (raw_section, raw_segment, address, size, offset, _align,
                 _reloff, _nreloc, flags, _reserved1, _reserved2, _reserved3) = _unpack(
                    "<16s16sQQIIIIIIII", data, section_cursor, cursor + cmdsize
                )
                section_name = raw_section.split(b"\0", 1)[0].decode("ascii", "replace")
                section_segment = raw_segment.split(b"\0", 1)[0].decode("ascii", "replace")
                sections.append(Section(section_segment, section_name, address, size, offset, flags))
                section_cursor += 80
        elif cmd == LC_FUNCTION_STARTS:
            if cmdsize < 16:
                raise ScanError("LC_FUNCTION_STARTS 长度不足")
            _cmd, _size, dataoff, datasize = _unpack("<IIII", data, cursor, cursor + cmdsize)
            if dataoff > selected.size or datasize > selected.size - dataoff:
                raise ScanError("LC_FUNCTION_STARTS 越过 ARM64 slice")
            function_blob = (dataoff, datasize)
        cursor += cmdsize

    text_segment = next((segment for segment in segments if segment.name == "__TEXT"), None)
    if text_segment is None:
        raise ScanError("ARM64 slice 缺少 __TEXT segment")
    starts: list[int] = []
    if function_blob is not None:
        fileoff, size = function_blob
        position, limit, cumulative = base + fileoff, base + fileoff + size, 0
        while position < limit:
            delta, position = _decode_uleb(data, position, limit)
            if delta == 0:
                break
            cumulative += delta
            starts.append(text_segment.vmaddr + cumulative)
    return ImageInfo(
        selected, tuple(segments), tuple(sections), text_segment.vmaddr,
        tuple(starts), function_blob is not None,
    )


def _cstring_for_marker(data: Any, base: int, section: Section, marker: bytes,
                        relative_offset: int) -> dict[str, int | bool]:
    section_start = base + section.fileoff
    section_end = section_start + section.size
    marker_start = section_start + relative_offset
    previous_nul = data.rfind(b"\0", section_start, marker_start)
    string_start = section_start if previous_nul < 0 else previous_nul + 1
    next_nul = data.find(b"\0", marker_start, section_end)
    terminated = next_nul >= 0
    string_end = next_nul if terminated else marker_start + len(marker)
    return {
        "file_offset": string_start - base,
        "vmaddr": section.vmaddr + (string_start - section_start),
        "end_vmaddr": section.vmaddr + (string_end - section_start),
        "marker_file_offset": marker_start - base,
        "marker_vmaddr": section.vmaddr + (marker_start - section_start),
        "marker_offset_in_string": marker_start - string_start,
        "nul_terminated": terminated,
    }


def find_marker_strings(data: Any, info: ImageInfo, markers: tuple[bytes, ...] = MARKERS
                        ) -> dict[bytes, list[dict[str, int | bool]]]:
    """只在 ARM64 slice 的非指令、文件映射 section 中定位标记字节串。"""
    result: dict[bytes, list[dict[str, int | bool]]] = {marker: [] for marker in markers}
    base = info.slice.offset
    for section in info.sections:
        if section.name == "__text" or section.size == 0:
            continue
        if section.fileoff > info.slice.size or section.size > info.slice.size - section.fileoff:
            continue
        for marker in markers:
            cursor = 0
            while True:
                found = data.find(marker, base + section.fileoff + cursor,
                                  base + section.fileoff + section.size)
                if found < 0:
                    break
                match = _cstring_for_marker(data, base, section, marker,
                                            found - (base + section.fileoff))
                match["section"] = section.name  # type: ignore[assignment]
                match["segment"] = section.segment  # type: ignore[assignment]
                if not any(item["marker_file_offset"] == match["marker_file_offset"]
                           for item in result[marker]):
                    result[marker].append(match)
                cursor = found - (base + section.fileoff) + 1
    return result


def _decode_adrp(word: int, pc: int) -> tuple[int, int] | None:
    if word & 0x9F000000 != 0x90000000:
        return None
    immediate = (((word >> 5) & 0x7FFFF) << 2) | ((word >> 29) & 0x3)
    if immediate & (1 << 20):
        immediate -= 1 << 21
    destination = word & 0x1F
    page = ((pc & ~0xFFF) + (immediate << 12)) & 0xFFFFFFFFFFFFFFFF
    return destination, page


def _decode_add_immediate(word: int) -> tuple[int, int, int] | None:
    # 仅接受 ADD Xd, Xn, #imm12（可选左移 12），排除 SUB/ADDS 和 32 位 W 寄存器。
    if word & 0x7F000000 != 0x11000000 or not (word & 0x80000000):
        return None
    destination = word & 0x1F
    source = (word >> 5) & 0x1F
    immediate = (word >> 10) & 0xFFF
    if (word >> 22) & 1:
        immediate <<= 12
    return destination, source, immediate


def _function_candidate(info: ImageInfo, address: int) -> dict[str, int] | None:
    index = bisect.bisect_right(info.function_starts, address) - 1
    if index < 0:
        return None
    candidate = info.function_starts[index]
    return {
        "vmaddr": candidate,
        "relative_to_text": candidate - info.text_vmaddr,
    }


def find_adrp_add_xrefs(data: Any, info: ImageInfo,
                        marker_strings: dict[bytes, list[dict[str, int | bool]]]
                        ) -> dict[bytes, list[dict[str, Any]]]:
    """只识别 __text 中紧邻的 ADRP Xn; ADD Xd,Xn,#imm12 字符串地址对。"""
    ranges: dict[bytes, list[tuple[int, int, int]]] = {}
    for marker, strings in marker_strings.items():
        ranges[marker] = [
            (int(item["vmaddr"]), int(item["end_vmaddr"]), int(item["marker_vmaddr"]))
            for item in strings
        ]
    result: dict[bytes, list[dict[str, Any]]] = {marker: [] for marker in marker_strings}
    base = info.slice.offset
    for section in info.sections:
        if section.name != "__text" or section.size < 8 or section.fileoff + section.size > info.slice.size:
            continue
        usable_size = section.size - (section.size % 4)
        section_file = base + section.fileoff
        word_count = usable_size // 4
        for index in range(word_count - 1):
            adrp_word = struct.unpack_from("<I", data, section_file + index * 4)[0]
            pc = section.vmaddr + index * 4
            decoded_page = _decode_adrp(adrp_word, pc)
            if decoded_page is None:
                continue
            adrp_register, page = decoded_page
            add_word = struct.unpack_from("<I", data, section_file + (index + 1) * 4)[0]
            decoded_add = _decode_add_immediate(add_word)
            if decoded_add is None:
                continue
            _destination, source, immediate = decoded_add
            if source != adrp_register:
                continue
            target = page + immediate
            for marker, string_ranges in ranges.items():
                for string_start, string_end, marker_address in string_ranges:
                    if string_start <= target < string_end:
                        ref_vmaddr = pc
                        result[marker].append({
                            "adrp_vmaddr": ref_vmaddr,
                            "add_vmaddr": ref_vmaddr + 4,
                            "adrp_file_offset": section.fileoff + index * 4,
                            "adrp_word": f"0x{adrp_word:08x}",
                            "add_word": f"0x{add_word:08x}",
                            "adrp_register": adrp_register,
                            "add_source_register": source,
                            "add_immediate": immediate,
                            "target_vmaddr": target,
                            "target_offset_in_string": target - string_start,
                            "marker_offset_from_target": marker_address - target,
                            "function_start_candidate": _function_candidate(info, ref_vmaddr),
                            "function_starts_available": info.function_starts_present,
                        })
    for xrefs in result.values():
        xrefs.sort(key=lambda item: (item["adrp_vmaddr"], item["target_vmaddr"]))
    return result


def _hash_range(data: Any, offset: int, size: int) -> str:
    digest = hashlib.sha256()
    end = offset + size
    for cursor in range(offset, end, 4 * 1024 * 1024):
        digest.update(data[cursor:min(cursor + 4 * 1024 * 1024, end)])
    return digest.hexdigest()


def _bundle_versions(binary_path: Path) -> dict[str, Any]:
    """读取所在 app/framework 自身 Info.plist 版本；缺失时明确留空。"""
    versions: dict[str, Any] = {"framework": None, "containing_app": None}
    for parent in binary_path.parents:
        if parent.name.endswith(".framework") and versions["framework"] is None:
            candidates = (
                parent / "Resources" / "Info.plist",
                parent / "Versions" / "Current" / "Resources" / "Info.plist",
                parent / "Versions" / "C" / "Resources" / "Info.plist",
            )
            plist_path = next((candidate for candidate in candidates if candidate.is_file()), None)
            if plist_path:
                versions["framework"] = _read_version(plist_path)
        if parent.name.endswith(".app") and versions["containing_app"] is None:
            plist_path = parent / "Contents" / "Info.plist"
            if plist_path.is_file():
                versions["containing_app"] = _read_version(plist_path)
    return versions


def _read_version(plist_path: Path) -> dict[str, Any]:
    with plist_path.open("rb") as stream:
        info = plistlib.load(stream)
    return {
        "bundle_id": info.get("CFBundleIdentifier"),
        "short_version": info.get("CFBundleShortVersionString"),
        "bundle_version": info.get("CFBundleVersion"),
    }


def validate_report_path(binary_path: Path, output_path: Path) -> None:
    """拒绝覆盖输入文件，包括经符号链接或硬链接指向的同一文件。"""
    resolved_binary = binary_path.resolve()
    resolved_output = output_path.resolve()
    if resolved_binary == resolved_output:
        raise ScanError("报告输出路径与输入二进制相同")
    if binary_path.exists() and output_path.exists():
        try:
            if binary_path.samefile(output_path):
                raise ScanError("报告输出路径与输入二进制是同一文件")
        except OSError:
            # 无法比较文件身份时，路径比较仍已完成；后续读取/写入会报告实际 I/O 错误。
            pass


def scan_path(binary_path: Path) -> dict[str, Any]:
    """只读映射 Mach-O 文件并生成候选地址报告，不接触运行中进程。"""
    binary_path = binary_path.resolve()
    file_size = binary_path.stat().st_size
    if file_size < 32:
        raise ScanError("二进制文件过短")
    with binary_path.open("rb") as stream:
        with mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ) as data:
            selected = select_arm64_slice(data)
            info = parse_image(data, selected)
            strings = find_marker_strings(data, info)
            xrefs = find_adrp_add_xrefs(data, info, strings)
            markers: list[dict[str, Any]] = []
            for marker in MARKERS:
                marker_report: dict[str, Any] = {
                    "marker": marker.decode("ascii"),
                    "strings": strings[marker],
                    "adrp_add_xrefs": xrefs[marker],
                    "xref_status": "candidate_found" if xrefs[marker] else "not_confirmed_by_adjacent_adrp_add",
                }
                markers.append(marker_report)
            return {
                "schema": "zombie-wmpf-static-scan-v1",
                "read_only": True,
                "live_process_access": False,
                "injection_or_ipc": False,
                "binary_path": str(binary_path),
                "binary_size": file_size,
                "binary_sha256": _hash_range(data, 0, file_size),
                "arm64_slice_sha256": _hash_range(data, selected.offset, selected.size),
                "bundle_versions": _bundle_versions(binary_path),
                "slice": {
                    "architecture": "arm64",
                    "fat_binary": selected.is_fat,
                    "file_offset": selected.offset,
                    "file_size": selected.size,
                    "cputype": selected.cputype,
                    "cpusubtype": selected.cpusubtype,
                    "__TEXT_vmaddr": info.text_vmaddr,
                    "LC_FUNCTION_STARTS_present": info.function_starts_present,
                    "LC_FUNCTION_STARTS_count": len(info.function_starts),
                },
                "xref_pattern": "adjacent ADRP Xn; ADD Xd,Xn,#imm12 only",
                "markers": markers,
                "interpretation_limit": (
                    "Addresses are static candidates only; no Frida configuration, runtime mapping, "
                    "injection compatibility, or structure-layout claim."
                ),
            }


def _cli() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="只读扫描指定 Mach-O ARM64 slice 的 WMPF 标记和有限 ADRP+ADD 引用候选。"
    )
    parser.add_argument("binary", type=Path, help="Mach-O 或 universal Mach-O 文件路径")
    parser.add_argument("--output", type=Path, help="报告 JSON 输出路径；不写入输入二进制")
    return parser


# 中文 CLI：只解析本地文件的 ARM64 slice，并将静态候选写成 JSON；不启动、附加或联系微信进程。
def main() -> int:
    args = _cli().parse_args()
    try:
        if args.output:
            validate_report_path(args.binary, args.output)
        report = scan_path(args.binary)
    except (OSError, ScanError, plistlib.InvalidFileException) as error:
        raise SystemExit(f"扫描失败：{error}") from error
    rendered = json.dumps(report, ensure_ascii=False, indent=2) + "\n"
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(rendered, encoding="utf-8")
    else:
        print(rendered, end="")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
