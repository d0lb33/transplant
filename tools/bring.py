"""Takes a game that a person drops into the library: Games/<title>/Original in the shared folder (tools/places.py).

On the same APFS disk that is a clone: it is there at once and takes no space of its own, and the person can delete what they
dropped. From another disk only a small game is copied. A larger one stays there, because it can need more room than this Mac has,
and the app offers to move it. The dropped folder itself is only read.

from.json beside the copy says where it came from and how it looked, so that the same game dropped again is known, and a newer
version of it can take the old one's place."""
import json
import os
from pathlib import Path
import shutil

import game_kept
import game_place
import mac_port
import places

NOTE = "from.json"
SMALL = 1 << 30     # bytes. Up to this a game is copied from another disk without a question
Problem = places.Problem


def look_for_shared(path):
    """A program that is not in a folder of its own would take everything beside it along."""
    if path.is_file() and path.suffix.lower() == ".exe" and mac_port.shared(path.parent):
        raise Problem(f"{path.name} is directly in your {path.parent.name} folder. Put the whole game in a folder of its own, then drop that folder")
    if path.is_file() and path.suffix.lower() in (".msi", ".iso", ".rar", ".7z"):
        raise Problem(f"{path.name} is not an installed game yet. Unpack or install it first, then drop the folder with the game's .exe")
    if path.is_dir() and mac_port.shared(path):
        raise Problem(f"Your {path.name or 'disk'} folder holds more than one thing. Drop only the game's own folder")


def known(found):
    """The settings folder of this game if it is in the library: the same title and program."""
    for dest in places.all_settings():
        scan = game_place.read(dest / "scan.json") or {}
        if (scan.get("title"), scan.get("exe"), scan.get("mac_game", "")) == (found["title"], found["exe"], found.get("mac_game", "")):
            return dest
    return None


def beside(folder, to):
    """Steam's record of a game is beside its folder and not in it. It says which game it is and which add-ons it has."""
    for place in (folder / "steamapps", folder.parent.parent):
        for record in place.glob("appmanifest_*.acf"):
            text = record.read_text(errors="replace")
            if place == folder / "steamapps" or f'"{folder.name.lower()}"' in text.lower():
                shutil.copyfile(record, to / record.name)
                return


def small(folder, to):
    total = 0
    for place, _, names in os.walk(folder):
        total += sum(os.lstat(os.path.join(place, name)).st_size for name in names)
        if total > SMALL:
            return False
    return total * 2 < shutil.disk_usage(to).free


def copy(folder, to, note):
    """Clones the game to a path in the library. False when this disk cannot, and then nothing is left there."""
    to.parent.mkdir(parents=True, exist_ok=True)
    part = to.with_name(".coming-" + to.name)
    if part.exists():
        shutil.rmtree(part)                             # of one that was cut off. Only this function makes this name
    if folder.is_relative_to(places.games() / ".unpacked"):
        os.rename(folder, part)                         # an archive that was taken apart for this
    elif not game_place.clone(folder, part):
        shutil.rmtree(part, ignore_errors=True)
        if not small(folder, to.parent):
            return False
        shutil.copytree(folder, part, symlinks=True)
    if to.exists():                                     # an older version. The person was asked
        game_kept.trash(to)
    os.rename(part, to)
    beside(folder, to.parent)
    game_place.write(to.parent / NOTE, note)
    return True


def bring(path, scan, place_for, update=False):
    """scan: port_setup.scan. place_for: port_setup.port_folder. Returns the scan with its "port", and "brought":
    "copied", "apart" (it stays on its own disk), "known" (it is in the library), or "newer" (the library has another version)."""
    path = Path(path).expanduser().resolve()
    look_for_shared(path)
    found = scan(path)
    folder = Path(found["folder"])
    inside = folder.is_relative_to(places.games().resolve()) and not folder.is_relative_to(places.games().resolve() / ".unpacked")
    if inside:
        return {**found, "port": str(place_for(str(folder), found["title"], found.get("mac_game", ""))), "brought": "known"}
    note = {"folder": str(folder), "mark": game_place.fingerprint(folder)}
    if dest := known(found):
        old = game_place.read(dest / "scan.json")
        if game_place.state(dest, old["folder"])[0] == "here" and game_place.fingerprint(old["folder"]) == note["mark"]:
            return {**old, "port": str(dest), "brought": "known"}
        if not update:
            return {**old, "port": str(dest), "brought": "newer"}
        with game_place.held(dest):
            at = Path(old["folder"])
            if not at.is_relative_to(places.game(dest)):        # it was used from its own place, and stays the person's
                at = places.game(dest) / places.ORIGINAL / folder.name
            copied = copy(folder, at, note)
    else:
        dest = Path(place_for(str(folder), found["title"], found.get("mac_game", "")))
        at = places.game(dest) / places.ORIGINAL / folder.name
        copied = copy(folder, at, note)
    new = places.renamed(found, str(folder), str(at)) if copied else found
    return {**new, "port": str(dest), "brought": "copied" if copied else "apart"}
