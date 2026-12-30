#!/usr/bin/env python3
"""Where everything of Transplant is. The app and all its tools ask here, and nothing else decides a location.

  ~/Transplant                    the shared folder, or where the person moved it to
    Games/<title>/Original        the game's own files, and the zips made from them (Original/Zips)
                 /Settings        what the person chose, the scan, the cover, and the notes and logs of builds
                 /Builds/macOS    what is built for this Mac
                       /iOS       and for iPhone and iPad. Another platform gets a folder of its own
    Cache                         parts that a later build uses again. Safe to delete
    iPhone and iPad App           the Transplant app for them, as an IPA
    Logs                          what paired devices said

What belongs to this Mac and this account, such as the keys of paired devices, is in Library/Application Support instead.

  places.py                       all of it as JSON, for the app
  places.py move <folder>         the shared folder to another folder or drive: <folder>/Transplant

For tests and a second copy of the app:
  TRANSPLANT_HOME=<folder>        the shared folder
  TRANSPLANT_ID=<name>            the app's bundle ID, which its settings, its support folder and the games it builds go by
  TRANSPLANT_SUPPORT=<folder>     in place of Library/Application Support/<ID>
  TRANSPLANT_CONTAINERS=<folder>  in place of Library/Containers
  TRANSPLANT_TEST=1               refuses every place that is not a temporary one (tests/ios/sandbox.py)"""
import json
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile

ID = "io.github.d0lb33.transplant"
SETTINGS, ORIGINAL, BUILDS, ZIPS = "Settings", "Original", "Builds", "Zips"
MAC, IOS = "macOS", "iOS"
GB = 10 ** 9            # as Finder and the app count


class Problem(SystemExit):
    """A message for the person, without a traceback."""


def testing():
    return bool(os.environ.get("TRANSPLANT_TEST")) or "unittest" in sys.modules


def temporary(path):
    path = Path(path).resolve()
    return any(path.is_relative_to(Path(t).resolve()) for t in (tempfile.gettempdir(), "/tmp", "/private/var/folders"))


def checked(path):
    """A test that forgets its own folder fails here, before it can touch a person's games."""
    path = Path(path).expanduser()
    if testing() and not temporary(path):
        raise Problem(f"A test may not use {path}. Import sandbox (tests/ios/sandbox.py) first")
    return path


def app_id():
    return os.environ.get("TRANSPLANT_ID") or ID


def support():
    return checked(os.environ.get("TRANSPLANT_SUPPORT") or Path.home() / "Library/Application Support" / app_id())


def chosen():
    """The folder the person moved everything to, or None."""
    try:
        note = json.loads((support() / "folder.json").read_text())
        moving = note.get("moving")
        return moving if moving and not os.path.isdir(note["folder"]) and os.path.isdir(moving) else note["folder"]
    except (OSError, ValueError, KeyError, TypeError):
        return None


def usual():
    """~/Transplant. A second copy of the app has one with another name."""
    extra = app_id().removeprefix(ID).strip(".")
    return Path.home() / ("Transplant" + (" " + extra.title() if extra else ""))


def missing_drive(path):
    """The name of the drive that this path is on, while it is not connected."""
    parts = Path(path).parts
    return parts[2] if len(parts) > 2 and parts[1] == "Volumes" and not os.path.ismount(os.path.join(*parts[:3])) else ""


def home():
    path = checked(os.environ.get("TRANSPLANT_HOME") or chosen() or usual())
    if name := missing_drive(path):         # never a new, empty library where the drive would be
        raise Problem(f"Your Transplant folder is on {name}, which is not connected. Connect it and try again")
    return path


def games():
    return home() / "Games"


def cache(name=""):
    return home() / "Cache" / name


def logs():
    return home() / "Logs"


def phone_app():
    return home() / "iPhone and iPad App"


def cache_limit_chosen():
    """Whether a person set the limit, and not cache_limit."""
    return bool(os.environ.get("DAISY_BUILD_CACHE_GB") or preference("cacheGB"))


def cache_limit(folder=None):
    """How many bytes the parts of builds may take. One large game needs about 15 GB for this, and all games share it: a quarter
    of what the disk has for it, from 20 to 100 GB."""
    if own := os.environ.get("DAISY_BUILD_CACHE_GB"):
        return int(float(own) * GB)
    if own := preference("cacheGB"):
        return int(own * GB)
    folder = Path(folder or cache("build"))
    while not folder.exists():
        folder = folder.parent
    return min(max(shutil.disk_usage(folder).free // 4, 20 * GB), 100 * GB)


def preference(name):
    try:
        value = json.loads((home() / "preferences.json").read_text()).get(name)
    except (OSError, ValueError, AttributeError):
        return None
    return value if isinstance(value, (int, float)) and value > 0 else None


# ---- parts that are not this project's own --------------------------------------------------------------------------

HERE = Path(__file__).resolve().parent.parent         # the checkout, or Contents/Resources/Engine in the app


def part(name):
    """A program or library that others made, such as "bin/7zz", "kit/sc" or "kit/sys": the app's own if it came with one, else
    that of the DAISY app, which has them all. Without either, the path where it would be, which does not exist."""
    apps = [Path(a) / "DAISY.app/Contents/Resources" for a in ("/Applications", Path.home() / "Applications")]
    return next((r / name for r in (HERE, *apps) if (r / name).exists()), HERE / name)


# ---- one game ------------------------------------------------------------------------------------------------------
# settings: the folder with port.json, which is what the tools are given. One of another name, made by hand, holds all of its game.

def game(settings):
    settings = Path(settings)
    return settings.parent if settings.name == SETTINGS else settings


def builds(settings, platform):
    return game(settings) / BUILDS / platform


def shared(settings):
    """What the builds for every platform have in common: a game's shaders."""
    return game(settings) / BUILDS / "Shared"


def build_set(settings, platform, name):
    """The builds of one set of files (tools/variants64.py)."""
    return builds(settings, platform) / "Sets" / name


def settings_for_set(project, platform, name):
    """Reverse build_set(...)/target/data-mode/project for a library or standalone port."""
    if len(project.parents) > 6:
        game_dir = project.parents[6]
        settings = game_dir / SETTINGS
        if not (settings / "port.json").is_file():
            settings = game_dir
        if (settings / "port.json").is_file() and project.parents[2] == build_set(settings, platform, name):
            return settings
    return None


def zips(settings):
    return game(settings) / ORIGINAL / ZIPS


def all_settings():
    """The settings folder of every game in the library."""
    return sorted(p.parent for p in games().glob(f"*/{SETTINGS}/port.json"))


def name_for(title):
    """A folder name that a person recognizes, and that every disk takes."""
    name = re.sub(r'[/:\\*?"<>|\0-\x1f]+', " ", title)
    return re.sub(r"\s+", " ", name).strip(" .")[:80].strip(" .") or "Game"


# ---- games on this Mac ---------------------------------------------------------------------------------------------

def bundle(name):
    """The bundle ID of a game's Mac app, which its saves go by."""
    return f"{app_id()}.game.{name}"


def container(name):
    root = os.environ.get("TRANSPLANT_CONTAINERS")
    if not root:                            # a real app of a test has a container with the test's own ID
        root = Path.home() / "Library/Containers"
        if testing() and not app_id().endswith(".test"):
            checked(root)
    return Path(root) / bundle(name) / "Data"


def describe():
    """home is there also when it cannot be used, and problem says why."""
    path, problem = checked(os.environ.get("TRANSPLANT_HOME") or chosen() or usual()), ""
    if name := missing_drive(path):
        problem = f"Your Transplant folder is on {name}, which is not connected. Connect it, then try again."
    size = cache_limit(path / "Cache/build") if not problem else 0
    return {"id": app_id(), "home": str(path), "games": str(path / "Games"), "cache": str(path / "Cache"), "logs": str(path / "Logs"),
            "phoneApp": str(path / "iPhone and iPad App"), "support": str(support()), "usual": str(usual()),
            "containers": os.environ.get("TRANSPLANT_CONTAINERS") or str(Path.home() / "Library/Containers"),
            "gamePrefix": bundle(""), "cacheLimit": size, "problem": problem}


# ---- moving the shared folder --------------------------------------------------------------------------------------

def renamed(value, old, new):
    """The same JSON value with every path in or at the old folder in the new one."""
    if isinstance(value, dict):
        return {k: renamed(v, old, new) for k, v in value.items()}
    if isinstance(value, list):
        return [renamed(v, old, new) for v in value]
    return re.sub(re.escape(old) + r"(?=/|$|[,:;\"'])", lambda _: new, value) if isinstance(value, str) and old in value else value


def rewrite(folder, old, new):
    """Every record in the shared folder names the new place. Doing it again changes nothing. A build finds its parts by what is
    in them (tools/buildcache.py), so nothing is translated or compiled again for this."""
    folder = Path(folder)
    for top, below, names in os.walk(folder):
        here = Path(top).relative_to(folder).parts
        if len(here) == 2 and here[0] == "Games":       # a game's own files are not records
            below[:] = [n for n in below if n != ORIGINAL]
        if not here:
            below[:] = [n for n in below if n != "Cache"]
        for n in list(below) + names:
            path = Path(top, n)
            if path.is_symlink():
                if (to := renamed(os.readlink(path), str(old), str(new))) != os.readlink(path):
                    path.unlink()
                    path.symlink_to(to)
            elif n in names and n.endswith((".json", ".args")):
                try:
                    text = path.read_text()
                    value = renamed(json.loads(text), str(old), str(new)) if n.endswith(".json") else renamed(text.splitlines(), str(old), str(new))
                    then = json.loads(text) if n.endswith(".json") else text.splitlines()
                except (OSError, ValueError):
                    continue
                if value != then:
                    part = path.with_name(n + ".part")
                    part.write_text(json.dumps(value, ensure_ascii=False) if n.endswith(".json") else "\n".join(value) + "\n")
                    os.replace(part, path)
        below[:] = [n for n in below if n not in ("Derived", "data") and not n.endswith((".app", ".xcodeproj"))]


def move_home(to, say=lambda fraction, words: None):
    """Moves the whole shared folder to <to>/Transplant. On another disk each file is copied and read back first, and the old
    folder goes to the Trash. Stopped before that, the old one is still in use and whole."""
    import contextlib
    import game_kept
    import game_place
    old, to = home().resolve(), Path(to).expanduser().resolve()
    if not to.is_dir():
        raise Problem(f"{to} is not a folder")
    new = to if to.name == "Transplant" and not any(p for p in to.iterdir() if p.name != ".DS_Store") else to / "Transplant"
    if new == old or old == to:
        raise Problem("Your Transplant folder is there already")
    if new.is_relative_to(old):
        raise Problem("Choose a folder that is not inside your Transplant folder")
    if new.exists() and any(p for p in new.iterdir() if p.name != ".DS_Store"):
        raise Problem(f"There is already something in {new}. Choose another folder")
    old.mkdir(parents=True, exist_ok=True)
    note = support() / "folder.json"
    note.parent.mkdir(parents=True, exist_ok=True)
    with contextlib.ExitStack() as locks:
        for dest in all_settings():
            locks.enter_context(game_place.held(dest))
        if new.exists():
            shutil.rmtree(new)                          # only a .DS_Store is in it
        if os.stat(old).st_dev == os.stat(to).st_dev:
            game_place.write(note, {"folder": str(old), "moving": str(new)})
            os.rename(old, new)
        else:
            files, dirs = game_place.listing(old)
            total = sum(size for size, _ in files.values())
            if total + game_place.SPARE > shutil.disk_usage(to).free:
                raise Problem(f"There is not enough space there. Your Transplant folder takes {game_place.size_text(total)}")
            part, done = to / f".transplant-moving-{os.getpid()}", 0

            def told(words):
                def more(n):
                    nonlocal done
                    done += n
                    say(done / (2 * total or 1), words)
                return more
            try:
                part.mkdir()
                for d in dirs:
                    (part / d).mkdir(parents=True, exist_ok=True)
                sums = {}
                for rel in files:
                    a, b = old / rel, part / rel
                    if a.is_symlink():
                        b.symlink_to(os.readlink(a))
                    else:
                        sums[b] = game_place.copy_file(a, b, told(f"Copying {a.name}"))
                for b, digest in sums.items():
                    if game_place.hash_of(b, told(f"Checking {b.name}")) != digest:
                        raise Problem(f"The copy of {b.name} is not the same as the original. The disk may be failing. Nothing was changed")
                os.rename(part, new)
            except OSError as e:
                raise Problem(game_place.why(e, to.name))
            finally:
                shutil.rmtree(part, ignore_errors=True)
        rewrite(new, old, new)
        game_place.write(note, {"folder": str(new)})
    if old.exists():
        try:
            game_kept.trash(old)
        except OSError:                                 # the new one is whole and in use. The old one is the person's to delete
            say(1, f"Moved. The old folder is still at {old}, because it could not go to the Trash")
            return new
    say(1, "Done")
    return new


def settle():
    """Finishes a move that was cut off between the new name and the records."""
    try:
        note = json.loads((support() / "folder.json").read_text())
    except (OSError, ValueError):
        return
    if note.get("moving") and chosen() == note["moving"]:
        rewrite(note["moving"], note["folder"], note["moving"])
        (support() / "folder.json").write_text(json.dumps({"folder": note["moving"]}))
    elif note.get("moving"):
        (support() / "folder.json").write_text(json.dumps({"folder": note["folder"]}))


if __name__ == "__main__":
    if sys.argv[1:2] == ["move"] and len(sys.argv) == 3:
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        move_home(sys.argv[2], lambda f, words: print(f"@P move {f:.3f} {words}", flush=True))
    elif len(sys.argv) > 1:
        sys.exit(__doc__)
    settle()
    print(json.dumps(describe()))
