"""Writes a minimal DLL: one export, `answer`, which returns 42, and an import of `answer` from another such DLL.
   tiny_dll.py [--32] <out.dll> [needed.dll[:another function of it]]"""
from pathlib import Path
import struct
import sys

wide = "--32" not in sys.argv
out, need = (sys.argv[1 if wide else 2:] + [None])[:2]
out = Path(out)
need, _, function = (need or "").partition(":")
RVA = 0x1000
code = (b"\xb8\x01\0\0\0" + (b"\xc3" if wide else b"\xc2\x0c\0")).ljust(16, b"\xcc") + b"\xb8\x2a\0\0\0\xc3".ljust(16, b"\xcc")   # DllMain: 1; answer: 42
sec = bytearray(code.ljust(0x400, b"\0"))


def put(at, data):
    sec[at:at + len(data)] = data


put(0x100, out.name.encode() + b"\0")
put(0x140, b"answer\0")
put(0x150, struct.pack("<I", RVA + 0x10) + struct.pack("<I", RVA + 0x140) + struct.pack("<H", 0))
put(0x180, struct.pack("<IIHHIIIIIII", 0, 0, 0, 0, RVA + 0x100, 1, 1, 1, RVA + 0x150, RVA + 0x154, RVA + 0x158))
if need:
    put(0x200, need.encode() + b"\0")
    put(0x240, struct.pack("<H", 0) + (function or "answer").encode() + b"\0")
    put(0x260, struct.pack("<QQ" if wide else "<II", RVA + 0x240, 0))
    put(0x280, struct.pack("<QQ" if wide else "<II", RVA + 0x240, 0))
    put(0x2A0, struct.pack("<IIIII", RVA + 0x260, 0, 0, RVA + 0x200, RVA + 0x280))
put(0x300, struct.pack("<II", RVA, 12) + bytes(4))   # relocations: a block with none
dirs = [(0, 0)] * 16
dirs[0] = (RVA + 0x180, 40)
dirs[1] = (RVA + 0x2A0, 40) if need else (0, 0)
dirs[5] = (RVA + 0x300, 12)
opt = struct.pack("<HBBIIIII", 0x20B if wide else 0x10B, 14, 0, 0x400, 0, 0, RVA, RVA) \
    + (struct.pack("<Q", 0x180000000) if wide else struct.pack("<II", RVA, 0x10000000)) \
    + struct.pack("<IIHHHHHHIIIIHH", 0x1000, 0x200, 6, 0, 0, 0, 6, 0, 0, 0x2000, 0x200, 0, 2, 0x160 if wide else 0x140) \
    + struct.pack("<QQQQII" if wide else "<IIIIII", 0x100000, 0x1000, 0x100000, 0x1000, 0, 16) + b"".join(struct.pack("<II", *d) for d in dirs)
head = b"MZ".ljust(0x3C, b"\0") + struct.pack("<I", 0x40) + b"PE\0\0" + struct.pack("<HHIIIHH", 0x8664 if wide else 0x14C, 1, 0, 0, 0, len(opt), 0x2022 if wide else 0x2102) + opt
head += b".text\0\0\0" + struct.pack("<IIIIIIHHI", 0x400, RVA, 0x400, 0x200, 0, 0, 0, 0, 0xE0000020)
out.write_bytes(head.ljust(0x200, b"\0") + sec)
