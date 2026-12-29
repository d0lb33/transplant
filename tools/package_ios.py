#!/usr/bin/env python3
"""Verify and archive an unsigned DAISY iOS Release build. Requires Python 3.11+ and Xcode."""
import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import game_data  # noqa: E402


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def inventory(root):
    require(root.is_dir(), f"Missing folder {root}")
    files = {}
    for path in root.rglob("*"):
        require(not path.is_symlink(), f"Review symlink before packaging {path}")
        if path.is_file():
            files[path.relative_to(root)] = path.stat().st_size
        else:
            require(path.is_dir(), f"Unsupported file {path}")
    return files


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("game", type=Path, nargs="?", help="Staged data directory used for this build")
    parser.add_argument("ipa", type=Path, help="New .ipa outside the app and game directories")
    parser.add_argument("--no-game", action="store_true", help="The app takes its games on the device (tools/build_library.py)")
    parser.add_argument("--symbols", action="store_true", help="Preserve the matching executable and dSYM beside the IPA")
    args = parser.parse_args()
    require(sys.version_info >= (3, 11), "Use Python 3.11 or newer")
    require(not args.ipa.is_symlink(), "Do not export to a symlink")
    require(args.no_game != bool(args.game), "Give the staged game folder, or --no-game")
    app, ipa, game = args.app.resolve(), args.ipa.resolve(), args.game and args.game.resolve()
    require(app.suffix == ".app" and ipa.suffix == ".ipa", "Expected a .app and a .ipa")
    require(not any(ipa.is_relative_to(p) for p in (app, game) if p), "Use a separate output location")
    checksum = Path(str(ipa) + ".sha256")
    symbols = Path(str(ipa) + ".symbols")
    require(not any(os.path.lexists(p) for p in (ipa, checksum, symbols)), "Archive or sidecar already exists")
    ipa.parent.mkdir(parents=True, exist_ok=True)
    plist = plistlib.loads((app / "Info.plist").read_bytes())
    require(plist["CFBundleSupportedPlatforms"] == ["iPhoneOS"], "Use a device build")
    exe = app / plist["CFBundleExecutable"]
    require(exe.parent == app and exe.is_file() and os.access(exe, os.X_OK), "Check main executable")
    archs = subprocess.check_output(["xcrun", "lipo", "-archs", exe], text=True)
    build = subprocess.check_output(["xcrun", "vtool", "-show-build", exe], text=True)
    require("arm64" in archs.split() and any(line.split() == ["platform", "IOS"]
            for line in build.splitlines()), "Expected iOS arm64")
    require(not any((app / n).exists() for n in ("_CodeSignature", "embedded.mobileprovision")),
            "Use the unsigned Release-iphoneos product")
    sig = subprocess.run(["codesign", "-d", exe], capture_output=True, text=True)
    require(sig.returncode and "not signed at all" in sig.stderr, "Cannot confirm an unsigned binary")
    listed = app / game_data.MANIFEST
    if args.no_game:
        require(not listed.exists() and not (app / "data").exists(), "This app has a game in it")
    elif listed.exists():
        require(not (app / "data").exists(), "The app both lists and bundles game files. Build in a fresh directory")
        game_data.check_manifest(listed, game)
    else:
        require(inventory(game) == inventory(app / "data"), "Staged and bundled data names or sizes differ")
    files = inventory(app)
    if args.symbols:
        dsym = Path(str(app) + ".dSYM")

        def arm64_uuid(binary):
            report = subprocess.check_output(["xcrun", "dwarfdump", "--uuid", binary], text=True)
            ids = [line.split()[1] for line in report.splitlines() if "(arm64)" in line]
            require(len(ids) == 1, f"Missing or ambiguous arm64 UUID for {binary}")
            return ids[0]

        uuid = arm64_uuid(exe)
        require(uuid == arm64_uuid(dsym), "dSYM UUID does not match executable")
        # a launcher in front of the game is a library of its own (tools/build_ios.py --launcher)
        libs = [(lib, app.parent / (lib.name + ".dSYM")) for lib in sorted((app / "Frameworks").glob("*.dylib"))]
        for lib, its in libs:
            require(arm64_uuid(lib) == arm64_uuid(its), f"dSYM UUID does not match {lib.name}")
    prefix = f"Payload/{app.name}/"
    print(plist["CFBundleIdentifier"], plist["UIDeviceFamily"], plist["MinimumOSVersion"])
    with tempfile.TemporaryDirectory(dir=ipa.parent) as tmp:
        part = Path(tmp) / "candidate.zip"
        with zipfile.ZipFile(part, "w", allowZip64=True) as z:
            z.mkdir("Payload/", mode=0o755)
            z.mkdir(prefix, mode=0o755)
            for path in sorted(app.rglob("*")):
                name = prefix + path.relative_to(app).as_posix()
                if path.is_dir():
                    z.mkdir(name + "/", mode=0o755)
                else:
                    # Large game archives do not shrink. Translated code shrinks to about a third.
                    stored = path != exe and path.suffix != ".dylib" and path.stat().st_size > (16 << 20)
                    method = zipfile.ZIP_STORED if stored else zipfile.ZIP_DEFLATED
                    z.write(path, name, compress_type=method, compresslevel=1)
        with zipfile.ZipFile(part) as z:
            require(len(z.namelist()) == len(set(z.namelist())), "Duplicate archive entry")
            require({i.filename: i.file_size for i in z.infolist() if not i.is_dir()} ==
                    {prefix + p.as_posix(): size for p, size in files.items()}, "Archive contents differ")
            require((z.getinfo(prefix + exe.name).external_attr >> 16) & 0o111, "Lost execute bit")
            require(z.testzip() is None, "Archive CRC validation failed")
        with part.open("rb") as f:
            digest = hashlib.file_digest(f, "sha256").hexdigest()
        manifest = Path(tmp) / "checksum"
        manifest.write_text(f"{digest}  {ipa.name}\n", encoding="utf-8")
        # Publish the archive last. Never replace a previous build.
        os.link(manifest, checksum)
        created = False
        try:
            if args.symbols:
                symbols.mkdir()
                created = True
                shutil.copytree(dsym, symbols / dsym.name)
                shutil.copy2(exe, symbols / exe.name)
                (symbols / "UUID.txt").write_text(uuid + "\n")
                for lib, its in libs:
                    shutil.copytree(its, symbols / its.name)
                    shutil.copy2(lib, symbols / lib.name)
            os.link(part, ipa)
        except BaseException:
            checksum.unlink()
            if created:
                shutil.rmtree(symbols)
            raise
    print(f"{digest}  {ipa}")
    if args.symbols:
        print(f"arm64 {uuid}  {symbols}")


if __name__ == "__main__":
    main()
