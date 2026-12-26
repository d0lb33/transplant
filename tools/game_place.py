"""Where a game's files are, and moving them to another folder or drive and back. tools/port_setup.py runs it for the Transplant app.

A game's files are its folder and the zips made from it (zip.json). They move together. The port folder, with the settings and the
builds, stays where it is: an older 64-bit desktop build has the player's saves in it. Saves of a Mac app are in its container.

  copy     into a new folder with a name of its own at the new place, each file hashed as it is read
  verify   each copy read again from the disk, past the cache, and compared
  switch   every record that names the old place (rewrite)
  remove   the old files, and only those that were copied and have not changed since

moving.json in the port folder says how far that is. settle() finishes or undoes what was cut off: before the switch the original
is in use and the copy goes, and after it the copy is in use and what is left of the original goes.

files.json: {"drive": {"name", "uuid", "mount"}, "home": {"folder", "zips": {kind: path}}, "place"}. home: where the files were first."""
import contextlib
import ctypes
import errno
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import stat
import subprocess
import unicodedata

NOTE = "files.json"
JOURNAL = "moving.json"
LEFT = "leftovers.json"
KEPT = "kept.json"        # the game's files, when only their zip was kept (tools/game_kept.py)
LOCK = "build.lock"       # the one a build holds
SPARE = 200 << 20         # left free on the disk
CHUNK = 4 << 20
libc = ctypes.CDLL(None, use_errno=True)


class Problem(SystemExit):
    """A message for the person, without a traceback."""


class Stopped(BaseException):
    """The person canceled."""


def stop_here(point):
    """For tests: ends as a crash or a power cut would, or as a canceled move does."""
    if os.environ.get("TRANSPLANT_TEST_DIE") == point:
        os._exit(9)
    if os.environ.get("TRANSPLANT_TEST_CANCEL") == point:
        raise Stopped


# ---- small files ---------------------------------------------------------------------------------------------------

def read(path, otherwise=None):
    try:
        return json.loads(Path(path).read_text())
    except (OSError, ValueError):
        return otherwise


def write(path, value):
    """Whole or not at all, and on the disk before anything that depends on it."""
    path = Path(path)
    part = path.with_name(path.name + ".part")
    with open(part, "w") as f:
        f.write(value if isinstance(value, str) else json.dumps(value, ensure_ascii=False))
        f.flush()
        os.fsync(f.fileno())
    os.replace(part, path)


@contextlib.contextmanager
def held(dest):
    """Nothing else builds or moves this game meanwhile."""
    with open(Path(dest) / LOCK, "a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            raise Problem("This game is already being built, or its files are being moved. Try again when that is done")
        yield


def size_text(n):
    for unit in ("bytes", "KB", "MB", "GB"):
        if n < 1000 or unit == "GB":
            return f"{n:.0f} {unit}" if unit in ("bytes", "KB") else f"{n:.1f} {unit}"
        n /= 1000


# ---- the game's folder ---------------------------------------------------------------------------------------------

def finders(path):
    """Finder's own files, which are not part of a game. A drive without room for them beside a file gets them as ._name."""
    name = os.path.basename(path)
    if name == ".DS_Store":
        return True
    if not name.startswith("._"):
        return False
    try:
        with open(path, "rb") as f:
            return f.read(4) == b"\0\5\x16\7"
    except OSError:
        return False


def unlink(path, how=os.unlink):
    """exFAT lists an accented name in one form and only deletes it by the other."""
    try:
        how(path)
    except FileNotFoundError:
        other = os.path.join(os.path.dirname(path), unicodedata.normalize("NFC", os.path.basename(path)))
        if other == path or not os.path.lexists(other):
            raise
        how(other)


def listing(folder):
    """({path in the folder: [size, date in ns]}, its folders). Links are listed as folders are, with no size."""
    files, dirs = {}, []
    for root, below, names in os.walk(folder):
        for n in list(below):
            p = os.path.join(root, n)
            if os.path.islink(p):
                below.remove(n)
                names.append(n)
            else:
                dirs.append(os.path.relpath(p, folder))
        for n in names:
            p = os.path.join(root, n)
            if finders(p):
                continue
            st = os.lstat(p)
            files[os.path.relpath(p, folder)] = [st.st_size, st.st_mtime_ns]
    return files, sorted(dirs)


def fingerprint(folder, all_names=False):
    """Changes when a file of the game does, so a zip that no longer matches is not offered. all_names: as it was counted before
    Finder's ._ files were left out."""
    count = size = newest = 0
    for root, _, names in os.walk(folder):
        for n in names:
            if n != ".DS_Store" and (all_names or not n.startswith("._")):
                st = os.stat(os.path.join(root, n))
                count, size, newest = count + 1, size + st.st_size, max(newest, st.st_mtime_ns)
    return [count, size, newest]


def marks(folder):
    now = fingerprint(folder)
    before = fingerprint(folder, True)
    return [now] if now == before else [now, before]


def translated(dest):
    """The notes that say which file a 32-bit module was translated from (tools/build_ios.py)."""
    return list(Path(dest).glob("*/m_*.a64.ios.base")) + list(Path(dest).glob("*/launcher/m_*.a64.ios.base"))


def by_contents(dest, folder):
    """Notes from before they had the file's hash have its path, and the file would be translated again at another one."""
    import build_ios
    for note in translated(dest):
        build_ios.stamp_by_contents(note, folder)


# ---- drives --------------------------------------------------------------------------------------------------------

def mount_of(path):
    """Where the disk with this path, or with the nearest folder above it, is mounted."""
    p = os.path.realpath(path)
    while not os.path.exists(p):
        p = os.path.dirname(p)
    while not os.path.ismount(p):
        p = os.path.dirname(p)
    return p


def about(mount):
    try:
        return plistlib.loads(subprocess.run(["/usr/sbin/diskutil", "info", "-plist", mount], capture_output=True, timeout=30).stdout)
    except (OSError, ValueError, subprocess.SubprocessError):
        return {}


def drive_of(path):
    """What to remember of the drive with this path, or None on the Mac's own disk."""
    mount = mount_of(path)
    if mount == "/" or mount.startswith("/System/Volumes/"):
        return None
    info = about(mount)
    return {"name": info.get("VolumeName") or os.path.basename(mount), "uuid": info.get("VolumeUUID", ""), "mount": mount}


def inside(path, folder):
    return Path(path) == Path(folder) or Path(folder) in Path(path).parents


def drive_away(path, note):
    """The name of the drive that has this path, if it is not connected."""
    drive = (note or {}).get("drive")
    if drive and inside(path, drive["mount"]):
        if not os.path.ismount(os.path.realpath(drive["mount"])):
            return drive["name"]
        if drive["uuid"] and not os.path.lexists(path) and about(drive["mount"]).get("VolumeUUID", drive["uuid"]) != drive["uuid"]:
            return drive["name"]                      # another one with the same name
        return None
    parts = Path(path).parts
    if len(parts) > 3 and parts[1] == "Volumes" and not os.path.ismount(os.path.realpath(os.path.join(*parts[:3]))):
        return parts[2]
    return None


def note_of(dest):
    return read(Path(dest) / NOTE, {}) or {}


def kept_note(dest):
    note = read(Path(dest) / KEPT)
    return note if isinstance(note, dict) and note.get("files") else None


def state(dest, folder):
    """("here" | "zip" | "away" | "missing", the drive's name). A drive that is away is not a game that is gone. zip: the person had
    the folder removed, and the zip has the game."""
    if os.path.isdir(folder):
        return "here", ""
    if kept_note(dest):
        folder = zips_of(dest).get("blocks", folder)
        if os.path.isfile(folder):
            return "zip", ""
    name = drive_away(folder, note_of(dest))
    return ("away", name) if name else ("missing", "")


def not_connected(name):
    return Problem(f"{name} is not connected. Connect it again. The game's files are on it")


def current(dest, folder):
    """The game folder that settings from before a move mean."""
    note = note_of(dest)
    if note.get("home", {}).get("folder") == folder and not os.path.isdir(folder):
        return (read(Path(dest) / "port.json", {}) or {}).get("folder") or folder
    return folder


# ---- records -------------------------------------------------------------------------------------------------------

def zips_of(dest):
    """{kind: path} of the zips made from this game that are known."""
    made = read(Path(dest) / "zip.json", {}) or {}
    if "zip" in made:                                 # from before there was a choice
        made = {"blocks": made}
    return {k: v["zip"] for k, v in made.items() if isinstance(v, dict) and v.get("zip")}


def rewrite(dest, places, was=(), now=None):
    """Every record that names an old path names the new one. was, now: the game folder's fingerprint at each place, because a
    drive can keep dates less exactly. Doing it again changes nothing."""
    dest = Path(dest)

    def moved(path):
        return places.get(path, path)

    def change(name, how):
        value = read(dest / name)
        if value is not None and (new := how(json.loads(json.dumps(value)))) != value:
            write(dest / name, new)

    def mark(value):
        return now if now and value in was else value

    def zips(v):
        for one in [v] if "zip" in v else [x for x in v.values() if isinstance(x, dict)]:
            one["zip"], one["game"] = moved(one["zip"]), mark(one.get("game"))
        return v

    def folder(v):
        v["folder"] = moved(v.get("folder", ""))
        return v

    def shaders(v):
        if isinstance(v, list) and v:
            v[0] = mark(v[0])
        return v

    def done(v):
        for one in (v, v.get("done")):
            if isinstance(one, dict) and one.get("zip"):
                one["zip"] = moved(one["zip"])
        return v
    change("zip.json", zips)
    for name in ("shaders.json", "shaders-mac.json"):
        change(name, shaders)
    for path in [*dest.glob("done-*.json"), dest / "progress.json"]:
        change(path.name, done)
    own = dest / "mac.args"                           # options that a person wrote can name a file of the game
    if own.is_file():
        text = new = own.read_text()
        for old, to in places.items():
            new = re.sub(re.escape(old) + r"(?=/|\n|$)", lambda m, to=to: to, new)
        if new != text:
            write(own, new)
    change("scan.json", folder)
    change("port.json", folder)                       # last: this is what builds and the app go by


# ---- copying -------------------------------------------------------------------------------------------------------

def hash_of(path, more=lambda n: None):
    """SHA-256 of what is on the disk, not of what is still in memory."""
    h = hashlib.sha256()
    with open(path, "rb", buffering=0) as f:
        fcntl.fcntl(f, fcntl.F_NOCACHE, 1)
        while block := f.read(CHUNK):
            h.update(block)
            more(len(block))
    return h.hexdigest()


def clone(source, to):
    """A copy that shares the original's space, on a disk that can do that."""
    return libc.clonefile(os.fsencode(source), os.fsencode(to), 0) == 0


def copy_file(source, to, more):
    """Returns the SHA-256 of what was read. more is told of each part."""
    st = os.stat(source)
    if clone(source, to):
        digest = hash_of(source, more)
    else:
        h = hashlib.sha256()
        with open(source, "rb", buffering=0) as a, open(to, "xb", buffering=0) as b:
            fcntl.fcntl(b, fcntl.F_NOCACHE, 1)
            while block := a.read(CHUNK):
                h.update(block)
                view = memoryview(block)
                while view:
                    view = view[b.write(view):]
                more(len(block))
            os.fsync(b.fileno())
        digest = h.hexdigest()
    os.chmod(to, stat.S_IMODE(st.st_mode) | 0o600)
    os.utime(to, ns=(st.st_atime_ns, st.st_mtime_ns))
    return digest


def why(e, drive):
    """What a failed read or write means."""
    if e.errno == errno.ENOSPC:
        return "There is not enough space. Nothing was changed"
    if e.errno == errno.EFBIG:
        return f"{drive} cannot hold files this large. Format it as APFS or exFAT"
    if e.errno in (errno.EIO, errno.ENXIO, errno.ENODEV, errno.ENOENT, errno.EBADF, errno.ESTALE):
        return "A file could not be read or written. A drive may have been disconnected. The game is where it was"
    if e.errno in (errno.EACCES, errno.EPERM, errno.EROFS):
        return f"{e.filename or drive} cannot be changed. Check its permissions"
    return f"The files could not be copied: {e.strerror}"


def unused(path):
    """This path, or the next one with a number that nothing has."""
    n, at = 1, path
    while os.path.lexists(at):
        n += 1
        at = f"{path} {n}"
    return at


def other_ports(dest):
    """(title, game folder) of the other games in the library that has this port."""
    dest = Path(dest)
    games = dest.parent.parent.parent if dest.name == "app" and dest.parent.name == "work" else dest.parent
    for path in [*games.glob("*/work/app/port.json"), *games.glob("*/port.json")]:
        port = read(path) if path.parent != dest else None
        if port and port.get("folder"):
            yield port.get("title", path.parent.name), port["folder"]


def plan(dest, port, to):
    """[(old path, new path)] and the folder for this game at the new place. to: a folder, or None for where it was first."""
    dest, folder, note, zips = Path(dest), port["folder"], note_of(dest), zips_of(dest)
    if to is None:
        home = note.get("home")
        if not home:
            raise Problem("These files have not been moved")
        items = [(folder, home["folder"])]
        spare = Path(home.get("zips_folder") or (dest.parent.parent if dest.parent.name == "work" else dest) / "zips")
        for kind, path in zips.items():
            at = home["zips"].get(kind)
            items.append((path, at if at and os.path.basename(at) == os.path.basename(path) else str(spare / os.path.basename(path))))
        place = None
    else:
        to = Path(to).expanduser()
        if not to.is_dir():
            name = drive_away(str(to), None)
            raise not_connected(name) if name else Problem(f"{to} is not a folder")
        to = to.resolve()
        name = re.sub(r'[/:\\*?"<>|\0-\x1f]', "-", unicodedata.normalize("NFC", port["title"])).strip().lstrip(".") or "Game"
        if note.get("place") and Path(note["place"]).parent == to:
            raise Problem(f"The files of {port['title']} are there already")
        if inside(to, folder):
            raise Problem("Choose a folder that is not inside the game's own")
        if inside(to, dest):
            raise Problem("Choose a folder that is not inside the game's builds")
        for title, theirs in other_ports(dest):
            if inside(to, theirs):
                raise Problem(f"Choose a folder that is not inside {title}")
        place = unused(str(to / name))
        items = [(folder, os.path.join(place, os.path.basename(folder)))]
        items += [(path, os.path.join(place, "zips", os.path.basename(path))) for path in zips.values()]
    return list(dict.fromkeys(i for i in items if i[0] != i[1])), place


def move(dest, to, say=lambda fraction, words: None):
    """Moves the game's files into a folder of its own in `to`, or back where they were first (None). Returns what is there now."""
    dest = Path(dest)
    with held(dest):
        settle(dest)
        if (dest / JOURNAL).exists():                 # it waits for the drive with the old copy
            raise not_connected(drive_away(read(dest / JOURNAL)["real"][0], {"drive": read(dest / JOURNAL)["source"]}) or "The other drive")
        port = read(dest / "port.json")
        if not port:
            raise Problem("The game's settings cannot be read")
        folder, note = port["folder"], note_of(dest)
        at, name = state(dest, folder)
        if at == "away":
            raise not_connected(name)
        if at == "missing":
            raise Problem(f"The game folder is missing: {folder}")
        for title, theirs in other_ports(dest):
            if inside(theirs, folder) or inside(folder, theirs):
                raise Problem(f"{title} uses the same folder. Remove one of them from the library first")
        for build in ("mac", "catalyst"):
            if inside(folder, dest / build):
                raise Problem("The game folder is inside a build, which can hold saves. It stays where it is")
        items, place = plan(dest, port, to)
        for a, b in items:
            if not os.path.lexists(a) and a != folder and (name := drive_away(a, note)):
                raise not_connected(name)
            if name := drive_away(b, None):
                raise not_connected(name)
            if os.path.lexists(b):
                raise Problem(f"Something else is at {b} now. Move it away first")
        items = [(a, b) for a, b in items if a == folder or os.path.lexists(a)]
        return carry(dest, folder, items, place, say)


def contents(path):
    if os.path.isdir(path):
        return listing(path)
    st = os.stat(path)
    return {"": [st.st_size, st.st_mtime_ns]}, []


def carry(dest, folder, items, place, say):
    say(0, "Looking at the game's files")
    name = ".transplant-moving-" + os.urandom(16).hex()
    real = [(a, b) for a, b in items if os.path.lexists(a)]
    lists = {a: contents(a) for a, _ in real}
    total = sum(size for files, _ in lists.values() for size, _ in files.values())
    tops = {a: os.path.join(os.path.dirname(place) if place else dir_above(b), name) for a, b in real}
    disk, source = drive_of(place or items[0][1]), drive_of(real[0][0])
    room(tops, lists)
    was = marks(folder) if folder in lists else []
    by_contents(dest, folder)
    journal = {"state": "copying", "folder": folder, "items": items, "real": [a for a, _ in real], "place": place, "tops": sorted(set(tops.values())),
               "disk": disk, "source": source, "note": note_of(dest) or None}
    write(dest / JOURNAL, journal)
    devices, done = {t: os.stat(os.path.dirname(t)).st_dev for t in journal["tops"]}, 0

    def told(words):
        def more(n):
            nonlocal done
            done += n
            say(done / (2 * total) if total else 1, words)
        return more

    def lost(e):
        away = next((d["name"] for d in (disk, source) if d and not os.path.ismount(d["mount"])), None)
        return Problem(f"{away} was disconnected. The game is where it was" if away else why(e, disk["name"] if disk else "This Mac"))
    parts, sums = {}, {}
    try:
        for t in journal["tops"]:
            os.makedirs(t)
        for i, (a, _) in enumerate(real):
            files, dirs = lists[a]
            part = parts[a] = os.path.join(tops[a], str(i))
            if os.path.isdir(a):
                os.mkdir(part)
                for d in dirs:
                    os.mkdir(os.path.join(part, d))
            for rel in files:
                old, to = (os.path.join(a, rel), os.path.join(part, rel)) if rel else (a, part)
                if os.path.islink(old):
                    link = os.readlink(old)
                    if os.path.isabs(link):
                        raise Problem(f"{rel} is a link to {link}, which a move would break. Replace it with the file first")
                    os.symlink(link, to)
                    continue
                sums[to] = copy_file(old, to, told(f"Copying {os.path.basename(old)}"))
                stop_here("copying")
        for to, digest in sums.items():
            if hash_of(to, told(f"Checking {os.path.basename(to)}")) != digest:
                raise Problem(f"The copy of {os.path.basename(to)} is not the same as the original. The disk may be failing. Nothing was changed")
        for a, _ in real:                              # nothing wrote to the original meanwhile
            if lists[a] != contents(a):
                raise Problem(f"{os.path.basename(a)} changed while it was copied. Close what uses it and move it again")
        for t in journal["tops"]:
            settled_on_disk(t)
        stop_here("copied")
        journal.update(state="switching", was=was, now=fingerprint(parts[folder]) if folder in parts else None, lists=lists, parts=parts)
        write(dest / JOURNAL, journal)
    except OSError as e:
        undo(dest, journal)
        raise lost(e)
    except BaseException:
        undo(dest, journal)
        raise
    say(0.99, "Switching over")                       # from here on it is finished, not undone, and a stop is no longer heard
    for s in (signal.SIGTERM, signal.SIGINT):
        signal.signal(s, signal.SIG_IGN)
    try:
        if any(os.stat(os.path.dirname(t)).st_dev != d for t, d in devices.items()):
            raise OSError(errno.ENXIO, "gone")
        switch(dest, journal)
    except OSError as e:
        back(dest, journal)
        raise lost(e)
    say(0.995, "Removing the old copy")
    return {**whereabouts(dest), "left": remove(dest, journal)}


def room(tops, lists):
    """Refuses what does not fit, before anything is copied."""
    need = {}
    for a, top in tops.items():
        at = os.path.dirname(top)
        need.setdefault(mount_of(at), [at, []])[1].append(a)
    for mount, (at, olds) in need.items():
        kind, drive = about(mount).get("FilesystemType"), drive_of(at)
        label = drive["name"] if drive else "this Mac"
        sizes = [size for a in olds for size, _ in lists[a][0].values()]
        if kind == "msdos" and max(sizes, default=0) >= 4 << 30:
            raise Problem(f"{label} cannot hold files of 4 GB. Format it as APFS or exFAT")
        shared = kind == "apfs" and all(os.stat(a).st_dev == os.stat(at).st_dev for a in olds)       # a copy there takes no space
        total, free = sum(sizes), shutil.disk_usage(at).free
        if (0 if shared else total) + SPARE > free:
            raise Problem(f"There is not enough space on {label}. The files take {size_text(total)}, and {size_text(free)} is free")


def settled_on_disk(folder):
    """Waits until a drive has really written what it was given."""
    fd = os.open(folder, os.O_RDONLY)
    try:
        fcntl.fcntl(fd, fcntl.F_FULLFSYNC)
    except OSError:
        os.fsync(fd)
    finally:
        os.close(fd)


def dir_above(path):
    """The nearest folder above a path that is there."""
    p = os.path.dirname(path)
    while not os.path.isdir(p):
        p = os.path.dirname(p)
    return p


def undo(dest, journal):
    """The original is in use and whole. The unfinished copy goes, now or when its drive is back (leftovers.json)."""
    dest = Path(dest)
    later = [{"top": t, "disk": journal["disk"]} for t in journal["tops"] if not tidy(t, journal["disk"])]
    if later:
        write(dest / LEFT, (read(dest / LEFT, []) or []) + later)
    empty(journal["place"])
    (dest / JOURNAL).unlink(missing_ok=True)


def tidy(top, disk):
    """Takes away a folder that a move made, by the name only a move gives. False while its drive is away."""
    if not os.path.basename(top).startswith(".transplant-moving-"):
        return True
    if disk and not os.path.ismount(disk["mount"]):
        return False
    for root, below, names in os.walk(top, topdown=False):
        for n, how in [(n, os.unlink) for n in names] + [(n, os.unlink if os.path.islink(os.path.join(root, n)) else os.rmdir) for n in below]:
            with contextlib.suppress(OSError):
                unlink(os.path.join(root, n), how)
    with contextlib.suppress(OSError):
        os.rmdir(top)
    return not os.path.isdir(top)


def empty(place):
    """The folder a game had at a place, if nothing is left in it."""
    for t in (os.path.join(place, "zips"), place) if place else ():
        with contextlib.suppress(OSError):
            names = [os.path.join(t, n) for n in os.listdir(t)]
            if all(finders(n) for n in names):
                for n in names:
                    with contextlib.suppress(FileNotFoundError):      # it can go with the file it was made for
                        unlink(n)
                unlink(t, os.rmdir)


def back(dest, journal):
    """The new place went at the moment of the switch. The original is whole, so every record names it again."""
    dest = Path(dest)
    rewrite(dest, {b: a for a, b in journal["items"]}, [journal["now"]], journal["was"][0] if journal["was"] else None)
    if journal["note"]:
        write(dest / NOTE, journal["note"])
    else:
        (dest / NOTE).unlink(missing_ok=True)
    undo(dest, journal)


def switch(dest, journal):
    """Puts the copies under their names and has every record name them. Doing it again finishes one that was cut off."""
    dest, places, place = Path(dest), {a: b for a, b in journal["items"]}, journal["place"]
    for a, part in journal["parts"].items():
        if os.path.lexists(part):
            os.makedirs(os.path.dirname(places[a]), exist_ok=True)
            os.rename(part, places[a])
        elif not os.path.lexists(places[a]):
            raise OSError(errno.ENOENT, "the copy is gone")
    stop_here("named")
    note = dict(journal["note"] or {})
    if place:
        zips = [a for a, _ in journal["items"] if a != journal["folder"]]
        note.setdefault("home", {"folder": journal["folder"], "zips": {k: v for k, v in zips_of(dest).items() if v in zips},
                                 "zips_folder": os.path.dirname(zips[0]) if zips else ""})
        note["place"] = place
        note.pop("drive", None)
        write(dest / NOTE, {**note, **({"drive": journal["disk"]} if journal["disk"] else {})})
    rewrite(dest, places, journal["was"], journal["now"])
    if not place:
        (dest / NOTE).unlink(missing_ok=True)
    stop_here("switched")
    journal["state"] = "removing"
    write(dest / JOURNAL, journal)
    for t in journal["tops"]:
        tidy(t, journal["disk"])


def remove(dest, journal):
    """The old files that were copied and are as they were. Returns the paths of others, which stay."""
    places, left = {a: b for a, b in journal["items"]}, []
    for d in (journal["disk"], journal["source"]):
        if d and not os.path.ismount(d["mount"]):
            return left                               # later. settle() comes here again
    if not all(os.path.lexists(places[a]) for a in journal["real"]):
        return left
    for a in journal["real"]:
        files = journal["lists"][a][0]
        for rel, old in files.items():
            path = os.path.join(a, rel) if rel else a
            try:
                st = os.lstat(path)
                if [st.st_size, st.st_mtime_ns] == list(old):
                    unlink(path)
                else:
                    left.append(path)                 # written since: it is nowhere else
            except FileNotFoundError:
                pass
            except OSError:
                left.append(path)
            stop_here("removing")
        if "" in files or not os.path.isdir(a):
            continue
        for root, _, names in os.walk(a, topdown=False):
            for path in (os.path.join(root, n) for n in names):
                if os.path.basename(path).startswith((".DS_Store", "._")) and finders(path):
                    with contextlib.suppress(OSError):
                        unlink(path)
                elif path not in left and os.path.lexists(path):
                    left.append(path)
            with contextlib.suppress(OSError):        # one with something new in it stays
                unlink(root, os.rmdir)
    empty((journal["note"] or {}).get("place"))
    (Path(dest) / JOURNAL).unlink(missing_ok=True)
    return left


def settle(dest):
    """Finishes or undoes a move that was cut off, and finds a drive that has another name now. The caller holds the lock."""
    dest = Path(dest)
    journal = read(dest / JOURNAL)
    if journal:
        if journal["state"] == "switching":
            places = {a: b for a, b in journal["items"]}
            there = not journal["disk"] or os.path.ismount(journal["disk"]["mount"])
            if there and all(os.path.lexists(part) or os.path.lexists(places[a]) for a, part in journal["parts"].items()):
                switch(dest, journal)
            else:
                back(dest, journal)
        if journal["state"] == "removing":
            remove(dest, journal)
        elif journal["state"] == "copying":
            undo(dest, journal)
    if later := read(dest / LEFT):
        later = [one for one in later if not tidy(one["top"], one["disk"])]
        if later:
            write(dest / LEFT, later)
        else:
            (dest / LEFT).unlink()
    find_drive(dest)
    return whereabouts(dest)


def find_drive(dest):
    """macOS mounts a second drive with the same name as "Name 1", and a person can rename one."""
    note = note_of(dest)
    drive = note.get("drive")
    port = read(Path(dest) / "port.json") or {}
    if not drive or not drive["uuid"] or not drive_away(port.get("folder", ""), note):
        return
    for v in sorted(Path("/Volumes").iterdir()):
        if os.path.ismount(v) and about(str(v)).get("VolumeUUID") == drive["uuid"]:
            new = os.path.join(str(v), "")
            places = {p: new + os.path.relpath(p, drive["mount"]) for p in [port["folder"], *zips_of(dest).values()] if inside(p, drive["mount"])}
            rewrite(dest, places)
            note.update(place=new + os.path.relpath(note["place"], drive["mount"]), drive={**drive, "mount": str(v), "name": v.name})
            write(Path(dest) / NOTE, note)
            return


def whereabouts(dest):
    """For the app and the terminal."""
    port, note = read(Path(dest) / "port.json") or {}, note_of(dest)
    folder = port.get("folder", "")
    at, name = state(dest, folder)
    return {"state": at, "folder": folder, "drive": name or (note.get("drive") or {}).get("name", ""), "moved": bool(note.get("home")),
            "home": note.get("home", {}).get("folder", ""), "zips": zips_of(dest)}
