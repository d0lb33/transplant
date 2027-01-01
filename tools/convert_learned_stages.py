#!/usr/bin/env python3
"""Prepare Metal resources from a Mac w64 learn folder without rebuilding the executable.

A Mac run records only the stage combinations it drew with. --stages, a folder from tools/unity_shaders.py, adds every
other combination of the same shaders, with the vertex layouts that were recorded for them."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import places  # noqa: E402


# Apple's converter's numbers for the systems. It has none for Mac Catalyst, which loads what is made for iOS.
OS = {"iphoneos": "1", "iphonesimulator": "3", "maccatalyst": "1"}
SETTINGS = Path(__file__).with_name("msc12") / "target_os.c"


NO_CONVERTER = ("Apple's shader converter is missing, so what the game draws with its Direct3D 12 shaders will not be shown. "
                "Download Transplant again. For a copy made from source, docs/RELEASE.md says how to add it")
NO_MERGER = ("Microsoft's shader tools are missing, so what the game draws with geometry and tessellation shaders will not be shown. "
             "Download Transplant again. For a copy made from source, docs/RELEASE.md says how to add it")


def fnv(b):
    h = 0xcbf29ce484222325
    for x in b:
        h = (h ^ x) * 0x100000001b3 & 0xffffffffffffffff
    return h


def outputs(path, kind):
    """The stage's signature as (name, index, register) of what it hands on ("osgn") or takes ("isgn")."""
    import dxbc
    return {(e["name"].upper(), e["idx"], e["reg"]) for e in getattr(dxbc.Shader(path.read_bytes()), kind)}


def complete(scratch, stages):
    """Requests for the vertex and geometry shader pairs no run drew with. The name is the hash of the request's text,
    as w64/d3d12.h merged12 writes it."""
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "pe2mac"))
    seen = [(p.read_text(), p.stem.split("_")[1]) for p in sorted(scratch.glob("*.reqx"))]
    added, without = 0, 0
    for group in json.loads((stages / "stages.json").read_text()):
        kinds = {k: [n[3:] for n in group if n[:2] == k] for k in ("vs", "gs", "ps", "hs")}
        layouts = {(t.split("\n", 1)[1], rs) for t, rs in seen if t.split()[0] in kinds["vs"]}
        if not layouts or kinds["hs"]:
            without += 1
            continue
        for gs in kinds["gs"]:
            want = outputs(stages / f"gs_{gs}.dxbc", "isgn")
            for vs in kinds["vs"]:
                if outputs(stages / f"vs_{vs}.dxbc", "osgn") != want:
                    continue
                for layout, rs in layouts:
                    text = f"{vs} {gs} - - 0\n{layout}"
                    req = scratch / f"{fnv(text.encode()):016x}_{rs}.reqx"
                    if not req.exists():
                        req.write_text(text)
                        added += 1
        for name in group:
            dxc = scratch / f"{name[3:]}.dxc"
            if not dxc.exists():
                shutil.copyfile(stages / f"{name}.dxbc", dxc)
        for ps in kinds["ps"]:
            for _, rs in layouts:
                (scratch / f"ps_{ps}_{rs}.req").touch()
    print(f"{added} stage combinations added, {without} shaders without a recorded vertex layout")


def converter(folder, env, sdk, min_ios="18.0.0"):
    """env for a conv12 that makes shaders for sdk, with the settings of tools/msc12/target_os.c, which is built in folder"""
    swap = Path(folder) / "target_os.dylib"
    subprocess.run(["clang", "-arch", "arm64", "-arch", "x86_64", "-dynamiclib", "-undefined", "dynamic_lookup",
                    "-o", swap, SETTINGS], check=True)
    return {**env, "DYLD_INSERT_LIBRARIES": str(swap), **({"DAISY_SC_OS": OS[sdk], "DAISY_SC_MIN": min_ios} if sdk != "macosx" else {})}


def drop_old(stages):
    """Remove what was converted with other settings, so that the build makes it again."""
    note, now = stages / "converter.txt", hashlib.sha256(SETTINGS.read_bytes()).hexdigest()
    if stages.is_dir() and (not note.is_file() or note.read_text() != now):
        for path in stages.iterdir():
            if path.suffix in (".metallib", ".json", ".pull"):
                path.unlink()
        note.write_text(now)


def keep_new(output, stages):
    """What convert made goes to the shaders of the app."""
    stages.mkdir(parents=True, exist_ok=True)
    (stages / "converter.txt").write_text(hashlib.sha256(SETTINGS.read_bytes()).hexdigest())
    for path in output.iterdir():
        path.replace(stages / path.name)


def convert(learn, output, kit, sdk="macosx", min_ios="18.0", stages=None):
    if output.exists():
        raise SystemExit(f"Choose a fresh output directory. Already exists: {output}")
    files = [p for p in learn.iterdir() if p.is_file() and p.suffix in
             {".dxc", ".rts", ".req", ".reqg", ".reqx", ".reqm"}]
    if not any(p.suffix.startswith(".req") for p in files):
        raise SystemExit(f"No recorded Direct3D stage requests in {learn}")
    env = os.environ.copy()

    def there(tools):
        return all([Path(env.setdefault("DAISY_" + name, str(kit / path))).is_file() for name, path in tools.items()])
    if not there({"CONV12": "bin/conv12"}) or not ("DAISY_CONV12" in os.environ or (kit / "lib/libmetalirconverter.dylib").is_file()):
        raise SystemExit(NO_CONVERTER)
    # Only stages that become one, and Direct3D 11 bytecode, go through Microsoft's tools (gsmerge.py)
    old = any(p.suffix in (".reqg", ".reqx", ".reqm") or p.suffix == ".dxc" and b"DXIL" not in p.read_bytes() for p in files)
    if not there({"DXC": "bin/dxc", "DXASM": "bin/dxasm", "DXBC2DXIL": "bin/dxbc2dxil", "DXLIB": "lib/libdxcompiler.dylib"}) and (old or stages):
        raise SystemExit(NO_MERGER)
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        scratch = Path(tmp)
        # gsmerge rewrites DXBC inputs in place. Never pass the live capture.
        for path in files:
            shutil.copyfile(path, scratch / path.name)
        out = scratch / "out"
        out.mkdir()
        if stages:
            complete(scratch, stages)
        conv = converter(scratch, env, sdk, ".".join((min_ios.split(".") + ["0", "0"])[:3]))
        subprocess.run([sys.executable, "-I", "-B", Path(__file__).with_name("gsmerge.py"), scratch],
                       env=env, check=True)
        subprocess.run([env["DAISY_CONV12"], scratch, out], env=conv, check=True)
        libraries = list(out.glob("*.metallib"))
        if not libraries:
            raise SystemExit("No Metal libraries produced")
        for lib in libraries:
            if not lib.stat().st_size or not json.loads(lib.with_suffix(".json").read_bytes()).get("EntryPoint"):
                raise SystemExit(f"Incomplete Metal function: {lib.name}")
            if lib.name.startswith("vx_") and not lib.with_suffix(".pull").is_file():
                raise SystemExit(f"Missing vertex layout: {lib.name}")
        for req in scratch.glob("*.reqx"):
            if (out / f"vx_{req.stem}.metallib").exists():
                continue
            # A passthrough GS can be folded directly into the vertex stage.
            vs, gs, *_ = req.read_text().splitlines()[0].split()
            if gs != "-" and not gs.startswith("p"):
                folded = ((int(vs, 16) * 31) % (1 << 64)) ^ int(gs, 16)
                rs = req.stem.split("_")[-1]
                if (out / f"vs_{folded:016x}_{rs}.metallib").exists():
                    continue
            raise SystemExit(f"Unresolved geometry or tessellation request: {req.name}")
        out.rename(output)
        print(f"Prepared {len(libraries)} Metal libraries in {output}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("learn", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--kit", type=Path, default=places.part("kit/sc"), help="Folder with bin and lib of the shader tools")
    parser.add_argument("--sdk", choices=["macosx", *OS], default="macosx")
    parser.add_argument("--min-ios", default="18.0")
    parser.add_argument("--stages", type=Path, help="Folder from tools/unity_shaders.py")
    args = parser.parse_args()
    convert(args.learn.resolve(), args.output.absolute(), args.kit.resolve(), args.sdk, args.min_ios, args.stages)
