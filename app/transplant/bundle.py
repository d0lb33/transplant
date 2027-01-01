#!/usr/bin/env python3
"""Puts everything a build needs into Transplant.app, so that the app works without this checkout and without the DAISY app.

  bundle.py <Transplant.app>/Contents/Resources [--with-kit]

  Engine/   the parts of this checkout that a build uses, in the same places as here, because they find each other by them
  Python/   a small Python for Apple silicon with Capstone, which reads the instructions of a program
  Licenses/ what each part is, and its terms

Direct3D 11 and 12 shaders need Apple's Metal Shader Converter. Its license lets an app include its library (section 2B), so save
Apple's package for macOS as build/parts/Metal_Shader_Converter_3.0.pkg, or name it with TRANSPLANT_CONVERTER. Take a finished
version: a beta can have other terms. Without the package the app uses the DAISY app's converter, if that is installed (tools/places.py, part).

Microsoft's C++ libraries are only in a copy that --with-kit makes, which you do not give to others."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
DAISY = Path(os.environ.get("DAISY_APP") or "/Applications/DAISY.app") / "Contents/Resources"
FOLDERS = ("runtime", "w64", "ios", "macios/kit", "pe2mac", "app/transplant/Transplant.icon", "games/mac", "tools/oodle", "tools/msc12",
           "tools/unity_patches", "tools/unity_autogen")
# m32/shim/plugipc.h: w64/plugwin.h includes it
FILES = ("m32/shim/plugipc.h", "LICENSE", "tools/apiargs.json.gz", "tools/pack_blocks.c", "tools/d3d9_recipes.c", "tools/shtool.c", "tools/tessellate.hlsl",
         "tools/unity_aot.sh")
TOOLS = """port_setup port_config places build build_ios build_jobs build_library buildcache lift_cache guest_parts guest_slices module_places pieces storage sign_masks rebuild_ios guest_archive
fault_rows a64thunks package_ios prepare_pe intake anticheat libraries64 clrmeta variants64 ms_runtime steam_appid steamstub unreal_starter unity_regions unity unity_gen unity_cache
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


def converter(package, engine, terms):
    """The shader tools: Apple's library as it is in Apple's package, conv12 made for it, and Microsoft's compiler."""
    signed = subprocess.run(["/usr/sbin/pkgutil", "--check-signature", package], capture_output=True, text=True).stdout
    if "signed Apple Software" not in signed:
        sys.exit(f"{package} is not signed by Apple")
    kit = engine / "kit/sc"
    with tempfile.TemporaryDirectory() as tmp:
        open_ = Path(tmp) / "package"
        subprocess.run(["/usr/sbin/pkgutil", "--expand-full", package, open_], check=True)
        local = next(open_.glob("*/Payload/usr/local"))
        for name in ("bin", "lib"):
            (kit / name).mkdir(parents=True)
        shutil.copy2(local / "lib/libmetalirconverter.dylib", kit / "lib")
        subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-arch", "arm64", "-mmacosx-version-min=13.0", "-O2", "-w", f"-I{local / 'include'}", "-o", kit / "bin/conv12",
                        ROOT / "tools/msc12/conv12.c", f"-L{local / 'lib'}", "-lmetalirconverter", "-Wl,-rpath,@executable_path/../lib", "-Wl,-headerpad_max_install_names"], check=True)
        shutil.copy2(open_ / "Resources/English.lproj/License.rtf", terms / "Metal Shader Converter.rtf")
        shutil.copy2(local / "include/metal_irconverter/Acknowledgements.rtf", terms / "Metal Shader Converter Acknowledgements.rtf")
    for name in ("bin/dxc", "bin/dxasm", "bin/dxbc2dxil", "lib/libdxcompiler.dylib"):
        shutil.copy2(DAISY / "kit/sc" / name, kit / name)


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

    if not (DAISY / "py/arm64/bin/python3").exists():
        sys.exit(f"bundle.py takes Python, Capstone and 7-Zip from the DAISY app, which is not at {DAISY.parent.parent}. DAISY_APP=<app> names another place")
    shutil.copytree(DAISY / "py/arm64", python, symlinks=True, ignore=SKIP)
    (engine / "bin").mkdir()
    subprocess.run(["/usr/bin/lipo", DAISY / "bin/7zz", "-thin", "arm64", "-output", engine / "bin/7zz"], check=True)
    if args.with_kit:
        for name in ("sys", "sys32"):
            shutil.copytree(DAISY / "kit" / name, engine / "kit" / name, symlinks=True, ignore=SKIP)
    terms.mkdir()
    (terms / "Parts.txt").write_text(PARTS)
    shutil.copy2(ROOT / "LICENSE", terms / "Transplant.txt")
    shutil.copy2(DAISY / "bin/7zz-License.txt", terms / "7-Zip.txt")
    if (DAISY / "bin/upx").is_file():
        shutil.copy2(DAISY / "bin/upx", engine / "bin/upx")
        for notice in ("upx-COPYING", "upx-LICENSE"):
            shutil.copy2(DAISY / "bin" / notice, terms / notice)
        with (terms / "Parts.txt").open("a") as parts:
            parts.write("\nUPX  https://upx.github.io/  GPL (upx-COPYING, upx-LICENSE). A separate program.\n")
    package = Path(os.environ.get("TRANSPLANT_CONVERTER") or ROOT / "build/parts/Metal_Shader_Converter_3.0.pkg")
    if package.is_file():
        converter(package, engine, terms)
    else:
        print(f"NOTE: {package.name} is not in {package.parent}, so this app needs the DAISY app for some Direct3D 11 and 12 games (docs/RELEASE.md)")
    # what a build starts first has to work from here, with this Python and nothing else
    r = subprocess.run([python / "bin/python3", "-I", "-B", engine / "tools/port_setup.py", "--help"], capture_output=True, text=True, env={"PATH": "/usr/bin:/bin", "HOME": os.environ["HOME"]})
    if r.returncode:
        sys.exit(f"The copy does not run by itself:\n{r.stderr[-2000:]}")


if __name__ == "__main__":
    main()
