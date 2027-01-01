#!/usr/bin/env python3
"""Makes a release of the Mac app, as .github/workflows/release.yml does after every push to main.

  release.py now                         releases what is on main from this Mac, without waiting for GitHub. GitHub then skips it
  release.py needed                      whether main has something that is not out yet
  release.py make <folder> [--build N]   Transplant.app, Transplant.dmg for people, Transplant.zip for the app's own updates, update.json and notes.md
  release.py sign <folder>               signs update.json with the key in TRANSPLANT_UPDATE_KEY (release_key.sh)
  release.py publish <folder>            puts all of it on GitHub at once, unless a newer release is there

The version is 1.0.<number of commits>, so that it always rises. Nothing is public before publish has everything in place."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
REPO = os.environ.get("GITHUB_REPOSITORY") or "d0lb33/transplant"
KEY = HERE / "update-key.txt"
FILES = ("Transplant.dmg", "Transplant.zip", "update.json")
KEEP = 60                       # changes that an update tells of: someone may have skipped many versions
INSTALL = """### Install

1. Download **Transplant.dmg**, open it and drag Transplant to Applications.
2. Open Transplant. macOS says that it could not check the app, because it is not notarized by Apple yet. Press **Done**.
3. Open **System Settings > Privacy & Security**, scroll down and press **Open Anyway** beside Transplant. You do this once.

You need a Mac with Apple silicon and macOS {system} or newer. Transplant says what else is missing. If you have Transplant already, it offers this version by itself."""


def run(*args, **more):
    return subprocess.run([str(a) for a in args], check=True, **more)


def said(*args):
    return run(*args, capture_output=True, text=True).stdout.strip()


def git(*args):
    return said("git", "-C", ROOT, *args)


def commits():
    if git("rev-parse", "--is-shallow-repository") == "true":
        sys.exit("The number of commits is the version, so this needs the whole history (fetch-depth: 0)")
    return int(git("rev-list", "--count", "HEAD"))


def changes(build):
    """[{build, text}] from the newest on. A merge tells what its pull request was called."""
    out = []
    for entry in git("log", "--first-parent", f"-{KEEP}", "--format=%H%x01%P%x01%s%x01%b%x02").split("\x02"):
        if not entry.strip():
            continue
        commit, parents, text, body = entry.strip("\n").split("\x01")
        if " " in parents and text.startswith("Merge "):
            text = next((line.strip() for line in body.splitlines() if line.strip()), "")
        if text:
            out.append({"build": int(git("rev-list", "--count", commit)) if out else build, "text": text})
    return out


def before():
    """The newest release of the Mac app on GitHub: its number, or 0."""
    r = subprocess.run(["gh", "release", "list", "--repo", REPO, "--exclude-drafts", "--exclude-pre-releases", "--limit", "50", "--json", "tagName", "--jq", ".[].tagName"],
                       capture_output=True, text=True)
    if r.returncode:
        sys.exit(f"The releases of {REPO} could not be read: {r.stderr.strip()}")
    return max([int(m[1]) for t in r.stdout.split() if (m := re.fullmatch(r"v1\.0\.(\d+)", t))], default=0)


def notes(all_, last, system):
    """What people read on the page of the release."""
    new = [c["text"] for c in all_ if c["build"] > last] if last else []
    what = "### What changed\n\n" + "\n".join(f"- {t}" for t in new) + "\n\n" if new else ""
    return what + INSTALL.format(system=system) + "\n"


def look_inside(app):
    """A release has nothing of Microsoft's or of a game, whoever builds it."""
    sample = app / "Contents/Resources/Engine/games/sample"
    bad = [p for p in app.rglob("*") if p.suffix.lower() in (".dll", ".exe", ".msi", ".cab", ".ipa", ".transplant", ".p12", ".mobileprovision") and sample not in p.parents]
    bad += [p for n in ("sys", "sys32") if (p := app / "Contents/Resources/Engine/kit" / n).exists()]
    if not (app / "Contents/Resources/Engine/kit/sc/lib/libmetalirconverter.dylib").is_file():
        sys.exit("Apple's shader converter is not in the app")
    if bad:
        sys.exit("These may not be in a release:\n" + "\n".join(str(p.relative_to(app)) for p in bad))


def make(out, build):
    if not KEY.is_file():
        sys.exit(f"{KEY.relative_to(ROOT)} is missing. Run app/transplant/release_key.sh once and commit it")
    build, out = build or commits(), out.resolve()
    version, app = f"1.0.{build}", out / "Transplant.app"
    out.mkdir(parents=True, exist_ok=True)
    for name in (*FILES, "update.txt", "notes.md"):
        (out / name).unlink(missing_ok=True)
    run(HERE / "build.sh", out, env={**os.environ, "TRANSPLANT_BUILD": str(build)})
    look_inside(app)
    run("/usr/bin/codesign", "--verify", "--strict", "-R=anchor apple", app / "Contents/Resources/Engine/kit/sc/lib/libmetalirconverter.dylib")     # as Apple made it
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if info["CFBundleVersion"] != str(build) or info["TransplantUpdateKey"] != KEY.read_text().strip():
        sys.exit("The app does not have its version or the public key")
    if (shown := said(app / "Contents/MacOS/Transplant", "--version")) != version:
        sys.exit(f"The app says that it is {shown}")
    for left in (4, 3, 2, 1, 0):
        try:
            run(HERE / "make_dmg.sh", app, out / "Transplant.dmg")
            break
        except subprocess.CalledProcessError:           # a Mac that is busy with a new disk refuses at times
            if not left:
                raise
            time.sleep(10)
    run("/usr/bin/ditto", "-ck", "--keepParent", "--norsrc", app, out / "Transplant.zip")
    with tempfile.TemporaryDirectory() as tmp:          # what an update does with it
        run("/usr/bin/ditto", "-xk", out / "Transplant.zip", tmp)
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", Path(tmp) / "Transplant.app")
    data, all_ = (out / "Transplant.zip").read_bytes(), changes(build)
    (out / "update.txt").write_text(json.dumps({
        "version": version, "build": build, "system": info["LSMinimumSystemVersion"], "url": f"https://github.com/{REPO}/releases/download/v{version}/Transplant.zip",
        "size": len(data), "sha256": hashlib.sha256(data).hexdigest(), "unpacked": sum(p.stat().st_size for p in app.rglob("*") if p.is_file() and not p.is_symlink()),
        "page": f"https://github.com/{REPO}/releases/tag/v{version}", "changes": all_}, ensure_ascii=False, indent=1))
    (out / "notes.md").write_text(notes(all_, all_[-1]["build"] if all_ else 0, info["LSMinimumSystemVersion"]))
    print(f"Made Transplant {version} in {out}")


def sign(out):
    with tempfile.TemporaryDirectory() as tmp:
        key = Path(tmp) / "key"
        run("xcrun", "--sdk", "macosx", "swiftc", "-O", "-swift-version", "5", HERE / "release_key.swift", "-o", key, env={k: v for k, v in os.environ.items() if k != "TRANSPLANT_UPDATE_KEY"})
        run(key, "check", KEY)
        run(key, "sign", out / "update.txt", out / "update.json")
    print("Signed update.json")


def publish(out):
    update = json.loads((out / "update.txt").read_text())
    tag, build, last = f"v{update['version']}", update["build"], before()
    if last >= build:
        print(f"1.0.{last} is out already, so {update['version']} is not published")
        return
    if missing := [n for n in FILES if not (out / n).is_file()]:
        sys.exit(f"{', '.join(missing)} is missing")
    (out / "notes.md").write_text(notes(update["changes"], last, update["system"]))
    api, mine, out_now = f"repos/{REPO}/releases", None, False
    try:
        # nobody sees a draft, and the app only asks for the latest release that is out. It goes by its own number: another Mac may have the same version
        mine = json.loads(said("gh", "api", "-X", "POST", api, "-f", f"tag_name={tag}", "-f", f"target_commitish={git('rev-parse', 'HEAD')}", "-f", f"name=Transplant {update['version']}",
                               "-F", f"body=@{out / 'notes.md'}", "-F", "draft=true"))
        to = mine["upload_url"].split("{")[0]
        for n in FILES:
            there = json.loads(said("gh", "api", "-X", "POST", f"{to}?name={n}", "-H", "Content-Type: application/octet-stream", "--input", out / n))
            if (there["name"], there["size"]) != (n, (out / n).stat().st_size):
                sys.exit(f"GitHub has another {n} than this")
        if before() < build:
            said("gh", "api", "-X", "PATCH", f"{api}/{mine['id']}", "-F", "draft=false", "-f", "make_latest=true", "--silent")
            out_now = True
    except subprocess.CalledProcessError as e:
        if before() < build:
            sys.exit(f"GitHub did not take the release: {(e.stderr or '').strip()}")
    finally:
        if mine and not out_now:
            subprocess.run(["gh", "api", "-X", "DELETE", f"{api}/{mine['id']}", "--silent"])
    print(f"Published {update['page']}" if out_now else f"{update['version']} came out from another Mac in the meantime")


def needed():
    """For the workflow: whether what is checked out is newer than the newest release."""
    build, last = commits(), before()
    print(f"needed={'true' if build > last else 'false'}")
    print(f"1.0.{build} is here, and 1.0.{last} is out", file=sys.stderr)


def now(out):
    """Releases what is on main on GitHub, from this Mac. From a copy of its own, so that nothing else of this checkout gets into it."""
    source, env = out / "source", {k: v for k, v in os.environ.items() if not k.startswith(("TRANSPLANT_", "DAISY_"))}
    out.mkdir(parents=True, exist_ok=True)
    with (out / "lock").open("w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            sys.exit("This Mac is making a release already")
        if source.exists() and subprocess.run(["git", "-C", source, "status", "--porcelain"], capture_output=True, text=True).stdout:
            shutil.rmtree(source)               # only ever a copy of what is on GitHub
        if not (source / ".git").exists():
            run("git", "clone", "--quiet", "--branch", "main", f"https://github.com/{REPO}.git", source)
        run("git", "-C", source, "fetch", "--quiet", "origin", "main")
        run("git", "-C", source, "checkout", "--quiet", "--force", "--detach", "FETCH_HEAD")
        build, last = int(said("git", "-C", source, "rev-list", "--count", "HEAD")), before()
        here = git("rev-parse", "HEAD")
        if subprocess.run(["git", "-C", source, "merge-base", "--is-ancestor", here, "HEAD"], capture_output=True).returncode:
            print("NOTE: this checkout has commits that are not on main. They are not in this release")
        if last >= build:
            print(f"Nothing to do: 1.0.{last} is out and has everything that is on main")
            return
        print(f"Releasing 1.0.{build}", flush=True)
        tool, made = source / "app/transplant/release.py", source / "build/release"
        key = given_key(source, out)            # first, because macOS may ask about it
        parts = said("gh", "variable", "get", "TRANSPLANT_PARTS_REPO", "--repo", REPO)
        name = "libmetalirconverter.dylib.xz"
        (source / "app/transplant/converter" / name).write_bytes(run("gh", "api", f"repos/{parts}/contents/{name}", "-H", "Accept: application/vnd.github.raw", capture_output=True).stdout)
        log = out / "log.txt"
        with log.open("w") as f:
            for what, more in (("make", {}), ("sign", {"TRANSPLANT_UPDATE_KEY": key})):
                if subprocess.run([sys.executable, tool, what, made], env={**env, **more}, stdout=f, stderr=subprocess.STDOUT).returncode:
                    sys.exit(f"Nothing was published. This is why:\n{''.join(log.read_text().splitlines(True)[-15:])}")
        print("Made and signed. Sending it to GitHub", flush=True)
        if subprocess.run([sys.executable, tool, "publish", made], env=env).returncode:
            sys.exit("Nothing was published")


def given_key(source, out):
    """The private half of the key, from this Mac's keychain. It goes to the step that signs and nowhere else."""
    code = source / "app/transplant/release_key.swift"
    tool = out / hashlib.sha256(code.read_bytes()).hexdigest()[:12] / "key"     # stays, so that macOS knows it the next time
    if not tool.is_file():
        tool.parent.mkdir(exist_ok=True)
        run("xcrun", "--sdk", "macosx", "swiftc", "-O", "-swift-version", "5", code, "-o", tool)
    r = subprocess.run([tool, "give"], capture_output=True, text=True)
    if r.returncode:
        sys.exit(f"{r.stderr.strip()}. Only a Mac with the key can make a release. GitHub makes this one")
    return r.stdout


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("what", choices=("now", "needed", "make", "sign", "publish"))
    p.add_argument("folder", type=Path, nargs="?", default=ROOT / "build/release")
    p.add_argument("--build", type=int, default=0, help="another number than that of the commits, for a test")
    args = p.parse_args()
    if args.what in ("now", "needed"):
        try:
            return now(args.folder.resolve()) if args.what == "now" else needed()
        except subprocess.CalledProcessError as e:
            why = e.stderr.decode() if isinstance(e.stderr, bytes) else e.stderr
            sys.exit(f"Nothing was published. {e.cmd[0]} {e.cmd[1]} failed{': ' + why.strip() if why else ''}")
    make(args.folder, args.build) if args.what == "make" else (sign if args.what == "sign" else publish)(args.folder.resolve())


if __name__ == "__main__":
    main()
