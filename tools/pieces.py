"""What each game has in the build cache, and what its next build will find there.

A build lists the cache entries that it used (buildcache.PIECES), and beside the list is what they were made with. While the
game is in the library, they are not among the old pieces that a person can delete. Before a build, looking whether they are
still there and whether Transplant, the compiler or the game changed says how much has to be compiled. That takes a moment:
nothing of the game is read, so it is an estimate, and a build decides for itself what fits.
port_setup.py forecast and cache print it.
"""
import hashlib
import json
import os
from pathlib import Path
import shutil
import statistics

import buildcache
import places

FOLDER = "Pieces"
ORIGINAL = "original"
# What the code of a game depends on, beside its files (guest_parts.identity, lift_cache.translation_key)
HEADERS = ("runtime/arm64/x86cpu.h", "runtime/arm64/pinned.h")
SETTINGS = ("exe", "launcher", "launcher_files", "skip_launcher", "files", "libraries", "steam", "set")
A_PART = 2_500_000      # bytes of the cache for one C file: its translation, object and functions (Satisfactory)
A_FUNCTION = 0.15       # of the time for a whole file, when most of its functions are kept


def lists():
    """The lists of all games in the library. A build in progress has one that ends with .new, and .old is what
    was made before the translator or the compiler changed: it stays the game's until a build is finished."""
    return sorted(p for p in places.games().glob(f"*/{places.BUILDS}/Shared/{FOLDER}/*.txt*") if p.is_file())


def list_of(dest, target, variant=""):
    return places.shared(dest) / FOLDER / f"{target}-{variant or ORIGINAL}.txt"


def read(path):
    try:
        found = json.loads(Path(path).read_text())
        return found if isinstance(found, dict) else {}
    except (OSError, ValueError):
        return {}


def made_with(bits):
    """{"translator", "compiler"}: names for the code that translates a game and for all that its C is compiled with."""
    import build_ios
    import guest_parts
    import lift_cache
    import sign_masks
    import capstone
    translator = buildcache.key("translator", capstone.__version__, ("file", lift_cache.__file__),
                                ("file", guest_parts.__file__), *(("file", lift_cache.ROOT / "pe2mac" / n) for n in lift_cache.TRANSLATOR))
    env, sdk = build_ios.xcode_env("iphoneos")
    system = ("iphoneos", sdk)
    cc = build_ios._guest_cc64(system, "18.0") if bits == 64 else build_ios._guest_cc32("/", system, "18.0")
    driver = buildcache._driver_of(cc, env)
    found = driver and buildcache._cc1(driver)
    compiler = buildcache.key("compiler", *(found[0] if found else [str(driver)]), *(("file", lift_cache.ROOT / h) for h in HEADERS),
                              ("file", sign_masks.__file__), guest_parts.shaped())
    return {"translator": translator, "compiler": compiler}


def choices(settings):
    said = {k: settings.get(k) for k in SETTINGS if settings.get(k)}
    return hashlib.sha256(json.dumps(said, sort_keys=True).encode()).hexdigest()


def begin(dest, target, variant, settings, mark, env):
    """Before a build: env gets the place of its list."""
    path = list_of(dest, target, variant)
    old = read(path.with_suffix(".json"))
    said = {**made_with(settings["bits"]), "game": mark, "choices": choices(settings), "finished": False,
            **{k: old[k] for k in ("parts", "seconds") if k in old}}
    if old and any(old.get(k) != said[k] for k in ("translator", "compiler")):
        kept = [e for n in ("", ".old") for e in buildcache._lines(path.with_name(path.name + n))]
        path.with_name(path.name + ".old").write_text("".join(f"{e}\n" for e in dict.fromkeys(kept)))
        for n in ("", ".new"):                                          # nothing of a build that was stopped fits any more
            path.with_name(path.name + n).unlink(missing_ok=True)
        said["before"] = "compiler" if old.get("compiler") != said["compiler"] else old.get("before", "translator")
    elif "before" in old and not old.get("finished"):
        said["before"] = old["before"]                                  # stopped again: .old is still what there was before
    path.parent.mkdir(parents=True, exist_ok=True)
    _write(path.with_suffix(".json"), said)
    env[buildcache.PIECES] = str(path)
    return path


def end(path, record, finished):
    """After it. record: what the build said about itself (built-<target>.json)."""
    said = read(path.with_suffix(".json"))
    said["finished"] = finished
    if finished:
        path.with_name(path.name + ".old").unlink(missing_ok=True)
    if counts := record.get("cache"):
        said["parts"] = counts["c_reused"] + counts["c_compiled"]
    elif tasks := [w["tasks"] for w in record.get("workers", []) if w.get("phase") == "compile"]:
        said.setdefault("parts", tasks[0])
    _write(path.with_suffix(".json"), said)


def _write(path, said):
    new = path.with_name(path.name + ".tmp")
    new.write_text(json.dumps(said, indent=1))
    os.replace(new, path)


# ---- before a build --------------------------------------------------------------------------------------------------

def pace(records):
    """(seconds for a C file, for a module to translate, for the rest of a build) of builds on this Mac, None where none says"""
    part, module, rest = [], [], []
    for r in records:
        try:
            n, s = r["cache"], r["cache"]["seconds"]
            if n["c_compiled"] >= 20:
                part.append(s["compile"] / n["c_compiled"])
            if n["modules_translated"] >= 3:
                module.append(s["translate"] / n["modules_translated"])
            rest.append(max(0, s["total"] - s["compile"] - s["translate"]))
        except (KeyError, TypeError):
            pass
    return tuple(statistics.median(x) if x else None for x in (part, module, rest))


def _there(entries, kind, root):
    mine = [e for e in entries if e.startswith(kind + "/")]
    if not mine:
        return 0, 0
    try:
        have = set(os.listdir(os.path.join(root, kind)))
    except OSError:
        have = set()
    return sum(e[len(kind) + 1:] in have for e in mine), len(mine)


def forecast(dest, target, settings, variant="", mark=None, now=None):
    """What the next build finds: {"state", "kept", "parts", "seconds", "why"}. state:
      first      nothing of the game was ever built
      ready      all of it is there
      some       a part of it is
      functions  Transplant's translator changed: only the functions that did are compiled
      all        everything is compiled, for the reason in why: translator, compiler, cache
    changed: the game or its settings are not those of the last build, so there is more to do than this says.
    seconds is None if no build on this Mac says how long it takes. adds: about how many bytes it puts in the cache."""
    dest = Path(dest)
    root = buildcache.root()
    here = [read(dest / f"built-{t}.json") for t in (target, "mac", "library", "iphone")]
    parts, translate, rest = pace([r for r in here if r])
    if None in (parts, translate, rest):
        others = pace([read(p) for p in places.games().glob(f"*/{places.SETTINGS}/built-*.json")])
        parts, translate, rest = (a if a is not None else b for a, b in zip((parts, translate, rest), others))
    last = next((r["cache"] for r in here if r.get("cache")), {})
    count, modules = last.get("c_reused", 0) + last.get("c_compiled", 0), last.get("modules_checked", 0)

    def answer(state, kept=0, whole=None, work=0.0, lift=0, why="", changed=False):
        whole = count if whole is None else whole
        known = parts is not None and whole
        return {"state": state, "kept": kept, "parts": whole, "why": why, "changed": changed,
                "seconds": round(work * parts + lift * (translate or 0) + (rest or 60)) if known else None,
                "adds": A_PART * (whole if state == "functions" else whole - kept)}

    # its own list, else that of the other system or of another file set: they share what they can
    folder = places.shared(dest) / FOLDER
    own = list_of(dest, target, variant)
    near = sorted(folder.glob("*.json"), key=lambda p: (p.stem != own.stem, p.stem.partition("-")[2] != (variant or ORIGINAL), -p.stat().st_mtime))
    if not root:
        return answer("all" if count else "first", work=count, lift=modules, why="cache")
    if not near:
        return answer("all", work=count, lift=modules, why="translator") if count else answer("first")
    now = now or made_with(settings["bits"])

    def look(path):
        path, said = path.with_suffix(".txt"), read(path)
        entries = set(buildcache._lines(path)) | set(buildcache._lines(path.with_name(path.name + ".new")))
        entries = {e for e in entries if not e.startswith(buildcache.KEEP)}
        changed = said.get("choices") != choices(settings) or bool(mark and said.get("game") != mark)
        kept, listed = _there(entries, "guest-obj", root)
        whole = max(said.get("parts") or 0, listed)
        if said.get("finished"):
            whole = listed or whole                     # files of one module can be equal, and are then listed once
        if not whole:
            return answer("first")
        if said.get("compiler") != now["compiler"]:
            return answer("all", 0, whole, whole, 0 if said.get("translator") == now["translator"] else modules, "compiler", changed)
        if said.get("translator") != now["translator"]:
            functions, _ = _there(entries, "guest-parts", root)
            functions = min(functions, whole)
            if not functions:
                return answer("all", 0, whole, whole, modules, "translator", changed)
            return answer("functions", functions, whole, whole - functions + functions * A_FUNCTION, modules, "translator", changed)
        lifted, translations = _there(entries, "lift64" if settings["bits"] == 64 else "lift32", root)
        if not kept:
            # a build with a new translator that was stopped before it compiled anything: the functions of the one before are there
            before = buildcache._lines(path.with_name(path.name + ".old")) if said.get("before") == "translator" and not said.get("finished") else []
            functions = min(_there(set(before), "guest-parts", root)[0], whole)
            if functions:
                return answer("functions", functions, whole, whole - functions + functions * A_FUNCTION, translations - lifted, "translator", changed)
            return answer("all", 0, whole, whole, translations - lifted, "cache", changed)
        lost = "" if kept >= whole else "cache" if said.get("finished") else "stopped"
        return answer("some" if lost else "ready", kept, whole, whole - kept, translations - lifted, lost, changed)

    # a list with nothing in the cache says nothing about what the others have
    found = look(near[0])
    if found["state"] == "all" and found["why"] == "cache":
        return next((f for f in map(look, near[1:]) if f["state"] not in ("all", "first")), found)
    if found["why"] in ("compiler", "translator"):      # older than the last build of the same files for the other system, which has it all
        same = [p for p in near[1:] if p.stem.partition("-")[2] == near[0].stem.partition("-")[2] and read(p).get("finished")]
        return next((f for f in map(look, same) if f["state"] == "ready"), found)
    return found


# ---- all of the cache --------------------------------------------------------------------------------------------------

def usage():
    """{"bytes", "limit", "chosen", "free", "games": [{"title", "folder", "bytes"}], "other", "unlisted"}: an entry of two games counts for the first.
    other: what no game lists. unlisted: games that were built before builds had lists, so that what they left is in other."""
    root = places.cache("build") if buildcache.root() is None else Path(buildcache.root())
    sizes = {}
    for kind in root.iterdir() if root.is_dir() else ():
        if kind.is_dir():
            for d in os.scandir(kind):
                if d.is_dir() and not d.name.startswith(".put-"):
                    sizes[f"{kind.name}/{d.name}"] = sum(f.stat().st_size for f in _files(d.path))
    total, games = sum(sizes.values()), {}
    for path in lists():
        folder = path.parents[3]
        n = sum(sizes.pop(e, 0) for e in buildcache._lines(path))
        games[folder] = games.get(folder, 0) + n
    where = root
    while not where.exists():
        where = where.parent
    return {"bytes": total, "limit": places.cache_limit(root), "chosen": places.cache_limit_chosen(), "free": shutil.disk_usage(where).free,
            "games": sorted(({"title": read(f / places.SETTINGS / "port.json").get("title") or f.name, "folder": str(f / places.SETTINGS), "bytes": n} for f, n in games.items() if n),
                            key=lambda g: -g["bytes"]), "other": sum(sizes.values()),
            "unlisted": sorted(read(d / places.SETTINGS / "port.json").get("title") or d.name for d in places.games().glob("*")
                               if d not in games and any((d / places.SETTINGS).glob("built-*.json")))}


def _files(folder):
    for f in os.scandir(folder):
        if f.is_dir(follow_symlinks=False):
            yield from _files(f.path)
        else:
            yield f

