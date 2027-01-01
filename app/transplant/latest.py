#!/usr/bin/env python3
"""Opens Transplant as this checkout has it now. When something that goes into the app has changed, it builds the app first.

  app/transplant/latest.py              build if needed, then open
  app/transplant/latest.py --build      build if needed, and open nothing. An app that is open goes on, and the next start takes the new one
  app/transplant/latest.py --last       open the last one that was built
  app/transplant/latest.py --install    make /Applications/Transplant Dev.app, which does the first when you open it

It is the app you use, with your own games and settings. build.sh --dev is the one with its own folder. The app is in build/latest/now. A new
one is made in build/latest/next and takes its place when it is whole and the app is closed, so a build that fails changes nothing."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import bundle                                                                                   # noqa: E402

ID = "io.github.d0lb33.transplant"
PLACE = bundle.ROOT / "build/latest"
LAUNCHER = Path("/Applications/Transplant Dev.app")
NOT_IN_IT = {"Snapshot.swift", "Latest.swift", "latest.py", "make_dmg.sh", "icon.py", "release.py", "release_key.sh", "release_key.swift", "update-key.txt", ".DS_Store"}      # of this folder
RUNNING = """ObjC.import('AppKit');
function run(a) {
    const all = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(a[0]), out = [];
    for (let i = 0; i < all.count; i++) {
        const app = all.objectAtIndex(i); out.push(ObjC.unwrap(app.bundleURL.path));
        if (a[1] === 'quit') { app.activateWithOptions(0); app.terminate; }
    }
    return JSON.stringify(out);
}"""


def files():
    """Everything that bundle.py and build.sh put into the app."""
    for name in bundle.FOLDERS + ("games/sample",):
        folder = bundle.ROOT / name
        skipped = {}
        for path in sorted(folder.rglob("*")):
            up = path.parent
            if up not in skipped:
                skipped[up] = bundle.SKIP(str(up), [p.name for p in up.iterdir()])
            if path.is_file() and path.name not in skipped[up] and "__pycache__" not in path.parts:
                yield path
    yield from (bundle.ROOT / f for f in bundle.FILES)
    yield from (bundle.ROOT / f"tools/{t}.py" for t in bundle.TOOLS)
    yield from sorted((bundle.ROOT / "games").glob("*.args"))
    yield from sorted(p for p in HERE.iterdir() if p.is_file() and p.name not in NOT_IN_IT)
    yield from (bundle.CONVERTER / n for n in ("conv12", "made.json", "License.rtf", "Acknowledgements.rtf"))


def made_from():
    """One number for all of it. The parts from outside this checkout count by their size and date."""
    total = hashlib.sha256()
    for path in files():
        total.update(f"{path.relative_to(bundle.ROOT)}\0".encode() + hashlib.sha256(path.read_bytes()).digest())
    path = bundle.DAISY.parent / "Info.plist"
    if path.exists():
        total.update(f"{path.name} {path.stat().st_size} {path.stat().st_mtime_ns}\n".encode())
    # Apple's library, which bundle.py takes out of the package when it needs it. made.json says which one it has to be
    parts = (bundle.CONVERTER / "libmetalirconverter.dylib.xz", bundle.ROOT / "build/parts/Metal_Shader_Converter_3.0.pkg")
    total.update(str(any(p.is_file() for p in parts)).encode())
    return total.hexdigest()


def read(folder):
    app, said = folder / "Transplant.app", folder / "made-from"
    return said.read_text() if app.is_dir() and said.is_file() else None


def build():
    """Into a folder of its own, which becomes next when everything has worked."""
    PLACE.mkdir(parents=True, exist_ok=True)
    wanted = made_from()                                    # before the build: a file that changes meanwhile is for the next time
    if wanted in (read(PLACE / "now"), read(PLACE / "next")):
        return wanted
    print("Building the latest Transplant", flush=True)
    with tempfile.TemporaryDirectory(dir=PLACE, prefix="making-") as tmp:
        new = Path(tmp) / "new"
        with (PLACE / "log.txt").open("w") as log:
            done = subprocess.run([HERE / "build.sh", "--with-kit", new], stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
        if done.returncode:
            sys.exit("The latest Transplant could not be built. Your current version has not changed.")
        (new / "made-from").write_text(wanted)
        if (PLACE / "next").exists():
            shutil.rmtree(PLACE / "next")
        new.rename(PLACE / "next")
    return wanted


def running(quit=False):
    r = subprocess.run(["/usr/bin/osascript", "-l", "JavaScript", "-e", RUNNING, ID, "quit" if quit else ""], capture_output=True, text=True)
    return [Path(p) for p in json.loads(r.stdout or "[]")]


def close(seconds=90):
    """The app asks the person itself when something would be lost, such as a build of a game."""
    if running(quit=True):
        print("Closing the Transplant that is open", flush=True)
    end = time.monotonic() + seconds
    while running():
        if time.monotonic() > end:
            return False
        time.sleep(.3)
    return True


def settle(wanted):
    """Put the new one in its place. False: an app that is open stays open, and the new one waits."""
    now, next_, old = (PLACE / n for n in ("now", "next", "old"))
    if read(now) == wanted:
        return True
    if running():
        return False
    if old.exists():
        shutil.rmtree(old)
    if now.exists():
        now.rename(old)
    next_.rename(now)
    shutil.rmtree(old, ignore_errors=True)
    return True


def show():
    app = PLACE / "now/Transplant.app"
    if not app.is_dir():
        sys.exit("No Transplant has been built here yet.")
    subprocess.run(["/usr/bin/open", app], check=True)


def install(to):
    """An app that starts this file. It holds no code of Transplant, so it does not need to be made again."""
    with tempfile.TemporaryDirectory() as tmp:
        app = Path(tmp) / to.name
        (app / "Contents/MacOS").mkdir(parents=True)
        (app / "Contents/Resources").mkdir()
        subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-O", "-swift-version", "5", "-parse-as-library", "-target", "arm64-apple-macos14.0",
                        HERE / "Latest.swift", "-o", app / "Contents/MacOS/Latest"], check=True)
        plist = app / "Contents/Info.plist"
        plist.write_bytes(about())
        subprocess.run([HERE / "icon.sh", app, plist], check=True)
        subprocess.run(["codesign", "--force", "--sign", "-", app], check=True, capture_output=True)
        if to.exists():
            if not (to / "Contents/MacOS/Latest").exists():
                sys.exit(f"{to} is something else, so it stays as it is.")
            shutil.rmtree(to)
        shutil.copytree(app, to, symlinks=True)
    print(f"Made {to}")


def about():
    return plistlib.dumps({"CFBundleIdentifier": ID + ".latest", "CFBundleName": "Transplant Dev", "CFBundleDisplayName": "Transplant Dev", "CFBundleExecutable": "Latest",
                           "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1", "LSMinimumSystemVersion": "14.0",
                           "LSUIElement": True, "NSHighResolutionCapable": True, "TransplantCheckout": str(bundle.ROOT)})


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    what = p.add_mutually_exclusive_group()
    for name in ("--build", "--last", "--install"):
        what.add_argument(name, action="store_true")
    args = p.parse_args()
    if args.install:
        return install(LAUNCHER)
    if args.last:
        return show()
    wanted = build()
    if args.build:
        print("The latest Transplant is ready" if settle(wanted) else "The latest Transplant is ready. It opens the next time, because Transplant is open now")
        return
    mine = PLACE / "now/Transplant.app"
    if (read(PLACE / "now") != wanted or any(p != mine for p in running())) and not close():
        sys.exit("Transplant is still open. Its new version is ready and opens the next time.")
    settle(wanted)
    show()


if __name__ == "__main__":
    main()
