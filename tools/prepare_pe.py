"""Prepare supported compressed PE files in private working copies, never in a game folder.

Only the compression format selects a decoder. Regular files take a small header read.
Protection and unsupported packers remain subject to the ordinary intake and loader checks.
"""
from contextlib import contextmanager
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile

import buildcache
import game_data
import game_place
import places
from places import Problem
from pe2mac import packers, wus

VERSION = 1
SUFFIXES = (".exe", ".dll", ".asi", ".mfx")


def format_of(path):
    """Read section names and the entry signature without scanning each DLL's contents."""
    with path.open("rb") as f:
        head = f.read(4096)
        if not head.startswith(b"MZ") or len(head) < 64:
            return None
        pe = struct.unpack_from("<I", head, 60)[0]
        if pe > 1 << 20:
            return None
        if pe + 24 > len(head):
            head += f.read(pe + 24 - len(head))
        if pe + 24 > len(head) or head[pe:pe + 4] != b"PE\0\0":
            return None
        count, opt = struct.unpack_from("<H12xH", head, pe + 6)
        end = pe + 24 + opt + 40 * count
        if not 0 < count <= 96:
            return None
        if end > len(head):
            head += f.read(end - len(head))
        parsed = packers.parse(head)
        if isinstance(parsed, str):
            return None
        secs, entry = parsed
        names = [s[0] for s in secs]
        if any(packers.SECTIONS.get(n.lower(), ("", ""))[1] == "protector" for n in names):
            return None
        if names[:2] == ["WUS0", "WUS1"] and not secs[0][3]:
            return "WUS"
        if b"UPX!" in head[:4096] or any(n.lower().lstrip(".") in ("upx0", "upx1", "upx2") for n in names):
            return "UPX"
        for _, va, _, size, offset, _ in secs:
            if va <= entry < va + size:
                f.seek(offset + entry - va)
                code = f.read(96)
                if any(n == "UPX" and rx.search(code) for n, _, rx in packers.ENTRY):
                    return "UPX"
    return None


def identity(data):
    parsed = packers.parse(data)
    if isinstance(parsed, str):
        raise ValueError(parsed)
    secs, entry = parsed
    pe = struct.unpack_from("<I", data, 60)[0]
    machine, flags, magic = struct.unpack_from("<H16xHH", data, pe + 4)
    if (machine, magic) not in ((0x14c, 0x10b), (0x8664, 0x20b)):
        raise ValueError("expected an x86 or x86-64 PE image")
    if not secs or any(n and p + n > len(data) for _, _, _, n, p, _ in secs):
        raise ValueError("truncated section data")
    if entry and not any(va <= entry < va + n and flags & 0x20000000 for _, va, _, n, _, flags in secs):
        raise ValueError("entry point outside executable data")
    return machine, bool(flags & 0x2000)


def decode(kind, data, out, tool):
    if kind == "WUS":
        out.write_bytes(wus.rebuild(*wus.unpack(data)))
    else:
        # The external decoder receives only a disposable copy and explicit output path.
        packed = out.with_name("packed.bin")
        packed.write_bytes(data)
        result = subprocess.run([tool, "-q", "-d", "-o", out, packed], stdin=subprocess.DEVNULL,
                                capture_output=True, timeout=120)
        if result.returncode:
            raise ValueError(result.stderr.decode(errors="replace").strip()[-400:] or "UPX rejected the file")


def prepare(path, rel, work, notify):
    """Return an independent, verified output or None. Never run the Windows image."""
    kind = format_of(path)
    if not kind:
        return None
    try:
        data = path.read_bytes()
        hits = packers.identify(str(path), data)
        if any(k == "protector" for k, _, _ in hits):
            return None
        if any(k == "packer" for k, _, _ in hits):
            raise ValueError("conflicting packer signatures")
        original = identity(data)
        tool = Path(wus.__file__) if kind == "WUS" else places.part("bin/upx")
        if not tool.is_file():
            raise ValueError(f"{kind} is unavailable in this installation")
        key = buildcache.key("prepare-pe", VERSION, kind, ("file", tool), data)
        root = work / key
        root.mkdir(exist_ok=True)
        out = root / "module"
        files = {"module": out}
        cached = out.is_file() or buildcache.get("pe", key, files)
        if not cached:
            notify(f"Unpacking {rel} ({kind})")
            decode(kind, data, out, tool)
        decoded = out.read_bytes()
        if identity(decoded) != original:
            raise ValueError("the machine or DLL flag changed")
        if packers.identify(str(out), decoded) or format_of(out):
            raise ValueError("the result is still packed or protected")
        if not cached:
            buildcache.put("pe", key, files)
        # A cache hit must not change the game folder fingerprint used to reuse zips.
        stamp = path.stat()
        os.utime(out, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        notify(f"{'Reused' if cached else 'Unpacked'} {rel} ({kind})")
        return out
    except (OSError, ValueError, IndexError, OverflowError, struct.error, subprocess.TimeoutExpired) as exc:
        raise Problem(f"Cannot unpack {rel} ({kind}): {exc}") from exc


def candidates(folder, programs):
    for root, _, names in os.walk(folder):
        for name in names:
            if name.lower().endswith(SUFFIXES) and not name.startswith("._"):
                path = Path(root) / name
                if not path.is_symlink() and path.is_file():
                    rel = path.relative_to(folder).as_posix()
                    if programs and name.lower().endswith(".exe") and rel.lower() not in programs:
                        continue
                    yield rel, path


@contextmanager
def copies(files, notify):
    """Keep temporary outputs alive for exactly one scan, preview or build."""
    with tempfile.TemporaryDirectory(prefix="transplant-pe-") as tmp:
        changed = {}
        for rel, path in files:
            if rel.lower().endswith(SUFFIXES):
                if out := prepare(path, rel, Path(tmp), notify):
                    changed[rel] = out
        yield changed


@contextmanager
def directory(folder, notify, *, programs=()):
    """Give ordinary builds and intake a consistent tree without ever modifying Original."""
    source = Path(folder)
    files = candidates(source, {str(p).replace("\\", "/").lower() for p in programs if p})
    with copies(files, notify) as changed:
        if not changed:
            yield folder, {}
            return
        paths, empty = game_data.scan(source)
        with tempfile.TemporaryDirectory(prefix="transplant-view-") as tmp:
            root = Path(tmp) / source.name
            for rel in empty:
                (root / rel).mkdir(parents=True, exist_ok=True)
            for rel in paths:
                dest = root / rel
                dest.parent.mkdir(parents=True, exist_ok=True)
                src = changed.get(rel, source / rel)
                if not game_place.clone(src, dest):
                    shutil.copy2(src, dest)
                if rel in changed:
                    shutil.copystat(source / rel, dest)
            yield str(root), {r: game_data.sha256(p) for r, p in changed.items()}
