"""Stage self-contained DXIL programs and shader/root pairs observed by the Mac app."""
import mmap
from pathlib import Path
import re
import shutil
import struct
import subprocess
import tempfile

from convert_learned_stages import convert, drop_old, fnv, keep_new
import dx12_own as own
import places


def embedded(data, others=False):
    """A DXIL program can carry its own root signature. Only then is its pairing known.
    others: also those that have none, as kind "own" (tools/dx12_library.py), or "gs" (tools/geometry.py)."""
    pos = -1
    while (pos := data.find(b"DXBC", pos + 1)) >= 0:
        if pos + 36 > len(data):
            return
        size, count = struct.unpack_from("<II", data, pos + 24)
        if not 2 <= count <= 64 or not 32 + count*4 <= size <= min(64 << 20, len(data)-pos):
            continue
        parts = {}
        for off in struct.unpack_from(f"<{count}I", data, pos + 32):
            if not 32 + count*4 <= off <= size - 8:
                break
            tag, length = struct.unpack_from("<4sI", data, pos + off)
            if length > size - off - 8:
                break
            parts[tag] = (pos + off + 8, length)
        else:
            if parts.get(b"DXIL", (0, 0))[1] < 24:
                continue
            if parts.get(b"RTS0", (0, 0))[1] < 24:
                if others and own.places(code := data[pos:pos+size]):
                    yield "own", code
                elif others and data[parts[b"DXIL"][0]+2:][:2] == b"\2\0":
                    yield "gs", data[pos:pos+size]
                continue
            index = parts[b"DXIL"][0]
            kind = {0: "ps", 1: "vs", 5: "cs"}.get(struct.unpack_from("<H", data, index + 2)[0])
            if kind and data[index+8:index+12] == b"DXIL":
                yield kind, data[pos:pos+size]


def pairs(folder):
    for request in folder.glob("*.req"):
        pair = re.fullmatch(r"(?:vs|ps|cs)_([0-9a-f]{16})_([0-9a-f]{16})", request.stem)
        if not pair or request.is_symlink() or not request.is_file():
            continue
        files = (folder / (pair[1] + ".dxc"), folder / (pair[2] + ".rts"))
        if all(not p.is_symlink() and p.is_file() and 0 < p.stat().st_size <= 64 << 20 for p in files):
            yield request, files


def keep(learned, kept):
    """Save complete requests outside both the Mac sandbox and the SDK-specific build outputs."""
    for request, files in pairs(learned):
        for path in files:
            dst = kept / path.name
            if not dst.is_symlink() and dst.is_file() and dst.stat().st_size == path.stat().st_size:
                continue
            data = path.read_bytes()
            if fnv(data) != int(path.stem, 16):   # a capture interrupted while the game was writing it
                break
            kept.mkdir(exist_ok=True)
            with tempfile.NamedTemporaryFile(dir=kept, delete=False) as part:
                part.write(data)
            Path(part.name).replace(dst)
        else:
            marker = kept / request.name
            if not marker.exists() and not marker.is_symlink():
                marker.touch(exist_ok=False)


def prepare(program, learned, library, sdk, report=print):
    """Keep the SDK's already converted pairs. Only pass complete new requests to the converter."""
    stages = library / "sc"
    drop_old(stages)

    def wanted(name):
        return not all((stages / (name + ext)).is_file() for ext in (".metallib", ".json"))

    pending = {}
    for path in (library / "dxil").glob("*.dxc"):
        match = re.fullmatch(r"(vs|ps|cs)_([0-9a-f]{16})", path.stem)
        if match and not path.is_symlink() and path.is_file():
            name = f"{path.stem}_{match[2]}"
            if wanted(name):
                pending[name] = (path, path)

    # Also handle a standalone EXE when the full scan was skipped or failed.
    if program.is_file() and program.stat().st_size:
        with program.open("rb") as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as data:
            for kind, code in embedded(data):
                key = f"{fnv(code):016x}"
                name = f"{kind}_{key}_{key}"
                if wanted(name):
                    pending[name] = (code, code)

    for request, files in pairs(learned):
        if wanted(request.stem):
            pending.setdefault(request.stem, files)

    # Keep completed batches if a build stops. Bound the converter's working set
    # even when the game ships thousands of variants for different settings.
    names = sorted(pending)
    batch_size = 1024
    for start in range(0, len(names), batch_size):
        batch = names[start:start+batch_size]
        report(f"Preparing Direct3D 12 shaders {start+1}–{start+len(batch)} of {len(names)}")
        with tempfile.TemporaryDirectory(dir=library.parent) as folder:
            source = Path(folder) / "inputs"
            source.mkdir()
            for name in batch:
                _, shader, root = name.split("_")
                for path, filename in zip(pending[name], (shader + ".dxc", root + ".rts")):
                    dst = source / filename
                    if not dst.exists():
                        if isinstance(path, bytes):
                            dst.write_bytes(path)
                        else:
                            shutil.copyfile(path, dst)
                (source / (name + ".req")).touch()
            output = source.parent / "converted"
            try:
                convert(source, output, places.part("kit/sc"), sdk)
            except (SystemExit, subprocess.CalledProcessError) as e:
                report(f"Direct3D 12 shader conversion failed: {e}")
                continue
            keep_new(output, stages)
    missing = sum(wanted(name) for name in names)
    if missing:
        report(f"{missing} Direct3D 12 shaders could not be converted")
