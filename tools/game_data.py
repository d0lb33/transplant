#!/usr/bin/env python3
"""Describe and zip a staged game folder for an iOS app built with --external-data.

  game_data.py zip <gamedir> <new.zip>      every file the app will ask for, checked after writing
                                            --plain: large files as they are, not in compressed blocks
                                            --last <old.zip>: take what did not change from there
  game_data.py unzip <game.zip> <newdir>    the game folder again, from such a zip
  game_data.py check <GameFiles.plist> <gamedir>

The app carries GameFiles.plist (path, size, SHA-256) instead of the files. On first launch it imports them from a zip or
a folder and refuses anything that differs (ios/game_import.m). The app can also play from the zip. Files above 1 MB are
kept there in separately compressed blocks (ios/zip_blocks.h), or as they are when that saves nothing."""
import argparse
import copy
from concurrent.futures import ThreadPoolExecutor
import hashlib
import os
from pathlib import Path
import plistlib
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unicodedata
import zipfile
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))   # not there with python -I
import game_place

MANIFEST = "GameFiles.plist"
STREAM_ABOVE = 1 << 20   # DAISY_STREAM_ABOVE in ios/game_import.h
BLOCKS = ".daisyz"       # DAISY_BLOCKS_SUFFIX in ios/zip_blocks.h
HEAD, BLOCK = struct.Struct("<8sQIIII32s"), struct.Struct("<IIB3x")      # daisy_blocks and daisy_block there
UNUSED = 0.1             # how much of a zip may be files that it no longer lists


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


def damaged(z, more, entries=None):
    """ZipFile.testzip(), part by part."""
    for info in z.infolist() if entries is None else entries:
        try:
            with z.open(info) as f:
                while part := f.read(1 << 20):
                    more(len(part))
        except zipfile.BadZipFile:
            return info.filename
    return None


class NotReusable(Exception):
    """The last zip is not what it should be. All files are compressed instead."""


def same_in_blocks(z, info, size, digest):
    """The header of a file in blocks has the SHA-256 of the file it was made from."""
    if info.compress_type != zipfile.ZIP_STORED:
        return False
    with z.open(info) as f:
        magic, was, _, count, _, _, sha = HEAD.unpack(f.read(HEAD.size))
        if (magic, was, sha.hex()) != (b"DAISYZ1\n", size, digest):
            return False
        table = f.read(count * BLOCK.size)
    return HEAD.size + len(table) + sum(b[0] for b in BLOCK.iter_unpack(table)) == info.file_size


def unchanged(z, files, sizes, sums, blocks, more):
    """{file: its entry} for the files that the open zip has as write_zip() would write them. By contents and not by date: a file
    that is not in blocks is read out of the zip for that."""
    entries, found = {i.filename: i for i in z.infolist() if not i.flag_bits & 9}, {}     # 1: encrypted, 8: sizes follow the data
    for rel in files:
        size, large = sizes[rel], sizes[rel] > STREAM_ABOVE
        packed, plain = entries.get(rel + BLOCKS) if large and blocks else None, entries.get(rel)
        if packed and same_in_blocks(z, packed, size, sums[rel]):
            found[rel] = packed
        elif plain and plain.file_size == size and plain.compress_type == (zipfile.ZIP_STORED if large else zipfile.ZIP_DEFLATED):
            h = hashlib.sha256()
            with z.open(plain) as f:
                while part := f.read(4 << 20):
                    h.update(part)
            if h.hexdigest() == sums[rel]:
                found[rel] = plain
        more(size)
    return found


def span(f, info):
    """How many bytes an entry takes in the zip f, with its own header."""
    f.seek(info.header_offset)
    head = f.read(30)
    if len(head) != 30 or head[:4] != b"PK\3\4":
        raise NotReusable("an entry is not where the zip says")
    return 30 + int.from_bytes(head[26:28], "little") + int.from_bytes(head[28:30], "little") + info.compress_size


def carried(last, part, found, more):
    """The zip `part`, open for more files, with only the entries of found. Also those of them that were written again.
    The old zip is only read. On its disk the new one is a clone, which takes no time or space, and what is no longer listed
    stays in it unused. When that is too much, or without clones, the entries are copied one after another."""
    keep = sorted(found.values(), key=lambda i: i.header_offset)
    with open(last, "rb") as f, zipfile.ZipFile(f) as old:
        spans, end = [span(f, i) for i in keep], old.start_dir
        if any(i.header_offset + n > (keep[k + 1].header_offset if k + 1 < len(keep) else end) for k, (i, n) in enumerate(zip(keep, spans))):
            raise NotReusable("its entries overlap")
        if end - sum(spans) <= UNUSED * end:
            if game_place.clone(last, part):
                os.chflags(part, 0)
                os.chmod(part, 0o644)
                z = zipfile.ZipFile(part, "a", allowZip64=True, strict_timestamps=False)
                if [(i.filename, i.header_offset, i.CRC) for i in z.infolist()] != [(i.filename, i.header_offset, i.CRC) for i in old.infolist()]:
                    z.close()
                    raise NotReusable("it changed while it was read")
                return listed(z, [z.getinfo(i.filename) for i in keep]), []
        z = zipfile.ZipFile(part, "x", allowZip64=True, strict_timestamps=False)
        moved = []
        for i, left in zip(keep, spans):
            now = copy.copy(i)
            now.header_offset = z.fp.tell()
            f.seek(i.header_offset)
            while left:
                if not (some := f.read(min(left, 8 << 20))):
                    z.close()
                    raise NotReusable("it is cut short")
                z.fp.write(some)
                left -= len(some)
                more(len(some))
            moved.append(now)
        z.start_dir = z.fp.tell()
        return listed(z, moved), moved


def listed(z, entries):
    """z lists only these, and writes its list again when it is closed."""
    z.filelist[:] = entries
    z.NameToInfo.clear()
    z.NameToInfo.update((i.filename, i) for i in entries)
    z._didModify = True
    return z


def add(z, root, files, dirs, sizes, blocks, tmp, told):
    """Writes the files to the open zip. Returns the sizes that its new entries should have."""
    for rel in dirs:
        z.writestr(zipfile.ZipInfo(rel + "/"), b"")
    total, done, stage, wrote = sum(sizes[rel] for rel in files), 0, "small", {}

    def more(n):
        nonlocal done
        done += n
        told(stage, done, total)
    for rel in files:
        if sizes[rel] <= STREAM_ABOVE:
            z.write(root / rel, rel, zipfile.ZIP_DEFLATED, 9)
            wrote[rel] = sizes[rel]
            more(sizes[rel])
    stage = "large"
    more(0)
    big = [rel for rel in files if sizes[rel] > STREAM_ABOVE]
    for rel, small in packed(root, big, tmp, more) if blocks else ((rel, None) for rel in big):
        if small:
            st = (root / rel).stat()
            os.utime(small, (st.st_atime, st.st_mtime))
        wrote[rel + BLOCKS if small else rel] = small.stat().st_size if small else sizes[rel]
        # the packer has counted this file already
        store(z, small or root / rel, rel + BLOCKS if small else rel, more if not blocks else lambda n: None)
    return wrote


def check(part, want, dirs, fresh, told):
    """Whether the zip has these entries and no others. fresh: the names of those to read back, which were written just now."""
    done = 0
    with zipfile.ZipFile(part) as z:
        entries = z.infolist()
        read = [i for i in entries if not i.is_dir() and i.filename in fresh]
        total = sum(i.file_size for i in read)

        def more(n):
            nonlocal done
            done += n
            told("check", done, total)
        if len(entries) != len(want) + len(dirs) or want != {i.filename: i.file_size for i in entries if not i.is_dir()} or \
                {i.filename for i in entries if i.is_dir()} != {d + "/" for d in dirs}:
            return False
        for i in entries:
            if i.filename not in fresh:
                z.open(i).close()          # its header is there and has the same name
        return damaged(z, more, read) is None


def renewed(last, part, root, files, dirs, sizes, blocks, sums, tmp, told):
    """Makes `part` from the last zip and the files that are not in it. Returns how many it wrote, or None if it has none of them."""
    done, total = 0, sum(sizes.values())

    def more(n):
        nonlocal done
        done += n
        told("reuse", min(done, total), total)
    if not sums:
        with ThreadPoolExecutor() as pool:
            sums = dict(zip(files, pool.map(lambda rel: sha256(root / rel), files)))
    with zipfile.ZipFile(last) as z:
        found = unchanged(z, files, sizes, sums, blocks, more)
    if not found:
        return None
    done, total = 0, sum(i.compress_size for i in found.values())
    z, moved = carried(last, part, found, more)
    with z:
        for rel, i in found.items():       # a file can have a new date and the same contents
            z.getinfo(i.filename).date_time = zipfile.ZipInfo.from_file(root / rel, rel, strict_timestamps=False).date_time
        new = [rel for rel in files if rel not in found]
        wrote = add(z, root, new, dirs, sizes, blocks, tmp, told)
    want = {i.filename: i.file_size for i in found.values()} | wrote
    if not check(part, want, dirs, wrote.keys() | {i.filename for i in moved}, told):
        raise NotReusable("the new one failed verification")
    return len(new)


def write_zip(gamedir, dest, blocks=True, told=lambda stage, done, total: None, last=None, sums=None):
    """blocks: files above 1 MB go into compressed blocks. Else they are stored as they are. The app can play from either.
    told: is given the stage ("reuse", "small", "large" or "check") and how many of its bytes are done.
    last: an older zip of the game, or of another file set. The files in it that are still the same are not compressed again. It
    is only read. sums: the SHA-256 of each file, if they are known."""
    root, dest = Path(gamedir).resolve(), Path(dest).resolve()
    if os.path.lexists(dest):
        raise SystemExit(f"{dest} already exists")
    if dest.suffix.lower() != ".zip" or dest.is_relative_to(root):
        raise SystemExit("Choose a new .zip outside the game directory")
    files, dirs = scan(root)
    sizes = {rel: (root / rel).stat().st_size for rel in files}
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
        part, wrote = Path(tmp) / "game.zip", None
        if last:
            try:
                wrote = renewed(last, part, root, files, dirs, sizes, blocks, sums, tmp, told)
            except (NotReusable, OSError, EOFError, ValueError, KeyError, RuntimeError, struct.error, zipfile.BadZipFile, zlib.error) as e:
                print(f"{Path(last).name} cannot be reused: {e}. All files are compressed again", flush=True)
                part.unlink(missing_ok=True)
            if wrote is not None:
                print(f"Reused {len(files) - wrote} of {len(files)} files from {Path(last).name}", flush=True)
        if wrote is None:
            with zipfile.ZipFile(part, "x", allowZip64=True, strict_timestamps=False) as z:
                want = add(z, root, files, dirs, sizes, blocks, tmp, told)
            if not check(part, want, dirs, want.keys(), told):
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
    z.add_argument("--last", metavar="OLD.zip")
    u = sub.add_parser("unzip")
    u.add_argument("zip")
    u.add_argument("newdir")
    c = sub.add_parser("check")
    c.add_argument("manifest")
    c.add_argument("gamedir")
    a = p.parse_args()
    if a.cmd == "zip":
        n, size = write_zip(a.gamedir, a.zip, not a.plain, last=a.last)
        print(f"{a.zip}: {n} files, {size} bytes")
    elif a.cmd == "unzip":
        unzip(a.zip, a.newdir)
        print(f"{a.newdir} has the game's files")
    else:
        check_manifest(a.manifest, a.gamedir)
        print("Names and sizes match")


if __name__ == "__main__":
    sys.exit(main())
