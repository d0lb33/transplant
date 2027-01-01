#!/usr/bin/env python3
"""Takes what Transplant needs out of Apple's package for the Metal Shader Converter, for this folder. A copy of the app that is built
from source needs this once for games with Direct3D 11 and 12. Releases get the library from a private repository (share.sh).

  update.py <Metal_Shader_Converter_3.0.pkg>          from https://developer.apple.com/download/all/?q=metal%20shader%20converter
  update.py --library <the package>                   only the library. bundle.py does this with a package in build/parts

Section 2B of Apple's license lets developers distribute the package's dynamic library for converting shaders, so it is in the app. It is
not for this repository: Git ignores it. Nothing else of the package may be in either, such as the command line tool and the headers.
Read the license of a new version first, above all of a beta.

  libmetalirconverter.dylib.xz    Apple's library as it is in the package, the half for Apple silicon, with Apple's signature
  conv12                          Transplant's own program that calls it, from tools/msc12/conv12.c, which needs the headers to compile
  *.rtf                           Apple's license and acknowledgements
  made.json                       what these were made from. bundle.py stops when conv12.c has changed since"""
import hashlib
import json
import lzma
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
SOURCE = HERE.parents[2] / "tools/msc12/conv12.c"


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main(package, library=False):
    signed = subprocess.run(["/usr/sbin/pkgutil", "--check-signature", package], capture_output=True, text=True).stdout
    if "signed Apple Software" not in signed:
        sys.exit(f"{package} is not signed by Apple")
    with tempfile.TemporaryDirectory() as tmp:
        open_, thin = Path(tmp) / "package", Path(tmp) / "libmetalirconverter.dylib"
        subprocess.run(["/usr/sbin/pkgutil", "--expand-full", package, open_], check=True)
        local = next(open_.glob("*/Payload/usr/local"))
        subprocess.run(["/usr/bin/lipo", local / "lib" / thin.name, "-thin", "arm64", "-output", thin], check=True)
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", thin], check=True)
        (HERE / "libmetalirconverter.dylib.xz").write_bytes(lzma.compress(thin.read_bytes(), preset=9 | lzma.PRESET_EXTREME))
        if library:
            return
        subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-arch", "arm64", "-mmacosx-version-min=13.0", "-O2", "-w", f"-I{local / 'include'}", "-o", HERE / "conv12",
                        SOURCE, f"-L{local / 'lib'}", "-lmetalirconverter", "-Wl,-rpath,@executable_path/../lib", "-Wl,-headerpad_max_install_names"], check=True)
        shutil.copyfile(open_ / "Resources/English.lproj/License.rtf", HERE / "License.rtf")
        shutil.copyfile(local / "include/metal_irconverter/Acknowledgements.rtf", HERE / "Acknowledgements.rtf")
        made = {"package": Path(package).name, "package_sha256": sha(package), "library_sha256": sha(thin), "conv12_source_sha256": sha(SOURCE)}
    (HERE / "made.json").write_text(json.dumps(made, indent=1) + "\n")


if __name__ == "__main__":
    only = sys.argv[1:2] == ["--library"]
    main(os.path.expanduser(sys.argv[-1]), only) if len(sys.argv) == 2 + only else sys.exit(__doc__)
