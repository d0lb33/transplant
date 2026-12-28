"""Keep Direct3D 12 stage combinations and vertex layouts recorded by the Mac.

These requests depend on the running game's pipeline layouts. They are
independent of the scan for self-contained shaders in the game files.
"""
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

from convert_learned_stages import convert, fnv


def folded_name(vs, gs, root):
    # gfx12 in w64/d3d12.h first asks for a passthrough geometry shader
    # folded into the vertex shader. merged12 tries the full layout next.
    folded = (int(vs, 16) * 31 & 0xffffffffffffffff) ^ int(gs, 16)
    return f"vs_{folded:016x}_{root}"


def merged(folder):
    """Yield the files for one layout and the alternative names Metal can use."""
    key = r"[0-9a-f]{16}"
    folds = {}
    for req in folder.glob("*.reqm"):
        if req.is_symlink() or not req.is_file() or not re.fullmatch(f"{key}(?:_{key}){{3}}", req.stem):
            continue
        folded, vs, gs, root = req.stem.split("_")
        if folded_name(vs, gs, root) == f"vs_{folded}_{root}":
            folds[vs, gs, root] = req

    paired = set()
    for req in folder.glob("*.reqx"):
        if req.is_symlink() or not req.is_file() or not re.fullmatch(f"{key}_{key}", req.stem):
            continue
        layout, root = req.stem.split("_")
        if not 0 < req.stat().st_size < 4096:
            continue
        data = req.read_bytes()
        if fnv(data) != int(layout, 16) or not data.isascii() or not data.endswith(b"\n"):
            continue
        header, *rows = data.decode("ascii").splitlines()
        if not re.fullmatch(fr"{key} (?:{key}|p[123]|-) (?:{key}|-) (?:{key}|-) [0-9]+", header):
            continue
        if any(not re.fullmatch(r"[A-Za-z_][A-Za-z_0-9]{0,63}(?: [0-9]{1,10}){6}", row) for row in rows):
            continue
        vs, gs, hs, ds, _ = header.split()
        files = [folder / (h + ".dxc") for h in (vs, gs, hs, ds) if len(h) == 16]
        files.append(folder / (root + ".rts"))
        names = ["vx_" + req.stem]
        fold = folds.get((vs, gs, root))
        if fold and hs == ds == "-":
            paired.add(fold)
            files.append(fold)
            names.append(folded_name(vs, gs, root))
        yield req, files, names
    for (vs, gs, root), req in folds.items():
        if req not in paired:
            yield req, [folder / (vs + ".dxc"), folder / (gs + ".dxc"),
                        folder / (root + ".rts")], [folded_name(vs, gs, root)]


def complete_merges(folder):
    for request, files, names in merged(folder):
        if all(not p.is_symlink() and p.is_file() and 0 < p.stat().st_size <= 64 << 20
               for p in files if p.suffix != ".reqm"):
            yield request, files, names


def keep(learned, kept):
    """Publish layout requests only after their bytecode and root signature."""
    for req, files, _ in complete_merges(learned):
        for path in [*files, req]:
            dst = kept / path.name
            if path.suffix == ".reqm":
                if not dst.exists() and not dst.is_symlink():
                    dst.touch(exist_ok=False)
                continue
            data = path.read_bytes()
            if fnv(data) != int(path.stem.split("_")[0], 16):
                break  # capture interrupted while writing
            if not dst.is_symlink() and dst.is_file() and dst.stat().st_size == len(data) and dst.read_bytes() == data:
                continue
            kept.mkdir(exist_ok=True)
            with tempfile.NamedTemporaryFile(dir=kept, delete=False) as part:
                part.write(data)
            Path(part.name).replace(dst)


def prepare(kept, library, sdk, report=print):
    stages = library / "sc"

    def ready(name):
        suffixes = (".metallib", ".json", ".pull") if name.startswith("vx_") else (".metallib", ".json")
        return all((stages / (name + ext)).is_file() for ext in suffixes)

    # Keep both forms together so gsmerge can fall back to the full layout.
    # One unsupported combination must not lose other successful conversions.
    for req, files, alternatives in complete_merges(kept):
        if any(ready(name) for name in alternatives):
            continue
        report(f"Preparing Direct3D 12 merged stages for {req.name}")
        with tempfile.TemporaryDirectory(dir=library.parent) as folder:
            source = Path(folder) / "inputs"
            source.mkdir()
            for path in [*files, req]:
                shutil.copyfile(path, source / path.name)
            output = Path(folder) / "converted"
            try:
                convert(source, output, Path("/Applications/DAISY.app/Contents/Resources/kit"), sdk)
            except (SystemExit, subprocess.CalledProcessError) as e:
                report(f"Could not convert {req.name}: {e}")
                continue
            stages.mkdir(parents=True, exist_ok=True)
            for path in output.iterdir():
                path.replace(stages / path.name)
        if not any(ready(name) for name in alternatives):
            report(f"Incomplete Direct3D 12 merged stages for {req.name}")
