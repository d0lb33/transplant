"""Tests of WUS compression and PE restoration using synthetic data."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import struct
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "pe2mac"))
import wus  # noqa: E402


class Filter(unittest.TestCase):
    def filtered(self, code, at=0x1010, length=0x40):
        mem = bytearray(0x2000)
        mem[at:at + len(code)] = code
        wus.bcj_filter(mem, 0x1000, length)
        return bytes(mem[at:at + len(code)])

    def test_a_jump_operand_is_decoded(self):
        # the stored form has 0x3d as its low byte: E9 3D lo hi top
        # bswap(0xacb51700) - 0x1011 + 0x1000 = 0x0017b59b
        self.assertEqual(self.filtered(bytes.fromhex("e93d17b5ac")), bytes.fromhex("e99bb51700"))

    def test_a_call_operand_is_decoded(self):
        self.assertEqual(self.filtered(bytes.fromhex("e83d17b5ac")), bytes.fromhex("e89bb51700"))

    def test_a_conditional_jump_operand_is_decoded(self):
        # 0F 8x (jcc rel32): the 0x0f before the 0x8x marks it too
        # bswap(0xacb51700) - 0x102a + 0x1000 = 0x0017b582
        self.assertEqual(self.filtered(bytes.fromhex("0f853d17b5ac"), at=0x1028), bytes.fromhex("0f8582b51700"))

    def test_other_bytes_are_left_alone(self):
        code = bytes.fromhex("e811223344c3909090")
        self.assertEqual(self.filtered(code), code)


class Restoration(unittest.TestCase):
    def test_filter_uses_stub_marker_and_length(self):
        for marker in (0x3d, 0x67):
            img = bytearray(0x300)
            img[0x136:0x146] = bytes.fromhex("4889f7564889f748c7c610000000b2") + bytes([marker])
            branch = bytes([0xe8, marker, 0, 0, 9])
            img[0x200:0x205] = img[0x210:0x215] = branch
            wus.filter_code(img, 0, 0x200, 0x220)
            self.assertEqual(img[0x200:0x205], bytes.fromhex("e808000000"))
            self.assertEqual(img[0x210:0x215], branch)
            with self.assertRaisesRegex(ValueError, "filter length"):
                wus.filter_code(img, 0, 0x200, 0x208)

    def test_imports_by_name_and_ordinal(self):
        img = bytearray(0x800)
        struct.pack_into("<II", img, 120, 0x200, 40)
        struct.pack_into("<II", img, 208, 0x300, 24)
        struct.pack_into("<I", img, 0x20c, 0x400)
        struct.pack_into("<QQ", img, 0x300, 0x500, (1 << 63) | 8)
        wus.restore_imports(img, 0, [(b"sample.dll", 0x300, [b"Open", 8])])
        self.assertEqual(wus.u32(img, 0x210), 0x300)
        self.assertEqual(img[0x400:0x40b], b"sample.dll\0")
        self.assertEqual(img[0x500:0x507], b"\0\0Open\0")
        with self.assertRaisesRegex(ValueError, "ordinal mismatch"):
            wus.restore_imports(img, 0, [(b"sample.dll", 0x300, [b"Open", 9])])

    def test_restore_pointer_and_dir64_page_padding(self):
        img = bytearray(0x4000)
        base = 0x180000000
        struct.pack_into("<Q", img, 24, base)
        struct.pack_into("<II", img, 152, 0x3000, 24)
        for site in (0x1020, 0x1030, 0x2040):
            struct.pack_into(">Q", img, site, 0x234)
        wus.restore_relocs(img, 0, 0x1000, [0x1020, 0x1030, 0x2040])
        self.assertEqual(struct.unpack_from("<Q", img, 0x1020)[0], base + 0x1234)
        self.assertEqual(struct.unpack_from("<IIHHIIHH", img, 0x3000),
                         (0x1000, 12, 0xa020, 0xa030, 0x2000, 12, 0xa040, 0))

    def test_compact_tables_and_header_boundary(self):
        img = bytearray(0x4000)
        img[0x18f:0x196] = bytes.fromhex("488dbe00100000")
        img[0x19f:0x1a7] = bytes.fromhex("488d8c3000200000")
        img[0x3010:0x3016] = b"a.dll\0"
        data = (struct.pack("<II", 16, 64) + b"\x01Read\0\x80\x09\0\0" + bytes(4) +
                bytes.fromhex("14 f0 0001 f0 0000 20000000 00") + b"PE\0\0")
        img[0x2000:0x2000 + len(data)] = data
        imports, sites, header = wus.tables(img, 0, 0x1000, 0x2100)
        self.assertEqual(imports, [(b"a.dll", 0x1040, [b"Read", 9])])
        self.assertEqual(sites, [0x1010, 0x1110, 0x1130])
        self.assertEqual(img[header:header + 4], b"PE\0\0")

    def test_export_rvas_move_but_code_does_not(self):
        img, packed = bytearray(0x800), bytearray(0x800)
        struct.pack_into("<II", img, 112, 0x200, 0x100)
        struct.pack_into("<II", packed, 112, 0x500, 0x100)
        struct.pack_into("<7I", packed, 0x50c, 0x590, 1, 2, 1, 0x540, 0x550, 0x560)
        struct.pack_into("<II", packed, 0x540, 0x120, 0x575)
        struct.pack_into("<I", packed, 0x550, 0x580)
        wus.restore_exports(img, 0, packed)
        self.assertEqual(struct.unpack_from("<II", img, 0x240), (0x120, 0x275))
        self.assertEqual(wus.u32(img, 0x250), 0x280)
        self.assertEqual(wus.u32(img, 0x20c), 0x290)

    def test_resource_payload_returns_to_original_rva(self):
        img, packed = bytearray(0x800), bytearray(0x800)
        struct.pack_into("<II", img, 128, 0x200, 0x80)
        struct.pack_into("<II", packed, 128, 0x500, 0x84)
        struct.pack_into("<HII", packed, 0x50e, 1, 16, 0x18)
        struct.pack_into("<II", packed, 0x518, 0x544, 4)
        struct.pack_into("<I4s", packed, 0x540, 0x240, b"test")
        wus.restore_resources(img, 0, packed)
        self.assertEqual(wus.u32(img, 0x218), 0x240)
        self.assertEqual(img[0x240:0x244], b"test")

    def test_reject_truncated_image(self):
        with self.assertRaises(ValueError):
            wus.map_image(b"MZ" + bytes(70))

    def test_empty_directories_in_an_executable(self):
        image = bytearray(0x200)
        wus.restore_imports(image, 0, [])
        wus.restore_exports(image, 0, bytes(image))
        self.assertFalse(any(image))
        with self.assertRaisesRegex(ValueError, "import descriptor"):
            wus.restore_imports(image, 0, [(b"missing.dll", 0, [])])
