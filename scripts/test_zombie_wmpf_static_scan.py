import struct
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from scripts.zombie_wmpf_static_scan import (
    CPU_TYPE_ARM64,
    FAT_MAGIC,
    LC_FUNCTION_STARTS,
    LC_SEGMENT_64,
    MH_MAGIC_64,
    find_adrp_add_xrefs,
    find_marker_strings,
    main,
    parse_image,
    select_arm64_slice,
    validate_report_path,
)


TEXT_VM = 0x100000000
SLICE_SIZE = 0x6000
MARKER_BLOB = (
    b"prefixOnLoadStart\0"
    b"SendToClientFilter\0"
    b"devtools_message_filter_applet_webview.cc\0"
)


def _uleb(value):
    encoded = bytearray()
    while True:
        byte = value & 0x7F
        value >>= 7
        encoded.append(byte | (0x80 if value else 0))
        if not value:
            return bytes(encoded)


def _adrp_x0(pc, target_page):
    page_delta = (target_page - (pc & ~0xFFF)) >> 12
    immediate = page_delta & 0x1FFFFF
    return 0x90000000 | ((immediate & 3) << 29) | ((immediate >> 2) << 5)


def _add_x0_x0(imm12):
    return 0x91000000 | (imm12 << 10)


def _cstring_section(name, vmaddr, size, fileoff, flags=0):
    return struct.pack(
        "<16s16sQQIIIIIIII",
        name.encode().ljust(16, b"\0"), b"__TEXT".ljust(16, b"\0"),
        vmaddr, size, fileoff, 0, 0, 0, flags, 0, 0, 0,
    )


def _make_thin(adrp_word=None, add_word=None):
    text_fileoff = 0x4F00
    text_vmaddr = TEXT_VM + text_fileoff
    string_fileoff = 0x1000
    strings_vmaddr = TEXT_VM + string_fileoff
    function_data = _uleb(0x4FF0) + _uleb(0x20) + b"\0"
    function_fileoff = 0x3000
    segment_size = 72 + 2 * 80
    function_command_size = 16
    sizeofcmds = segment_size + function_command_size
    image = bytearray(SLICE_SIZE)
    struct.pack_into(
        "<IiiIIIII", image, 0, MH_MAGIC_64, CPU_TYPE_ARM64, 0, 2, 2,
        sizeofcmds, 0, 0,
    )
    struct.pack_into(
        "<II16sQQQQiiII", image, 32,
        LC_SEGMENT_64, segment_size, b"__TEXT".ljust(16, b"\0"),
        TEXT_VM, SLICE_SIZE, 0, SLICE_SIZE, 7, 5, 2, 0,
    )
    section_base = 32 + 72
    image[section_base:section_base + 80] = _cstring_section(
        "__text", text_vmaddr, 0x200, text_fileoff, 0x80000400
    )
    image[section_base + 80:section_base + 160] = _cstring_section(
        "__cstring", strings_vmaddr, len(MARKER_BLOB), string_fileoff, 2
    )
    function_command = 32 + segment_size
    struct.pack_into(
        "<IIII", image, function_command, LC_FUNCTION_STARTS,
        function_command_size, function_fileoff, len(function_data),
    )
    image[string_fileoff:string_fileoff + len(MARKER_BLOB)] = MARKER_BLOB
    image[function_fileoff:function_fileoff + len(function_data)] = function_data
    reference_fileoff = 0x5000
    reference_vmaddr = TEXT_VM + reference_fileoff
    if adrp_word is None:
        adrp_word = _adrp_x0(reference_vmaddr, strings_vmaddr)
    if add_word is None:
        add_word = _add_x0_x0(6)
    struct.pack_into("<II", image, reference_fileoff, adrp_word, add_word)
    return bytes(image)


def _fat_with_x86_and_arm64(arm64_slice):
    x86_slice = b"x86-fixture"
    x86_offset, arm64_offset = 0x1000, 0x2000
    result = bytearray(arm64_offset + len(arm64_slice))
    struct.pack_into(">II", result, 0, FAT_MAGIC, 2)
    struct.pack_into(">iiIII", result, 8, 0x01000007, 3, x86_offset, len(x86_slice), 12)
    struct.pack_into(">iiIII", result, 28, CPU_TYPE_ARM64, 0, arm64_offset, len(arm64_slice), 12)
    result[x86_offset:x86_offset + len(x86_slice)] = x86_slice
    result[arm64_offset:] = arm64_slice
    return bytes(result), arm64_offset


class WmpfStaticScanTests(unittest.TestCase):
    def test_fat_file_selects_only_the_arm64_slice(self):
        thin = _make_thin()
        fat, arm64_offset = _fat_with_x86_and_arm64(thin)
        selected = select_arm64_slice(fat)
        self.assertTrue(selected.is_fat)
        self.assertEqual(selected.offset, arm64_offset)
        self.assertEqual(selected.size, len(thin))
        self.assertEqual(selected.cputype, CPU_TYPE_ARM64)

    def test_signed_adrp_add_maps_marker_and_function_candidate(self):
        thin = _make_thin()
        selected = select_arm64_slice(thin)
        info = parse_image(thin, selected)
        strings = find_marker_strings(thin, info)
        xrefs = find_adrp_add_xrefs(thin, info, strings)
        hit = xrefs[b"OnLoadStart"][0]
        self.assertEqual(hit["target_vmaddr"], TEXT_VM + 0x1006)
        self.assertEqual(hit["target_offset_in_string"], 6)
        self.assertEqual(hit["adrp_vmaddr"], TEXT_VM + 0x5000)
        self.assertEqual(
            hit["function_start_candidate"],
            {"vmaddr": TEXT_VM + 0x4FF0, "relative_to_text": 0x4FF0},
        )
        self.assertTrue(hit["function_starts_available"])

    def test_nonmatching_add_register_is_not_reported_as_xref(self):
        thin = _make_thin(add_word=_add_x0_x0(6) | (1 << 5))
        selected = select_arm64_slice(thin)
        info = parse_image(thin, selected)
        strings = find_marker_strings(thin, info)
        xrefs = find_adrp_add_xrefs(thin, info, strings)
        self.assertEqual(xrefs[b"OnLoadStart"], [])

    def test_report_path_rejects_same_file_aliases(self):
        with tempfile.TemporaryDirectory() as temporary_directory:
            directory = Path(temporary_directory)
            binary = directory / "fixture.bin"
            binary.write_bytes(b"fixture only; no real binary is touched")
            symlink = directory / "fixture-symlink.bin"
            symlink.symlink_to(binary)
            hardlink = directory / "fixture-hardlink.bin"
            hardlink.hardlink_to(binary)

            # 三种输出别名均必须在创建报告前被拒绝。
            for output in (binary, symlink, hardlink):
                with self.subTest(output=output.name):
                    with self.assertRaisesRegex(ValueError, "报告输出路径"):
                        validate_report_path(binary, output)

    def test_cli_refuses_to_overwrite_input_binary(self):
        with tempfile.TemporaryDirectory() as temporary_directory:
            binary = Path(temporary_directory) / "valid-fixture.macho"
            original = _make_thin()
            binary.write_bytes(original)
            with patch("sys.argv", ["scanner", str(binary), "--output", str(binary)]):
                with self.assertRaisesRegex(SystemExit, "报告输出路径"):
                    main()
            self.assertEqual(binary.read_bytes(), original)


if __name__ == "__main__":
    unittest.main()
