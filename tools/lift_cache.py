"""Inputs and outputs of the ARM64 translator. Compiler inputs are tracked by buildcache.compile_guest."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys

import buildcache

ROOT = Path(__file__).resolve().parents[1]
TRANSLATOR = ("lift_a64.py", "rewrite.py", "pe64.py", "packers.py")


def translation_key(bits, path, prefix, base):
    import capstone
    # The file here is the image actually translated, after any target-specific preparation.
    # Code generation includes CPU headers by name. Only the compiler reads their contents.
    return buildcache.key(f"lift{bits} v2", capstone.__version__, prefix, base, os.path.basename(path),
                          buildcache.content_hash(path), ("file", __file__),
                          *(("file", ROOT / "pe2mac" / name) for name in TRANSLATOR),
                          sorted((k, v) for k, v in os.environ.items() if k.startswith("DAISY_A64_")))


def _restore(kind, key, folder, prefix, extra):
    index = os.path.join(folder, "parts.json")
    if not buildcache.get(kind, key, {"parts.json": index}):
        return None
    try:
        names = json.loads(Path(index).read_text())
    except (ValueError, OSError):
        return None
    if not (isinstance(names, list) and prefix + ".h" in names and prefix + "_map.c" in names
            and all(isinstance(n, str) and re.fullmatch(re.escape(prefix) + r"(?:\.h|_(?:map|[0-9]+)\.c)", n)
                    for n in names) and len(names) == len(set(names))):
        return None
    parts = {n: os.path.join(folder, n) for n in names}
    if buildcache.get(kind, key, {**parts, **extra}):
        return sorted(f for f in parts.values() if f.endswith(".c"))


def _store(kind, key, folder, prefix, cs, extra):
    parts = {os.path.basename(c): c for c in cs}
    parts[prefix + ".h"] = os.path.join(folder, prefix + ".h")
    index = Path(folder) / "parts.json"
    index.write_text(json.dumps(sorted(parts)))
    buildcache.put(kind, key, {**parts, "parts.json": str(index), **extra})


def lift64(path, pfx, b, src_dir, note=""):
    if str(ROOT) not in sys.path:
        sys.path.insert(0, str(ROOT))
    from pe2mac import lift_a64
    a64_dir = os.path.join(src_dir, f"{pfx}_a64")
    os.makedirs(a64_dir, exist_ok=True)
    cache = None
    # No part of an earlier translation may survive: a module can come out in fewer parts, or have another place in the list.
    for old in Path(a64_dir).glob("*.c"):
        old.unlink()
    if buildcache.root():
        cache = translation_key(64, path, pfx, b)
        extra = {"asm": os.path.join(src_dir, pfx + ".s"), "image": os.path.join(src_dir, pfx + ".img")}
        cs = _restore("lift64", cache, a64_dir, pfx + "a", extra)
        if cs:
            return pfx, note + os.path.basename(path) + ": reused translation", cs, extra["asm"]
    pe_obj, _, lf, _ = lift_a64.lift(path, pfx + "a", a64_dir, b)
    bad = sum(len(v) for v in lf.unimpl.values())
    msg = note + (f"{os.path.basename(path)}: base {pe_obj.base:#x}, lifted {lf.stats['instructions']} insns "
           f"in {lf.stats['blocks']} blocks" + (f", {bad} unlifted" if bad else ""))
    with open(os.path.join(src_dir, f"{pfx}.img"), "wb") as imf:
        imf.write(bytes(pe_obj.img[:pe_obj.size]))
    nm = os.path.basename(path).lower().encode("utf-8", "surrogateescape") + b"\0"
    asm_path = os.path.join(src_dir, f"{pfx}.s")
    with open(asm_path, "w") as sf:
        sf.write(
            f'.section __DATA,__a64img\n.p2align 14\n.globl _{pfx}_img\n_{pfx}_img:\n.incbin "{pfx}.img"\n'
            f'.section __DATA,__data\n.p2align 3\n_{pfx}_slot:\n.quad 0\n'
            f'.section __DATA,__const\n.p2align 3\n.globl _{pfx}_mod\n_{pfx}_mod:\n'
            f'.quad {pe_obj.base:#x}, {pe_obj.size:#x}, {pe_obj.entry:#x}\n.quad _{pfx}_slot\n'
        )
        sf.write(".byte " + ", ".join(str(c) for c in nm) + "\n")
    cs = sorted(os.path.join(a64_dir, x) for x in os.listdir(a64_dir) if x.endswith(".c"))
    if cache:
        _store("lift64", cache, a64_dir, pfx + "a", cs, extra)
    return pfx, msg, cs, asm_path


def _object32(key, folder, prefix, cc, env):
    # The map includes the generated header, CPU headers and pe2.h. Probe the
    # compiler too, so changing SDK, target, options or compiler defeats the shortcut.
    return buildcache.compiler_input(cc, os.path.join(folder, prefix + "_map.c"),
                                     key, *buildcache._after(), env=env)


def lift32(path, prefix, base, folder, obj, stamp, cc, env):
    """Shared by the standalone Mac and iOS builders. Keep their existing stamp formats."""
    key = translation_key(32, path, prefix, base) if buildcache.root() else None
    name = os.path.basename(path)
    proof = Path(folder) / "combined.json"
    if key and proof.is_file() and os.path.isfile(stamp) and os.path.isfile(obj):
        try:
            saved = json.loads(proof.read_text())
            if (isinstance(saved, dict) and saved.get("key") == key and saved.get("compiler")
                    and saved["compiler"] == _object32(key, folder, prefix, cc, env)
                    and saved.get("object") == buildcache.content_hash(obj)
                    and isinstance(saved.get("parts"), int) and saved["parts"] > 0):
                buildcache.still_used()
                os.utime(obj)  # record32 checks that the verified object follows its headers
                return None, f"{name}: up to date", saved["parts"]
        except (OSError, ValueError, KeyError):
            pass
    for stale in (Path(obj), Path(stamp), proof):
        stale.unlink(missing_ok=True)
    for old in Path(folder).glob(prefix + "_*.c"):
        old.unlink()
    if key:
        cs = _restore("lift32", key, folder, prefix, {})
        if cs:
            return cs, f"{name}: reused translation", len(cs)
    result = subprocess.run([sys.executable, "-I", "-B", str(ROOT / "pe2mac/lift_a64.py"),
                             path, prefix, folder, "--base", hex(base)], capture_output=True, text=True)
    if result.returncode:
        return None, f"LIFT FAILED {path}\n{result.stderr[-3000:]}", 0
    cs = sorted(str(c) for c in Path(folder).glob(prefix + "_*.c"))
    if key and cs:
        _store("lift32", key, folder, prefix, cs, {})
    return cs, result.stdout.strip(), len(cs)


def combined32(path, prefix, base, folder, obj, cc, env, count):
    if not buildcache.root(): return
    key = translation_key(32, path, prefix, base)
    compiler = _object32(key, folder, prefix, cc, env)
    if compiler:
        proof = dict(key=key, compiler=compiler, object=buildcache.content_hash(obj), parts=count)
        (Path(folder) / "combined.json").write_text(json.dumps(proof))
