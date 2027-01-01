#!/usr/bin/env python3
"""Puts everything a build needs into Transplant.app, so that the app works without this checkout and without the DAISY app.

  bundle.py <Transplant.app>/Contents/Resources [--with-kit]

  Engine/   the parts of this checkout that a build uses, in the same places as here, because they find each other by them
  Python/   a small Python for Apple silicon with Capstone, which reads the instructions of a program
  Licenses/ what each part is, and its terms

Python, Capstone, 7-Zip, UPX and Microsoft's shader compiler come from the DAISY app: the installed one (DAISY_APP names another
place), else its release from GitHub, which is fetched once into build/parts and has to have the checksum from here.

Direct3D 11 and 12 shaders need the library of Apple's Metal Shader Converter, in the converter folder. It is not in
this repository: converter/update.py takes it out of Apple's package. Without it the app is made for other games only, and a release stops.

Microsoft's C++ libraries are only in a copy that --with-kit makes, which you do not give to others."""
import argparse
import hashlib
import json
import lzma
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
DAISY = Path(os.environ.get("DAISY_APP") or "/Applications/DAISY.app") / "Contents/Resources"
RELEASE = ("https://github.com/nullmoth/daisy/releases/download/v1.3/DAISY.zip", 97425403, "e5fb2659d94db4a473eac02fbc589965631ef1f6595664c22aa909e615075cac")
CONVERTER = ROOT / "app/transplant/converter"
FOLDERS = ("runtime", "w64", "ios", "macios/kit", "pe2mac", "app/transplant/Transplant.icon", "games/mac", "tools/oodle", "tools/msc12",
           "tools/unity_patches", "tools/unity_autogen")
# m32/shim/plugipc.h: w64/plugwin.h includes it
FILES = ("m32/shim/plugipc.h", "LICENSE", "tools/apiargs.json.gz", "tools/pack_blocks.c", "tools/d3d9_recipes.c", "tools/shtool.c", "tools/tessellate.hlsl",
         "tools/unity_aot.sh")
TOOLS = """port_setup port_config places build build_ios build_jobs build_library buildcache lift_cache guest_parts guest_slices module_places pieces storage sign_masks rebuild_ios guest_archive
fault_rows a64thunks package_ios prepare_pe intake anticheat libraries64 clrmeta variants64 ms_runtime ms_download steam_appid steamstub unreal_starter unity_regions unity unity_gen unity_cache
game_data game_kept game_place movies find_d3d9_shaders ios_shaderlib find_d3d11_shaders unity_shaders build_dx11lib dx12_shaders dx12_merged geometry
dx12_library dx12_own convert_learned_stages gsmerge stagemerge unreal_archives dxil_kit steam_ios_helper steam_ios_wifi steam_sdk gen_steam
bring mac_port mac_image build_m64 m64sigs cxx_kit perf_report exeicon""".split()
SKIP = shutil.ignore_patterns("__pycache__", "*.pyc", "*.o", ".DS_Store", "steam_gen.h", "steam_widths.h", "steam_answers.h", "steam_structs.h", "steam_tables.commit")
PARTS = """Transplant is a fork of DAISY by NullMoth Systems, under the PolyForm Noncommercial License 1.0.0 (Transplant.txt).
Required Notice: Copyright (c) 2026 NullMoth Systems (https://nullmothsystems.com)

Python       https://www.python.org            PSF License. Built by the python-build-standalone project
Capstone     https://www.capstone-engine.org   BSD 3-Clause License
7-Zip        https://www.7-zip.org             LGPL 2.1 or later, with the unRAR restriction (7-Zip.txt). A separate program
.NET wmpn    https://github.com/dotnet         MIT License (Engine/w64/wmpn/LICENSE.TXT)
DirectX Shader Compiler, with dxbc2dxil   https://github.com/microsoft/DirectXShaderCompiler
             University of Illinois/NCSA License. Its text is in Metal Shader Converter Acknowledgements.rtf
Metal Shader Converter   https://developer.apple.com/metal/shader-converter
             Apple's license (Metal Shader Converter.rtf). Only its library, for converting shaders
API numbers  https://www.winehq.org            how many arguments Windows functions take, from Wine's .spec files
"""


def version():
    git = ["git", "-C", str(ROOT)]
    commit = subprocess.run([*git, "log", "-1", "--format=%h %cs"], capture_output=True, text=True).stdout.strip()
    changed = subprocess.run([*git, "status", "--porcelain", "--untracked-files=no"], capture_output=True, text=True).stdout.strip()
    return (commit or "unknown") + (" with local changes" if changed else "")


def daisy():
    """Resources of the DAISY app."""
    release = os.environ.get("TRANSPLANT_BUILD")        # always has the same parts, whichever Mac makes it
    if (DAISY / "py/arm64/bin/python3").exists() and not release:
        return DAISY
    if os.environ.get("DAISY_APP") and not release:
        sys.exit(f"DAISY_APP is {os.environ['DAISY_APP']}, which is not the DAISY app")
    url, size, sha = RELEASE
    parts = ROOT / "build/parts"
    at = parts / f"DAISY-{sha[:8]}"
    if not at.is_dir():
        print(f"Getting {url}", flush=True)
        parts.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=parts, prefix="getting-") as tmp:
            file, out = Path(tmp) / "DAISY.zip", Path(tmp) / "out"
            subprocess.run(["/usr/bin/curl", "-fsSL", "--retry", "3", "--proto", "=https", "--max-filesize", str(size), "-o", file, url], check=True)
            with file.open("rb") as f:
                if hashlib.file_digest(f, "sha256").hexdigest() != sha:
                    sys.exit(f"{url} is not the file it should be")
            subprocess.run(["/usr/bin/ditto", "-xk", file, out], check=True)
            out.rename(at)
    return at / "DAISY.app/Contents/Resources"


def converter(engine, terms, parts):
    """The shader tools: Apple's library as Apple signed it, conv12 made for it, and Microsoft's compiler."""
    made = json.loads((CONVERTER / "made.json").read_text())
    if hashlib.sha256((ROOT / "tools/msc12/conv12.c").read_bytes()).hexdigest() != made["conv12_source_sha256"]:
        sys.exit("tools/msc12/conv12.c has changed since app/transplant/converter/conv12 was made from it. Run update.py there")
    packed, package = CONVERTER / "libmetalirconverter.dylib.xz", ROOT / "build/parts" / made["package"]
    if not packed.is_file() and package.is_file() and hashlib.sha256(package.read_bytes()).hexdigest() == made["package_sha256"]:
        subprocess.run([sys.executable, CONVERTER / "update.py", "--library", package], check=True)
    if not packed.is_file():
        why = "Apple's shader converter is not in app/transplant/converter. docs/RELEASE.md (The shader converter) says how to get it"
        if os.environ.get("TRANSPLANT_BUILD"):
            sys.exit(f"{why}. A release needs it")
        print(f"NOTE: {why}. This app builds games with Direct3D 9 and older, but not most with Direct3D 11 and 12", flush=True)
        return
    try:
        library = lzma.decompress(packed.read_bytes())
    except (lzma.LZMAError, EOFError):
        library = b""
    if hashlib.sha256(library).hexdigest() != made["library_sha256"]:
        sys.exit("The library in app/transplant/converter is not the one that made.json names")
    kit = engine / "kit/sc"
    for name in ("bin", "lib"):
        (kit / name).mkdir(parents=True)
    (kit / "lib/libmetalirconverter.dylib").write_bytes(library)
    (kit / "lib/libmetalirconverter.dylib").chmod(0o755)
    shutil.copy2(CONVERTER / "conv12", kit / "bin")
    shutil.copy2(CONVERTER / "License.rtf", terms / "Metal Shader Converter.rtf")
    shutil.copy2(CONVERTER / "Acknowledgements.rtf", terms / "Metal Shader Converter Acknowledgements.rtf")
    for name in ("bin/dxc", "bin/dxasm", "bin/dxbc2dxil", "lib/libdxcompiler.dylib"):
        shutil.copy2(parts / "kit/sc" / name, kit / name)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("resources", type=Path)
    p.add_argument("--with-kit", action="store_true")
    args = p.parse_args()
    engine, python, terms = (args.resources / n for n in ("Engine", "Python", "Licenses"))
    for old in (engine, python, terms):
        shutil.rmtree(old, ignore_errors=True)
    for name in FOLDERS:
        shutil.copytree(ROOT / name, engine / name, ignore=SKIP)
    for path in [ROOT / f for f in FILES] + [ROOT / f"tools/{t}.py" for t in TOOLS] + sorted((ROOT / "games").glob("*.args")):
        to = engine / path.relative_to(ROOT)
        to.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, to)
    if (ROOT / "games/sample").is_dir():
        shutil.copytree(ROOT / "games/sample", engine / "games/sample", ignore=SKIP)
    (engine / "version.txt").write_text(version() + "\n")

    parts = daisy()
    shutil.copytree(parts / "py/arm64", python, symlinks=True, ignore=SKIP)
    (engine / "bin").mkdir()
    subprocess.run(["/usr/bin/lipo", parts / "bin/7zz", "-thin", "arm64", "-output", engine / "bin/7zz"], check=True)
    if args.with_kit:
        for name in ("sys", "sys32"):
            shutil.copytree(parts / "kit" / name, engine / "kit" / name, symlinks=True, ignore=SKIP)
    terms.mkdir()
    (terms / "Parts.txt").write_text(PARTS)
    shutil.copy2(ROOT / "LICENSE", terms / "Transplant.txt")
    shutil.copy2(parts / "bin/7zz-License.txt", terms / "7-Zip.txt")
    if (parts / "bin/upx").is_file():
        shutil.copy2(parts / "bin/upx", engine / "bin/upx")
        for notice in ("upx-COPYING", "upx-LICENSE"):
            shutil.copy2(parts / "bin" / notice, terms / notice)
        with (terms / "Parts.txt").open("a") as f:
            f.write("\nUPX  https://upx.github.io/  GPL (upx-COPYING, upx-LICENSE). A separate program.\n")
    converter(engine, terms, parts)
    # what a build starts first has to work from here, with this Python and nothing else
    r = subprocess.run([python / "bin/python3", "-I", "-B", engine / "tools/port_setup.py", "--help"], capture_output=True, text=True, env={"PATH": "/usr/bin:/bin", "HOME": os.environ["HOME"]})
    if r.returncode:
        sys.exit(f"The copy does not run by itself:\n{r.stderr[-2000:]}")


if __name__ == "__main__":
    main()
