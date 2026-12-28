#!/usr/bin/env python3
"""Puts everything a build needs into Transplant.app, so that the app works without this checkout and without the DAISY app.

  bundle.py <Transplant.app>/Contents/Resources [--with-kit]

  Engine/   the parts of this checkout that a build uses, in the same places as here, because they find each other by them
  Python/   a small Python for Apple silicon with Capstone, which reads the instructions of a program
  Licenses/ what each part is, and its terms

Apple's shader converter and Microsoft's libraries have terms of their own, so only --with-kit takes them along, for a copy that
you do not give to others. Without them the app uses those of the DAISY app, if that is installed (tools/places.py, part)."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
DAISY = Path(os.environ.get("DAISY_APP") or "/Applications/DAISY.app") / "Contents/Resources"
FOLDERS = ("runtime", "w64", "ios", "macios/kit", "pe2mac", "app/transplant/Transplant.icon", "games/mac", "tools/oodle", "tools/msc12")
# m32/shim/plugipc.h: w64/plugwin.h includes it
FILES = ("m32/shim/plugipc.h", "LICENSE", "tools/apiargs.json.gz", "tools/pack_blocks.c", "tools/d3d9_recipes.c", "tools/shtool.c")
TOOLS = """port_setup port_config places build build_ios build_jobs build_library buildcache lift_cache sign_masks rebuild_ios guest_archive
fault_rows a64thunks package_ios intake anticheat libraries64 variants64 ms_runtime steam_appid steamstub unreal_starter unity_regions
game_data game_kept game_place movies find_d3d9_shaders ios_shaderlib find_d3d11_shaders unity_shaders build_dx11lib dx12_shaders dx12_merged
dx12_library dx12_own convert_learned_stages gsmerge stagemerge unreal_archives dxil_kit steam_ios_helper steam_ios_wifi steam_sdk gen_steam
bring mac_port mac_image build_m64 m64sigs cxx_kit perf_report""".split()
SKIP = shutil.ignore_patterns("__pycache__", "*.pyc", "*.o", ".DS_Store", "steam_gen.h", "steam_widths.h", "steam_answers.h", "steam_structs.h", "steam_tables.commit")
PARTS = """Transplant is a fork of DAISY by NullMoth Systems, under the PolyForm Noncommercial License 1.0.0 (Transplant.txt).
Required Notice: Copyright (c) 2026 NullMoth Systems (https://nullmothsystems.com)

Python       https://www.python.org            PSF License. Built by the python-build-standalone project
Capstone     https://www.capstone-engine.org   BSD 3-Clause License
7-Zip        https://www.7-zip.org             LGPL 2.1 or later, with the unRAR restriction (7-Zip.txt). A separate program
.NET wmpn    https://github.com/dotnet         MIT License (Engine/w64/wmpn/LICENSE.TXT)
API numbers  https://www.winehq.org            how many arguments Windows functions take, from Wine's .spec files
"""


def version():
    git = ["git", "-C", str(ROOT)]
    commit = subprocess.run([*git, "log", "-1", "--format=%h %cs"], capture_output=True, text=True).stdout.strip()
    changed = subprocess.run([*git, "status", "--porcelain", "--untracked-files=no"], capture_output=True, text=True).stdout.strip()
    return (commit or "unknown") + (" with local changes" if changed else "")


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
        for name in ("sc", "sys", "sys32"):
            shutil.copytree(DAISY / "kit" / name, engine / "kit" / name, symlinks=True, ignore=SKIP)
    terms.mkdir()
    (terms / "Parts.txt").write_text(PARTS)
    shutil.copy2(ROOT / "LICENSE", terms / "Transplant.txt")
    shutil.copy2(DAISY / "bin/7zz-License.txt", terms / "7-Zip.txt")
    # what a build starts first has to work from here, with this Python and nothing else
    r = subprocess.run([python / "bin/python3", "-I", "-B", engine / "tools/port_setup.py", "--help"], capture_output=True, text=True, env={"PATH": "/usr/bin:/bin", "HOME": os.environ["HOME"]})
    if r.returncode:
        sys.exit(f"The copy does not run by itself:\n{r.stderr[-2000:]}")


if __name__ == "__main__":
    main()
