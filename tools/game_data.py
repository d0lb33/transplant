#!/usr/bin/env python3
"""Describe and zip a staged game folder for an iOS app built with --external-data.

  game_data.py zip <gamedir> <new.zip>      every file the app will ask for, checked after writing
                                            --plain: large files as they are, not in compressed blocks
  game_data.py unzip <game.zip> <newdir>    the game folder again, from such a zip
  game_data.py check <GameFiles.plist> <gamedir>

The app carries GameFiles.plist (path, size, SHA-256) instead of the files. On first launch it imports them from a zip or
a folder and refuses anything that differs (ios/game_import.m). The app can also play from the zip. Files above 1 MB are
kept there in separately compressed blocks (ios/zip_blocks.h), or as they are when that saves nothing."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import threading
import time
import unicodedata
import zipfile

MANIFEST = "GameFiles.plist"
STREAM_ABOVE = 1 << 20   # DAISY_STREAM_ABOVE in ios/game_import.h
BLOCKS = ".daisyz"       # DAISY_BLOCKS_SUFFIX in ios/zip_blocks.h


def scan(gamedir):
    """(files, empty folders) as sorted relative POSIX paths, without Finder's own files."""
    root = Path(gamedir)
    if not root.is_dir():
        raise SystemExit(f"Missing game folder {root}")
    files, dirs, seen = [], [], {}
    for path in sorted(root.rglob("*")):
        if path.name == ".DS_Store" or path.name.startswith("._"):
            continue
        rel = path.relative_to(root).as_posix()
        if path.is_symlink():
            raise SystemExit(f"Review symlink before exporting {path}")
        key = unicodedata.normalize("NFC", rel).lower()
        if key in seen:
            raise SystemExit(f"{rel} and {seen[key]} are the same name on Windows")
        seen[key] = rel
        if path.is_dir():
            if not any(path.iterdir()):
                dirs.append(rel)
        elif path.is_file():
            files.append(rel)
        else:
            raise SystemExit(f"Unsupported file {path}")
    if not files:
        raise SystemExit(f"No files in {root}")
    return files, dirs


def sha256(path):
    with open(path, "rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest() if hasattr(hashlib, "file_digest") else _sha256(f)


def _sha256(f):
    h = hashlib.sha256()
    while block := f.read(4 << 20):
        h.update(block)
    return h.hexdigest()


def write_manifest(gamedir, dest, name, code):
    """code: relative paths of the modules translated into the app. They must match for the app to run at all."""
    root = Path(gamedir)
    files, dirs = scan(root)
    code = {c.lower() for c in code}
    unknown = code - {f.lower() for f in files}
    if unknown:
        raise SystemExit(f"Translated modules missing from the game folder: {', '.join(sorted(unknown))}")
    with ThreadPoolExecutor() as pool:
        hashes = list(pool.map(lambda rel: sha256(root / rel), files))
    rows = []
    for rel, digest in zip(files, hashes):
        st = (root / rel).stat()
        rows.append({"path": rel, "size": st.st_size, "sha256": digest, "mtime": max(0, int(st.st_mtime)),
                     "code": rel.lower() in code})
    Path(dest).write_bytes(plistlib.dumps({"format": 1, "name": name, "files": rows, "folders": dirs},
                                          fmt=plistlib.FMT_BINARY))
    return len(rows), sum(r["size"] for r in rows)


def check_manifest(manifest, gamedir):
    """Fail unless gamedir still has the names and sizes the manifest lists."""
    want = {f["path"]: f["size"] for f in plistlib.loads(Path(manifest).read_bytes())["files"]}
    have = {rel: (Path(gamedir) / rel).stat().st_size for rel in scan(gamedir)[0]}
    if want != have:
        diff = sorted(k for k in want.keys() | have.keys() if want.get(k) != have.get(k))
        raise SystemExit(f"Game folder and {MANIFEST} differ: {', '.join(diff[:5])}")


def packer(tmp):
    """tools/pack_blocks.c, compiled into tmp."""
    here = Path(__file__).resolve().parent
    out = Path(tmp) / "pack_blocks"
    subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-O2", "-w", str(here / "pack_blocks.c"),
                    str(here.parent / "ios" / "zip_blocks.c"), "-lz", "-o", str(out)], check=True)
    return out


def packed(root, files, tmp, more=lambda n: None):
    """(name, file in blocks or None) for each of files, in order. The next one replaces a packed file. more: is given the
    bytes of a file that are done, part by part."""
    def send():
        for i, rel in enumerate(files):
            tool.stdin.write(f"{root / rel}\t{Path(tmp) / f'{i}{BLOCKS}'}\n")
        tool.stdin.close()
    if not files:
        return
    tool = subprocess.Popen([str(packer(tmp)), "pack", "-", "-"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    threading.Thread(target=send, daemon=True).start()
    for i, rel in enumerate(files):
        while (said := tool.stdout.readline().strip()).startswith("+"):
            more(int(said[1:]))
        out = Path(tmp) / f"{i}{BLOCKS}"
        if said not in ("packed", "raw"):
            raise SystemExit(f"Could not pack {rel}")
        yield rel, out if said == "packed" else None
        out.unlink(missing_ok=True)
    tool.stdout.close()
    if tool.wait():
        raise SystemExit("Packing failed")


def store(z, path, name, more):
    """ZipFile.write() of a large file as it is, part by part."""
    info = zipfile.ZipInfo.from_file(path, name, strict_timestamps=False)
    info.compress_type = zipfile.ZIP_STORED
    with open(path, "rb") as source, z.open(info, "w") as out:
        while part := source.read(8 << 20):
            out.write(part)
            more(len(part))


def damaged(z, more):
    """ZipFile.testzip(), part by part."""
    for info in z.infolist():
        try:
            with z.open(info) as f:
                while part := f.read(1 << 20):
                    more(len(part))
        except zipfile.BadZipFile:
            return info.filename
    return None


def write_zip(gamedir, dest, blocks=True, told=lambda stage, done, total: None):
    """blocks: files above 1 MB go into compressed blocks. Else they are stored as they are. The app can play from either.
    told: is given the stage ("small", "large" or "check") and how many of its bytes are done."""
    root, dest = Path(gamedir).resolve(), Path(dest).resolve()
    if os.path.lexists(dest):
        raise SystemExit(f"{dest} already exists")
    if dest.suffix.lower() != ".zip" or dest.is_relative_to(root):
        raise SystemExit("Choose a new .zip outside the game directory")
    files, dirs = scan(root)
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
        part = Path(tmp) / "game.zip"
        with zipfile.ZipFile(part, "w", allowZip64=True, strict_timestamps=False) as z:
            for rel in dirs:
                z.writestr(zipfile.ZipInfo(rel + "/"), b"")
            sizes = {rel: (root / rel).stat().st_size for rel in files}
            big = [rel for rel in files if sizes[rel] > STREAM_ABOVE]
            total, done, stage = sum(sizes.values()), 0, "small"

            def more(n):
                nonlocal done
                done += n
                told(stage, done, total)
            for rel in files:
                if sizes[rel] <= STREAM_ABOVE:
                    z.write(root / rel, rel, zipfile.ZIP_DEFLATED, 9)
                    more(sizes[rel])
            stage = "large"
            more(0)
            for rel, small in packed(root, big, tmp, more) if blocks else ((rel, None) for rel in big):
                if small:
                    st = (root / rel).stat()
                    os.utime(small, (st.st_atime, st.st_mtime))
                    sizes[rel + BLOCKS] = small.stat().st_size
                    del sizes[rel]
                # the packer has counted this file already
                store(z, small or root / rel, rel + BLOCKS if small else rel, more if not blocks else lambda n: None)
        with zipfile.ZipFile(part) as z:
            stage, done, total = "check", 0, sum(sizes.values())
            if sizes != {i.filename: i.file_size for i in z.infolist() if not i.is_dir()} or damaged(z, more) is not None:
                raise SystemExit("The zip failed verification")
        os.link(part, dest)   # never replaces an existing file
    return len(files), dest.stat().st_size


def unzip(source, dest):
    dest = Path(dest)
    dest.mkdir(parents=True)
    with tempfile.TemporaryDirectory(dir=dest) as tmp, zipfile.ZipFile(source) as z:
        tool = packer(tmp)
        for i in z.infolist():
            out, date = Path(z.extract(i, dest)), time.mktime((*i.date_time, 0, 0, -1))
            if i.filename.endswith(BLOCKS):
                blocks = out.rename(Path(tmp) / "blocks")
                subprocess.run([str(tool), "unpack", str(blocks), str(out := out.with_name(out.name[:-len(BLOCKS)]))], check=True)
                blocks.unlink()
            if not i.is_dir():
                os.utime(out, (date, date))            # a zip keeps two seconds. tools/game_kept.py knows them exactly


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    z = sub.add_parser("zip")
    z.add_argument("gamedir")
    z.add_argument("zip")
    z.add_argument("--plain", action="store_true")
    u = sub.add_parser("unzip")
    u.add_argument("zip")
    u.add_argument("newdir")
    c = sub.add_parser("check")
    c.add_argument("manifest")
    c.add_argument("gamedir")
    a = p.parse_args()
    if a.cmd == "zip":
        n, size = write_zip(a.gamedir, a.zip, not a.plain)
        print(f"{a.zip}: {n} files, {size} bytes")
    elif a.cmd == "unzip":
        unzip(a.zip, a.newdir)
        print(f"{a.newdir} has the game's files")
    else:
        check_manifest(a.manifest, a.gamedir)
        print("Names and sizes match")


if __name__ == "__main__":
    sys.exit(main())
