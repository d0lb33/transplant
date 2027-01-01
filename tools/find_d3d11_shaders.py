#!/usr/bin/env python3
"""Take the Direct3D 11 shaders out of a game's files, so a build has them before anyone has played.

  find_d3d11_shaders.py <game folder> <new folder> [--dxil <stage folder> [--older | --older-alone]] [--geometry <request folder>]

Compiled Direct3D 11 bytecode is a container that starts with DXBC and says its own length, so it is found in any file:
as it is, in a ZIP member, in a zlib or LZMA stream inside an archive of the game's own, or in Unity's files
(tools/unity_shaders.py). Writes <kind>_<hash>.dxbc for tools/build_dx11lib.py. With --dxil, the same pass also
collects the Direct3D 12 stages for tools/dx12_shaders.py and tools/dx12_library.py. --older: the game gives its Direct3D 11
bytecode to Direct3D 12, so that is collected there too. --older-alone: only if no other Direct3D 12 stage is found. With --geometry, the vertex and geometry shaders that fit
each other are written for tools/geometry.py, and for Direct3D 12 those of tessellation. Reads the game only."""
import argparse
from concurrent.futures import ProcessPoolExecutor
from functools import partial
import os
from pathlib import Path
import struct
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import find_d3d9_shaders as files  # noqa: E402
import unity_shaders as unity  # noqa: E402
import dx12_shaders  # noqa: E402
import geometry  # noqa: E402

MOST = 25000                   # a build with more would take many minutes and hundreds of megabytes


OLDER = ("vs", "ps", "cs")      # stages that tools/dx12_library.py makes from Direct3D 11 bytecode


def programs(b, dxil):
    yield from unity.programs(b)
    if dxil:
        for kind, code in unity.programs(b, (0x51,)):
            if kind in OLDER or kind == "gs":
                yield "dxil_" + ("own" if kind in OLDER else kind), code
        for kind, code in dx12_shaders.embedded(b, others=True):
            yield "dxil_" + kind, code


def look(path, dxil=False):
    """the (kind, bytecode) of every shader in one file, and ("together", a set of them) for each of Unity's shaders with a geometry stage or tessellation"""
    try:
        with open(path, "rb") as f:
            head = f.read(24)
        if head[:7] == b"UnityFS" or len(head) == 24 and 17 <= struct.unpack_from(">I", head, 8)[0] <= 22:
            found, objects, _, groups = unity.read(path, partial(programs, dxil=dxil))
            if objects or head[:7] == b"UnityFS":
                sets = {frozenset((kind, code) for code, kind in g.items()) for g in groups if {"gs", "hs"} & set(g.values())}
                return {(kind, code) for code, kind in found.items()} | {("together", s) for s in sets}
    except OSError as e:
        print(f"{path} cannot be searched: {e}", file=sys.stderr)
        return set()
    except (ValueError, IndexError, struct.error):    # it only looked like one of Unity's
        pass
    return files.look(path, lambda b, found: found.update(programs(b, dxil)))


def write(found, out, suffix=".dxbc"):
    out.mkdir(parents=True)
    with ProcessPoolExecutor(min(8, os.cpu_count() or 2)) as pool:
        for (kind, code), h in zip(found, pool.map(unity.fnv, [code for _, code in found], chunksize=64)):
            (out / f"{kind}_{h:016x}{suffix}").write_bytes(code)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("game", type=Path)
    p.add_argument("out", type=Path)
    p.add_argument("--dxil", type=Path)
    p.add_argument("--older", action="store_true")
    p.add_argument("--older-alone", action="store_true")
    p.add_argument("--geometry", type=Path)
    p.add_argument("--jobs", type=int, default=0)
    a = p.parse_args()
    if not a.game.is_dir():
        p.error(f"{a.game} is not a folder")
    if any(f and f.exists() for f in (a.out, a.dxil, a.geometry)):
        p.error("Choose a new output folder")
    found = files.find(a.game, a.jobs, partial(look, dxil=bool(a.dxil)))
    groups = [s for k, s in found if k == "together"]
    found = [(k, b) for k, b in found if k != "together"]
    if a.geometry:
        apart = {s for g in groups for s in g}      # other engines do not say which belong together
        n, left = geometry.write([*groups, {s for s in found if s not in apart and s[0] in ("vs", "gs", "hs", "ds", "ps")}], a.geometry, a.older or a.older_alone)
        if n:
            print(f"Pairs of a vertex and a geometry shader in the game's files: {n}" + (f", and {left} more that are too many to prepare" if left else ""), flush=True)
    if a.dxil:
        stages = sorted((k[5:], b) for k, b in found if k.startswith("dxil_"))
        found = [(k, b) for k, b in found if not k.startswith("dxil_")]
        whole = [s for s in stages if s[0] not in ("own", "gs")]
        without = sum(s[0] == "own" for s in stages)
        print(f"Direct3D 12 shaders found in the game's files: {len(whole)} with a root signature, {without} without", flush=True)
        if len(whole) > MOST:
            print("Too many Direct3D 12 shaders with a root signature to prepare them all, using the executable and recorded pairs")
            stages = [s for s in stages if s not in whole]
        if a.older or a.older_alone and not stages:
            older = [("own", b) for k, b in found if k in OLDER]
            print(f"The game can draw with Direct3D 12, so its {len(older)} shaders in the older form are prepared for that too", flush=True)
            stages += older
        if stages:
            write(stages, a.dxil, ".dxc")
    if len(found) > MOST:
        print(f"The game has {len(found)} Direct3D 11 shaders, too many to prepare them all")
        return
    write(sorted(found), a.out)
    print(f"Direct3D 11 shaders found in the game's files: {len(found)}")


if __name__ == "__main__":
    main()
