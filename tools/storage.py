"""What Transplant keeps on this Mac, how much room each part takes and where it is, for the Storage page of the app.

A file that macOS shares between copies (a clone) takes its room once, so it counts once, for the first part that has it: the
game's own files, then its zips, then what was built from them. The cache is counted by tools/pieces.py.
port_setup.py storage prints it.
"""
import ctypes
import os
from pathlib import Path
import shutil
import struct

import game_place
import pieces
import places


class _Attributes(ctypes.Structure):
    _fields_ = [("count", ctypes.c_ushort), ("reserved", ctypes.c_ushort)] + [(n, ctypes.c_uint32) for n in ("common", "volume", "folder", "file", "more")]


_CLONE = _Attributes(5, 0, 0, 0, 0, 0, 0x100)       # ATTR_CMNEXT_CLONEID
try:
    _getattrlist = ctypes.CDLL(None, use_errno=True).getattrlist
    _getattrlist.argtypes = [ctypes.c_char_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_ulong]
except (OSError, AttributeError):
    _getattrlist = None


def content_id(path, st):
    """The same for two files whose content macOS keeps once."""
    if _getattrlist:
        out = ctypes.create_string_buffer(32)
        if _getattrlist(os.fsencode(path), ctypes.byref(_CLONE), out, 32, 0x21) == 0:       # not through a link, and the extended set
            size, clone = struct.unpack_from("=IQ", out.raw)
            if size >= 12 and clone:
                return st.st_dev, "clone", clone
    return st.st_dev, "file", st.st_ino


def measure(path, seen, leave=()):
    """Bytes on the disk below a path, without what is in seen already. leave: folders that count elsewhere."""
    try:
        st = os.lstat(path)
        if not os.path.isdir(path) or os.path.islink(path):
            entries = None
        else:
            entries = list(os.scandir(path))
    except OSError:
        return 0
    if entries is None:
        return _file(str(path), st, seen)
    total, folders = 0, [entries]
    while folders:
        for e in folders.pop():
            try:
                if e.is_dir(follow_symlinks=False):
                    if e.path not in leave:
                        folders.append(list(os.scandir(e.path)))
                else:
                    total += _file(e.path, e.stat(follow_symlinks=False), seen)
            except OSError:
                pass                            # it went meanwhile, or cannot be read
    return total


def _file(path, st, seen):
    size = st.st_blocks * 512
    if not size:
        return 0
    one = content_id(path, st)
    if one in seen:
        return 0
    seen.add(one)
    return size


ORDER = ("files", "zips", "mac", "device", "cache", "shaders", "settings")       # as the ring has them


def of_game(dest, seen):
    """[{"kind", "path", "bytes", "count"}] of one game, largest things apart. dest: its settings folder"""
    dest, port = Path(dest), pieces.read(Path(dest) / "port.json")
    folder, home = str(port.get("folder") or ""), places.game(dest)
    parts = []

    def add(kind, paths, leave=()):
        paths = [str(p) for p in dict.fromkeys(map(str, paths)) if p and os.path.exists(p)]
        n = sum(measure(p, seen, leave) for p in paths)
        if n:
            parts.append({"kind": kind, "path": paths[0], "bytes": n, "count": len(paths)})

    original, zips = home / places.ORIGINAL, places.zips(dest)
    known = [z for z in game_place.zips_of(dest).values()]
    beside = sorted(map(str, zips.glob("*"))) if zips.is_dir() else []
    beside = [p for p in beside if not os.path.basename(p).startswith(".")]
    # the folder first, which Show opens; the rest of Original is what else came with the game
    add("files", [folder, original], leave={str(zips), *known})
    add("zips", [*known, *beside])
    add("shaders", [places.shared(dest)])
    builds = home / places.BUILDS
    add("device", [builds / places.IOS])
    add("mac", [p for p in sorted(builds.glob("*")) if p.name not in ("Shared", places.IOS) and not p.name.startswith(".")] if builds.is_dir() else [])
    add("settings", [dest])
    return sorted(parts, key=lambda p: ORDER.index(p["kind"]))


def everything():
    """{"games": [{"folder", "parts"}], "shared": [parts that belong to no game], "cache": pieces.usage(), "free", "size"}"""
    seen = set()
    games = [{"folder": str(d), "parts": of_game(d, seen)} for d in map(Path, places.all_settings())]
    use = pieces.usage()
    pieces_of = {g["folder"]: g["bytes"] for g in use["games"]}
    for g in games:
        if n := pieces_of.get(g["folder"]):
            g["parts"].append({"kind": "cache", "path": str(places.cache("build")), "bytes": n, "count": 1})
            g["parts"].sort(key=lambda p: ORDER.index(p["kind"]))
    shared = [{"kind": "old", "path": str(places.cache("build")), "bytes": use["other"], "count": 1}] if use["other"] else []
    for kind, path, leave in (("tools", places.cache(), {str(places.cache("build"))}), ("phone", places.phone_app(), ()), ("logs", places.logs(), ())):
        if n := measure(path, seen, leave):
            shared.append({"kind": kind, "path": str(path), "bytes": n, "count": 1})
    where = places.home()
    while not where.exists():
        where = where.parent
    disk = shutil.disk_usage(where)
    return {"games": games, "shared": shared, "cache": use, "free": disk.free, "size": disk.total}

