"""Inputs and outputs of the ARM64 translator. Compiler inputs are tracked by buildcache.compile_guest."""
import json
import os
from pathlib import Path
import re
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


def lift64(path, pfx, b, src_dir, note="", use_cache=True):
    if str(ROOT) not in sys.path:
        sys.path.insert(0, str(ROOT))
    from pe2mac import lift_a64
    a64_dir = os.path.join(src_dir, f"{pfx}_a64")
    os.makedirs(a64_dir, exist_ok=True)
    cache = None
    # No part of an earlier translation may survive: a module can come out in fewer parts, or have another place in the list.
    for old in Path(a64_dir).glob("*.c"):
        old.unlink()
    if use_cache and buildcache.root():
        cache = translation_key(64, path, pfx, b)
        index = os.path.join(a64_dir, "parts.json")
        if buildcache.get("lift64", cache, {"parts.json": index}):
            try:
                names = json.loads(Path(index).read_text())
            except (ValueError, OSError):
                names = None
            if (isinstance(names, list) and f"{pfx}a.h" in names and f"{pfx}a_map.c" in names
                    and all(isinstance(n, str) and re.fullmatch(re.escape(pfx) + r"a[\w]*\.[ch]", n) for n in names)):
                parts = {n: os.path.join(a64_dir, n) for n in names}
                asm = os.path.join(src_dir, pfx + ".s")
                if buildcache.get("lift64", cache, {**parts, "asm": asm, "image": os.path.join(src_dir, pfx + ".img")}):
                    cs = sorted(f for f in parts.values() if f.endswith(".c"))
                    return pfx, note + os.path.basename(path) + ": reused translation", cs, asm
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
        parts = {p.name: str(p) for p in Path(a64_dir).iterdir() if p.suffix in (".c", ".h")}
        Path(index).write_text(json.dumps(sorted(parts)))
        buildcache.put("lift64", cache, {**parts, "parts.json": index, "asm": asm_path, "image": os.path.join(src_dir, pfx + ".img")})
    return pfx, msg, cs, asm_path
