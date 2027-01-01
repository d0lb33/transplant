#!/usr/bin/env python3
"""What the Transplant desktop app (app/transplant) runs: look at a game folder, keep its settings, build it.

  port_setup.py scan <game folder> [--exe <program>] [--launcher <program>]    one JSON object: programs, files to translate, Steam, advice
  port_setup.py save <port folder> < settings.json      port.json, modules.args and options.args
  port_setup.py variant <port folder> < request.json    edit or check a named 64-bit file set
  port_setup.py build <port folder> --for mac|iphone|library|desktop    build a Catalyst app, IPA, library package or ARM64 desktop app
  port_setup.py phone-app [--check]                    the Transplant app for iPhone and iPad as an unsigned IPA, or whether the last one
        still has this checkout's code
  port_setup.py add <port folder> <file>                take a Microsoft library the game lacks out of its installer
  port_setup.py why <port folder>                       what the Mac app's last run says about how the game ended
  port_setup.py export <port folder> <new.zip>          settings, logs and a summary, to send to someone who can help
  port_setup.py move <port folder> --to <folder> | --back    the game's files to another folder or drive, or back (tools/game_place.py)
  port_setup.py keep-zip <port folder> | restore <port folder>    remove the game's folder when its zip has all of it, or bring it back
        (tools/game_kept.py)
  port_setup.py settle <port folder>                    finishes or undoes what was cut off, and says where the files are

The game folder is only read. The .args files are the ones tools/build_ios.py takes, so a port can move between the app
and a terminal. Lines that start with "@P " (stage, fraction, words), "@S " (JSON: a step with a bar of its own) and "@DONE " (JSON) are for the app."""
import argparse
import contextlib
import fcntl
import getpass
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import shlex
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import zipfile

HERE = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(HERE / "tools"))
import bring  # noqa: E402
import build as daisy_build  # noqa: E402
import build_ios  # noqa: E402
import build_jobs  # noqa: E402
import buildcache  # noqa: E402
import pieces  # noqa: E402
import storage  # noqa: E402
import game_data  # noqa: E402
import dx12_merged  # noqa: E402
import dx12_shaders  # noqa: E402
import unity_shaders  # noqa: E402
import unreal_archives  # noqa: E402
import unreal_starter  # noqa: E402
import game_kept  # noqa: E402
import game_place  # noqa: E402
import libraries64  # noqa: E402
import geometry  # noqa: E402
import mac_port  # noqa: E402
import movies  # noqa: E402
import ms_download  # noqa: E402
import ms_runtime  # noqa: E402
import places  # noqa: E402
import port_config as config  # noqa: E402
import prepare_pe  # noqa: E402
import steamstub  # noqa: E402
import variants64  # noqa: E402

PORT = config.PORT
GIVEN = "added"       # in a port folder: libraries the person added. "runtime" has those from the game's own installers
STEAM = ("none", "account", "game")
STEAM_API = "steam_api.dll"
GAME_FILES = ("blocks", "plain", "none", "inside")   # a compressed zip, a plain one, no new zip, or all in the app
STEAM_FILES = {STEAM_API, "steamclient.dll", "steam.dll", "tier0_s.dll", "vstdlib_s.dll"}   # the last two are the client's
# Files whose name says what they are for, so they can be switched off together. Every file starts switched on: a game can
# need any of them to start, as Left 4 Dead does its web browser.
TOOLS = re.compile(r"^(adminserver|serverplugin.*|matchmaking_ds.*|bugreporter.*|crashhandler.*|crashrpt.*|trackernet|trackerui|"
                   r"filesystemopendialog|filesystem_steam|unitlib|rdmwin32|haptics|libmysql|parsifal|unicows)\.dll$")
BROWSER = re.compile(r"^(libcef|chrome_elf|icudt\w*|awesomium|libegl|libglesv2|widevinecdm\w*)\.dll$")
GROUPS = (   # id, title, what it is for
    ("game", "Game files", "The program's libraries"),
    ("sound", "Sound add-ons", "Play MP3 and speech files"),
    ("browser", "In-game web browser", "News pages and overlays. Some games do not start without it"),
    ("tools", "Server, editor and crash tools", "For running a server, making levels and reporting crashes"),
)
LAUNCHER = re.compile(r"launch|^(start|play|run)(?![a-z])|^autorun", re.I)      # file names of programs that start a game
SOURCE_ARGS = ["-noip", "-nomaster", "-processheap"]   # off the network and one heap: how Portal 2 was tested


Problem = game_place.Problem                           # a message for the person, without a traceback


def game_folder(path):
    p = Path(path).expanduser()
    if p.is_file():
        p = p.parent
    if not p.is_dir():
        raise Problem(f"The game folder is missing: {p}")
    return p.resolve()


def intake(*args):
    r = subprocess.run([sys.executable, "-I", "-B", str(HERE / "tools" / "intake.py"), *map(str, args)],
                       capture_output=True, text=True)
    return r.returncode, r.stdout.strip(), r.stderr.strip()


def programs(folder):
    """The folder's programs, best first. A launcher behind which the game itself stands in the list goes after it."""
    rc, out, err = intake("--list", folder)
    try:
        rows = json.loads(out.splitlines()[-1])
    except (IndexError, ValueError):
        raise Problem(f"Could not read this folder: {err.splitlines()[-1] if err else 'no answer'}")
    if rows.get("kind") == "linux":
        raise Problem("This is a Linux program. Transplant takes Windows and Mac games")
    rows = [{"exe": c["exe"].replace("\\", "/"), "why": c.get("why", "")} for c in rows["candidates"]]
    if not rows:
        raise Problem("No Windows program and no Mac game was found in this folder")

    def launcher(row):
        return "launcher" in os.path.basename(row["exe"]).lower()
    if launcher(rows[0]):
        kind = rows[0]["why"].split(",")[0]
        for i, row in enumerate(rows[1:], 1):
            if not launcher(row) and row["why"].split(",")[0] == kind and "/" not in row["exe"]:
                rows.insert(0, rows.pop(i))
                break
    return rows


def title(folder, exe):
    """The game's own name: from a Source game's settings, else what intake makes of the program and the folder."""
    if (folder / "bin" / "engine.dll").is_file():
        for info in sorted(folder.glob("*/gameinfo.txt")):
            m = re.search(r'^\s*"?game"?\s+"([^"\n]+)"', info.read_text("utf-8", "replace"), re.M | re.I)
            if m and info.parent.name.lower() == Path(exe).stem.lower():
                return m[1].strip()
    rc, out, _ = intake("--title", folder, exe, folder, "0")
    return out.splitlines()[-1].strip() if rc == 0 and out else Path(exe).stem


def preset(exe):
    """games/<title>.args for this program, tested on a device. Its lines, or None."""
    for path in sorted((HERE / "games").glob("*.args")):
        lines = path.read_text().splitlines()
        if lines and lines[0].lower() == os.path.basename(exe).lower():
            return path.stem, lines
    return None


def preset_values(lines):
    p = argparse.ArgumentParser(add_help=False)
    for flag in ("--auto", "--touch-menu-escape", "--provision-steam", "--external-data", "--offline"):
        p.add_argument(flag, action="store_true")
    for flag in ("--name", "--display-name", "--device-family", "--steam-appid", "--steam", "--touch-input", "--tap-pointer", "--args"):
        p.add_argument(flag, default="")
    p.add_argument("files", nargs="*")
    return p.parse_known_args(lines[1:])[0]


def answered_by_transplant():
    """Library names the 32-bit runtime has its own version of, which it uses before a translated one."""
    names = set()
    for path, _ in build_ios.host32(False):
        names.update(re.findall(r"^\s*(?:NATIVE|CDECL|NATIVE_ORD)\((\w+),", Path(path).read_text("utf-8", "replace"), re.M))
    # runtime/loader.c, pe2_load_library: for these the game's copy wins
    return {n.lower() + ".dll" for n in names if not n.lower().startswith(("d3dx", "d3dcompiler", "x3daudio", "xactengine"))}


def imported(path):
    """The libraries a module asks for when it starts."""
    try:
        return set(daisy_build.imported_libraries(path))
    except OSError:
        return set()


def is_pe32(path):
    try:
        with open(path, "rb") as f:
            b = f.read(4096)
        return b[:2] == b"MZ" and struct.unpack_from("<H", b, struct.unpack_from("<I", b, 0x3C)[0] + 4)[0] == 0x14C
    except (OSError, struct.error):
        return False


def group_of(name):
    if name.endswith(".asi"):
        return "sound"
    return "browser" if BROWSER.match(name) else "tools" if TOOLS.match(name) else "game"


def about_launchers(folder, rows):
    """What each program can be in front of a game: `opens`, the programs it names, `launcher`, whether it looks like one, and
    `problem`, why it cannot be one here."""
    def names(texts, exe):
        name = os.path.basename(exe).lower()
        whole = [re.compile(rb"(?<![\w.-])" + re.escape(name.encode())),
                 re.compile(rb"(?<![\w.-]\0)" + re.escape(name.encode("utf-16-le")))]
        return any(w.search(t) for w in whole for t in texts)
    for row in rows:
        path = folder / row["exe"]
        try:
            texts = [path.read_bytes().lower()] if path.stat().st_size < (64 << 20) else []
            texts += [f.read_bytes().lower() for ext in (".ini", ".cfg", ".xml", ".json", ".txt")
                      for f in [path.with_suffix(ext)] if f.is_file() and f.stat().st_size < (1 << 20)]
            row["problem"] = build_ios.launcher_problem(str(path))
        except (OSError, ValueError, struct.error, IndexError, KeyError):
            texts, row["problem"] = [], "a program that could not be read"
        own = os.path.basename(row["exe"]).lower()      # rows start with the best guess for the game, and so does this
        row["opens"] = [r["exe"] for r in rows if os.path.basename(r["exe"]).lower() != own and names(texts, r["exe"])]
        row["launcher"] = bool(LAUNCHER.search(Path(row["exe"]).stem))


def launcher_files(folder, launcher, game):
    """The libraries of a launcher. One that only lies beside it and is the game's too (game: paths) starts off: a launcher in
    the game's folder has all of the game around it, which would be translated twice."""
    near = str((folder / launcher).parent)
    index, base = daisy_build.lib_index(str(folder), near), os.path.basename(launcher).lower()
    lists = [daisy_build.auto_modules(str(folder), base, near, beside) for beside in (False, True)]
    named, every = ([n for n in need + optional if n != base] for need, optional in lists)
    own, asked = answered_by_transplant(), {}
    for name in [base, *every]:
        for dep in imported(index[name]):
            asked.setdefault(dep, []).append(name)
    rows = []
    for n in named + sorted(set(every) - set(named)):
        path = Path(index[n]).relative_to(folder).as_posix()
        rows.append({"name": os.path.basename(path), "path": path, "bytes": os.path.getsize(index[n]), "on": n in named or path not in game,
                     "asked_by": asked.get(n, []), "own": n in own})
    return rows


def beside(port):
    """Where a program's own DLLs are looked for first. Only a build with a launcher does that (tools/build_ios.py)."""
    return str((Path(port["folder"]) / port["exe"]).parent) if launcher_of(port) else None


def launcher_of(port):
    """The program that runs before the game in a build, or ''."""
    return "" if port.get("skip_launcher") else port.get("launcher", "")


def files32(folder, exe, listed, near=None):
    """(groups, Steam files, whether it asks for Direct3D 8) of a 32-bit game. listed: the libraries of a tested preset, or None."""
    index = daisy_build.lib_index(str(folder), near)
    base = os.path.basename(exe).lower()
    if base not in index:
        raise Problem(f"{exe} is too deep inside the game folder")
    need, optional = daisy_build.auto_modules(str(folder), base, near)
    found = [n for n in need + optional if n != base]
    found += sorted(n for n, p in index.items() if n in STEAM_FILES and n not in found and is_pe32(p))
    if listed:
        listed = [n.lower() for n in listed if n.lower() in index]
        found = listed + [n for n in found if n not in listed]
    own = answered_by_transplant()
    asked = {}
    for name in [base, *found]:
        for dep in imported(index[name]):
            asked.setdefault(dep, []).append(name)

    def row(name, on):
        path = Path(index[name])
        return {"name": path.name, "path": path.relative_to(folder).as_posix(), "bytes": path.stat().st_size, "on": on,
                "asked_by": asked.get(name, []), "own": name in own}
    steam = [row(n, n == STEAM_API) for n in found if n in STEAM_FILES]
    groups = []
    for gid, name, detail in GROUPS:
        # tested settings say which of the last two groups the game plays without
        rows = [row(n, listed is None or gid in ("game", "sound") or n in listed) for n in found if group_of(n) == gid and n not in STEAM_FILES]
        if rows:
            groups.append({"id": gid, "title": name, "detail": detail, "files": rows})
    return groups, steam, "d3d8.dll" in asked


def steamstub_status(folder, exe):
    modules = steamstub.inspect_folder(folder, exe)
    if not modules:
        return [], False, 0, ""
    for path, info in modules:
        if not info.get("supported"):
            return modules, False, 0, f"{path.name}: {info.get('reason', 'unsupported')}"
    app_ids = sorted({info.get("app_id") for _, info in modules})
    if not app_ids or not app_ids[0]:
        return modules, False, 0, "SteamStub header has no AppID"
    if len(app_ids) > 1:
        return modules, False, 0, "SteamStub modules use different AppIDs: " + ", ".join(map(str, app_ids))
    return modules, True, app_ids[0], ""


def scan(folder, exe=None, launcher="", dest=None):
    if mac := mac_port.scan(folder, games_folder(), exe):
        return mac
    folder = game_folder(folder)
    notes = []
    with prepare_pe.directory(folder, notes.append, programs=(exe, launcher) if exe else ()) as (real, changed):
        result = scan_windows(Path(real), exe, launcher, dest)
        if changed:
            result = as_kept(result, str(real), str(folder))
            result["notes"] += notes
            result["bytes"] = fingerprint(folder)[1]
        return result


def scan_windows(folder, exe, launcher, dest):
    rows = programs(folder)
    if exe is None:
        exe = rows[0]["exe"]
    path = Path(build_ios.find_exe(str(folder), exe))
    exe = path.relative_to(folder).as_posix()
    if exe not in [r["exe"] for r in rows]:
        rows.append({"exe": exe, "why": "chosen by you"})
    about_launchers(folder, rows)
    if launcher:
        launcher = Path(build_ios.find_exe(str(folder), launcher)).relative_to(folder).as_posix()
        if launcher == exe:
            raise Problem("The launcher and the game cannot be the same program")
    bits = 64 if build_ios.is_pe64(str(path)) else 32
    stubs, stub_supported, stub_app_id, stub_problem = steamstub_status(folder, exe) if bits == 64 else ([], False, 0, "")
    known = preset(exe)
    tested = preset_values(known[1]) if known else None
    source = bits == 32 and (path.parent / "bin" / "engine.dll").is_file()
    name = tested.display_name if tested and tested.display_name else title(folder, exe)
    size = count = 0
    for root, _, names in os.walk(folder):
        for n in names:
            if n != ".DS_Store":
                count += 1
                size += os.lstat(os.path.join(root, n)).st_size
    notes = []
    if bits == 32:
        groups, steam, direct3d8 = files32(folder, exe, tested.files if tested and tested.files else None,
                                          str(path.parent) if launcher else None)
        if direct3d8:
            notes.append("This game uses Direct3D 8. It needs the d3d8to9 bridge, which this app cannot set up yet. "
                         "See docs/WINDOWS-GAME-PORTING.md")
    else:
        groups, steam = [], []
        if (path.parent / "UnityPlayer.dll").is_file():
            notes.append("A Unity game needs its shaders converted first, which this app cannot do yet. See games/README.md")
    # one that names this game, or whose name says so and which can run here
    likely = [r["exe"] for r in rows if r["exe"] != exe and r["launcher"] and not r["problem"] and bits == 32]
    likely.sort(key=lambda e: exe not in next(r["opens"] for r in rows if r["exe"] == e))
    for row in rows:
        if row["launcher"] and row["exe"] != exe and (row["problem"] or bits == 64):
            why = f"is {row['problem']}" if row["problem"] else "cannot run here. A launcher works with 32-bit games only so far"
            notes.append(f"{row['exe']} looks like a launcher, but {why}. The game starts without it")
    handled_stub = bool(stubs and stub_supported)
    if handled_stub:
        names = ", ".join(path.name for path, _ in stubs)
        versions = "/".join(sorted({info["version"] for _, info in stubs}))
        verb = "is" if len(stubs) == 1 else "are"
        notes.append(f"{names} {verb} protected with SteamStub v{versions} x64. "
                     "Transplant will verify Steam ownership and unpack working copies when building.")
    elif stubs:
        notes.append(f"{stubs[0][0].name} is protected with SteamStub: {stub_problem}")
    rc, stop, err = intake("--packer-stop", folder, exe)
    if rc:
        stop = "The check for packed or protected programs failed" + (f": {err.splitlines()[-1]}" if err else "")
    elif handled_stub and stop and "SteamStub" in stop and any(path.name.lower() in stop.lower() for path, _ in stubs):
        stop = ""
    app_id = build_ios.detect_steam_appid(str(folder))
    if tested and tested.steam_appid.isdigit() and int(tested.steam_appid):
        app_id = int(tested.steam_appid)
    if handled_stub and stub_app_id:
        app_id = stub_app_id
    needs = missing = absent = []
    extra = launcher_files(folder, launcher, {f["path"] for g in groups for f in g["files"]} | {f["path"] for f in steam}) if launcher and bits == 32 else []
    if bits == 32:
        with tempfile.TemporaryDirectory() as tmp:       # a scan writes nothing. The build takes them out again to keep them
            needs, missing, absent = lacking(folder, exe, [f["name"] for g in groups for f in g["files"]] + [f["name"] for f in steam if f["name"].lower() == STEAM_API],
                                             launcher, [f["name"] for f in extra], Path(dest) if dest else None, Path(tmp))
    else:
        saved = game_place.read(Path(dest) / PORT, {}) if dest else {}
        with tempfile.TemporaryDirectory() as tmp:
            libraries = libraries64.find(folder, exe, Path(dest) / GIVEN if dest else None, Path(tmp), saved.get("libraries"))
        needs, missing, absent = (libraries.pop(k) for k in ("needs", "missing", "absent"))
        del libraries["from"]
    choice = "account" if handled_stub or (tested and (tested.provision_steam or int(tested.steam_appid or 0))) else "none"
    choices = steam_choices(bits, steam)
    if handled_stub:
        choices["none"] = ("This game is protected with SteamStub. Choose Transplant's Steam so Steam can verify "
                           "ownership and Transplant can unpack a working copy.")
        choices["game"] = choices["none"]
    args = tested.args.split(",") if tested and tested.args else SOURCE_ARGS if source and not tested else []
    return {
        "folder": str(folder), "title": name, "bits": bits, "engine": "Source engine" if source else "",
        "bytes": size, "count": count, "exe": exe, "programs": rows, "groups": groups,
        "stop": stop, "notes": notes, "preset": known[0] if known else "",
        "launcher": launcher, "launcher_files": extra, "starter_options": [] if launcher else unreal_starter.options(folder, exe),
        **({"libraries": libraries} if bits == 64 else {}),
        "runtime": {"needs": [{**{k: v for k, v in n.items() if k != "path"}, "coming": bool(n["source"] and not n["path"])} for n in needs],
                    "missing": [{"product": "", "source": "", **n} for n in missing], "absent": [n["name"] for n in absent if n["name"] != "d3d8.dll"]},
        "steam": {"files": steam, "app_id": app_id or 0, "choices": choices},
        "suggested": {
            "steam": choice, "launch": shlex.join(args),
            "touch": (tested.touch_input if tested else "") or "xinput",
            "menu_escape": tested.touch_menu_escape if tested else source,
            "launcher": likely[0] if likely else "",
            **({"libraries": {}} if bits == 64 else {}),
        },
    }


def steam_choices(bits, steam):
    """The three choices, each with the reason it cannot be used here, or ''."""
    has = any(f["name"].lower() == STEAM_API for f in steam)
    # The desktop app routes a 64-bit game's own files through a private file set.
    return {"none": "", "account": "", "game": "" if bits == 64 or has else "This game folder has no steam_api.dll"}


# ---- settings ------------------------------------------------------------------------------------------------------

def slug(text):
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-") or "game"


def app_name(text):
    return re.sub(r"[^A-Za-z0-9]", "", text)[:40] or "Game"


def name_of(port):
    """What the game's app is called inside, and so its bundle ID, the folder of its saves and the names of its zips and IPAs.
    Two games can call themselves the same (GIANTS Engine), and a device takes games with one ID for versions of one game.
    So the name of the program is in it, unless that says the same as the title."""
    if port.get("app_name"):
        return port["app_name"]
    title, program = app_name(port["title"]), re.sub(r"[^A-Za-z0-9]", "", PurePosixPath(port["exe"].replace("\\", "/")).stem)
    if program.lower() == title.lower():
        return title
    name = title + program
    return name if len(name) <= 40 else name[:32] + hashlib.sha256(name.encode()).hexdigest()[:8]


def ran_as(dest, port):
    """The name of the Mac app that was built last. The title or the program can have changed since."""
    done = game_place.read(Path(dest) / "done-mac.json", {}) or {}
    return done.get("name") or (Path(done["app"]).stem if done.get("app") else name_of(port))


def title_of(dest, port):
    """What the person calls the game: the name they gave it in the Transplant app, or its title."""
    named = game_place.read(Path(dest) / "name.json", {})
    name = named.get("name") if isinstance(named, dict) else None
    return name.strip() if isinstance(name, str) and name.strip() and name.isprintable() and not name.strip().startswith("-") else port["title"]


def launch_args(text):
    try:
        args = shlex.split(text)
    except ValueError as e:
        raise Problem(f"Launch options: {e}")
    bad = [a for a in args if "," in a or "\n" in a]
    if bad:
        raise Problem(f"Launch options: {bad[0]} has a comma, which separates options in the build settings")
    return args


def module_list(port, before=()):
    """The program, then the files that are on. Files a build already had keep their places, because a module's address
    depends on those before it and a new address means translating it again."""
    on = []
    for name in port["files"]:
        if name.lower() not in on and name.lower() != STEAM_API:
            on.append(name.lower())
    before = [b.lower() for b in before]
    order = [b for b in before if b in on]
    order += [n for n in on if n not in order]
    if port["steam"] == "game":
        order.append(STEAM_API)
    # with a launcher both can have the same name, in different folders
    return [port["exe"] if launcher_of(port) else os.path.basename(port["exe"]), *order]


def options(port):
    out = ["--name", name_of(port), "--display-name", port["title"], "--device-family", "universal"]
    if port["bits"] == 32 or port["steam"] != "none":
        out += ["--steam", port["steam"]]
    if port["steam"] == "account":
        out += ["--steam-appid", str(port["steam_app_id"])]
    if port["bits"] == 32:
        out += ["--touch-input", port["touch"]]
        if port["menu_escape"]:
            out.append("--touch-menu-escape")
        known = preset(port["exe"])                 # measured for the game, so it is not a question in the app
        if known and preset_values(known[1]).tap_pointer:
            out += ["--tap-pointer", preset_values(known[1]).tap_pointer]
        if launcher_of(port):
            out += ["--launcher", launcher_of(port)]
            for name in port.get("launcher_files", []):
                if name.lower() != STEAM_API or port["steam"] == "game":
                    out += ["--launcher-dll", name]
    if port["game_files"] != "inside":
        out.append("--external-data")
    args = launch_args(port["launch"])
    if args:      # with a launcher, the game gets them after the launcher's
        out.append("--args=" + ",".join(args))
    return out


def checked(port):
    """The settings with every value of the kind the build needs, or a Problem."""
    want = {"folder": str, "exe": str, "title": str, "bits": int, "files": list, "steam": str, "steam_app_id": int,
            "launch": str, "touch": str, "menu_escape": bool, "game_files": str}
    for key, kind in want.items():
        if not isinstance(port.get(key), kind):
            raise Problem(f"The settings have no usable {key}")
    port["title"] = port["title"].strip()
    if not port["title"] or not port["title"].isprintable() or port["title"].startswith("-"):
        raise Problem("Give the game a name")
    if port["steam"] not in STEAM or port["touch"] not in ("xinput", "dinput", "keyboard") or \
            port["game_files"] not in GAME_FILES or port["bits"] not in (32, 64):
        raise Problem("The settings have an unknown choice")
    if port["steam"] == "account" and port["steam_app_id"] <= 0:
        raise Problem("Enter the game's Steam App ID to use your Steam account")
    if not all(isinstance(f, str) and re.fullmatch(r"[^/\\\n\-@][^/\\\n]*", f) for f in port["files"]):
        raise Problem("A file to translate has an unusable name")
    if "mac_profile" in port:
        if (port.get("mac_arch", "arm64") not in ("arm64", "x86_64") or
                not isinstance(port["mac_profile"], str) or not port["mac_profile"] or port["bits"] != 64 or
                port["game_files"] != "inside" or port["steam"] != "none" or port["files"] or
                port.get("launcher") or port.get("launcher_files")):
            raise Problem("A Mac game takes launch options only. Its package holds everything else")
    launch_args(port["launch"])
    # Left out by games without a launcher
    for key, kind in (("launcher", str), ("skip_launcher", bool), ("launcher_files", list)):
        if not isinstance(port.get(key, kind()), kind):
            raise Problem(f"The settings have no usable {key}")
    if not isinstance(port.get("prepared_shaders", True), bool):
        raise Problem("The settings have no usable prepared_shaders")
    if not isinstance(port.get("device_shaders", False), bool):
        raise Problem("The settings have no usable device_shaders")
    libraries = port.get("libraries", {})        # without it, a 64-bit game is built as before there was a choice
    if not isinstance(libraries, dict) or not all(
            isinstance(on, bool) and path.isprintable() and not path.startswith(("-", "@")) and not {"", ".", ".."} & set(path.split("/"))
            for path, on in libraries.items()):
        raise Problem("The settings have no usable libraries")
    launcher = port.get("launcher", "")
    if launcher:
        parts = launcher.split("/")
        if not launcher.isprintable() or launcher.startswith("-") or "" in parts or ".." in parts:
            raise Problem("The launcher has an unusable name")
        if launcher.lower() == port["exe"].lower():
            raise Problem("The launcher and the game cannot be the same program")
        if port["bits"] == 64 and launcher_of(port):
            raise Problem("A launcher works with 32-bit games only so far. Skip the launcher")
    if not all(isinstance(f, str) and re.fullmatch(r"[^/\\\n\-@][^/\\\n]*", f) for f in port.get("launcher_files", [])):
        raise Problem("A file of the launcher has an unusable name")
    return port


def rendered(dest, p, sets, scan=None):
    """Regenerate both argument files from the validated settings. The order of the modules so far
    matters for guest addresses, so port.json keeps it."""
    p, sets = config.valid(p, sets)
    port = checked(config.flat(p))
    p["title"] = port["title"]
    before = p.get("moduleOrder") or []
    if not isinstance(before, list) or not all(isinstance(n, str) for n in before):
        raise Problem("Invalid module order")
    if port.get("mac_profile"):
        lines, flags = [], []
    else:
        lines = module_list(port, list(dict.fromkeys(before))) if port["bits"] == 32 else [port["exe"], "--auto"]
        flags = options(port)
    p["moduleOrder"] = lines[1:] if port["bits"] == 32 else []
    files = {PORT: config.encode(p), "modules.args": "".join(line + "\n" for line in lines).encode(),
             "options.args": "".join(flag + "\n" for flag in flags).encode()}
    if (dest / config.SETS).exists() or sets["variants"]:
        files[config.SETS] = config.encode(sets)
    if scan is not None:
        scan.update(folder=p["folder"], port=str(dest))
        files["scan.json"] = config.encode(scan)
    return files


def saved(dest):
    """The settings of a game, in the flat form."""
    p = config.read(dest / PORT)
    config.version(p, PORT)
    return checked(config.flat(p))


def ready(dest):
    """Caller holds game_place.held. Undoes a save that was cut off, and refuses settings of another version of Transplant."""
    config.recover(dest)
    config.inspect(dest)


def save(dest, port, scan=None):
    dest = Path(dest).expanduser().resolve()
    if "schemaVersion" in port:              # else the app's form, which has none
        config.version(port, PORT)
    values = checked(config.flat(port))
    if dest.is_relative_to(Path(values["folder"]).resolve()):
        raise Problem("Keep the port's files outside the game folder")
    dest.mkdir(parents=True, exist_ok=True)
    with game_place.held(dest):
        ready(dest)
        if (dest / game_place.JOURNAL).exists():
            game_kept.settle(dest)
        values["folder"] = game_place.current(dest, values["folder"])
        if game_place.state(dest, values["folder"])[0] not in ("away", "zip"):
            game_folder(values["folder"])
        old, sets = config.load(dest) if (dest / PORT).exists() else ({}, config.no_sets())
        incoming = config.from_form(values)
        if "schemaVersion" in port:
            incoming["steam"].update(port["steam"])
            incoming["activeFileSet"] = port["activeFileSet"]
        elif old:
            incoming["activeFileSet"] = old["activeFileSet"]
        p = config.merge(old, incoming)
        files = rendered(dest, p, sets, scan=scan)
        config.commit(dest, files)
    return dest


def configuration(dest, restore=None):
    dest = Path(dest).expanduser().resolve()
    with game_place.held(dest):
        ready(dest)
        p, sets = config.load(dest)
        checked(config.flat(p))
        if restore:
            if restore not in config.snapshots(dest):
                raise Problem("Choose a saved configuration from this game’s history")
            source = dest / "history" / restore
            previous, saved = config.load(source)
            previous["folder"] = p["folder"]       # a settings restore never moves a game
            scan = config.read(source / "scan.json") if (source / "scan.json").exists() else None
            if scan is None and previous["exe"] != p["exe"] and (dest / "scan.json").exists():
                raise Problem("This snapshot lacks the scan for its program")
            config.commit(dest, rendered(dest, previous, saved, scan))
        return {"schemaVersion": config.SCHEMA, "history": config.snapshots(dest)}


def games_folder():
    return places.games().resolve()


def port_folder(folder, name, mac=""):
    """Where the settings of a new game go: in its folder in the library if it has one, else a new one there. mac: what
    tells a Mac game from others (mac_game in its scan). A newer copy of a Mac game has the same place. Another game with
    its name, or its Windows version, has another one: nothing says that two Windows folders are one game (tools/bring.py asks)."""
    games = games_folder()
    folder = Path(folder).resolve()
    top = folder.relative_to(games).parts[0] if folder.is_relative_to(games) and folder != games else "."
    home = games / (places.name_for(name) if top.startswith(".") else top)        # .unpacked: where tools/mac_port.py puts archives
    for n in range(1, 100):
        dest = home.with_name(home.name + ("" if n == 1 else " (Mac)" if n == 2 and mac else f" {n}")) / places.SETTINGS
        try:
            there = json.loads((dest / "scan.json").read_text())
        except (OSError, ValueError):
            return dest
        if there.get("folder") == str(folder) or (mac and there.get("mac_game", "") == mac):
            return dest
    return dest


# ---- building ------------------------------------------------------------------------------------------------------

def cover_of(dest):
    """The game's cover in its port folder, for --launcher-art, or None. The Transplant app writes cover.jpg there."""
    return next((dest / n for n in ("cover.jpg", "cover.png", "cover.heic") if (dest / n).is_file()), None)


def say(stage, fraction, words):
    PACE.shown = None                                # what counted down to now is over
    if status := Status.now:                         # one variable: a thread of Progress can still be here as the build ends
        status.set(fraction=max(fraction, status.values["fraction"]), words=words, step=None)
    print(f"@P {stage} {fraction:.3f} {words}", flush=True)


class Pace:
    """How long the rest of a step takes, from how fast it went in the last minute. What was kept from an earlier build goes
    many times faster than what has to be made, so the speed since the start would say little."""

    def __init__(self):
        self.seen, self.shown, self.ticking = {}, None, False

    def left(self, step, done, total, work=None, now=None):
        """Seconds, or None while that cannot be told. work: what is left, if that is more than what is not done yet."""
        now, seen = time.monotonic() if now is None else now, self.seen.get(step, [])
        if seen and done < seen[-1][1]:              # the same step of something else
            seen = []
        old = [s for s in seen if now - s[0] >= 60]  # the last of them stays: a step can stand still for longer than that
        seen = self.seen[step] = old[-1:] + seen[len(old):] + [(now, done)]
        spent, went = now - seen[0][0], done - seen[0][1]
        return round((total - done if work is None else work) * spent / went) if spent >= 10 and went > 0 and done < total else None

    def show(self, *step):
        """step: fraction, words, done, total, left, unit"""
        self.shown = step, time.monotonic() + step[4]
        if not self.ticking:
            self.ticking = True
            threading.Thread(target=self.tick, daemon=True).start()

    def tick(self):
        """Counts down while nothing new comes, such as when one large program is translated last."""
        while True:
            time.sleep(5)
            if shown := self.shown:
                (*step, said, unit), until = shown
                left = round(until - time.monotonic())
                if left <= 0:                        # it takes longer than that
                    left = None
                elif (left + 30) // 60 == (said + 30) // 60 and (left < 60) == (said < 60):
                    continue                         # the same in the app's words
                if self.shown is shown:
                    self.shown = ((*step, left, unit), until) if left else None
                    draw(*step, left, unit)


PACE = Pace()


def bar(fraction, words, done, total, step, unit="count", left=...):
    """A step that can be counted, with its own bar and the time that is left once that can be told. step: its name, which Pace
    goes by. unit: "count", or "percent" for a share from 0 to 1. left: seconds or None, if the count says nothing about the time."""
    left = PACE.left(step, done, total) if left is ... else left
    if unit == "percent":
        done, total = int(100 * done / total), 100
    tell_step(fraction, words, done, total, left, unit)
    if left is not None:
        PACE.show(fraction, words, done, total, left, unit)


def tell_step(fraction, words, done, total, left=None, unit=None):
    """How far one long part of the build is, beside the whole build. left: seconds, once they can be told. unit: see bar, else bytes."""
    PACE.shown = None
    draw(fraction, words, done, total, left, unit)


def draw(fraction, words, done, total, left, unit):
    step = {"done": done, "total": total, "left": left, **({"unit": unit} if unit else {})}
    if status := Status.now:
        status.set(fraction=max(fraction, status.values["fraction"]), words=words, step=step)
    print("@S " + json.dumps({"fraction": fraction, "words": words, **step}), flush=True)


class Status:
    """progress.json in the port folder, for as long as a build runs and after it: how far it is, then "done", "error" or
    "stopped". The Transplant app shows a build that something else started from it. A build that was killed leaves no end,
    so the app also looks whether pid is still the process that wrote the file."""
    now = None

    def __init__(self, path, target):
        self.path, self.lock = path, threading.RLock()
        self.values = {"for": target, "pid": os.getpid(), "started": now(), "fraction": 0.0, "words": "Reading the game", "log": False}
        self.set()

    def set(self, **changes):
        with self.lock:
            self.values.update(changes)
            part = self.path.with_name(self.path.name + ".part")
            try:
                part.write_text(json.dumps(self.values, ensure_ascii=False))
                os.replace(part, self.path)
            except OSError as e:                     # a build does not fail for this
                print(f"{self.path.name} was not written: {e}", flush=True)


def lacking(folder, exe, files, launcher, launcher_files, dest, keep):
    """What the files ask for that the game does not have (tools/ms_runtime.py): Microsoft's libraries to put in the app, those
    that should be in the game folder, and parts of Windows that Transplant lacks. dest: the port, or None. keep: a folder for
    what is taken out of the installers in the game folder."""
    paths, own = [], set()
    for program, names in ((exe, files), (launcher, launcher_files)) if launcher else ((exe, files),):
        index = daisy_build.lib_index(str(folder), str((Path(folder) / program).parent) if launcher else None)
        own |= set(index)
        paths += [index[n] for n in dict.fromkeys([os.path.basename(program).lower(), *map(str.lower, names)]) if n in index]
    return ms_runtime.look(Path(folder), paths, own, dest / GIVEN if dest else keep, keep)


def libraries_of(dest, port, folder=None, exe=None, progress=None, prepared=None):
    """What libraries64.find says for a build and the rows that go in, or None for a port that never had the choice."""
    if port["bits"] != 64 or port.get("libraries") is None:
        return None
    found = libraries64.find(folder or port["folder"], exe or port["exe"], dest / GIVEN, dest / "runtime", port["libraries"],
                             progress=progress, prepared=prepared)
    return found, libraries64.included(found, port["libraries"])


def told_libraries(found, rows):
    """The log says what is in the build beside the program's own imports, and what is not. The record of the build keeps it."""
    on = {f["path"] for f in rows}
    for f in rows:
        if not f["auto"]:
            print(f"Also in the app: {f['path']}" + (f", from {f['source']}" if f["product"] else "") + f". {f['why']}", flush=True)
    left = [{"path": f["path"], "why": f["why"] if not f["on"] else "Switched off"} for f in found["files"] if f["path"] not in on]
    for f in left:
        print(f"Left out: {f['path']}. {f['why']}", flush=True)
    return {"included": [f["path"] for f in rows], "left_out": left}


def with_libraries(dest, folder, choice, port, progress=None, prepared=None):
    """A file set together with the libraries the game needs beyond it: (the set, the paths that were added). What the set
    itself says about a library wins."""
    exe = next((p for p in game_data.scan(folder)[0] if variants64.key(p) == variants64.key(choice["exe"])), None)
    if choice["steam"] == "bridge" or not exe or not (found := libraries_of(dest, port, folder, exe, progress, prepared)):
        return choice, []
    choice = {**choice, "files": dict(choice["files"]), "choices": dict(choice["choices"])}
    own = {os.path.basename(variants64.key(p)) for p in (*choice["files"], *choice["choices"])}
    added = []
    # Remember which guest choices came from discovery. A named file set
    # must distinguish these from a request to replace the Mono runtime.
    player = Path(folder) / exe
    layout = {}
    supplied = {variants64.key(p) for p in choice["files"]}
    mono = ((player.parent / "MonoBleedingEdge/EmbedRuntime").is_dir()
            and player.with_name(player.stem + "_Data").joinpath("Managed").is_dir())
    for f in (sorted(found[1], key=lambda row: row.get("companion", False)) if mono else found[1]):
        if f["auto"]:
            continue
        path = variants64.key(f["path"])
        if f["name"].lower() in own:
            # A replacement at the discovered path keeps its slot. It still
            # has to pass all checks for an explicitly selected provider.
            if mono and not f["product"] and (choice["choices"].get(path) == "guest"
                    or (path in supplied and path not in choice["choices"])):
                choice["choices"][path] = "guest"
                layout[path] = dict(automatic=False, late=bool(f.get("late")))
            continue
        if f["product"]:
            variants64.add(dest, choice, found[0]["from"][f["name"]], (PurePosixPath(exe).parent / f["name"]).as_posix())
        else:
            choice["choices"][path] = "guest"
            added.append(path)
            if mono:
                layout[path] = dict(automatic=True, late=bool(f.get("late")))
    if layout:
        choice["unity_layout"] = layout
    return choice, added


def runtime_files(dest, port):
    """(Microsoft's libraries to put in the app, what the game goes without) for a build of a 32-bit game."""
    if port["bits"] != 32:
        return [], []
    files = port["files"] + ([STEAM_API] if port["steam"] == "game" else [])
    needs, missing, _ = lacking(port["folder"], port["exe"], files, launcher_of(port), port.get("launcher_files", []), dest, dest / "runtime")
    for n in needs:
        if n["path"]:
            print(f"{n['name']} goes in the app, from {n['source']}. {', '.join(n['asked_by'][:3])} needs it", flush=True)
    without = [n for n in needs if not n["path"]] + missing
    for n in without:
        print(f"Missing: {n['name']}, which {', '.join(n['asked_by'][:3])} needs" + (f". It is in {n['product']}" if n.get("product") else ""), flush=True)
    return [n["path"] for n in needs if n["path"]], [n["name"] for n in without]


def videos_for(dest, port):
    """(copies of the game's Windows Media videos to put in the app, how many have none), if the game plays them itself."""
    folder = Path(port["folder"])
    names = {n.lower() for n in port["files"]} | {port["exe"].lower()}
    programs = [os.path.join(root, n) for root, _, files in os.walk(folder) for n in files if n.lower() in names]
    if port["bits"] != 32 or not (found := movies.find(folder)) or not movies.plays_them(programs):
        return [], 0

    def told(done, count):
        bar(0.0, "Converting the game's videos", done, count, "videos")
    copies, failed = movies.convert(found, dest / "videos", told)
    if failed and not movies.ffmpeg():
        print(movies.WITHOUT.format(n=len(failed)), flush=True)
    else:
        for video, why in failed.items():
            print(f"Videos: {os.path.relpath(video, folder)} will not play: {why}", flush=True)
    return sorted({str(c) for c in copies.values()}), len(failed)


def here(dest, port):
    """Refuses what needs the game's folder while that is on a drive that is not connected."""
    there, drive = game_place.state(dest, port["folder"])
    if there == "away":
        raise game_place.not_connected(drive)
    if there == "missing" and (gone := game_kept.missing(dest)):
        raise gone


def as_kept(value, was, now):
    """What was found in an unzipped copy, with the names in the game's own folder."""
    if isinstance(value, str):
        return now + value[len(was):] if value == was or value.startswith(was + "/") else value.replace(was + "/", now + "/")
    if isinstance(value, dict):
        return {k: as_kept(v, was, now) for k, v in value.items()}
    return [as_kept(v, was, now) for v in value] if isinstance(value, list) else value


def scan_port(folder, exe, launcher, dest):
    """scan() for a game that has a port folder. Its files can be on a drive that is away, or only in its zip."""
    dest = Path(dest).expanduser().resolve()
    folder = game_place.current(dest, folder)
    here(dest, {"folder": folder})
    if game_place.state(dest, folder)[0] != "zip":
        return scan(folder, exe, launcher, dest)
    with game_place.held(dest), stoppable(), game_kept.at_hand(dest, folder) as real:
        return as_kept(scan(real, exe, launcher, dest), str(game_folder(real)), folder)


@contextlib.contextmanager
def stoppable():
    """A stop ends with the cleaning up done, not at once."""
    def stopped(*_):
        raise game_place.Stopped
    before = [(s, signal.signal(s, stopped)) for s in (signal.SIGTERM, signal.SIGINT)]
    try:
        yield
    finally:
        for s, was in before:
            signal.signal(s, was)


def provide(dest, source):
    """Take what the game lacks out of a file the person has: Microsoft's installer, a cabinet or the DLL itself."""
    dest, source = Path(dest).expanduser().resolve(), Path(source).expanduser().resolve()
    port = saved(dest)
    here(dest, port)
    if not source.is_file():
        raise Problem(f"{source.name} cannot be read")
    with contextlib.ExitStack() as after:
        if game_place.state(dest, port["folder"])[0] == "zip":
            after.enter_context(game_place.held(dest))
            after.enter_context(stoppable())
        folder = after.enter_context(game_kept.at_hand(dest, port["folder"]))
        needs = libraries64.find(folder, port["exe"], dest / GIVEN, dest / "runtime", port.get("libraries"))["needs"] if port["bits"] == 64 else \
            lacking(folder, port["exe"], port["files"], launcher_of(port), port.get("launcher_files", []), dest, dest / "runtime")[0]
    wanted = {n["name"]: n["product"] for n in needs if not n["path"]}
    if not wanted:
        raise Problem("Nothing is missing any more")
    got = ms_runtime.take_out(source, wanted, dest / GIVEN, port["bits"] == 64)
    ms_runtime.note_origin(dest / GIVEN, got, source.name)
    if not got:
        raise Problem(f"{source.name} does not have {', '.join(wanted)} for {port['bits']}-bit programs. Look for {' and '.join(sorted(set(wanted.values()) - {''}))}")
    return got


fingerprint = game_place.fingerprint


def zips_made(dest):
    """zip.json: for each kind of zip, the last one made and the fingerprint of the game it holds."""
    try:
        return json.loads((dest / "zip.json").read_text())
    except (OSError, ValueError, TypeError):
        return {}


def zip_key(kind, variant=""):
    return f"{kind}-{variant}" if variant else kind


def game_zip(dest, port, folder, variant=""):
    """(zip, True if the build must write it). Kept from build to build while the game folder and the kind of zip stay the same.
    variant: a file set's ID. port["overlay"] has the hashes of its imported files, and the zip must hold the same ones."""
    moved = game_place.note_of(dest).get("place")          # with the rest of the game's files, if they were moved
    home = Path(moved) / places.ZIPS if moved else places.zips(dest)
    last = zips_made(dest).get(zip_key(port["game_files"], variant), {})
    same = last.get("files", {}) == port.get("overlay", {})
    if same and last.get("game") == fingerprint(folder) and Path(last["zip"]).is_file():
        return Path(last["zip"]), False
    name, n = name_of(port) + ("-plain" if port["game_files"] == "plain" else ""), 1
    if variant:
        name += "-" + variant
    while True:
        path = home / (f"{name}-files.zip" if n == 1 else f"{name}-files-{n}.zip")
        if not os.path.lexists(path):
            path.parent.mkdir(parents=True, exist_ok=True)
            return path, True
        n += 1


def last_zip(dest, kind, variant=""):
    """An older zip to take unchanged files from: of this file set, of the game as it is, or of another file set."""
    made = zips_made(dest)
    keys = [zip_key(kind, variant), kind, *(k for k in made if k.startswith(kind + "-"))]
    return next((made[k]["zip"] for k in keys if k in made and os.path.isfile(made[k]["zip"])), None)


def package_of(dest, port):
    """The game's .transplant file. A new one takes its place: an older one may not fit the Transplant app any more."""
    return places.builds(dest, places.IOS) / (re.sub(r"[/:\\]", "-", port["title"]).lstrip(".") + ".transplant")


def package_info(package):
    """What the package says about itself: its bundle ID, and the version of the Transplant app that takes it."""
    with zipfile.ZipFile(package) as z:
        info = plistlib.loads(z.read("Info.plist"))
    return {"package_id": info["CFBundleIdentifier"], "package_version": info["TransplantABI"]}


def next_ipa(dest, port):
    name, folder = name_of(port), places.builds(dest, places.IOS)
    folder.mkdir(parents=True, exist_ok=True)
    used = [int(m[1]) for f in os.listdir(folder) if (m := re.match(re.escape(name) + r"-(\d+)\.ipa", f))]
    n = max(used, default=0) + 1
    return folder / f"{name}-{n}.ipa", n


class Progress:
    """Turns the builder's lines, and the objects it has written so far, into stages."""

    def __init__(self, out, modules, zipping):
        self.out, self.modules, self.zipping = out, max(1, modules), zipping
        self.lifted = self.total = self.reused = 0
        self.began = time.time()
        self.stop = threading.Event()
        self.seen, self.stage = [], ""
        self.left = None                    # seconds for the translation

    def step(self, text, now=None):
        """A line of tools/build_ios.py about the game zip: "@S <reuse, small, large or check> <bytes done> <bytes in all>".
        Or about the parts of earlier builds ("saved", how many), or the programs to translate ("modules", their bytes and what is left)."""
        stage, done, total, *work = text.split()[1:]
        done, total, now = int(done), int(total), time.monotonic() if now is None else now
        if stage == "mono":
            say("start", 0.01, "Preparing the Unity Mono runtime for this Mac")
            return
        if stage == "unity":
            bar(0.01 + 0.01 * done / max(1, total), "Preparing Unity assemblies for ARM64", done, total, "assemblies")
            return
        if stage == "saved":
            bar(0.02, "Checking the saved parts", done, total, stage, left=PACE.left(stage, done, total, now=now))
            return
        if stage == "modules":              # the line about the program follows
            self.left = PACE.left(stage, done, total, int(work[0]), now)
            return
        if stage != self.stage:
            self.stage, self.seen = stage, []
        self.seen = [s for s in self.seen if now - s[0] <= 30] + [(now, done)]
        # Small files go one by one and many times slower than large ones, so their speed says nothing about the rest.
        spent, went = now - self.seen[0][0], done - self.seen[0][1]
        left = round((total - done) * spent / went) if stage != "small" and spent >= 5 and went > 0 else None
        part = done / total if total else 1
        words = "Checking the game zip" if stage == "check" else "Reusing the last game zip" if stage == "reuse" else "Writing the game zip" if self.zipping == "plain" else "Compressing the game files"
        tell_step(0.87 + 0.01 * part if stage == "check" else 0.82 if stage == "reuse" else 0.82 + 0.05 * part, words, done, total, left)

    def line(self, text):
        if m := re.match(r"64-bit modules: (.+)", text):
            self.modules = len(m[1].split())
            say("translate", 0.02, "Translating the game")
        elif re.match(r"\S.*: (32-bit|64-bit|up to date|reused translation|base 0x[0-9a-f]+, lifted )", text):
            self.lifted += 1
            name = text.rsplit("/", 1)[-1].split(":")[0]
            if ": reused translation" in text or ": up to date" in text:
                self.reused += 1
                words = "Reusing the translations"
            else:
                words = f"Translated {name}"
            done = min(self.lifted, self.modules)
            bar(0.02 + 0.28 * done / self.modules, words, done, self.modules, "programs", left=self.left)
        elif m := re.match(r"Compiling (\d+) (?:lifted C files|parts of the 64-bit guest code)", text):
            self.total = int(m[1])
            say("compile", 0.30, "Compiling and reusing game code")
            threading.Thread(target=self.count, daemon=True).start()
        elif re.match("Archived (64-bit )?guest code", text):
            self.stop.set()
            say("app", 0.82, {"blocks": "Compressing the game files", "plain": "Writing the game zip"}.get(self.zipping, "Building the app"))
        elif m := re.match(r"(\d+)/(\d+) processed", text):
            bar(0.82 + 0.06 * int(m[1]) / int(m[2]), "Preparing the shaders", int(m[1]), int(m[2]), "shaders9")
        elif re.match("Generated (64-bit )?Xcode project", text):
            self.stop.set()
            say("app", 0.88, "Building the app")
        elif text.startswith("Built "):
            say("app", 0.96, "Checking the app")

    def count(self):
        while not self.stop.wait(2):
            done = 0
            for path in [p for at in ("m_*.a64/*.ios.o", "launcher/m_*.a64/*.ios.o", "obj64_*/*.o") for p in self.out.glob(at)]:
                try:
                    done += os.stat(path).st_mtime >= self.began
                except OSError:
                    pass
            done = min(done, self.total)
            if not self.stop.is_set():
                bar(0.30 + 0.50 * done / self.total, "Compiling and reusing game code", done, self.total, "compile")


ERRORS = (
    (r"Needed module failed to lift/compile: (.+)", "Could not translate {0}. Switch it off if the game can do without it, then build again"),
    (r"Steam helper stopped: Steam initialization failed", "Open Steam on this Mac and sign in, then build again. Steam has to confirm that you own this game"),
    (r"(iOS [\d.]+) is not installed", "Xcode does not have {0} yet, which an app for iPhone and iPad needs. In Xcode, choose Settings > Components and get it there, then build again"),
    (r"Steam helper stopped: (.+)", "Steam could not confirm that you own this game: {0}"),
    (r"^(?:error|ConnectionError): (.+)", "{0}"),
)


def explain(lines):
    for text in reversed(lines):
        for pattern, words in ERRORS:
            if m := re.search(pattern, text):
                return words.format(*(g.strip() for g in m.groups()))
    for text in reversed(lines):
        if text.strip() and not text.startswith((" ", "Traceback", "@")):
            return text.strip()[:400]
    return "The build stopped without saying why"


def variant(dest, request):
    """The desktop editor can change a file set while the game's drive is away."""
    dest = Path(dest).expanduser().resolve()
    with game_place.held(dest), stoppable():
        ready(dest)
        game_kept.settle(dest)
        port = saved(dest)
        if request.get("op") == "report" and port["bits"] == 32:
            raise Problem("Only 64-bit games log which files they load")
        if request.get("op") == "report":
            log = container(ran_as(dest, port)) / "Documents/DAISY Logs/Current.log"
            note = dest / "built-mac.json"
            if not note.exists() or not log.is_file() or log.stat().st_mtime < note.stat().st_mtime:
                raise Problem("Run this file set on this Mac first")
            last = game_place.read(note, {}).get("providers", {})
            if not last or last["name"] != variants64.active(dest)[0]:
                raise Problem("The last Mac build used another file set")
            lines = [line for line in end_of(log).splitlines() if line.startswith(("w64: provider ", "w64: missing "))]
            return list(dict.fromkeys(lines)) or ["The log has no provider entries"]
        state = variants64.edit(dest, port, request)
        name = state["active"]
        if request.get("op", "show") not in ("show", "check"):
            p, sets = config.load(dest)
            p["activeFileSet"] = name or "Original"
            sets["variants"] = state["variants"]
            config.commit(dest, rendered(dest, p, sets))
        answer = {"active": name, "names": list(state["variants"]), "sets": state["variants"], "candidates": [], "problem": ""}
        if not name and request.get("op") not in ("show", "check"):
            return answer
        choice = state["variants"].get(name)
        if choice:
            answer.update(appID=port["steam_app_id"])
            answer.update(choice)
        candidates = dest / "candidates64.json"
        folder = port["folder"]
        location = game_place.state(dest, folder)[0]
        paths = game_place.read(candidates, [])
        try:
            if location in ("away", "missing") or (location == "zip" and request.get("op") != "check"):
                answer["deferred"] = True
                answer["problem"] = "Check the files before building. " + (
                    "Checking unzips the game temporarily." if location == "zip" else "Reconnect the game drive first.")
            else:
                with game_kept.at_hand(dest, folder) as real:
                    # Browsing Original never activates a plan or applies stricter import checks.
                    if choice:
                        view, empty = variants64.inputs(dest, real, choice)
                        originals = (p for p, src in view.values() if src.is_relative_to(Path(real)))
                    else:
                        originals = game_data.scan(real)[0]
                    paths = [p for p in originals if p.lower().endswith((".exe", ".dll", ".asi"))]
                    game_place.write(candidates, paths)
                    if choice:
                        notes = []
                        with file_set(dest, real, name, choice, port, notes.append, snapshot=(view, empty)) as result:
                            answer["plan"] = result[0]
                        if notes:
                            answer["preparation"] = notes
        except (SystemExit, OSError) as e:
            answer["problem"] = str(e)
        if choice:
            paths = [*choice["choices"], *paths, *choice["files"]]
        names = {variants64.key(p): p for p in paths}
        answer["candidates"] = sorted(names.values(), key=variants64.key)
        # What Transplant can answer in place of a file, so that only these offer it
        answer["builtin"] = [p for p in answer["candidates"] if port["bits"] == 64 and variants64.windows(os.path.basename(p).lower())]
        return answer


variant_id = variants64.variant_id


@contextlib.contextmanager
def file_set(dest, folder, name, choice, port, notify, *, snapshot=None, progress=None, desktop=False):
    """Prepare the effective input, after the person's overrides. Preview and build see identical bytes."""
    view, empty = snapshot or variants64.inputs(dest, folder, choice)

    def selected():
        for path, (rel, src) in view.items():
            if not path.endswith(prepare_pe.SUFFIXES):
                continue
            mode = choice["choices"].get(path)
            if mode in ("data", "absent", "host"):
                continue
            if path.endswith(".exe") and path not in (variants64.key(choice["exe"]), variants64.key(launcher_of(port) or "")):
                continue
            dll = Path(path).name
            if choice["steam"] == "bridge" and dll == "steamclient64.dll":
                continue
            if dll in variants64.STEAM | {variants64.STEAM32} and mode != "guest" and choice["steam"] not in ("game", "bridge"):
                continue
            yield rel, src

    with prepare_pe.copies(selected(), notify) as changed:
        # Discovery must read an explicit replacement even if it was already uncompressed.
        effective = {variants64.key(r): view[variants64.key(r)][1] for r in choice["files"]}
        effective.update((variants64.key(r), src) for r, src in changed.items())
        full, added = with_libraries(dest, folder, choice, port, progress, effective) if not desktop else (choice, [])
        if full is not choice:
            view, empty = variants64.inputs(dest, folder, full)
        hashes = {}
        if changed:
            full = {**full, "files": dict(full["files"])}
            supplied = {variants64.key(r): r for r in full["files"]}
            for rel, src in changed.items():
                path = variants64.key(rel)
                view[path] = (rel, src)
                hashes[rel] = game_data.sha256(src)
                if path in supplied:
                    full["files"][supplied[path]] = hashes[rel]
        plan = planned(dest, folder, name, full, added, port, view, progress)
        yield plan, (view, empty), hashes


def planned(dest, folder, name, choice, added, port, view=None, progress=None):
    """Preview and build with the same choices. Only builds write progress."""
    view = view or variants64.inputs(dest, folder, choice)[0]
    if port["bits"] == 64:
        return variants64.resolve(view, name, choice, added=added, progress=progress)
    return variants64.resolve32(view, name, choice, port, bool(launcher_of(port)))


def checking(name):
    """Throttle updates for small DLLs. Discovery has no total until the last import is followed."""
    last, shown = None, 0

    def update(stage, done, total):
        nonlocal last, shown
        now = time.monotonic()
        if last == stage and done != total and now - shown < 0.2:
            return
        last, shown = stage, now
        if total:
            bar(0.0, f"{stage} for {name}", done, total, stage)
        else:
            say("start", 0.0, f"{stage} for {name} ({done} read)")

    return update


def packed_data(folder, exe, plan):
    """A known compressed neighbour kept as data is never translated. Still check it for protection."""
    if not plan:
        return []
    parent = Path(exe).parent
    selected = {variants64.key(m["path"]) for m in plan["modules"]}
    excluded = set(plan["host"]) | set(plan["absent"])
    if plan["steam"] != "game" and "names" in plan:
        excluded.add(variants64.STEAM32)
    data = []
    for path in (Path(folder) / parent).iterdir():
        if path.suffix.lower() != ".dll" or not path.is_file():
            continue
        rel = variants64.key((parent / path.name).as_posix())
        if rel in selected:
            continue
        if path.name.lower() in excluded or plan["choices"].get(rel) in ("data", "absent", "host"):
            if prepare_pe.format_of(path):
                data.append(path.name)
    return data


def report_preparation(message):
    say("start", 0.0, message)
    print(message, flush=True)


def build(dest, target, no_zip=False):
    dest = Path(dest).expanduser().resolve()
    try:
        build_jobs.check()
    except ValueError as e:
        raise Problem(str(e))
    if not (dest / PORT).is_file():
        raise Problem(f"The port's settings cannot be read: there is no {PORT} in {dest}")
    try:
        with game_place.held(dest), ms_download.allowed(lambda product, done, total: tell_step(0.01, f"Getting {product}", done, total)):
            ready(dest)
            game_kept.settle(dest)
            p, sets = config.load(dest)
            config.commit(dest, rendered(dest, p, sets))
            settings = checked(config.flat(p))
            if no_zip and (settings.get("mac_profile") or target == "desktop" or settings["game_files"] == "inside"):
                raise Problem("--no-zip needs a Windows game built with external files for mac, iphone or library")
            if settings.get("mac_profile"):
                if target != "library":
                    raise Problem("Build this Mac game for the Transplant library.")
                Status.now = Status(dest / "progress.json", target)
                package = package_of(dest, settings)
                with stoppable():
                    try:
                        mac_port.build(dest, settings, package, cover_of(dest), say)
                    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
                        raise Problem(f"Mac package build failed. Check library.log. {exc}") from exc
                    done = {"for": target, "app": "", "ipa": "", "package": str(package),
                            "package_bytes": package.stat().st_size, "zip": "", "zip_bytes": 0,
                            "game_files": "inside", "steam": "", "added": [], **package_info(package)}
                    return finished(dest, target, done)
            folder = settings.get("folder", "")
            name, choice = variants64.active(dest)
            wide = settings["bits"] == 64
            with contextlib.ExitStack() as after:
                if choice or game_place.state(dest, folder)[0] == "zip":
                    Status.now = Status(dest / "progress.json", "mac" if target == "desktop" else target)
                after.enter_context(stoppable())
                real = after.enter_context(game_kept.at_hand(dest, folder, lambda v, words: bar(0.0, words, v, 1, "unzip", "percent")))
                if choice:
                    if target != "desktop" and choice["steam"] == "bridge":
                        raise Problem("The Steam client bridge needs the desktop Mac builder (--for desktop)")
                    if target == "desktop" and wide and choice["steam"] in ("none", "account"):
                        raise Problem("Use This Mac (Mac Catalyst) for Transplant’s Steam support")
                    if target != "desktop" and choice["files"] and (no_zip or settings["game_files"] == "none"):
                        raise Problem("Choose a zip or Inside the app so the supplied files travel with this build")
                    here(dest, settings)
                    say("start", 0.0, "Checking " + name)
                    progress = checking(name)
                    plan, snapshot, prepared = after.enter_context(file_set(
                        dest, real, name, choice, settings, report_preparation, progress=progress, desktop=target == "desktop"))
                    for line in plan["limits"][1:] if wide else []:
                        print(line, flush=True)
                    if choice["steam"] == "account" and not choice.get("appID", settings["steam_app_id"]):
                        raise Problem("Enter the Steam App ID before building")
                    say("start", 0.0, "Preparing a separate copy of the game")
                    real = after.enter_context(variants64.materialize(dest, real, choice, snapshot=snapshot))
                else:
                    def report_original(message):
                        if not Status.now:
                            Status.now = Status(dest / "progress.json", "mac" if target == "desktop" else target)
                        report_preparation(message)
                    real, prepared = after.enter_context(prepare_pe.directory(
                        real, report_original, programs=(settings["exe"], launcher_of(settings))))
                options = {"unpacked": prepared} if prepared else {}
                if choice:
                    options["plan"] = plan
                build_port(dest, target, real, no_zip=no_zip, **options)
    except BaseException as e:
        if isinstance(e, game_place.Stopped):
            if Status.now:
                Status.now.set(stopped=True)
            print("Stopped", flush=True)
            sys.exit(130)
        if Status.now:
            Status.now.set(error=str(e) if isinstance(e, Problem) else f"The build stopped: {e or type(e).__name__}")
        raise
    finally:
        Status.now = None


def library_place(dest):
    """The Direct3D 11 and 12 library of a game's files. One is made, for iOS, and Mac Catalyst loads that too."""
    return dest / "shaders11"


def older_for_12(port):
    """How the shaders in the form of Direct3D 11 are prepared for Direct3D 12 too, as an option of tools/find_d3d11_shaders.py, or "". The
    files hold them once, and nothing says what they are for. A game that offers both can change to Direct3D 12 at any time, in its own
    settings or with a launch option, also on a phone, and nobody has to build again for that. So an option for Direct3D 11 takes nothing away."""
    options = [*unreal_starter.options(port["folder"], port["exe"]), *launch_args(port.get("launch", ""))]
    if any(re.fullmatch(r"[-/](?:force-)?(?:d3d|dx)12", o.lower()) for o in options):
        return "--older"
    exe = Path(port["folder"]) / port["exe"]
    if listed := unity_shaders.graphics(exe.with_name(exe.stem + "_Data")):
        return "--older" if 18 in listed else ""
    if not exe.is_file() or not build_ios.names_dll([exe], rb"d3d12"):
        return ""
    # One that also names Direct3D 11 mostly has other shaders for 12, and then these are not for it
    return "--older-alone" if build_ios.names_dll([exe], rb"d3d11") else "--older"


def game_shaders(dest, port, started=lambda p: None, own=False):
    """The Direct3D 9, 11 and 12 shaders in the game's own files go in the build, so nobody has to play first. Searched once,
    and again when the game folder or the search changes. started: is given each program, so it can be stopped. own: the person
    made the library by hand."""
    tools, note = HERE / "tools", dest / "shaders.json"
    used = [tools / "find_d3d9_shaders.py"]
    if port["bits"] == 64:
        if own:
            return
        used += [tools / "find_d3d11_shaders.py", tools / "unity_shaders.py", tools / "dx12_shaders.py", tools / "geometry.py",
                 tools / "build_dx11lib.py", HERE / "pe2mac" / "dxbc.py"]
    mark = [fingerprint(port["folder"]), hashlib.sha256(b"".join(f.read_bytes() for f in used)).hexdigest()]
    if "overlay" in port:
        mark[1] += hashlib.sha256(json.dumps(port["overlay"], sort_keys=True).encode()).hexdigest()
    if older := older_for_12(port) if port["bits"] == 64 else "":
        mark[1] += "+12" + older[7:]
    if game_place.read(note) == mark:
        return

    def run(*command):
        p = subprocess.Popen([sys.executable, "-I", "-B", *map(str, command)], stdout=subprocess.PIPE, text=True, errors="replace", start_new_session=True)
        started(p)
        with p.stdout:
            for text in p.stdout:
                print(text, end="", flush=True)
                if m := re.match(r"(\d+)/(\d+) compiled", text):
                    bar(0.015, "Preparing the shaders", int(m[1]), int(m[2]), "shaders")
                elif m := re.match(r"(\d+) of (\d+) shaders are ready", text):
                    say("start", 0.015, f"{m[1]} of {m[2]} shaders kept from an earlier build")
        return p.wait() == 0
    say("start", 0.01, "Looking for shaders in the game's files")
    try:
        ok = library_11(dest, port, tools, run, older) if port["bits"] == 64 else run(used[0], port["folder"], dest / "shaders")
    finally:
        started(None)
    if ok:
        note.write_text(json.dumps(mark))
    else:
        print("Some shaders could not be prepared. The next build will try again", flush=True)


def archives_of(folder):
    """What tools/dx12_library.py reads of a game: [name, size, date] of each archive, whatever else changed in the game.
    Dates count in steps of two seconds, as some drives keep them, so moving the game changes nothing here."""
    found = []
    for root, _, names in os.walk(folder):
        for n in names:
            if n.lower().endswith((".utoc", ".ucas")) and not n.startswith("._"):
                st = os.stat(os.path.join(root, n))
                found.append([os.path.relpath(os.path.join(root, n), folder), st.st_size, st.st_mtime_ns // 2_000_000_000])
    return sorted(found)


def same_library(dest, library, mark):
    """The folder of another file set, or of the game without one, whose Direct3D 12 library was made from the same archives."""
    shared = places.shared(dest)
    for home in (shared, *sorted((shared / "Sets").glob("*"))):
        other = library_place(home)
        if other != library and game_place.read(other / "dx12.json") == mark:
            return other
    return None


def library_12(dest, port, library, sdk, started=lambda p: None):
    """Every Direct3D 12 shader in the game's files, ready for any root signature (tools/dx12_library.py): nobody has to play first,
    on a Mac or a phone. Made once for all file sets, and again when the archives, the tools or the system it is for change."""
    tools, out, note = HERE / "tools", library / "sc" / "dx12.own", library / "dx12.json"
    used = [tools / f for f in ("dx12_library.py", "dx12_own.py", "unreal_archives.py", "convert_learned_stages.py", "msc12/target_os.c")]
    unpacks = bool(unreal_archives.unpacker() or unreal_archives.cargo())
    loose = sorted(p.stem for p in (library / "dxil").glob("own_*.dxc"))
    archives = archives_of(port["folder"])
    if not loose and not archives:
        out.unlink(missing_ok=True)
        return
    mark, failed = [archives, hashlib.sha256(b"".join(f.read_bytes() for f in used) + repr((sdk, unpacks, loose)).encode()).hexdigest()], False
    if game_place.read(note) == mark:
        return
    if other := same_library(dest, library, mark):
        note.unlink(missing_ok=True)
        out.unlink(missing_ok=True)
        if (made := other / "sc" / "dx12.own").is_file():       # there is none if the archives have no shaders
            out.parent.mkdir(parents=True, exist_ok=True)
            part = out.with_name(out.name + ".part")
            part.unlink(missing_ok=True)
            if not game_place.clone(made, part):
                shutil.copy2(made, part)
            os.replace(part, out)
        library.mkdir(parents=True, exist_ok=True)
        game_place.write(note, mark)
        print("The Direct3D 12 shaders of the game's files are those of another file set", flush=True)
        return
    say("start", 0.017, "Looking for Direct3D 12 shaders in the game's archives")
    out.unlink(missing_ok=True)             # one of another system or version is worse than none
    note.unlink(missing_ok=True)
    p = subprocess.Popen([sys.executable, "-I", "-B", *map(str, (tools / "dx12_library.py", port["folder"], out, "--sdk", sdk, "--loose", library / "dxil"))],
                         stdout=subprocess.PIPE, text=True, errors="replace", start_new_session=True)
    started(p)
    try:
        with p.stdout:
            for text in p.stdout:
                if m := re.match(r"(\d+) of (\d+) Direct3D 12 shaders converted", text):
                    bar(0.017, "Preparing the Direct3D 12 shaders", int(m[1]), int(m[2]), "shaders12")
                else:
                    failed |= "could not be made" in text
                    print(text, end="", flush=True)
        if p.wait() == 0:
            library.mkdir(parents=True, exist_ok=True)
            if not failed:              # without the network the unpacker cannot be made: the next build tries again
                note.write_text(json.dumps(mark))
        else:
            print("The Direct3D 12 shaders in the game's files could not be prepared. The next build will try again", flush=True)
    finally:
        started(None)


def own_library(dest):
    """whether the port's options already name a Direct3D 11 library, made by hand"""
    try:
        return any(o.startswith("--d3d11-shaders") for o in (dest / "options.args").read_text().splitlines())
    except OSError:
        return False


def library_11(dest, port, tools, run, older=""):
    """Keep the D3D11 library and the self-contained DXIL inputs from the same scan."""
    out, part = library_place(dest), dest / "shaders11.part"
    shutil.rmtree(part, ignore_errors=True)
    try:
        if not run(tools / "find_d3d11_shaders.py", port["folder"], part / "dxbc", "--dxil", part / "dxil", *filter(None, [older]), "--geometry", part / "geometry"):
            return False
        count = len(list((part / "dxbc").glob("*.dxbc")))
        if count:
            say("start", 0.015, f"Preparing {count} shaders")
            jobs = max(1, min(8, (os.cpu_count() or 2) - 2))
            if not run(tools / "build_dx11lib.py", part / "dxbc", part, "--sdk", "iphoneos", "--jobs", jobs,
                       "--cache", str(out) + "-compiled"):
                # An unrelated D3D11 compiler failure must not discard the DXIL
                # scan. Keep the previous library and retry on the next build.
                for inputs in ("dxil", "geometry"):
                    if (part / inputs).is_dir():
                        out.mkdir(exist_ok=True)
                        shutil.rmtree(out / inputs, ignore_errors=True)
                        os.replace(part / inputs, out / inputs)
                return False
        shutil.rmtree(part / "dxbc", ignore_errors=True)
        shutil.rmtree(out, ignore_errors=True)
        if part.is_dir() and any(part.iterdir()):
            os.replace(part, out)
        return True
    finally:
        shutil.rmtree(part, ignore_errors=True)


def kept_shaders(dest, port):
    """The Direct3D 9 shaders the Mac app has met go in the next build, so a phone does not make them during play.
    Copies stay in the port folder, for when that app or its data is gone. Returns how many there are."""
    if port["bits"] != 32:
        return 0
    name, kept = ran_as(dest, port), places.shared(dest) / "shaders"
    try:
        met = sorted((container(name) / "Library/Application Support" / name / "learn/d3d9").glob("*.recipe"))
        for f in met:
            if not (kept / f.name).exists():
                kept.mkdir(parents=True, exist_ok=True)
                part = kept / (f.name + ".part")
                part.write_bytes(f.read_bytes())
                os.replace(part, kept / f.name)
    except OSError as e:      # macOS can refuse another app's data
        print(f"The shaders the Mac app has met cannot be read: {e}", flush=True)
    return len(list(kept.glob("*.recipe")))


def other_airs(other, out):
    """The Direct3D 9 shaders that the build for the other system compiled. Their names are hashes of all they were made from, and
    tools/ios_shaderlib.py takes away what it does not use."""
    for f in (other / "shaders-air").glob("*.air"):
        kept = out / "shaders-air" / f.name
        if not kept.exists():
            kept.parent.mkdir(parents=True, exist_ok=True)
            buildcache._copy(f, kept)


def microsoft64(dest, port):
    """The folder where tools/daisy64.py looks for Microsoft's libraries that the game lacks."""
    if ms_runtime.kit(True).is_dir():
        return ms_runtime.kit(True)
    keep = dest / "runtime"
    keep.mkdir(exist_ok=True)
    libraries64.find(port["folder"], port["exe"], dest / GIVEN, keep, port.get("libraries"))       # puts them there
    for own in (dest / GIVEN).glob("*.dll"):
        shutil.copy2(own, keep)
    return keep


def build_port_mac64(dest, port, settings, started, plan=None, unpacked=None):
    """Build a 64-bit game as a desktop Mac app with tools/daisy64.py, with the game's own windows and Steam library. It
    makes its shaders as it runs. `build --for mac` makes the Mac Catalyst app, which has them. The same progress.json and log that the
    Transplant app follows are written here, so a build started from a terminal appears in its window."""
    name, folder = name_of(port), port["folder"]
    out = places.builds(dest, places.MAC) / "Desktop"      # the player's saves are in it
    if plan:
        out = places.build_set(dest, places.MAC, variant_id(plan["name"])) / "Desktop"
        out.mkdir(parents=True, exist_ok=True)
        game_place.write(out / "selection.json", plan)
    exe = Path(folder) / port["exe"]
    command = [sys.executable, "-I", "-B", "-u", str(HERE / "tools" / "daisy64.py"),
               str(exe.parent), exe.name, name, "--arch", "arm64", "--top", str(folder)]
    if plan:
        command += ["--providers64", str(out / "selection.json")]
    first = [a for a in unreal_starter.options(folder, port["exe"]) if "," not in a]
    launch = unreal_starter.with_starter(first, launch_args(port["launch"]))
    if launch:
        command += ["--args", ",".join(launch)]         # daisy64.py does not read --args=
    if (own := dest / "mac.args").is_file():        # options of daisy64.py for this game, one on a line, as in options.args
        command += [line.strip() for line in own.read_text().splitlines() if line.strip()]
    env = dict(os.environ, DAISY_ARCH="arm64", DAISY_OUT=str(out))
    env.setdefault("DAISY_SYS", str(microsoft64(dest, port)))
    print("$ " + shlex.join(command), flush=True)
    note = dest / "built-mac.json"
    record = {"for": "mac", "started": now(), "transplant": transplant_version(), "settings": settings,
              "modules": [port["exe"], "--auto"], "options": [], "added": [], "missing": [], "videos": 0,
              "videos_without_copy": 0, "jobs": None, "result": "stopped before the end"}
    if unpacked:
        record["unpacked"] = unpacked
    if plan:
        record.update(providers=plan, modules=[m["path"] for m in plan["modules"]])
    note.write_text(json.dumps(record, indent=1, ensure_ascii=False))
    tail = []
    with listed(dest, "desktop", env, record):
        child = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace",
                                 env=env, start_new_session=True)
        started(child)
        reused = total_modules = 0
        with open(dest / "mac.log", "w") as log:
            Status.now.set(log=True)
            for text in child.stdout:
                log.write(text)
                log.flush()
                text = text.rstrip("\n")
                print(text, flush=True)
                tail = (tail + [text])[-200:]
                if text.startswith("@JOBS "):
                    build_jobs.note(record, text)
                    note.write_text(json.dumps(record, indent=1, ensure_ascii=False))      # a build that is stopped keeps it too
                if text.startswith("@CACHE "):
                    record["cache"] = json.loads(text[7:])
                if m := re.fullmatch(r"@MODULES (\d+)", text):
                    total_modules = int(m[1])
                if ": reused translation" in text:
                    reused += 1
                if m := re.match(r"@P (data|rewrite|compile) ([0-9.]+)$", text):
                    stage, v = m.group(1), float(m.group(2))
                    if stage == "data":
                        bar(0.01 + 0.04 * v, "Copying the game files", v, 1, "data", "percent")
                    elif stage == "rewrite":
                        bar(0.05 + 0.20 * v, f"Reused {reused} of {total_modules} translations" if reused else "Translating the game", v, 1, "translate", "percent")
                    else:
                        bar(0.25 + 0.70 * v, "Compiling and reusing game code", v, 1, "compile", "percent")
        failed = child.wait()
        record.update(ended=now(), result="failed: " + explain(tail) if failed else "finished")
        note.write_text(json.dumps(record, indent=1, ensure_ascii=False))
    if failed:
        raise Problem(explain(tail))
    app = out / f"{name}.app"
    if not app.exists():
        raise Problem("The build finished without making the app")
    steam = next((t.split(": ", 1)[1] for t in tail if t.startswith("steam bridge: ")), "")
    done = {"for": "mac", "app": str(app), "ipa": "", "zip": "", "zip_bytes": 0,
            "game_files": port["game_files"], "steam": steam, "added": []}
    if plan:
        done["variant"] = plan["name"]
        game_place.write(dest / "done-mac.json", done)
    say("done", 1.0, "Done")
    Status.now.set(done=done)
    print("@DONE " + json.dumps(done), flush=True)


def in_cache(dest, settings):
    """(settings, file set, the game's files) as tools/pieces.py compares them with those of the last build."""
    name, choice = variants64.active(dest)
    folder = settings["folder"]
    return {**settings, "set": choice}, variant_id(name) if choice else "", fingerprint(folder) if os.path.isdir(folder) else None


@contextlib.contextmanager
def listed(dest, target, env, record):
    """The build in this block lists what it uses of the cache. record: gets what the build says about itself.
    A list that cannot be written stops no build: the app then only cannot say what the next one will find."""
    path = None
    with contextlib.suppress(OSError, ValueError, Problem):
        settings, name, mark = in_cache(dest, saved(dest))
        path = pieces.begin(dest, target, name, settings, mark, env)
    try:
        yield
    finally:
        if path:
            with contextlib.suppress(OSError):
                pieces.end(path, record, record["result"] == "finished")


def forecasts(dest):
    """What a build for each system would find in the cache, for the Transplant app."""
    dest = Path(dest).expanduser().resolve()
    settings = saved(dest)
    if settings.get("mac_profile"):
        return {}
    settings, name, mark = in_cache(dest, settings)
    made = pieces.made_with(settings["bits"])
    return {t: pieces.forecast(dest, t, settings, name, mark, made) for t in ("mac", "library", "iphone")}


def app_folder(dest, target, sdk=""):
    """Where the app of a target is made. A package for the Transplant app and a separate app share their translated code."""
    if target in ("mac", "desktop"):
        return places.builds(dest, places.MAC) / ("App" if target == "mac" else "Desktop")
    return places.builds(dest, places.IOS) / ("App" if sdk in ("", "iphoneos") else "Simulator")


def renamed(out, name):
    """Takes away what a build under another name generated here: the tools expect one project and one library of code."""
    for old in [p for p in out.glob("*.xcodeproj") if p.stem != name]:
        shutil.rmtree(old)
    for old in out.glob("lib*Guest*.a"):
        if not re.fullmatch(rf"lib{re.escape(name)}Guest(64)?(-\w+)?\.a", old.name):
            old.unlink()


def build_port(dest, target, folder=None, plan=None, no_zip=False, *, unpacked=None):
    """folder: a copy out of the game's zip for this build, if only that is kept."""
    try:
        settings = saved(dest)
    except (OSError, ValueError) as e:
        raise Problem(f"The port's settings cannot be read: {e}")
    here(dest, settings)
    if no_zip:
        print("Using external files without making a zip for this build", flush=True)
        settings = dict(settings, game_files="none")
    folder = folder or settings["folder"]
    port = {**settings, "folder": folder}
    if plan:
        port["app_name"] = name_of(port)            # a set can start another program and is still the same game
        port.update(exe=plan["exe"], overlay=plan["files"], steam=plan["steam"])
        if port["bits"] == 32:
            port["files"] = plan["names"]
        elif port["steam"] != "account":
            port["steam"] = "none"          # the plan says who answers Steam, not this option
        if port["steam"] == "account":
            port["steam_app_id"] = variants64.active(dest)[1].get("appID", port["steam_app_id"])
    if unpacked:
        port["overlay"] = {**port.get("overlay", {}), **unpacked}
    for exe in filter(None, (port["exe"], launcher_of(port))):
        exe_path = Path(port["folder"]) / exe
        stubs, stub_supported, stub_app_id, stub_problem = (
            steamstub_status(port["folder"], exe) if port["bits"] == 64 and exe_path.is_file() else ([], False, 0, ""))
        handled_stub = bool(stubs and stub_supported)
        if stubs and not stub_supported:
            raise Problem(f"This game is protected with SteamStub: {stub_problem}")
        if handled_stub:
            if port["steam"] != "account":
                raise Problem("This game is protected with SteamStub. Choose Transplant's Steam so Steam can verify "
                              "ownership and Transplant can unpack working copies")
            if port["steam_app_id"] != stub_app_id:
                raise Problem(f"This game's Steam App ID is {port['steam_app_id']}, but its SteamStub header says "
                              f"{stub_app_id}. Rescan the game and build again")
        data = packed_data(port["folder"], exe, plan)
        for dll in data:
            print(f"{dll} stays compressed as data under the selected provider plan", flush=True)
        rc, stop, _ = intake("--packer-stop", port["folder"], exe, *data)
        if rc or stop:
            if handled_stub and "SteamStub" in stop and any(path.name.lower() in stop.lower() for path, _ in stubs):
                continue
            raise Problem(stop or "The check for packed or protected programs failed")
    if target == "desktop" and port["bits"] != 64:
        raise Problem("The desktop build is for 64-bit games")
    Status.now = Status(dest / "progress.json", "mac" if target == "desktop" else target)
    child = None

    def cancel(*_):
        if child:
            try:
                os.killpg(child.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
        if plan or unpacked:
            # Unwind both contexts, including the potentially large derived game folder.
            raise game_place.Stopped
        Status.now.set(stopped=True)
        print("Stopped", flush=True)
        game_kept.clean(dest)
        os._exit(130)
    signal.signal(signal.SIGTERM, cancel)
    signal.signal(signal.SIGINT, cancel)
    say("start", 0.0, "Reading the game")
    if not (dest / "scan.json").exists():             # what puts a game on the app's list
        try:
            found = as_kept(scan(folder, port["exe"], launcher_of(port), dest), folder, settings["folder"])
            (dest / "scan.json").write_text(json.dumps({**found, "port": str(dest)}, ensure_ascii=False))
        except (Problem, OSError) as e:
            print(f"The Transplant app will not list this game: {e}", flush=True)
    if target == "desktop":
        if port.get("libraries"):
            print("The choice of libraries is for the Mac and the iPhone and iPad app. The desktop build finds its own", flush=True)

        def build_started(p):
            nonlocal child
            child = p
        return build_port_mac64(dest, port, settings, build_started, plan, unpacked)
    runtime, without = runtime_files(dest, port)
    libraries, extra, late = None, [], []
    if not plan and (found := libraries_of(dest, port)):
        libraries = told_libraries(*found)
        runtime = [found[0]["from"][f["name"]] for f in found[1] if f["product"]]
        # Append plug-ins and their dependencies after the EXE manifest's DLLs.
        for f in sorted(found[1], key=lambda row: row.get("companion", False)):
            if not f["auto"] and not f["product"]:
                (late if f.get("late") else extra).append(f["path"])
        without = [n["name"] for n in found[0]["needs"] + found[0]["missing"]]
        for n in found[0]["needs"] + found[0]["missing"]:
            print(f"Missing: {n['name']}, which {', '.join(n['asked_by'][:3])} needs" + (f". It is in {n['product']}" if n.get("product") else ""), flush=True)
    added = [os.path.basename(a) for a in runtime]
    videos, silent = videos_for(dest, port)
    sdk = os.environ.get("TRANSPLANT_LIBRARY_SDK", "iphoneos") if target == "library" else ""      # another one, for tests
    out = app_folder(dest, target, sdk)
    if plan:
        out = places.build_set(dest, out.parent.name, variant_id(plan["name"])) / target / port["game_files"] / out.name
        out.mkdir(parents=True, exist_ok=True)
        game_place.write(out / "selection.json", plan)
    if (out / "data").is_symlink() and os.path.realpath(out / "data") != os.path.realpath(folder):
        (out / "data").unlink()   # the game folder moved, or a copy took its place
    modules = (dest / "modules.args").read_text().splitlines()
    if extra:
        modules = [port["exe"], *extra]                  # these, and what the program imports as with --auto
    flags = [f"@{dest / 'options.args'}"]
    if plan and port["bits"] == 32:
        modules = module_list(port, modules[1:])         # the files of the game itself keep their addresses
        flags = options(port)
    elif plan:
        modules = [plan["exe"]]
        flags = [*options(port), "--providers64", str(out / "selection.json")]
    command = [sys.executable, "-I", "-B", "-u", str(HERE / "tools" / "build_ios.py"), folder, str(out), *modules, *flags]
    if target == "mac":     # a device's library gets the person's name for a game on its own (ios/Nearby.m)
        command += ["--display-name", title_of(dest, settings)]       # the last one counts: options.args has another
    command += ["--places", str(places.shared(dest) / "modules.json")]       # one for all its file sets, and for the Mac and iOS
    command += [x for a in late for x in ("--late-dll", a)]
    command += [x for a in runtime for x in ("--runtime-dll", a)]
    command += [x for v in videos for x in ("--video", v)]
    if art := cover_of(dest):
        command += ["--launcher-art", str(art)]
    name = name_of(port)
    renamed(out, name)

    def started(search):
        nonlocal child
        child = search
    prepared = port.get("prepared_shaders", True)
    shared = shader_home = places.shared(dest)       # one folder has all the shaders of a 32-bit game
    if plan and port["bits"] == 64:                  # and one those of a file set
        shader_home = shared / "Sets" / variant_id(plan["name"])
    shader_home.mkdir(parents=True, exist_ok=True)
    own = not plan and own_library(dest)
    if prepared:
        game_shaders(shader_home, port, started, own)
    else:       # what is prepared stays in the port folder, for when this is on again
        command.append("--no-prepared-shaders")
        print("Prepared shaders are off. Direct3D 12 rendering requires prepared shaders"
              if port["bits"] == 64 else "Prepared shaders are off. The game makes its shaders as it runs", flush=True)
    if port.get("device_shaders") and port["bits"] == 64:
        command.append("--device-shaders")
        if target == "library" and not translator_made():
            print("Update Transplant on the iPhone or iPad too: the app itself makes the missing shaders, and its next update can", flush=True)
    shaders = kept_shaders(dest, port) if prepared else 0
    if shaders:
        if not plan:
            other_airs(app_folder(dest, "iphone" if target == "mac" else "mac"), out)
        command += ["--shader-recipes", str(shared / "shaders")]
        print(f"Shaders from the game and from playing it on this Mac, ready in this app: {shaders}", flush=True)
    library = library_place(shader_home) / "shaders.metallib"
    if prepared and port["bits"] == 64 and not own:
        ran = ran_as(dest, port)
        learned = container(ran) / "Library/Application Support" / ran / "learn/d3d12"
        kept = shared / "shaders12"
        try:
            dx12_shaders.keep(learned, kept)
            dx12_merged.keep(learned, kept)
        except OSError as e:
            print(f"Could not keep the Mac's Direct3D 12 shaders: {e}", flush=True)
        shader_sdk = "iphoneos" if target == "mac" else sdk or "iphoneos"     # the Mac app loads these too

        def told(line):
            if m := re.search(r" (\d+)–\d+ of (\d+)$", line):       # one group after another
                bar(0.018, "Preparing the Direct3D 12 shaders", int(m[1]) - 1, int(m[2]), "groups12")
            else:
                say("start", 0.018, line)
        try:
            dx12_shaders.prepare(Path(folder) / port["exe"], kept, library.parent, shader_sdk, told)
            dx12_merged.prepare(kept, library.parent, shader_sdk, lambda line: say("start", 0.018, line))
        except OSError as e:
            print(f"Could not prepare Direct3D 12 shaders: {e}", flush=True)
        try:
            library_12(dest, port, library.parent, shader_sdk, started)
        except OSError as e:
            print(f"Could not prepare the Direct3D 12 shaders of the game's files: {e}", flush=True)
        try:
            geometry.find12(Path(port["folder"]), library.parent)
            geometry.prepare(library.parent, shader_sdk, lambda line: say("start", 0.018, line))
        except OSError as e:
            print(f"Could not prepare the geometry shaders of the game's files: {e}", flush=True)
        if library.is_file() and (library.parent / "sc/dx12.own").is_file():
            print("This build has the game's shaders for Direct3D 11 and for Direct3D 12. Changing between them needs no new build", flush=True)
        if library.is_file() or (library.parent / "sc").is_dir():
            command += ["--d3d11-shaders", str(library.parent)]
            stages = len(list((library.parent / "sc").glob("*.metallib")))
            if stages:
                print(f"Direct3D 12 shaders ready for {shader_sdk} with the game's own root signature: {stages}", flush=True)
            if library.is_file():
                print(f"Shaders from the game's files, ready in this app: {len(json.loads((library.parent / 'shaders.json').read_text()))}", flush=True)
    command += ["--bundle-id", places.bundle(name)]       # its files and saves are apart from what other tools make
    ipa = zipped = package = None
    make = False
    kind = port["game_files"]
    if kind in ("blocks", "plain"):
        zipped, make = game_zip(dest, port, folder, variant_id(plan["name"]) if plan else "")
        if make:
            command += ["--game-zip", str(zipped)] + (["--plain-zip"] if kind == "plain" else [])
            if last := last_zip(dest, kind, variant_id(plan["name"]) if plan else ""):
                command += ["--last-game-zip", last]
    if target == "mac":
        command += ["--sdk", "maccatalyst", "--build"]
    elif target == "library":
        package = package_of(dest, port)
        if plan:
            package = package.with_stem(package.stem + "-" + variant_id(plan["name"]))
        package.parent.mkdir(parents=True, exist_ok=True)
        command += ["--sdk", sdk]
    else:
        ipa, number = next_ipa(dest, port)
        command += ["--sdk", "iphoneos", "--build-number", str(number), "--ipa", str(ipa)]
    env = dict(os.environ, DAISY_STEPS="1")
    print("$ " + shlex.join(command), flush=True)
    mark = fingerprint(folder)
    tail = []
    count = len(modules) + len(late) + len(added) + (1 + len(port.get("launcher_files", [])) + len(added) if launcher_of(port) else 0)
    progress = Progress(out, len(plan["modules"]) if plan and port["bits"] == 64 else count, kind if make else "")
    record = {"for": target, "started": now(), "transplant": transplant_version(), "settings": settings, "modules": modules,
              "options": (dest / "options.args").read_text().splitlines(), "added": added, "missing": without, "videos": len(videos), "videos_without_copy": silent, "jobs": None, "result": "stopped before the end"}
    if unpacked:
        record["unpacked"] = unpacked
    if libraries:
        record["libraries"] = libraries
        if late:
            record["late_dlls"] = late
    if plan:
        record.update(providers=plan, modules=[m["path"] for m in plan["modules"]] if port["bits"] == 64 else modules, options=options(port))
    note = dest / f"built-{target}.json"      # what this build used. The settings may change after it
    note.write_text(json.dumps(record, indent=1, ensure_ascii=False))
    fresh = package and package.with_name(f".{package.stem}.new.transplant")
    if fresh:
        fresh.unlink(missing_ok=True)       # of one that was stopped
    failed = 0
    with listed(dest, target, env, record):
        with open(dest / f"{target}.log", "w") as log:
            Status.now.set(log=True)
            for step in [command] + ([[sys.executable, "-I", "-B", "-u", str(HERE / "tools" / "build_library.py"), "game", str(out), str(fresh)]] if fresh else []):
                if step is not command:
                    say("app", 0.9, "Packing the game")
                child = subprocess.Popen(step, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace",
                                         env=env, start_new_session=True)
                for text in child.stdout:
                    if text.startswith("@S "):
                        progress.step(text)
                        continue
                    log.write(text)
                    log.flush()
                    text = text.rstrip("\n")
                    print(text, flush=True)
                    tail = (tail + [text])[-200:]
                    if text.startswith("@JOBS "):
                        build_jobs.note(record, text)
                        note.write_text(json.dumps(record, indent=1, ensure_ascii=False))
                    if text.startswith("@CACHE "):
                        record["cache"] = json.loads(text[7:])
                    progress.line(text)
                failed = child.wait()
                if failed:
                    break
        progress.stop.set()
        if fresh and not failed:
            os.replace(fresh, package)
        record.update(ended=now(), result="failed: " + explain(tail) if failed else "finished")
        note.write_text(json.dumps(record, indent=1, ensure_ascii=False))
    if failed:
        raise Problem(explain(tail))
    if make:
        made = {"zip": str(zipped), "game": mark, **({"files": port["overlay"]} if "overlay" in port else {})}
        game_place.write(dest / "zip.json", {**zips_made(dest), zip_key(kind, variant_id(plan["name"]) if plan else ""): made})
    app = out / "Derived" / "Build" / "Products" / "Release-maccatalyst" / (build_ios.mac_app(out) or f"{name}.app")
    done = {"for": target, "app": str(app) if target == "mac" else "", "ipa": str(ipa or ""), "package": str(package or ""),
            "package_bytes": package.stat().st_size if package else 0, "zip": str(zipped or ""),
            "zip_bytes": zipped.stat().st_size if zipped else 0, "game_files": kind,
            "steam": next((t[7:] for t in tail_of(dest / f"{target}.log") if t.startswith("Steam: ")), ""), "added": added}
    if target == "mac":
        done["name"] = name                 # its program, its saves and its bundle ID. The file has the game's title
    if not Path(done["app"] or done["ipa"] or done["package"]).exists():
        raise Problem("The build finished without making the app")
    if target == "mac":                     # the Transplant app opens the one that is there
        for old in [p for p in app.parent.glob("*.app") if p != app]:
            shutil.rmtree(old)
    if plan:
        done["variant"] = plan["name"]
        game_place.write(out / "variant-build.json", {"name": plan["name"], "target": target, "sdk": sdk})
    else:
        marker = out / "prepared-build.json"
        if unpacked:
            game_place.write(marker, {"target": target, "sdk": sdk, "no_zip": no_zip})
        else:
            marker.unlink(missing_ok=True)
    if package:
        done |= package_info(package)
    finished(dest, target, done)


def finished(dest, target, done):
    (dest / f"done-{target}.json").write_text(json.dumps(done, ensure_ascii=False))      # progress.json has the last build only
    say("done", 1.0, "Done")
    Status.now.set(done=done)
    print("@DONE " + json.dumps(done), flush=True)


def phone_sources():
    """One name for the code that the Transplant app for iPhone and iPad is made of. Another one means a new IPA has changes."""
    files = [p for d in ("ios", "runtime", "w64") for p in (HERE / d).rglob("*") if p.is_file() and not p.name.startswith(".") and p.suffix != ".o" and "__pycache__" not in p.parts]
    files += [p for p in (HERE / "app/transplant/Transplant.icon").rglob("*") if p.is_file() and not p.name.startswith(".")]
    files += [HERE / "tools" / n for n in ("build_library.py", "build_ios.py", "package_ios.py", "dxil_kit.py", "steam_sdk.py", "gen_steam.py", "places.py")]
    mark = hashlib.sha256()
    for p in sorted(files):
        mark.update(f"{p.relative_to(HERE)}\0{hashlib.sha256(p.read_bytes()).hexdigest()}\n".encode())
    return mark.hexdigest()


def translator_wanted():
    """A game here has its missing Direct3D 12 shaders made on the device. In the app of many games the translator is in the app
    itself, so one such game is enough (tools/dxil_kit.py)."""
    for at in places.games().glob(f"*/{places.SETTINGS}/{PORT}"):
        port = game_place.read(at, {})
        if isinstance(port, dict) and port.get("device_shaders") is True and port.get("bits") == 64:
            return True
    return False


def translator_made(home=None):
    return game_place.read((home or places.phone_app()) / "made.json", {}).get("translator", False)


def phone_state(home=None):
    """The last IPA that was made here, its engine alone, and whether both still have this checkout's code. Without one: ipa is empty.
    made, starter, shell and fits are what a device is asked for (app/transplant/Nearby.swift)."""
    try:
        kept = json.loads(((home or places.phone_app()) / "made.json").read_text())
        size, more = Path(kept["ipa"]).stat().st_size, Path(kept["engine"]).stat().st_size
        its = kept["its"]
        engine = {"engineBytes": more, "made": its["TransplantMade"], "starter": its["TransplantStarter"], "shell": its["TransplantShell"], "fits": its["TransplantFits"]}
    except (OSError, ValueError, KeyError):
        return {"ipa": "", "bytes": 0, "number": 0, "current": False, "engine": "", "engineBytes": 0, "made": 0, "starter": 0, "shell": "", "fits": []}
    return {"ipa": kept["ipa"], "bytes": size, "number": kept["number"], "current": kept["sources"] == phone_sources() and (kept.get("translator", False) or not translator_wanted()), "engine": kept["engine"], **engine}


def phone_app(home=None, device_shaders=False):
    """Make the IPA from this checkout. A game's package fits only the Transplant app made with the same runtime headers, so
    one from here fits the packages that are built here. Older IPAs stay, with the symbols that read their crash logs."""
    home = home or places.phone_app()
    device_shaders = device_shaders or translator_wanted()
    home.mkdir(parents=True, exist_ok=True)
    lock = open(home / "build.lock", "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        raise Problem("The Transplant app is already being made")
    child = None

    def cancel(*_):
        if child:
            try:
                os.killpg(child.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
        print("Stopped", flush=True)
        os._exit(130)
    signal.signal(signal.SIGTERM, cancel)
    signal.signal(signal.SIGINT, cancel)
    number = 1 + max((int(m[1]) for f in os.listdir(home) if (m := re.match(r"Transplant-(\d+)\.ipa", f))), default=0)
    ipa, engine, sources = home / f"Transplant-{number}.ipa", home / f"Transplant-{number}.transplantengine", phone_sources()
    say("start", 0.05, "Compiling the 64-bit runtime")
    tail = []
    with open(home / "build.log", "w") as log:
        child = subprocess.Popen([sys.executable, "-I", "-B", "-u", str(HERE / "tools" / "build_library.py"), "app", str(home / "Project"), "--ipa", str(ipa), "--engine", str(engine),
                                  "--build-number", str(number), *(["--device-shaders"] if device_shaders else [])], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace", start_new_session=True)
        for text in child.stdout:
            log.write(text)
            log.flush()
            text = text.rstrip("\n")
            print(text, flush=True)
            tail = (tail + [text])[-200:]
            if text.startswith("64-bit runtime: "):
                say("app", 0.45, "Building the app")
            elif text.startswith("Built "):
                say("app", 0.9, "Packing the IPA")
        failed = child.wait()
    if failed or not ipa.is_file() or not engine.is_file():
        raise Problem(explain(tail))
    with zipfile.ZipFile(engine) as z:
        its = plistlib.loads(z.read("Info.plist"))
    part = home / "made.json.part"
    part.write_text(json.dumps({"ipa": str(ipa), "engine": str(engine), "its": its, "number": number, "sources": sources, "translator": device_shaders, "made": now(), "transplant": transplant_version()}))
    os.replace(part, home / "made.json")
    say("done", 1.0, "Done")
    print("@DONE " + json.dumps(phone_state(home)), flush=True)


def now():
    return time.strftime("%Y-%m-%d %H:%M:%S %z")


# ---- after it has run ----------------------------------------------------------------------------------------------

NO_CODE = re.compile(r"pe2: (?:callback to|indirect branch to) (0x[0-9a-f]+).*no (?:rewritten|lifted) code")
LACKS64 = re.compile(r"w64: MISSING ([^!\s]+)!(\S+) called")
LACKS = re.compile(r"pe2: (?:game called unimplemented (\S+)!(\S+)|(\S+)!(\S+) is not implemented yet)")
SIGNAL = re.compile(r"pe2: signal (\d+) ")
INSIDE = re.compile(r"pe2: in n_([A-Za-z0-9]+(?:_\d+)?)_(\w+)")       # the runtime's own function (runtime/pe2.h, NATIVE)
ENDED = re.compile(r"\] .* exited normally|(?:\] .* exited \(code |w64: ExitProcess\()(\d+)(?: at|\))")
SAYS = re.compile(r"pe2: the game says: (?:.*? \| )?(.+)")
BOX64 = re.compile(r"^w64: MessageBox \[([^\]]*)\] (.+)")
ATTACH_BOX64 = re.compile(r"^w64: MessageBox during process attach of (.+) \((?:DllMain|TLS)\)$")
CODE_REFUSAL64 = re.compile(r"^w64: .+ \(([^()]+)\) asked for (?:writable )?executable memory outside every library "
                            r"with (VirtualAlloc|VirtualProtect): refused\b")
ALLOCATIONS64 = re.compile(r"^w64: attach (.+) w_KERNEL32_VirtualAlloc calls=(\d+) rax-zero=(\d+)\b")
SEND = "Use Export and send the report to someone who can help with Transplant"


def container(name):
    return places.container(name)


def own_words(data, since):
    """The last line of the newest log that the game itself wrote about a crash or an error in this run, or ''."""
    found = []
    for root, dirs, names in os.walk(data / "Library" / "Application Support"):
        if len(Path(root).relative_to(data).parts) > 9:
            dirs[:] = []
        for n in names:
            if re.search(r"crash|error|fatal", n, re.I) and n.lower().endswith((".log", ".txt")):
                st = os.stat(os.path.join(root, n))
                if st.st_mtime >= since and 0 < st.st_size < 1 << 20:
                    found.append((st.st_mtime, os.path.join(root, n)))
    lines = [t.strip() for t in Path(max(found)[1]).read_text("utf-8", "replace").splitlines() if t.strip()] if found else []
    return next((t[:300] for t in reversed(lines) if re.search(r"[A-Za-z]{3}", t)), "")


def memory_error64(lines):
    """Correlate an error dialog with a logged refusal. A caller can recover
    from a refusal, and a failed allocation count alone gives no reason."""
    for i in range(len(lines) - 1, 0, -1):
        if not lines[i].startswith("w64: MessageBox ["):
            continue
        box = BOX64.match(lines[i])
        if not box or not re.search(r"\b(error|fatal|failed|failure)\b", lines[i], re.I):
            return None
        # With no trace require adjacent events. With tracing the intervening
        # summary identifies the DLL that displayed the message.
        owner = ATTACH_BOX64.match(lines[i - 1])
        count = None
        for j in range(i - 1, -1, -1):
            line = lines[j]
            if line.startswith("w64: MessageBox [") or ENDED.search(line):
                break
            allocation = ALLOCATIONS64.match(line)
            if allocation and owner and allocation[1] == owner[1] and count is None:
                count = allocation[2], allocation[3]
            denied = CODE_REFUSAL64.match(line)
            if denied and (not owner or owner[1] == denied[1]):
                module, api = denied.groups()
                detail = f"Transplant refused a request for executable memory from {module} through {api}."
                if api == "VirtualAlloc" and count and count[0] == count[1] and int(count[0]) > 1:
                    detail += f" All {int(count[0]):,} VirtualAlloc calls recorded during initialization failed."
                return detail + " The program may require that memory to continue.", box[2].strip()[:300]
            if not owner:
                break
        return None
    return None


def reason(lines, port, build, words=""):
    """What a log says about how the game ended: {title, detail, advice, said}. words: what the game wrote about it itself."""
    boxes = [m[1].strip()[:300] for m in map(SAYS.search, lines) if m]
    said = words or (boxes[-1] if boxes else "")
    ended = next((m for m in map(ENDED.search, reversed(lines)) if m), None)
    lacks = [(m[1] or m[3], m[2] or m[4]) for m in map(LACKS.search, lines) if m]
    stopped = any("game called unimplemented" in t for t in lines)
    advice = SEND

    def answer(title, detail, advice=advice):
        return {"title": title, "detail": detail, "advice": advice, "said": said}
    missed = next((m for m in map(NO_CODE.search, lines) if m), None)
    if missed:
        browser = [f for f in port["files"] if group_of(f.lower()) == "browser"]
        if browser:
            advice = "Switch off In-game web browser and build again. A browser writes code while it runs, which Transplant cannot translate. If that changes nothing, export a report"
        return answer("The game reached code that Transplant did not translate", f"It stopped at {missed[1]}.", advice)
    for m in filter(None, (re.search(r"pe2: cannot read (.+)", t) for t in lines)):
        return answer("A file of the game is missing", f"The app could not read {os.path.basename(m[1])}.",
                      "Give the app the game's files again. If you changed the game folder, build again first")
    failed = stopped or ended and ended[1] not in (None, "0")
    if failed and lacks:
        dll, function = lacks[-1]
        cxx = daisy_build.crt_family(dll) or ms_runtime.CXX.match(dll.lower())
        if cxx and not build.get("added"):
            return answer("The game needs Microsoft's C++ files, which this build does not have", f"It asked for {function} from {dll}, then closed.",
                          "Build it again. Transplant puts these files in the app now")
        return answer("The game closed after it asked for something Transplant does not have", f"The last thing was {function} from {dll}. "
                      + ("The game cannot go on without it." if stopped else "That may be why it closed."), advice)
    calls = [m for m in map(LACKS64.search, lines) if m]
    cxx = next((m for m in reversed(calls) if ms_runtime.CXX.match(m[1].lower())), None)
    if cxx and (not ended or failed) and not build.get("libraries") and not build.get("providers"):
        return answer("The game needs Microsoft's C++ files, which this build does not have", f"It asked for {cxx[2]} from {cxx[1]}.",
                      "Include the libraries it needs on the game's page, then build it again")
    crash = next((m for m in map(SIGNAL.search, reversed(lines)) if m), None)
    helper = next(((dll, f) for dll, f in reversed(lacks) if ms_runtime.D3DX.match(dll.lower())), None) if crash else None
    if helper and helper[0].lower() not in build.get("added", []):
        return answer("The game needs Microsoft's DirectX files, which this build does not have", f"It asked for {helper[1]} from {helper[0]}, then crashed.",
                      f"Build it again. Transplant gets {helper[0]} from Microsoft and puts it in the app")
    if crash or any("unhandled exception" in t or "terminate() - an exception" in t for t in lines):
        inside = next((m for m in map(INSIDE.search, reversed(lines)) if m), None) if crash else None
        if inside:
            return answer("The game crashed inside Transplant", f"It was in {inside[2]} of {inside[1]}, which Transplant has its own version of. Your game files are not the cause.")
        return answer("The game crashed", "The log has the place where it happened.")
    if failed and calls:
        dll, function = calls[-1].groups()
        return answer("The game closed after a missing function call",
                      f"It ended with code {ended[1]}. The last call Transplant reported missing was {function} from {dll}. "
                      "That may be why it closed.")
    if refusal := memory_error64(lines):
        detail, message = refusal
        said = words or message
        return answer("The game reported an error after an executable memory request failed", detail)
    if failed:
        return answer("The game closed itself", f"It ended with code {ended[1]}, which usually means that something went wrong.")
    if any("this build has no Direct3D 12 shaders of the game" in t for t in lines):
        return answer("This build is not ready for Direct3D 12", "It was made without the game's Direct3D 12 shaders, so parts of the picture were missing.",
                      "Build it again. Until then, play it with Direct3D 11")
    if ended:
        return answer("The game closed normally", "The log has no sign of a problem.", "")
    return answer("The log does not say why", "The app was closed while the game was still running.", "If it froze or closed by itself, export a report")


def why(dest):
    """What the Mac app's last run says about how the game ended."""
    dest = Path(dest).expanduser().resolve()
    port = saved(dest)
    name = ran_as(dest, port)
    data, note = container(name), dest / "built-mac.json"
    log = data / "Documents/DAISY Logs/Current.log"
    try:
        lines, st = end_of(log).splitlines(), log.stat()
        build = json.loads(note.read_text()) if note.is_file() else {}
        words = own_words(data, st.st_birthtime)
    except FileNotFoundError:
        raise Problem("The Mac app has not run yet")
    except OSError as e:
        raise Problem(f"The game's log could not be read: {e.strerror}. Allow Transplant to read data from other apps if macOS asks")
    out = reason(lines, port, build, words)
    if note.is_file() and st.st_mtime < note.stat().st_mtime:
        out.update(detail=out["detail"] + " This was before the last build.")
    return {**out, "when": time.strftime("%Y-%m-%d %H:%M", time.localtime(st.st_mtime))}


# ---- exporting -----------------------------------------------------------------------------------------------------

LOG_LIMIT = 8 << 20   # the end of a longer log: that is where it went wrong


def answer(*command):
    try:
        r = subprocess.run(command, capture_output=True, text=True, timeout=20)
        return r.stdout.strip() if r.returncode == 0 else ""
    except (OSError, subprocess.SubprocessError):
        return ""


def transplant_version():
    if (own := HERE / "version.txt").is_file():      # tools/make_bundle.py: in the app there is no Git
        return own.read_text().strip()
    commit = answer("git", "-C", str(HERE), "log", "-1", "--format=%h %cs")
    changed = answer("git", "-C", str(HERE), "status", "--porcelain", "--untracked-files=no")
    return (commit or "unknown") + (" with local changes" if changed else "")


def private_words():
    """(pattern, what stands in its place) for what a log says about this Mac's owner."""
    out = [(re.escape(str(Path.home())), "~"), (r"/Users/(?!Shared\b)[^/\s\"':]+", "/Users/USER"),
           (r"\b7656119\d{10}\b", "STEAM-ID"), (r"\[U:1:\d+\]", "[STEAM-ID]"), (r"(?<![\w.+-])[\w.+-]+@[\w-]+(?:\.[\w-]+)*\.[A-Za-z]{2,}", "EMAIL"),
           (r'("(?:crashReporterKey|bootSessionUUID|sleepWakeUUID)"\s*:\s*")[^"]*', r"\1REMOVED")]
    names = {getpass.getuser(), socket.gethostname(), socket.gethostname().split(".")[0], answer("scutil", "--get", "ComputerName"), answer("id", "-F")}
    out += [(rf"(?<![\w-]){re.escape(n)}(?![\w-])", "NAME") for n in sorted(names, key=len, reverse=True) if len(n) > 3]
    return [(re.compile(p, re.I), to) for p, to in out]


def cleaned(text, words):
    for pattern, to in words:
        text = pattern.sub(to, text)
    return text


def end_of(path):
    with open(path, "rb") as f:
        size = f.seek(0, os.SEEK_END)
        f.seek(max(0, size - LOG_LIMIT))
        text = f.read().decode("utf-8", "replace")
    return text if size <= LOG_LIMIT else f"(the first {size - LOG_LIMIT} bytes are left out)\n" + text


def translated_files(folder, modules, near=None):
    """Name, size and SHA-256 of each file that is translated: which version of the game this is, without any of it."""
    index = daisy_build.lib_index(str(folder), near)
    rows = []
    for name in modules:
        path = index.get(os.path.basename(name).lower())
        if path:
            with open(path, "rb") as f:
                rows.append(f"{hashlib.file_digest(f, 'sha256').hexdigest()}  {os.path.getsize(path):>10}  {os.path.relpath(path, folder)}")
        else:
            rows.append(f"{'not in the game folder':64}  {'':>10}  {name}")
    return "\n".join(rows) + "\n"


def describe(port, plan=None):
    steam = {"none": "No Steam", "account": f"Transplant's Steam, App ID {port['steam_app_id']}",
             "game": "The game's own steam_api.dll"}[port["steam"]]
    files = {"blocks": "Compressed zip (DAISYZ)", "plain": "Plain zip", "none": "No zip", "inside": "Inside the app"}[port["game_files"]]
    rows = [("Program", port["exe"]), ("Kind", f"{port['bits']}-bit"), ("Steam", steam), ("Game files", files),
            ("Launch options", port["launch"] or "none"), ("Touch controls", port["touch"]), ("Menu sends Escape", "yes" if port["menu_escape"] else "no"),
            ("Prepared shaders", "yes" if port.get("prepared_shaders", True) else "no")]
    if port.get("device_shaders"):
        rows.append(("Makes missing shaders", "yes"))
    if plan:
        rows[:3] = [("File set", plan["name"]), ("Program", plan["exe"]), ("Kind", f"{port['bits']}-bit"),
                    ("Steam", plan["steam"]), ("Guest", ", ".join(m["path"] for m in plan["modules"])),
                    ("Host", ", ".join(plan["host"])), ("Absent", ", ".join(plan["absent"]))]
    for on, words in ((False, "Switched off"), (True, "Switched on")):
        if paths := [p for p, v in (port.get("libraries") or {}).items() if v == on]:
            rows.append((words, ", ".join(sorted(paths))))
    if port.get("launcher"):
        rows[:1] = [("Starts with", port["launcher"] + (", skipped" if port.get("skip_launcher") else "")), ("Then runs", port["exe"])]
        if launcher_of(port):
            rows = [(k, ("the launcher's, then " + port["launch"] if port["launch"] else "the launcher's") if k == "Launch options" else v) for k, v in rows]
    return [f"  {k + ':':20}{v}" for k, v in rows]


def left_out(dest, port):
    """Files the scan found that are not translated, and which translated ones ask for them."""
    try:
        scan = json.loads((dest / "scan.json").read_text())
        rows = [f for g in scan["groups"] for f in g["files"]] + scan["steam"]["files"]
    except (OSError, ValueError, KeyError, TypeError):
        return []
    on = {f.lower() for f in port["files"]} | {os.path.basename(port["exe"]).lower()} | ({STEAM_API} if port["steam"] == "game" else set())
    out = []
    for f in rows:
        if f["name"].lower() not in on:
            asked = [a for a in f["asked_by"] if a in on]
            out.append(f"  {f['name']}" + (f", which {', '.join(asked[:4])} asks for" if asked else ""))
    if launcher_of(port) and scan.get("launcher") == port["launcher"]:
        on = {f.lower() for f in port.get("launcher_files", [])}
        out += [f"  {f['name']}, for the launcher" for f in scan.get("launcher_files", []) if f["name"].lower() not in on]
    return out


def game_logs(name):
    """(name in the zip, path) of what the Mac app wrote while it ran, and a note for each place that could not be read."""
    found, notes = [], []
    logs = container(name) / "Documents/DAISY Logs"
    try:
        found += [(f"game/{p.name}", p) for p in sorted(logs.iterdir()) if p.suffix == ".log" and p.is_file()]
    except FileNotFoundError:
        notes.append("The Mac app has not run yet, so it has no log.")
    except OSError as e:
        notes.append(f"The Mac app's log could not be read: {e.strerror}. Allow Transplant to read data from other apps if macOS asks.")
    try:
        reports = [p for p in (Path.home() / "Library/Logs/DiagnosticReports").glob("*.ips") if re.fullmatch(re.escape(name) + r"-\d{4}-.*\.ips", p.name)]
        found += [(f"crashes/{p.name}", p) for p in sorted(reports, key=lambda p: p.stat().st_mtime)[-5:]]
    except OSError as e:
        notes.append(f"macOS crash reports could not be read: {e.strerror}.")
    return found, notes


def export(dest, out, replace=False):
    """A zip for someone who helps with a problem. It has no game files, saves or Steam sign-in, and nothing in it is changed on disk."""
    dest, out = Path(dest).expanduser().resolve(), Path(out).expanduser().resolve()
    try:
        port = saved(dest)
    except (OSError, ValueError) as e:
        raise Problem(f"The port's settings cannot be read: {e}")
    if out.suffix.lower() != ".zip" or out.is_relative_to(Path(port["folder"]).resolve()):
        raise Problem("Save the export as a .zip outside the game folder")
    if os.path.lexists(out) and not replace:
        raise Problem(f"{out.name} already exists")
    name, words = ran_as(dest, port), private_words()
    texts, notes = {}, []

    def add(arc, path):
        try:
            texts[arc] = end_of(path)
        except OSError as e:
            notes.append(f"{arc} could not be read: {e.strerror}.")
    for f in ("modules.args", "options.args", PORT, "scan.json"):
        if (dest / f).is_file():
            add(f"settings/{f}", dest / f)
    builds = []
    for target, words_for in (("mac", "Mac"), ("iphone", "iPhone and iPad"), ("library", "Transplant library")):
        log, note = dest / f"{target}.log", dest / f"built-{target}.json"
        if not log.is_file():
            continue
        add(f"builds/{target}.log", log)
        lines = tail_of(log)
        steam = next((t for t in lines if t.startswith("Steam: ")), "")
        when = time.strftime("%Y-%m-%d %H:%M", time.localtime(log.stat().st_mtime))
        if note.is_file():
            add(f"builds/{note.name}", note)
            made = json.loads(note.read_text())
            builds += [f"{words_for} build, {made['started']}: {made['result']}", f"  {'Transplant:':20}{made['transplant']}",
                       *describe(made["settings"], made.get("providers"))]
            if made["settings"] != port:
                builds.append("  The settings were changed after this build.")
        else:
            done = any(t.startswith("Built ") for t in lines)
            builds += [f"{words_for} build, {when}: {'finished' if done else 'did not finish: ' + explain(lines)}",
                       "  Made before builds kept a record of their settings, so the settings now may not be the ones it used."]
        builds += [f"  {steam}", ""] if steam else [""]
    logs, more = game_logs(name)
    for arc, path in logs:
        add(arc, path)
    notes += more
    try:
        if game_place.state(dest, port["folder"])[0] == "zip":
            raise Problem("only its zip is kept, so the hashes of the translated files are not listed")
        folder = game_folder(port["folder"])
        texts["settings/translated-files.txt"] = translated_files(folder, (dest / "modules.args").read_text().splitlines(), beside(port)) if port["bits"] == 32 else ""
        if launcher_of(port):
            texts["settings/translated-files.txt"] += "\nFor the launcher\n" + translated_files(
                folder, [port["launcher"], *port.get("launcher_files", [])], str((folder / port["launcher"]).parent))
    except (Problem, OSError) as e:
        notes.append(f"The game folder could not be read: {e}")
    if not texts.get("settings/translated-files.txt"):
        texts.pop("settings/translated-files.txt", None)
    off = left_out(dest, port) if port["bits"] == 32 else []
    memory = answer("sysctl", "-n", "hw.memsize")
    system = [f"  {'Transplant:':20}{transplant_version()}",
              f"  {'macOS:':20}{answer('sw_vers', '-productVersion')} ({answer('sw_vers', '-buildVersion')})",
              f"  {'Mac:':20}{answer('sysctl', '-n', 'machdep.cpu.brand_string')}, {int(memory or 0) >> 30} GB",
              f"  {'Xcode:':20}{answer('xcodebuild', '-version').replace(chr(10), ', ')}"]
    try:
        last = why(dest)
        ran = [f"The Mac app's last run, {last['when']}", f"  {last['title']}. {last['detail']}", *([f"  The game's own words: {last['said']}"] if last["said"] else []), ""]
    except (Problem, OSError, ValueError):
        ran = []
    active = variants64.active(dest)[0]
    heading = f"Original settings (selected file set is {active})" if active else "Settings now"
    coverage = "Files that are not translated" if off else "Every file that was found is translated"
    if port["bits"] == 64:
        coverage = "See each build log for the 64-bit modules translated for it, and what was left out."
    summary = [port["title"], f"Exported {now()}", "", heading, *describe(port), "", *(builds or ["Not built yet", ""]), *ran,
               coverage, *off, "", "This Mac", *system, "",
               *(["Not included", *(f"  {n}" for n in notes), ""] if notes else []),
               "An iPhone or iPad keeps its own log. In the Files app it is under On My iPhone, the game, DAISY Logs.",
               "There are no game files, saves or Steam sign-in in this zip. Your name, home folder, email and Steam IDs were taken out where",
               "they were recognized. Read it before you share it."]
    texts = {"SUMMARY.txt": "\n".join(summary) + "\n", **texts}
    out.parent.mkdir(parents=True, exist_ok=True)
    data = io.BytesIO()
    with zipfile.ZipFile(data, "w", zipfile.ZIP_DEFLATED) as z:
        for arc, text in texts.items():
            z.writestr(f"{name}-report/{arc}", cleaned(text, words))
    part = out.with_name(out.name + ".part")
    part.write_bytes(data.getvalue())
    os.replace(part, out)
    return out


def files(dest, work, unchanged):
    """Moves, removes or restores the game's files, and says how far that is. unchanged: what to say after a stop, if nothing was done."""
    dest, last = Path(dest).expanduser().resolve(), -1

    def told(fraction, words):
        nonlocal last
        if fraction - last > 0.001 or fraction in (0, 1):
            last = fraction
            print(f"@P move {fraction:.3f} {words}", flush=True)
    before = game_place.whereabouts(dest)
    try:
        with stoppable():
            done = work(dest, told)
    except game_place.Stopped:
        with game_place.held(dest):
            done = game_kept.settle(dest)             # it can come just when the work is done
        if (done["folder"], done["state"]) == (before["folder"], before["state"]):
            raise Problem(unchanged)
    print("@DONE " + json.dumps(done, ensure_ascii=False), flush=True)


def tail_of(path):
    return Path(path).read_text(errors="replace").splitlines()


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("scan")
    s.add_argument("folder")
    s.add_argument("--exe")
    s.add_argument("--launcher", default="")
    s.add_argument("--port", help="its port folder, for libraries that were added to it")
    s = sub.add_parser("bring", help="take a game into the library, as when it is dropped on the app")
    s.add_argument("path")
    s.add_argument("--update", action="store_true", help="in place of another version of it that is there")
    s = sub.add_parser("save")
    s.add_argument("port")
    s = sub.add_parser("configuration", help="List history, or restore a snapshot")
    s.add_argument("port")
    s.add_argument("--restore")
    s = sub.add_parser("variant", help="Edit or check a 64-bit file set using a JSON request on stdin")
    s.add_argument("port")
    s = sub.add_parser("build")
    s.add_argument("port")
    s.add_argument("--no-zip", action="store_true", help="Skip the external game zip for this build only")
    s.add_argument("--for", dest="target", choices=["mac", "iphone", "library", "desktop"], required=True)
    s = sub.add_parser("phone-app")
    s.add_argument("--check", action="store_true", help="only say what the last one is")
    s.add_argument("--device-shaders", action="store_true", help="it makes Direct3D 12 shaders that a game's package lacks, also if no game here has that switched on. Experimental")
    s = sub.add_parser("export")
    s.add_argument("port")
    s.add_argument("zip")
    s.add_argument("--replace", action="store_true", help="write over an earlier export")
    s = sub.add_parser("add")
    s.add_argument("port")
    s.add_argument("file")
    s = sub.add_parser("move")
    s.add_argument("port")
    to = s.add_mutually_exclusive_group(required=True)
    to.add_argument("--to", help="a folder, on this Mac or on a drive")
    to.add_argument("--back", action="store_true", help="where they were first")
    s = sub.add_parser("keep-zip", help="remove the game's folder, to the Trash, if its compressed zip has every file")
    s.add_argument("port")
    s = sub.add_parser("restore", help="unzip the folder that keep-zip removed")
    s.add_argument("port")
    s = sub.add_parser("settle")
    s.add_argument("port")
    s = sub.add_parser("forecast", help="how much of a game's next build is in the cache")
    s.add_argument("port")
    sub.add_parser("storage", help="what Transplant keeps on this Mac, how large it is and where")
    s = sub.add_parser("cache", help="what the build cache holds. Nothing in it is deleted unless you ask")
    s.add_argument("--delete", metavar="old | port folder", help="old: what no game in the library uses. A port folder: what only that game uses")
    s = sub.add_parser("why")
    s.add_argument("port")
    args = p.parse_args()
    if args.cmd in ("move", "keep-zip", "restore", "settle", "add"):
        dest = Path(args.port).expanduser().resolve()
        if (dest / config.PENDING).exists():
            with game_place.held(dest):
                config.recover(dest)
        config.inspect(dest)
    if args.cmd == "configuration":
        print(json.dumps(configuration(args.port, args.restore)))
    elif args.cmd == "scan":
        found = scan_port(args.folder, args.exe, args.launcher, args.port) if args.port else scan(args.folder, args.exe, args.launcher)
        found["port"] = args.port or str(port_folder(found["folder"], found["title"], found.get("mac_game", "")))
        print(json.dumps(found, ensure_ascii=False))
    elif args.cmd == "bring":
        print(json.dumps(bring.bring(args.path, scan, port_folder, args.update), ensure_ascii=False))
    elif args.cmd == "variant":
        print(json.dumps(variant(args.port, json.load(sys.stdin))))
    elif args.cmd == "save":
        payload = json.load(sys.stdin)
        if "settings" in payload and "scan" in payload and "folder" not in payload:
            print(save(args.port, payload["settings"], payload["scan"]))
        else:
            print(save(args.port, payload))
    elif args.cmd == "export":
        print(export(args.port, args.zip, args.replace))
    elif args.cmd == "phone-app":
        print(json.dumps(phone_state())) if args.check else phone_app(device_shaders=args.device_shaders)
    elif args.cmd == "add":
        print(json.dumps(provide(args.port, args.file)))
    elif args.cmd == "move":
        files(args.port, lambda dest, told: game_place.move(dest, args.to, told), "Stopped. The game's files are where they were")
    elif args.cmd == "keep-zip":
        files(args.port, game_kept.keep, "Stopped. The folder was not removed")
    elif args.cmd == "restore":
        files(args.port, game_kept.restore, "Stopped. Only the zip is kept, as before")
    elif args.cmd == "settle":
        dest = Path(args.port).expanduser().resolve()
        with game_place.held(dest):
            print(json.dumps(game_kept.settle(dest), ensure_ascii=False))
    elif args.cmd == "forecast":
        print(json.dumps(forecasts(args.port)))
    elif args.cmd == "storage":
        print(json.dumps(storage.everything(), ensure_ascii=False))
    elif args.cmd == "cache":
        if args.delete:
            if args.delete != "old" and not (Path(args.delete) / PORT).is_file():
                raise Problem(f"There is no game in {args.delete}")
            buildcache.delete(None if args.delete == "old" else places.shared(Path(args.delete).expanduser().resolve()) / pieces.FOLDER)
        print(json.dumps(pieces.usage(), ensure_ascii=False))
    elif args.cmd == "why":
        print(json.dumps(why(args.port), ensure_ascii=False))
    else:
        build(args.port, args.target, no_zip=args.no_zip)


if __name__ == "__main__":
    build_ios.ensure_capstone()
    main()
