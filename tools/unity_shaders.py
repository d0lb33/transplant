#!/usr/bin/env python3
"""Take every Direct3D 11 shader out of a Unity player's files, for tools/build_dx11lib.py.

  unity_shaders.py <X_Data> <new folder>

An iOS app that carries all of them, not only those a Mac run happened to draw with, does not have to make any while the
game runs. Unity keeps the compiled programs in its Shader objects as LZ4 blocks. Each program is written as
<kind>_<hash>.dxbc, the name the runtime looks it up by. Reads serialized files and AssetBundles of Unity 2017 to
2022. stages.json lists, for each shader with geometry or tessellation stages, the programs that belong together
(tools/convert_learned_stages.py --stages)."""
import argparse
from concurrent.futures import ProcessPoolExecutor
import ctypes
import json
import lzma
import mmap
import os
from pathlib import Path
import struct
import sys

SHADER, COMPUTE, D3D11, BUILD_SETTINGS = 48, 72, 4, 141
INTERFACES = {2, 17, 18, 21}     # Direct3D 11, OpenGL, Direct3D 12, Vulkan
KINDS = {0: "ps", 1: "vs", 2: "gs", 3: "hs", 4: "ds", 5: "cs"}
LZ4_RAW = 0x101


def lz4(data, size):
    lib = ctypes.CDLL("/usr/lib/libcompression.dylib")
    lib.compression_decode_buffer.restype = ctypes.c_size_t
    lib.compression_decode_buffer.argtypes = [ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p, ctypes.c_size_t,
                                              ctypes.c_void_p, ctypes.c_int]
    out = ctypes.create_string_buffer(size)
    n = lib.compression_decode_buffer(out, size, bytes(data), len(data), None, LZ4_RAW)
    return out.raw if n == size else None


def objects(b):
    """(class, start, size) of every object in a serialized file, or None when it is not one"""
    if len(b) < 48:
        return None
    meta, total, version, data = struct.unpack_from(">IIII", b)
    if not 17 <= version <= 22:
        return None
    big = b[16]
    at = 20
    if version >= 22:
        meta, total, data = struct.unpack_from(">Iqq", b, 20)
        at = 48
    if total != len(b) or data > len(b) or big:
        return None
    at = b.index(b"\0", at) + 1 + 4             # Unity's version, the platform
    tree = b[at]
    count, = struct.unpack_from("<i", b, at + 1)
    at += 5
    classes = []
    for _ in range(count):
        cls, = struct.unpack_from("<i", b, at)
        at += 7 + (16 if cls == 114 else 0) + 16
        if tree:
            nodes, chars = struct.unpack_from("<ii", b, at)
            at += 8 + nodes * (32 if version >= 19 else 24) + chars
            if version >= 21:
                at += 4 + 4 * struct.unpack_from("<i", b, at)[0]
        classes.append(cls)
    count, = struct.unpack_from("<i", b, at)
    at += 4
    found = []
    for _ in range(count):
        at = (at + 3) & ~3
        start, size, kind = struct.unpack_from("<qIi" if version >= 22 else "<IIi", b, at + 8)
        at += 24 if version >= 22 else 20
        found.append((classes[kind], data + start, size))
    return found


def ints(b, at, end):
    n, = struct.unpack_from("<I", b, at)
    if at + 4 + 4 * n > end:
        raise struct.error
    return struct.unpack_from(f"<{n}I", b, at + 4), at + 4 + 4 * n


def table(b, at, end, platforms):
    """one row per platform: a list of numbers (2019.3 and later), or a single number"""
    n, = struct.unpack_from("<I", b, at)
    if n != platforms:
        raise struct.error
    rows = []
    at += 4
    for _ in range(n):
        row, at = ints(b, at, end)
        rows.append(row)
    return rows, at


def blobs(b):
    """The decompressed Direct3D 11 blocks of one Shader object. Its length varies with the parsed form before the
    arrays, so they are found by their shape: platforms, offsets, both lengths, then a blob they fit exactly. Other numbers
    can have that shape by chance, so only one with blocks that unpack ends the search."""
    end, skip, bad = len(b), 0, None
    for at in range(0, end - 24, 4):
        if at < skip:
            continue
        n, = struct.unpack_from("<I", b, at)
        if not 1 <= n <= 8:
            continue
        for nested in (True, False):
            try:
                platforms, p = ints(b, at, end)
                if max(platforms) > 40 or len(set(platforms)) != n:
                    break
                rows = []
                for _ in range(3):
                    if nested:
                        r, p = table(b, p, end, n)
                    else:
                        flat, p = ints(b, p, end)
                        if len(flat) != n:
                            raise struct.error
                        r = [(x,) for x in flat]
                    rows.append(r)
                size, = struct.unpack_from("<I", b, p)
                p += 4
                offs, packed, full = rows
                spans = [(o, c) for a, d in zip(offs, packed) for o, c in zip(a, d)]
                if not size or p + size > end or max(o + c for o, c in spans) != size \
                        or any(len({len(r[i]) for r in rows}) != 1 for i in range(n)):
                    continue
            except (struct.error, ValueError):
                continue
            if D3D11 not in platforms:
                skip = p + size
                break
            i = platforms.index(D3D11)
            found = [lz4(b[p + o:p + o + c], f) for o, c, f in zip(offs[i], packed[i], full[i])]
            if any(x is not None for x in found):
                yield from found
                return
            bad = bad or found
            break
    yield from bad or ((None,) if not skip else ())


def programs(b, versions=range(0x51)):
    """(kind, bytecode) of every DXBC container with a Direct3D 10 or 11 program in it. Version 5.1 is for Direct3D 12 alone."""
    at = b.find(b"DXBC")
    while at >= 0:
        step = 4
        if at + 32 <= len(b):
            one, size, chunks = struct.unpack_from("<III", b, at + 20)
            if one == 1 and 32 + 4 * chunks <= size <= len(b) - at and chunks < 32:
                code = b[at:at + size]
                for o in struct.unpack_from(f"<{chunks}I", code, 32):
                    if code[o:o + 4] in (b"SHEX", b"SHDR") and o + 12 <= size:
                        version, = struct.unpack_from("<I", code, o + 8)
                        if version >> 16 in KINDS and version & 0xffff in versions:
                            yield KINDS[version >> 16], code
                            step = size
                        break
        at = b.find(b"DXBC", at + step)


def fnv(b):
    h = 0xcbf29ce484222325
    for x in b:
        h = (h ^ x) * 0x100000001b3 & 0xffffffffffffffff
    return h


def unpack(data, size, how):
    if how in (2, 3):
        return lz4(data, size)
    if how == 1:                                # five bytes of settings, then the stream without its length
        return lzma.decompress(bytes(data[:5]) + b"\xff" * 8 + bytes(data[5:]), lzma.FORMAT_ALONE)[:size]
    return bytes(data) if not how else None


def bundle(b):
    """The serialized files inside an AssetBundle. Its textures and meshes (.resS) stay packed."""
    version, = struct.unpack_from(">I", b, 8)
    at = b.find(b"\0", b.find(b"\0", 12) + 1) + 1
    _, packed, size, flags = struct.unpack_from(">qIII", b, at)
    at += 20
    if version >= 7:
        at = (at + 15) & ~15
    where = len(b) - packed if flags & 0x80 else at
    info = unpack(b[where:where + packed], size, flags & 0x3f)
    if not flags & 0x80:
        at += packed
    if flags & 0x200:
        at = (at + 15) & ~15
    n, = struct.unpack_from(">I", info, 16)
    blocks, out, p = [], 0, 20
    for _ in range(n):
        full, small, how = struct.unpack_from(">IIH", info, p)
        blocks.append((out, full, at, small, how & 0x3f))
        out, at, p = out + full, at + small, p + 10
    n, = struct.unpack_from(">I", info, p)
    p += 4
    for _ in range(n):
        start, size, _ = struct.unpack_from(">qqI", info, p)
        end = info.index(b"\0", p + 20)
        name, p = info[p + 20:end], end + 1
        if name.endswith((b".resS", b".resource")):
            continue
        part = [(o, unpack(b[a:a + c], f, how)) for o, f, a, c, how in blocks if o < start + size and o + f > start]
        if any(x is None for _, x in part):
            raise ValueError("unknown compression")
        yield b"".join(x for _, x in part)[start - part[0][0]:][:size]


def read(path, scan=programs):
    """({bytecode: kind}, Shader and ComputeShader objects, unreadable objects or blocks, groups with more stages)"""
    found, shaders, bad, groups = {}, 0, 0, []
    with open(path, "rb") as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as m:
        try:
            files = list(bundle(m)) if m[:7] == b"UnityFS" else [m[:]]
        except (ValueError, struct.error, TypeError, lzma.LZMAError):
            return found, 0, 1, groups
    for b in files:
        for cls, start, size in objects(b) or ():
            if cls not in (SHADER, COMPUTE):
                continue
            shaders += 1
            one, group = b[start:start + size], {}
            for block in blobs(one) if cls == SHADER else (one,):
                if block is None:
                    bad += 1
                    continue
                for kind, code in scan(block):
                    found[code] = group[code] = kind
            if {"gs", "hs"} & set(group.values()):
                groups.append(group)
    return found, shaders, bad, groups


def graphics(data):
    """The graphics interfaces that a game's settings list, the one it starts with first: 2 is Direct3D 11, 18 is Direct3D 12. [] when
    they cannot be read. They are the end of Unity's build settings, whose earlier fields differ between versions."""
    for name in ("globalgamemanagers", "data.unity3d"):
        try:
            with open(Path(data) / name, "rb") as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as m:
                for b in bundle(m) if m[:7] == b"UnityFS" else (m[:],):
                    for cls, start, size in objects(b) or ():
                        for n in range(1, 9) if cls == BUILD_SETTINGS else ():
                            at = start + size - 4*n - 4
                            if at >= start and struct.unpack_from("<I", b, at)[0] == n and at % 4 == start % 4:
                                found = struct.unpack_from(f"<{n}I", b, at + 4)
                                if len(set(found)) == n and set(found) <= INTERFACES:
                                    return list(found)
        except (OSError, ValueError, IndexError, struct.error, TypeError, lzma.LZMAError):
            continue
    return []


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("data", type=Path)
    p.add_argument("out", type=Path)
    a = p.parse_args()
    if a.out.exists():
        p.error("Choose a new output folder")
    files = []
    for f in sorted(x for x in a.data.rglob("*") if x.is_file()):
        with f.open("rb") as h:
            head = h.read(24)
        if head[:7] == b"UnityFS" or len(head) == 24 and 17 <= struct.unpack_from(">I", head, 8)[0] <= 22:
            files.append(f)
    found, shaders, bad, groups = {}, 0, 0, []
    # A big asset file is read whole: a few at a time.
    with ProcessPoolExecutor(min(6, os.cpu_count() or 2)) as pool:
        for one, n, b, g in pool.map(read, files):
            found.update(one)
            groups += g
            shaders += n
            bad += b
        a.out.mkdir(parents=True)
        for (code, kind), h in zip(found.items(), pool.map(fnv, found, chunksize=64)):
            (a.out / f"{kind}_{h:016x}.dxbc").write_bytes(code)
    rows = {json.dumps(sorted(f"{kind}_{fnv(code):016x}" for code, kind in g.items())) for g in groups}
    (a.out / "stages.json").write_text(json.dumps([json.loads(x) for x in sorted(rows)], indent=1))
    print(f"{len(found)} Direct3D 11 programs from {shaders} shaders in {len(files)} files, {bad} unreadable")
    if not found:
        sys.exit("No Direct3D 11 shaders found")


if __name__ == "__main__":
    main()
