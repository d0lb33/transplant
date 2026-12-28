"""Keeping only a game's compressed zip, when the person chooses that for a game, and unzipping it when something needs the folder.
tools/port_setup.py runs it for the Transplant app.

  keep      reads every file of the folder and what the zip has for it, compares their SHA-256, and only then moves the folder
            to the Trash. Nothing is deleted
  at_hand   the folder unzipped in <port folder>/unzipped for as long as a build or a scan needs it
  restore   the whole folder where it was

kept.json in the port folder lists every file with its size, exact date and SHA-256. Unzipped files get those dates, so nothing that
goes by them, such as the zip and the prepared shaders, is made again. The note counts only while the folder is not there."""
import contextlib
import ctypes
import os
from pathlib import Path
import shutil
import signal
import stat
import subprocess
import tempfile
import unicodedata
import zipfile
import hashlib

import game_data
import game_place
import places
from game_place import CHUNK, SPARE, Problem, stop_here

NOTE = game_place.KEPT
UNZIPPED = "unzipped"
PART = ".transplant-unzipping-"


def same_name(rel):
    return unicodedata.normalize("NFC", rel)


# ---- the zip -------------------------------------------------------------------------------------------------------

class Blocks:
    """tools/pack_blocks.c, reading files out of the zip itself. It answers each with its SHA-256, and writes it if asked to."""

    def __init__(self, tmp, zipped):
        self.zip = zipped
        self.tool = subprocess.Popen([str(game_data.packer(tmp)), "from", str(zipped)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                     start_new_session=True)

    def read(self, entry, to=""):
        with open(self.zip, "rb") as f:                # where the entry's bytes start
            f.seek(entry.header_offset)
            head = f.read(30)
        at = entry.header_offset + 30 + int.from_bytes(head[26:28], "little") + int.from_bytes(head[28:30], "little")
        try:
            self.tool.stdin.write(f"{at}\t{entry.file_size}\t{to}\n")
            self.tool.stdin.flush()
            said = self.tool.stdout.readline().strip()
        except OSError:
            said = ""
        if len(said) != 64:
            raise OSError(self.tool.stderr.read().strip() or "the zip could not be read")
        return said

    def close(self):
        self.tool.kill()
        self.tool.wait()
        for f in (self.tool.stdin, self.tool.stdout, self.tool.stderr):
            with contextlib.suppress(OSError):
                f.close()


@contextlib.contextmanager
def opened(zipped):
    """({name of a file: its entry}, read(entry, path to write or "") -> SHA-256)"""
    with tempfile.TemporaryDirectory() as tmp, contextlib.ExitStack() as after:
        try:
            z = after.enter_context(zipfile.ZipFile(zipped))
        except (OSError, zipfile.BadZipFile) as e:
            raise Problem(f"The zip cannot be read: {e}")
        entries = {}
        for i in z.infolist():
            if not i.is_dir():
                entries[same_name(i.filename.removesuffix(game_data.BLOCKS))] = i
        blocks = None

        def read(i, to=""):
            nonlocal blocks
            if i.filename.endswith(game_data.BLOCKS):
                if not blocks:
                    blocks = Blocks(tmp, zipped)
                    after.callback(blocks.close)
                return blocks.read(i, to)
            h = hashlib.sha256()
            with z.open(i) as a, open(to, "xb") if to else contextlib.nullcontext() as b:
                while block := a.read(CHUNK):
                    h.update(block)
                    if b:
                        b.write(block)
            return h.hexdigest()
        yield entries, read


def zip_of(dest):
    """The compressed zip, if there is one and it can be reached."""
    path = game_place.zips_of(dest).get("blocks")
    if path and not os.path.isfile(path) and (name := game_place.drive_away(path, game_place.note_of(dest))):
        raise game_place.not_connected(name)
    return path if path and os.path.isfile(path) else None


# ---- removing the folder -------------------------------------------------------------------------------------------

def trash(path):
    """Moves it to the Trash of its disk as Finder does, or raises OSError. Returns where it is."""
    if fake := os.environ.get("TRANSPLANT_TEST_TRASH"):
        if not os.path.isdir(fake):
            raise OSError("There is no Trash here")
        to = game_place.unused(os.path.join(fake, os.path.basename(path)))
        os.rename(path, to)
        return to
    objc = ctypes.CDLL("/usr/lib/libobjc.dylib")
    ctypes.CDLL("/System/Library/Frameworks/Foundation.framework/Foundation")
    objc.objc_getClass.restype = objc.sel_registerName.restype = ctypes.c_void_p
    p = ctypes.c_void_p

    def send(to, name, result, *values):
        kinds = [k for k, _ in values]
        call = ctypes.CFUNCTYPE(result, p, p, *kinds)(("objc_msgSend", objc))
        return call(to, objc.sel_registerName(name), *[v for _, v in values])

    def one(name):
        return objc.objc_getClass(name)
    pool = send(send(one(b"NSAutoreleasePool"), b"alloc", p), b"init", p)
    try:
        text = send(one(b"NSString"), b"stringWithUTF8String:", p, (ctypes.c_char_p, os.fsencode(path)))
        url, now, error = send(one(b"NSURL"), b"fileURLWithPath:", p, (p, text)), p(), p()
        done = send(send(one(b"NSFileManager"), b"defaultManager", p), b"trashItemAtURL:resultingItemURL:error:", ctypes.c_bool,
                    (p, url), (ctypes.POINTER(p), ctypes.byref(now)), (ctypes.POINTER(p), ctypes.byref(error)))
        if not done:
            raise OSError(send(send(error, b"localizedDescription", p), b"UTF8String", ctypes.c_char_p).decode() if error else "macOS did not say why")
        return os.fsdecode(send(send(now, b"path", p), b"UTF8String", ctypes.c_char_p)) if now else ""
    finally:
        send(pool, b"drain", None)


def apps_using(dest, folder):
    """Built Mac apps that read the game out of this folder. Those that Transplant makes have the game inside, or get it from the zip."""
    top, made = places.game(dest) / places.BUILDS, "Derived/Build/Products/*/*.app"
    for app in [p for at in ("*/Desktop/*.app", "*/*/" + made, "*/Sets/*/Desktop/*.app", "*/Sets/*/*/*/*/" + made) for p in top.glob(at)]:
        for root, below, names in os.walk(app):
            for n in below + names:
                path = os.path.join(root, n)
                if os.path.islink(path) and game_place.inside(os.path.realpath(path), folder):
                    yield app.name
                    break
            else:
                continue
            break


def compare(folder, files, zipped, told):
    """(SHA-256 of each file, [what is wrong])"""
    sums, wrong = {}, []
    with opened(zipped) as (entries, read):
        mine = {same_name(rel): rel for rel in files}
        for name, rel in mine.items():
            if name not in entries:
                wrong.append(f"{rel} is not in the zip")
        wrong += [f"{name} is only in the zip" for name in entries if name not in mine and not os.path.basename(name).startswith("._")]
        if wrong:                                      # known before anything is read
            return sums, wrong
        for name, rel in sorted(mine.items()):
            size = files[rel][0]
            sums[rel] = game_place.hash_of(os.path.join(folder, rel), told(f"Checking {os.path.basename(rel)}"))
            stop_here("checking")
            try:
                other = read(entries[name])
            except (OSError, zipfile.BadZipFile, EOFError, ValueError) as e:
                return sums, wrong + [f"{rel} is damaged in the zip ({e})"]
            told(f"Checking {os.path.basename(rel)} in the zip")(size)
            if other != sums[rel]:
                wrong.append(f"{rel} is different in the zip")
    return sums, wrong


def in_words(wrong):
    more = len(wrong) - 3
    return ". ".join(wrong[:3]) + (f". {more} more {'file is' if more == 1 else 'files are'} missing or different" if more > 0 else "")


def keep(dest, say=lambda fraction, words: None):
    """Moves the game's folder to the Trash if the compressed zip has all of it."""
    dest = Path(dest)
    with game_place.held(dest):
        settle(dest)
        port = game_place.read(dest / "port.json")
        if not port:
            raise Problem("The game's settings cannot be read")
        folder = port["folder"]
        at, name = game_place.state(dest, folder)
        if at == "away":
            raise game_place.not_connected(name)
        if at == "zip":
            raise Problem("Only the zip of this game is kept already")
        if at == "missing":
            raise Problem(f"The game folder is missing: {folder}")
        for title, theirs in game_place.other_ports(dest):
            if game_place.inside(theirs, folder) or game_place.inside(folder, theirs):
                raise Problem(f"The folder was not removed. {title} uses it too")
        if game_place.inside(dest, folder) or game_place.inside(folder, places.game(dest) / places.BUILDS):
            raise Problem("The folder was not removed. It has a build in it, or is in one, and a build can hold saves")
        zipped = zip_of(dest)
        if not zipped:
            raise Problem("This game has no compressed zip. Choose A Compressed Zip for its files and build it once")
        if game_place.inside(zipped, folder):
            raise Problem("The folder was not removed. The zip is inside it")
        if app := next(apps_using(dest, folder), None):
            raise Problem(f"The folder was not removed. {app} reads the game from it. Build it again first")
        say(0, "Looking at the game's files")
        before = files, dirs = game_place.listing(folder)
        if link := next((rel for rel in files if os.path.islink(os.path.join(folder, rel))), None):
            raise Problem(f"The folder was not removed. {link} is a link, which a zip does not keep")
        total, done = 2 * sum(size for size, _ in files.values()), 0

        def told(words):
            def more(n):
                nonlocal done
                done += n
                say(min(done / total, 0.99) if total else 0.99, words)
            return more
        seal = os.stat(zipped)
        try:
            sums, wrong = compare(folder, files, zipped, told)
            modes = {rel: stat.S_IMODE(os.stat(os.path.join(folder, rel)).st_mode) for rel in files}
        except OSError as e:
            raise Problem(f"The folder was not removed. A file could not be read: {e}")
        if wrong:
            raise Problem(f"The folder was not removed. {in_words(wrong)}. A build makes a new zip when the folder has changed")
        now = os.stat(zipped)
        if game_place.listing(folder) != before or (seal.st_size, seal.st_mtime_ns, seal.st_ino) != (now.st_size, now.st_mtime_ns, now.st_ino):
            raise Problem("The folder was not removed. Its files or the zip changed while they were compared")
        for s in (signal.SIGTERM, signal.SIGINT):
            with contextlib.suppress(ValueError):
                signal.signal(s, signal.SIG_IGN)
        mark = game_place.fingerprint(folder)          # without Finder's files, which the zip does not have
        made = game_place.read(dest / "zip.json")
        made["blocks"]["game"] = mark
        game_place.write(dest / "zip.json", made)
        game_place.write(dest / NOTE, {"files": {rel: [*files[rel], modes[rel], sums[rel]] for rel in files}, "dirs": dirs})
        stop_here("noted")
        say(0.99, "Moving the folder to the Trash")
        try:
            where = trash(folder)
        except OSError as e:
            if os.path.isdir(folder):
                (dest / NOTE).unlink()
            raise Problem(f"The folder could not be moved to the Trash, so it was not removed: {e}")
        stop_here("trashed")
        return {**game_place.whereabouts(dest), "freed": sum(size for size, _ in files.values()), "trash": where}


# ---- unzipping -----------------------------------------------------------------------------------------------------

def fill(zipped, note, to, say, again=False):
    """Every file of the note out of the zip, with its date. again: also read back from the disk, for a folder that stays."""
    files = note["files"]
    total, done = sum(f[0] for f in files.values()) * (2 if again else 1), 0
    os.makedirs(to)
    for d in note["dirs"]:
        os.makedirs(os.path.join(to, d), exist_ok=True)
    with opened(zipped) as (entries, read):
        for rel, (size, date, mode, digest) in files.items():
            path = os.path.join(to, rel)
            try:
                same = read(entries[same_name(rel)], path) == digest
            except KeyError:
                raise Problem(f"The zip no longer has {rel}")
            except (zipfile.BadZipFile, EOFError, ValueError) as e:
                raise Problem(f"{rel} is damaged in the zip: {e}")
            if not same:
                raise Problem(f"{rel} is different in the zip now. The folder may still be in the Trash")
            os.chmod(path, mode | 0o600)
            os.utime(path, ns=(date, date))
            done += size
            say(done / total if total else 1, f"Unzipping {os.path.basename(rel)}")
            stop_here("unzipping")
    if again:
        game_place.settled_on_disk(to)
        for rel, (size, _, _, digest) in files.items():
            if game_place.hash_of(os.path.join(to, rel)) != digest:
                raise Problem(f"{rel} was not written correctly. The disk may be failing")
            done += size
            say(done / total if total else 1, f"Checking {os.path.basename(rel)}")


def room(note, at):
    need, free = sum(f[0] for f in note["files"].values()), shutil.disk_usage(at).free
    if need + SPARE > free:
        drive = game_place.drive_of(at)
        raise Problem(f"There is not enough space on {drive['name'] if drive else 'this Mac'} to unzip the game. "
                      f"It takes {game_place.size_text(need)}, and {game_place.size_text(free)} is free")


def failed(e, at):
    if isinstance(e, OSError):
        return Problem(f"The game could not be unzipped: {e}")
    return e


def clean(dest):
    """What at_hand() left, also after a crash."""
    top = Path(dest) / UNZIPPED
    for _ in range(3):                                 # a program that is just ending can still write
        if not os.path.lexists(top):
            return
        shutil.rmtree(top, ignore_errors=True)


@contextlib.contextmanager
def at_hand(dest, folder, say=lambda fraction, words: None):
    """The game's folder, or a copy out of its zip that is gone afterward. The caller holds the lock."""
    dest = Path(dest)
    if game_place.state(dest, folder)[0] != "zip":
        yield folder
        return
    clean(dest)
    note = game_place.kept_note(dest)
    room(note, dest)
    to = str(dest / UNZIPPED / os.path.basename(folder))
    try:
        try:
            fill(zip_of(dest), note, to, say)
        except (Problem, OSError) as e:
            raise failed(e, to)
        yield to
    finally:
        clean(dest)


def restore(dest, say=lambda fraction, words: None):
    """The whole folder where it was. The zip stays."""
    dest = Path(dest)
    with game_place.held(dest):
        settle(dest)
        folder = (game_place.read(dest / "port.json") or {}).get("folder", "")
        at, name = game_place.state(dest, folder)
        if at == "away" or (at == "zip" and (name := game_place.drive_away(folder, game_place.note_of(dest)))):
            raise game_place.not_connected(name)
        if at == "here":
            raise Problem("The game's folder is there already")
        if at != "zip":
            raise missing(dest) or Problem(f"The game folder is missing: {folder}")
        if os.path.lexists(folder):
            raise Problem(f"Something else is at {folder} now. Move it away first")
        note, above = game_place.kept_note(dest), os.path.dirname(folder)
        try:
            os.makedirs(above, exist_ok=True)
        except OSError as e:
            raise failed(e, above)
        room(note, above)
        part = os.path.join(above, PART + os.urandom(16).hex())
        game_place.write(dest / NOTE, {**note, "part": part})
        try:
            fill(zip_of(dest), note, part, say, again=True)
            game_place.settled_on_disk(part)
            stop_here("unzipped")
            os.rename(part, folder)
        except BaseException as e:
            shutil.rmtree(part, ignore_errors=True)
            game_place.write(dest / NOTE, note)
            raise failed(e, part)
        stop_here("restored")
        settle(dest)
        return game_place.whereabouts(dest)


def missing(dest):
    """What to say when only the zip was kept and that is gone too, or None."""
    if game_place.kept_note(dest):
        return Problem(f"The zip with this game's files is missing: {game_place.zips_of(dest).get('blocks', 'it is not in the records')}. "
                       "Put it back, or put the game's folder back from the Trash")
    return None


def settle(dest):
    """After a crash: unzipped copies go, and a folder that is back, from here or from the Trash, is the game again."""
    dest = Path(dest)
    game_place.settle(dest)
    clean(dest)
    note = game_place.kept_note(dest)
    if not note:
        return game_place.whereabouts(dest)
    part, folder = note.get("part"), (game_place.read(dest / "port.json") or {}).get("folder", "")
    if part and os.path.basename(part).startswith(PART) and os.path.isdir(part):
        shutil.rmtree(part, ignore_errors=True)
    if os.path.isdir(folder):
        there = {same_name(rel): size for rel, (size, _) in game_place.listing(folder)[0].items()}
        if there == {same_name(rel): f[0] for rel, f in note["files"].items()}:
            counted = [f for rel, f in note["files"].items() if not os.path.basename(rel).startswith("._")]
            was = [len(counted), sum(f[0] for f in counted), max((f[1] for f in counted), default=0)]
            game_place.rewrite(dest, {}, was, game_place.fingerprint(folder))        # a drive can keep dates less exactly
            (dest / NOTE).unlink()
    return game_place.whereabouts(dest)
