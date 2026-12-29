"""An interpreter's handlers that only a list of 16-bit offsets names are places the program can jump to
(pe2mac/lift_a64.py Disc64.handler_offsets). LuaJIT is built like this."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import re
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

BASE, CODE, DATA, PDATA = 0x140000000, 0x1000, 0x2000, 0x3000
HANDLER = bytes.fromhex("83c001" "ff24eb")          # add eax, 1; jmp [rbx + rbp*8]
JOINED = bytes.fromhex("83c002")                    # add eax, 2, and on into the next handler


def interpreter(path, spoil=False):
    """48 handlers, the 20th reached both by a jump and from the one before it. Returns where it is."""
    text, offsets = bytearray(), []
    for k in range(48):
        offsets.append(len(text))
        text += JOINED if k == 19 else HANDLER
    size = len(text)
    text += b"\xcc" * (-len(text) % 16)
    entry = CODE + len(text)
    text += bytes.fromhex("488d05") + struct.pack("<i", DATA - (entry + 7)) + b"\xc3"      # lea rax, [list]; ret
    listed = offsets if not spoil else [o + 1 for o in offsets]                           # not instructions
    data = struct.pack("<48H", *listed) + b"\xff" * 256
    pdata = struct.pack("<6I", CODE, CODE + size, PDATA + 0x40, entry, CODE + len(text), PDATA + 0x40)
    pdata = pdata.ljust(0x40, b"\0") + b"\1\0\0\0"
    head = bytearray(0x400)
    head[:2] = b"MZ"
    struct.pack_into("<I", head, 0x3c, 0x80)
    head[0x80:0x84] = b"PE\0\0"
    struct.pack_into("<HHIIIHH", head, 0x84, 0x8664, 3, 0, 0, 0, 0xf0, 0x22)
    o = 0x98
    struct.pack_into("<H", head, o, 0x20b)
    struct.pack_into("<II", head, o + 16, entry, CODE)
    struct.pack_into("<QII", head, o + 24, BASE, 0x1000, 0x200)
    struct.pack_into("<HH", head, o + 48, 6, 0)
    struct.pack_into("<II", head, o + 56, 0x4000, 0x400)
    struct.pack_into("<H", head, o + 68, 3)
    struct.pack_into("<I", head, o + 108, 16)
    struct.pack_into("<II", head, o + 112 + 24, PDATA, 24)
    body = b""
    for k, (name, va, d, flags) in enumerate(((b".text", CODE, text, 0x60000020), (b".rdata", DATA, data, 0x40000040), (b".pdata", PDATA, pdata, 0x40000040))):
        raw = bytes(d).ljust(0x400, b"\0")
        struct.pack_into("<8sIIIIIIHHI", head, o + 0xf0 + 40 * k, name, 0x400, va, 0x400, 0x400 + len(body), 0, 0, 0, 0, flags)
        body += raw
    Path(path).write_bytes(head + body)
    return CODE + offsets[20]


@unittest.skipUnless(lift_a64, "needs capstone")
class HandlerOffsets(unittest.TestCase):
    def test_unlisted_leaf_group_with_relative_alignment(self):
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / "leaves.exe"
            interpreter(exe)
            image = bytearray(exe.read_bytes())
            # Two unreferenced leaves between unwind rows. All starts are
            # aligned relative to the following function, not the image.
            image[0x400:0x450] = b"\xcc" * 80
            image[0x400] = 0xc3
            image[0x414:0x418] = bytes.fromhex("83 c0 01 c3")
            image[0x424:0x428] = bytes.fromhex("31 c0 eb 0e")
            image[0x434] = 0xc3
            struct.pack_into("<I", image, 0x98 + 16, CODE + 0x34)
            struct.pack_into("<6I", image, 0xc00, CODE, CODE + 1, PDATA + 64,
                             CODE + 0x34, CODE + 0x35, PDATA + 64)
            exe.write_bytes(image)
            disc = lift_a64.Disc64(str(exe))
            disc.discover()
            for off in (0x14, 0x24):
                self.assertIn(CODE + off, disc.insns)
                self.assertIn(CODE + off, disc.entries)
            # One valid leaf beside non-terminating data isn't a group.
            image[0x426:0x428] = b"\x90\x90"
            exe.write_bytes(image)
            disc = lift_a64.Disc64(str(exe))
            disc.discover()
            self.assertNotIn(CODE + 0x14, disc.entries)

    def test_unwind_range_starts_in_breakpoint_padding(self):
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / "padded.exe"
            interpreter(exe, False)
            image = bytearray(exe.read_bytes())
            image[0x400:0x408] = bytes.fromhex("cc cc cc cc 31 c0 c3 cc")
            exe.write_bytes(image)
            _, _, _, files = lift_a64.lift(str(exe), "pad", str(Path(tmp) / "out"))
            text = "\n".join(Path(f).read_text() for f in files if f.endswith("_map.c"))
            self.assertIn(f"pad_B{BASE + CODE + 4:x}", text)

    def blocks(self, spoil):
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / "lua.exe"
            want = interpreter(exe, spoil)
            _, _, _, files = lift_a64.lift(str(exe), "lj", str(Path(tmp) / "out"))
            text = "\n".join(Path(f).read_text() for f in files if f.endswith("_map.c"))
            return want, {int(x, 16) - BASE for x in re.findall(r"lj_B([0-9a-f]+)", text)}

    def test_a_handler_the_one_before_runs_into_is_a_block(self):
        want, blocks = self.blocks(False)
        self.assertIn(want, blocks)

    def test_a_list_that_does_not_fit_is_left_alone(self):
        want, blocks = self.blocks(True)
        self.assertNotIn(want, blocks)


if __name__ == "__main__":
    unittest.main()
