"""A function's unwind range can stop just before its final `repz ret` (pe2mac/lift_a64.py Disc64).

MSVC emits the two-byte return after the epilogue outside .pdata. The lifter must still decode it: it is reached by
falling through from the last instruction inside the range.
"""
import sandbox  # noqa: F401  first: no test uses a person's folders
import struct
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
try:
    import capstone  # noqa: F401
    from pe2mac import lift_a64
except ImportError:
    lift_a64 = None

BASE = 0x140000000


def tiny_pe(path):
    """One function: mov eax, 7; then repz ret outside its .pdata range."""
    dos = bytearray(0x80)
    dos[:2] = b"MZ"
    struct.pack_into("<I", dos, 0x3c, 0x80)
    pe = bytearray(0x180)
    pe[:4] = b"PE\0\0"
    struct.pack_into("<HHIIIHH", pe, 4, 0x8664, 2, 0, 0, 0, 0xf0, 0x0022)
    o = 24
    struct.pack_into("<H", pe, o, 0x20b)
    struct.pack_into("<I", pe, o + 16, 0x1000)     # entry
    struct.pack_into("<I", pe, o + 20, 0x1000)     # BaseOfCode
    struct.pack_into("<Q", pe, o + 24, BASE)
    struct.pack_into("<I", pe, o + 32, 0x1000)     # SectionAlignment
    struct.pack_into("<I", pe, o + 36, 0x200)      # FileAlignment
    struct.pack_into("<HH", pe, o + 48, 6, 0)
    struct.pack_into("<I", pe, o + 56, 0x3000)     # SizeOfImage
    struct.pack_into("<I", pe, o + 60, 0x200)      # SizeOfHeaders
    struct.pack_into("<H", pe, o + 68, 3)
    struct.pack_into("<I", pe, o + 108, 16)
    struct.pack_into("<II", pe, o + 112 + 8 * 3, 0x2000, 12)   # .pdata
    sh = o + 0xf0
    for i, (name, vsz, va, rsz, off, ch) in enumerate([
        (b".text\0\0\0", 0x100, 0x1000, 0x200, 0x200, 0x60000020),
        (b".pdata\0\0", 0x100, 0x2000, 0x200, 0x400, 0x40000040),
    ]):
        p = sh + 40 * i
        pe[p:p + 8] = name
        struct.pack_into("<IIIIIIHHI", pe, p + 8, vsz, va, rsz, off, 0, 0, 0, 0, ch)
    text = bytearray(0x200)
    text[:7] = bytes.fromhex("b807000000f3c3")     # mov eax, 7; repz ret at RVA 0x1005
    pdata = bytearray(0x200)
    struct.pack_into("<III", pdata, 0, 0x1000, 0x1005, 0x2010)   # range excludes the ret
    pdata[0x10:0x16] = bytes([0x01, 0x04, 0x01, 0x00, 0x04, 0x42])
    Path(path).write_bytes(dos + pe + text + pdata)


@unittest.skipUnless(lift_a64, "needs capstone")
class TrailingReturn(unittest.TestCase):
    def test_repz_ret_outside_the_unwind_range_is_lifted(self):
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / "trailing.exe"
            tiny_pe(exe)
            pe, rw, lf, files = lift_a64.lift(str(exe), "tr", str(Path(tmp) / "out"))
            ret = 0x1005
            self.assertIn(ret, rw.insns)
            self.assertEqual(rw.insns[ret].mnemonic, "repz ret")
            generated = "\n".join(Path(f).read_text() for f in files if f.endswith(".c") and not f.endswith("_map.c"))
            self.assertIn(f"/* {BASE + ret:08x} repz ret", generated)
            self.assertNotIn(f"c->eip = {BASE + ret:#x}ull;", generated)


if __name__ == "__main__":
    unittest.main()
