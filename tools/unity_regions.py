#!/usr/bin/env python3
"""Make a Unity player reserve addresses in 32 MB regions instead of 256 MB ones.

  unity_regions.py <UnityPlayer.dll> <new file>

Every allocator of a 64-bit Unity player takes its memory from regions of 256 MB on a 256 MB boundary, and a table maps
an address to its allocator by the address's upper bits. The engine starts about twenty allocators, most of them nearly
empty, so it takes about 5 GB of addresses before the first frame. Windows and macOS have plenty; an iPhone app has a few
GB in all, in pieces, and the engine crashed when a region was refused. With 32 MB regions the same start takes 0.6 GB.

The size is a constant in a few instructions of the allocator: shifts by 28, masks, roundings and what sets an allocator's
region size. Each version of the engine has them in a form of its own. This finds the table's lookup function and the
other places by their code and changes those instructions and nothing else; their lengths stay the same. A player whose
instructions are not one of the known sets is refused. The game's own file is not changed: the output is only what gets
translated.
"""
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(HERE))

OLD, NEW = 28, 25
# the lookup: and rdx,-1<<28; mov r10,rcx; mov r8,rdx; shr r8,28; movsxd rax,r8d; shr rax,12
LOOKUP = bytes.fromhex("4881e2000000f0" "4c8bd1" "4c8bc2" "49c1e81c" "4963c0" "48c1e80c")
BEFORE, AFTER = 0x2000, 0x8000                 # the shifts, the division and Unity 2021's size are this near to it
_le = lambda v: (v & 0xffffffff).to_bytes(4, "little")
SIZE, MASK, ROUND = 1 << OLD, -(1 << OLD), (1 << OLD) - 1
_S = b"(" + re.escape(_le(SIZE)) + b")"
# (kind, what the constant is, near the lookup only, the code with the constant in groups)
CODE = [(kind, was, near, re.compile(code, re.S)) for kind, was, near, code in (
    ("shift", None, True, rb"[\x48\x49]\xc1[\xe0-\xef](\x1c)"),                        # shl/shr r64, 28
    ("mask", MASK, False, rb"[\x48\x49]\x81[\xe0-\xe7](\x00\x00\x00\xf0)"),            # and r64, -1 << 28
    ("round", ROUND, False, rb"[\x48\x49]\x81[\xc0-\xc7](\xff\xff\xff\x0f)"),          # add r64, (1 << 28) - 1
    ("round", ROUND, False, rb"[\x48\x49\x4c\x4d]\x8d(?:[\x80-\x83\x85-\x8b\x8d-\x93\x95-\x9b\x9d-\xa3\xa5-\xab\xad-\xb3\xb5-\xbb\xbd-\xbf])(\xff\xff\xff\x0f)"),   # lea r64, [r64 + (1 << 28) - 1]
    ("align", SIZE, True, rb"\xb8" + _S + rb"[\x48\x49]\xf7[\xf0-\xf7]"),                # mov eax, 1 << 28; div r64
    # an allocator's region size, and the largest step it grows by
    ("size", SIZE, True, rb"[\x48\x49]\xc7[\x00-\x03\x06\x07]" + _S),                   # 2021: mov qword [r64], 1 << 28
    ("size 2022", SIZE, False, rb"\x41\xb8" + _S + rb".{60,200}?\x49\x3b\xc0\x48\x8b\xc8\x49\x0f\x47\xc8\x49\x3b\xc8"),   # mov r8d, 1 << 28 ... cmp rax, r8; cmova rcx, r8; cmp rcx, r8
    ("size 6000", SIZE, False, rb"\xb9" + _S + rb"\x48\x3d" + _S + rb"\x77\x02\x8b\xc8\x48\x81\xf9" + _S + rb"\x49\x89\x8e.{4}\x49\xc7\x86.{4}" + _S),
    # the memory of an allocator that has all of it from the start: max(its block, 1 << 28), and rounded up to that
    ("whole 2022", SIZE, False, rb"\xb8" + _S + rb"\x44\x0f\xb7\x46.\x41\x81\xe0\xff\x07\x00\x00\x48\x3b\xc8\x48\x0f\x47\xc1"),
    ("whole 6000", SIZE, False, rb"\xb9" + _S + rb"\x48\x89\x86.{40,90}?\x41\x81\xe0\xff\x07\x00\x00\x48\x3b\xc1\x48\x0f\x47\xc8"))]
KNOWN = {"2021": {"shift": 7, "mask": 4, "round": 3, "align": 1, "size": 1},
         "2022": {"shift": 7, "mask": 3, "round": 2, "align": 1, "size 2022": 1, "whole 2022": 1},
         "6000": {"shift": 7, "mask": 3, "round": 2, "align": 1, "size 6000": 4, "whole 6000": 1}}


class Unknown(Exception):
    pass


def sites(code):
    """[(offset of the constant, its new bytes, kind)] of the allocator's code in `code`, the engine's code section."""
    at = code.find(LOOKUP)
    if at < 0 or code.find(LOOKUP, at + 1) >= 0:
        raise Unknown("this player has no allocator table of the known kind")
    out = []
    for kind, was, near, find in CODE:
        new = bytes([NEW]) if was is None else _le({SIZE: 1 << NEW, MASK: -(1 << NEW), ROUND: (1 << NEW) - 1}[was])
        for m in find.finditer(code, max(0, at - BEFORE) if near else 0, min(len(code), at + AFTER) if near else len(code)):
            out += [(m.start(g), new, kind) for g in range(1, find.groups + 1)]
    found = {}
    for _, _, kind in out:
        found[kind] = found.get(kind, 0) + 1
    if found not in KNOWN.values():
        raise Unknown(f"this player's allocator is not a known one: {found}")
    return out


def patch(data):
    """The PE file's bytes with smaller regions. Raises Unknown when it is not a player this can change."""
    pe = int.from_bytes(data[60:64], "little")
    if data[:2] != b"MZ" or data[pe:pe + 4] != b"PE\0\0":
        raise Unknown("not a Windows program")
    n, opt = int.from_bytes(data[pe + 6:pe + 8], "little"), int.from_bytes(data[pe + 20:pe + 22], "little")
    for k in range(n):
        h = pe + 24 + opt + 40 * k
        if data[h:h + 8].rstrip(b"\0") == b".text":
            size, raw = int.from_bytes(data[h + 16:h + 20], "little"), int.from_bytes(data[h + 20:h + 24], "little")
            out = bytearray(data)
            for at, new, _ in sites(data[raw:raw + size]):
                out[raw + at:raw + at + len(new)] = new
            return bytes(out)
    raise Unknown("no code section")


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    src, dst = map(Path, sys.argv[1:])
    if dst.exists():
        raise SystemExit(f"{dst} exists already")
    try:
        new = patch(src.read_bytes())
    except Unknown as e:
        raise SystemExit(f"{src.name}: {e}")
    dst.write_bytes(new)
    print(f"{src.name}: regions of {1 << NEW >> 20} MB instead of {1 << OLD >> 20} MB")


if __name__ == "__main__":
    main()
