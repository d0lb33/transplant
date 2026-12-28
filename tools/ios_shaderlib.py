"""Compile a DAISY D3D9 recipe directory into a device, simulator or Mac Catalyst Metal library."""
import argparse
import concurrent.futures
import hashlib
import os
from pathlib import Path
import subprocess
import tempfile


def build(recipes, out, target, workers, sdk="iphoneos"):
    """The compiled shaders stay beside the library, in <name>-air, so the next build compiles only new ones."""
    triple = "air64-apple-ios" + target + {"iphonesimulator": "-simulator", "maccatalyst": "-macabi"}.get(sdk, "")
    xcrun = "macosx" if sdk == "maccatalyst" else sdk
    # a number too large for a texture becomes its format's largest, as in Direct3D. A Mac does that by itself, iOS would store infinity
    rounds = [] if sdk == "maccatalyst" else ["-ftexture-write-rounding-mode=rtz"]
    root = Path(__file__).resolve().parents[1]
    files = sorted(recipes.glob("*.recipe"))
    if not files:
        raise SystemExit("No D3D9 recipes found")
    out.parent.mkdir(parents=True, exist_ok=True)
    sources = [Path(__file__)] + [root / f for f in ("tools/shtool.c", "runtime/d3d9_shader.c", "runtime/d3d9_shader.h", "runtime/d3d9_ff.c")]
    metal = subprocess.run(["xcrun", "-sdk", xcrun, "metal", "--version"], capture_output=True, text=True).stdout
    made_by = hashlib.sha256(b"".join(f.read_bytes() for f in sources) + (triple + metal).encode()).digest()
    kept = out.parent / (out.stem + "-air")
    kept.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out.parent) as tmp:
        tmp = Path(tmp)
        tool = tmp / "shtool"
        subprocess.run(["clang", "-O1", "-w", "-DDAISY_BUILDER", "-o", tool,
                        root / "tools/shtool.c", root / "runtime/d3d9_shader.c",
                        root / "runtime/d3d9_ff.c"], check=True)

        def compile_one(recipe):
            name = recipe.stem
            air = kept / f"{name}-{hashlib.sha256(made_by + recipe.read_bytes()).hexdigest()[:20]}.air"
            if air.exists():
                return air
            src, part = tmp / (name + ".metal"), tmp / (name + ".air")
            for cmd in ([tool, recipe, src, name],
                        ["xcrun", "-sdk", xcrun, "metal", "-target", triple,
                         "-fno-fast-math", *rounds, "-w", "-c", src, "-o", part]):
                result = subprocess.run(cmd, capture_output=True, text=True)
                if result.returncode:
                    print(name, result.stderr[:500], flush=True)
                    return None
            os.replace(part, air)
            return air

        print(f"Compiling {len(files)} D3D9 shaders for {sdk} {target}", flush=True)
        with concurrent.futures.ThreadPoolExecutor(workers) as pool:
            airs = []
            for i, obj in enumerate(pool.map(compile_one, files), 1):
                if obj:
                    airs.append(obj)
                if i % 200 == 0:
                    print(f"{i}/{len(files)} processed, {i - len(airs)} failed", flush=True)
        if not airs:
            raise SystemExit("No shader compiled")
        if len(airs) != len(files):          # one the program loads but may never draw with is no reason to have no app
            print(f"{len(files) - len(airs)} of {len(files)} shaders failed and are left out. What draws with them is not shown", flush=True)
        # Relative paths keep long input lists under the system argument limit.
        result = tmp / "shaders.metallib"
        subprocess.run(["xcrun", "-sdk", xcrun, "metallib", "-o", result.resolve(),
                        *(f.name for f in airs)], cwd=kept, check=True)
        for old in set(kept.glob("*.air")) - set(airs):
            old.unlink()
        os.replace(result, out)
        print(f"Built {out} with {len(airs)} shaders")


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("recipes", type=Path)
    p.add_argument("out", type=Path)
    p.add_argument("--min-ios", default="18.0")
    p.add_argument("--sdk", choices=["iphoneos", "iphonesimulator", "maccatalyst"], default="iphoneos")
    p.add_argument("--jobs", default=max(2, min(12, (os.cpu_count() or 4) - 2)), type=int)
    args = p.parse_args()
    build(args.recipes, args.out, args.min_ios, args.jobs, args.sdk)
