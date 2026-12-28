#!/usr/bin/env python3
"""The options that an Unreal Engine game's starter gives the game.

A packaged Unreal game has a small program at the top of its folder, <Name>.exe, that only starts
<Project>/Binaries/Win64/<Name>-Win64-Shipping.exe. Which one, and with what options, is in two resources of the starter
(BootstrapPackagedGame in the engine's source: 201 and 202). Transplant runs the game's program itself, so it has to give it those
options. A game whose program is not called like its project does not find its files without them.

  unreal_starter.py <game folder> <program>     the options, one on a line
"""
import os
import re
import struct
import sys
from pathlib import Path

SHIPPING = re.compile(r"(.+)/binaries/win(64|32)/[^/]+-shipping\.exe", re.I)
RCDATA, PROGRAM, OPTIONS = 10, 201, 202


def texts(path):
    """The two resources of a starter: {201: program, 202: options}. {} for any other program. Only its header and resources are read."""
    try:
        with open(path, "rb") as f:
            head = f.read(4096)
            pe = struct.unpack_from("<I", head, 60)[0]
            if head[:2] != b"MZ" or head[pe:pe + 4] != b"PE\0\0":
                return {}
            count, size = struct.unpack_from("<H", head, pe + 6)[0], struct.unpack_from("<H", head, pe + 20)[0]
            opt = pe + 24
            base = struct.unpack_from("<I", head, opt + (112 if struct.unpack_from("<H", head, opt)[0] == 0x20B else 96) + 16)[0]
            sections = [struct.unpack_from("<4I", head, opt + size + 40 * i + 8) for i in range(count)]

            def read(rva, n):
                for virtual, at, raw, place in sections:
                    if at <= rva and rva + n <= at + min(max(virtual, raw), raw):
                        f.seek(place + rva - at)
                        data = f.read(n)
                        if len(data) == n:
                            return data
                raise ValueError("outside the file")

            def entries(at):
                named, numbered = struct.unpack("<2H", read(base + at + 12, 4))
                return dict(struct.iter_unpack("<2I", read(base + at + 16, 8 * (named + numbered))))

            found = {}
            kinds = entries(0) if base else {}
            names = entries(kinds[RCDATA] & 0x7FFFFFFF) if RCDATA in kinds else {}
            for number in (PROGRAM, OPTIONS):
                if number in names:
                    leaf = next(iter(entries(names[number] & 0x7FFFFFFF).values()))       # its first language
                    rva, n = struct.unpack("<2I", read(base + leaf, 8))
                    if n <= 1 << 16:
                        found[number] = read(rva, n & ~1).decode("utf-16-le").split("\0")[0].strip()
            return found
    except (OSError, ValueError, struct.error, StopIteration):
        return {}


def split(line):
    """The options of a line. Quotes keep one together, as ios/LaunchOptions.h reads them; a backslash stays."""
    return [word.replace('"', "") for word in re.findall(r'(?:[^\s"]|"[^"]*(?:"|$))+', line) if word.strip('"')]


def options(folder, exe):
    """What the starter of the program `exe` in the game folder gives it, or []."""
    folder = Path(folder)
    exe = Path(exe)
    try:
        exe = (exe if exe.is_absolute() else folder / exe).resolve().relative_to(folder.resolve()).as_posix()
    except ValueError:
        return []
    if not (m := SHIPPING.fullmatch(exe)):
        return []
    top = (folder / m[1]).parent                     # beside the project's folder. In a collection that is not the game folder
    try:
        starters = sorted(p for p in top.iterdir() if p.suffix.lower() == ".exe" and p.is_file())
    except OSError:
        return []
    for starter in starters:
        found = texts(starter)
        if os.path.normpath(top / found.get(PROGRAM, "").replace("\\", "/")).lower() == os.path.normpath(folder / exe).lower():
            return split(found.get(OPTIONS, ""))
    return []


def with_starter(first, own):
    """The program's options: the starter's, then the player's. A player who wrote the starter's too gets them once."""
    return own if [o.lower() for o in own[:len(first)]] == [o.lower() for o in first] else [*first, *own]


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    print(*options(os.path.abspath(sys.argv[1]), sys.argv[2]), sep="\n")
