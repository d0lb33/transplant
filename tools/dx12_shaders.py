"""Stage self-contained DXIL programs and shader/root pairs observed by the Mac app."""
import mmap
from pathlib import Path
import re
import shutil
import struct
import subprocess
import tempfile

from convert_learned_stages import convert, fnv


def embedded(data):
    """A DXIL program can carry its own root signature. Only then is its pairing known."""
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
            if parts.get(b"RTS0", (0, 0))[1] < 24 or parts.get(b"DXIL", (0, 0))[1] < 24:
                continue
            index = parts[b"DXIL"][0]
            kind = {0: "ps", 1: "vs", 5: "cs"}.get(struct.unpack_from("<H", data, index + 2)[0])
            if kind and data[index+8:index+12] == b"DXIL":
                yield kind, data[pos:pos+size]


def prepare(program, learned, library, sdk, report=print):
    """Keep the SDK's already converted pairs. Only pass complete new requests to the converter."""
    stages = library / "sc"
    with tempfile.TemporaryDirectory(dir=library.parent) as folder:
        source = Path(folder) / "inputs"
        source.mkdir()

        def wanted(name):
            return not all((stages / (name + ext)).is_file() for ext in (".metallib", ".json"))

        if program.is_file() and program.stat().st_size:
            with program.open("rb") as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as data:
                for kind, code in embedded(data):
                    key = f"{fnv(code):016x}"
                    name = f"{kind}_{key}_{key}"
                    if wanted(name):
                        for ext in (".rts", ".dxc"):
                            (source / (key + ext)).write_bytes(code)
                        (source / (name + ".req")).touch()

        for request in learned.glob("*.req"):
            pair = re.fullmatch(r"(?:vs|ps|cs)_([0-9a-f]{16})_([0-9a-f]{16})", request.stem)
            if not pair or not wanted(request.stem):
                continue
            files = (learned / (pair[1] + ".dxc"), learned / (pair[2] + ".rts"))
            if any(p.is_symlink() or not p.is_file() or not 0 < p.stat().st_size <= 64 << 20 for p in files):
                continue
            for path in files:
                if not (source / path.name).exists():
                    shutil.copyfile(path, source / path.name)
            (source / request.name).touch()
        count = len(list(source.glob("*.req")))
        if not count:
            return
        report(f"Preparing {count} Direct3D 12 shaders")
        output = source.parent / "converted"
        try:
            convert(source, output, Path("/Applications/DAISY.app/Contents/Resources/kit"), sdk)
        except (SystemExit, subprocess.CalledProcessError) as e:
            report(f"Direct3D 12 shader conversion failed: {e}")
            return
        stages.mkdir(parents=True, exist_ok=True)
        for path in output.iterdir():
            path.replace(stages / path.name)
        missing = sum(wanted(p.stem) for p in source.glob("*.req"))
        if missing:
            report(f"{missing} Direct3D 12 shaders could not be converted")
