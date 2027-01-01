"""The libraries a 64-bit game needs, wherever they lie in its folder, and why each one is in the build or not.

tools/build_ios.py --auto takes the DLLs beside the program that the program imports. That is all most games need, and these
rows say "auto". A larger game has more in other folders, which it asks for later (delay imports) or opens by name, and counts
on its installer for Microsoft's C++ libraries. A program that holds several games opens each as <game>/<game>.dll. Those are
the parts that the person can leave out. Nothing in the game folder is changed or run.

tools/port_setup.py uses this for the scan and for both builds. The setting `libraries` holds only what differs from what is
suggested here: {path in the game: on or off}. A port without that setting is built as before there was one, with --auto alone."""
import json
import os
from pathlib import Path
import re
import struct

import build_ios
import clrmeta
import ms_runtime
import variants64
from anticheat import AC
from game_place import Problem

CEF = {"libcef.dll", "chrome_elf.dll"}
BROWSER = re.compile(r"^(libcef|chrome_elf|icudt\w*|libegl|libglesv2|widevinecdm\w*)\.dll$")
HLSL = re.compile(r"d3dcompiler_\d+\.dll$")      # w64/d3d11.m answers for it, but only a program from DAISY has the compiler
CARDS = re.compile(r"^(gfsdk_|nvapi|nvngx|nvlowlatency|amd_?ags|atiadl|sl\.|libxess|igxess|vulkan-1)")      # libraries of one maker's graphics cards
INSTALLERS = {"_commonredist", "commonredist", "_redist", "redist", "redistributables", "__installer", "_installer", "installers"}
KINDS = ("import", "delay", "name", "manifest", "managed", "set", "chosen")
OUT = {
    "steam": "Transplant answers for Steam. The Steam choice decides about it",
    "anticheat": "Anti-cheat, which Transplant always leaves out",
    "browser": "Part of a web browser, which writes code while it runs. That cannot be translated",
    "host": "Transplant has its own version",
    "cards": "For graphics cards that Apple devices do not have",
    "unreadable": "It is packed or protected, so it cannot be translated",
}
# What the games of a collection are called. Their files only have a short name.
TITLES = {"mcc-win64-shipping.exe": {
    "halo1": "Halo: Combat Evolved", "halo2": "Halo 2", "groundhog": "Halo 2: Anniversary multiplayer", "halo3": "Halo 3",
    "halo3odst": "Halo 3: ODST", "halo4": "Halo 4", "haloreach": "Halo: Reach"}}


def is_native64(path):
    """Whether this is an x86-64 library with machine code, not one of .NET's or for another processor."""
    try:
        with open(path, "rb") as f:
            b = f.read(4096)
        nt = struct.unpack_from("<I", b, 60)[0]
        return (b[:2] == b"MZ" and b[nt:nt + 6] == b"PE\0\0\x64\x86" and b[nt + 24:nt + 26] == b"\x0b\x02"
                and not struct.unpack_from("<I", b, nt + 24 + 112 + 14 * 8)[0])
    except (OSError, struct.error):
        return False


def built_size(path):
    """About how much a module adds to an app. Its image goes in whole, and its code grows by 7: over the 31 modules of one
    large game this gives 787 MB, and the program in that app had 811 MB. A single module was at most a third off."""
    with open(path, "rb") as f:
        b = f.read(4096)
    nt = struct.unpack_from("<I", b, 60)[0]
    count, table = struct.unpack_from("<H", b, nt + 6)[0], nt + 24 + struct.unpack_from("<H", b, nt + 20)[0]
    code = 0
    for at in range(table, min(table + 40 * count, len(b) - 39), 40):
        if struct.unpack_from("<I", b, at + 36)[0] & 0x20000000:
            code += struct.unpack_from("<I", b, at + 16)[0]
    return struct.unpack_from("<I", b, nt + 24 + 56)[0] + 7 * code


def names_in(path):
    """Every library name in a file's text, in one byte or two a letter, with the folder that stands before it."""
    b, out = Path(path).read_bytes().lower(), set()
    for step, text in ((1, b".dll"), (2, ".dll".encode("utf-16-le"))):
        at = -1
        while (at := b.find(text, at + 1)) >= 0:
            after = b[at + 4 * step:at + 5 * step]
            if after[:1].isalnum() or after[:1] in (b"_", b"."):
                continue
            first = at
            while first >= step and at - first < 200 * step and (b[first - step:first - step + 1].isalnum() or b[first - step] in b"_+.-/\\") \
                    and (step == 1 or b[first - 1] == 0):
                first -= step
            if first < at:
                out.add(re.sub(r"[/\\]+", "/", b[first:at + 4 * step:step].decode("latin1")).lstrip("./"))
    return out


def unreal_modules(manifest):
    """Unreal's build identity and the DLL basenames it maps short module names to."""
    if manifest.is_symlink() or not manifest.is_file():
        return "", set()
    try:
        with manifest.open(encoding="utf-8-sig") as stream:
            data = json.load(stream)
    except (OSError, ValueError, RecursionError):
        return "", set()
    if not isinstance(data, dict) or not isinstance(data.get("BuildId"), str) or not isinstance(data.get("Modules"), dict):
        return "", set()
    dlls = {dll.lower() for module, dll in data["Modules"].items()
            if module and isinstance(dll, str) and dll.lower().endswith(".dll")
            and not any(c in dll for c in "/\\:")}
    return data["BuildId"], dlls


def unreal_companion(primary, candidate):
    """The engine and project in a packaged game share a root. Each can have nested plug-ins."""
    home, other = primary.parent.parts, candidate.parent.parts
    win64 = ("binaries", "win64")
    if other[-2:] != win64:
        return False
    if len(home) >= 3 and home[-2:] == win64:
        root = home[:-3]
        if other[:len(root)] != root or len(other) < len(root) + 3:
            return False
        other = other[len(root):]
        # An engine EXE can start a sibling project. A project EXE already identifies it.
        if other[0] != "plugins" and (home[-3] == "engine" or other[0] in ("engine", home[-3])):
            return len(other) == 3 or (len(other) >= 5 and other[1] == "plugins")
    return len(other) >= 4 and other[0] == "plugins"


def il2cpp_plugins(folder, exe, at, real):
    """Native plug-ins of a player whose scripts are machine code: GameAssembly.dll has the name of each DllImport as a text of its
    own, and the metadata has every text of the scripts, where Burst's is."""
    data = Path(exe).with_name(Path(exe).stem + "_Data")
    code, texts = Path(exe).with_name("GameAssembly.dll"), folder / data / "il2cpp_data/Metadata/global-metadata.dat"
    if any(p.is_symlink() or not p.is_file() for p in (folder / code, texts)) or (folder / data).is_symlink():
        return
    try:
        native, script = Path(real.get(code.as_posix(), folder / code)).read_bytes().lower(), texts.read_bytes()
    except OSError:
        return
    for dll in sorted(at):
        name = dll[:-4]
        if name == "lib_burst_generated":
            if name.encode() not in script:
                continue
        elif b"\0\0" + name.encode("utf-16le") + b"\0\0" not in native and b"\0" + name.encode() + b"\0" not in native:
            continue
        for home in (data / "Plugins/x86_64", data / "Plugins"):
            path = at[dll].get(str(home / dll).lower())
            if path and not (folder / path).is_symlink():
                yield dll, path, code.name
                break


def unity_plugins(folder, exe, at, real):
    """Native plug-ins named by this player's C# assemblies. A DllImport often omits the .dll.
    Burst finds its generated code by name instead of declaring a P/Invoke."""
    data = Path(exe).with_name(Path(exe).stem + "_Data")
    managed = folder / data / "Managed"
    if not managed.exists():
        yield from il2cpp_plugins(folder, exe, at, real)
        return
    if not managed.is_dir() or managed.is_symlink() or (folder / data).is_symlink():
        return
    plugin = data / "Plugins"
    for assembly in sorted(managed.iterdir()):
        if assembly.suffix.lower() != ".dll" or assembly.is_symlink() or not assembly.is_file():
            continue
        try:
            meta = clrmeta.Meta(assembly)
            names = {name.lower() for name, _ in meta.imports()}
        except (OSError, ValueError, TypeError, KeyError, IndexError, struct.error):
            continue  # A native or incomplete assembly gives no suggestions.
        if assembly.name.lower() == "unity.burst.dll" and "lib_burst_generated".encode("utf-16le") in meta.d:
            names.add("lib_burst_generated")
        for name in sorted(names):
            if not name or any(c in name for c in "/\\:"):
                continue
            dll = name if name.endswith(".dll") else name + ".dll"
            for home in (plugin / "x86_64", plugin):
                path = at.get(dll, {}).get(str(home / dll).lower())
                if path and not (folder / path).is_symlink():
                    yield dll, path, assembly.name
                    break


def some(names):
    names = list(dict.fromkeys(names))
    return names[0] if len(names) == 1 else f"{names[0]} and {names[1]}" if len(names) == 2 else f"{names[0]} and {len(names) - 1} others"


def find(folder, exe, given=None, keep=None, choice=None, *, progress=None, prepared=None):
    """What a 64-bit program needs. given: a folder of libraries the person added. keep: a folder for those that are taken out
    of the game's own installers. choice: the setting, for libraries that the person added which nothing asks for.

    Returns {program_bytes, files, parts, absent_parts, needs, missing, absent}:
    files: {path, name, bytes (in the app), on (suggested), fixed (no choice), auto, reason, why, asked_by, parts, product, source}.
      A library of Microsoft's that the game lacks has a product and its name as its path. parts: the only parts that need it.
    parts: {path, title, bytes} of each game of a collection. absent_parts: titles of those that are not in the folder.
    needs, missing, absent: as ms_runtime.survey."""
    folder, exe = Path(folder), Path(exe).as_posix()
    prepared = prepared or {}
    beside, program = Path(exe).parent.as_posix(), Path(exe).name
    primary = Path(exe.lower()).with_suffix(".modules")
    manifest, companions = None, []
    at = {}                              # library name: {path in lowercase: path}
    for root, dirs, names in os.walk(folder):
        dirs[:] = sorted(d for d in dirs if d.lower() not in INSTALLERS)
        for n in sorted(names):
            path = os.path.join(root, n)
            rel = os.path.relpath(path, folder)
            if n.lower() == primary.name:
                if Path(rel.lower()) == primary:
                    manifest = Path(rel)
                elif unreal_companion(primary, Path(rel.lower())):
                    companions.append(Path(rel))
            if n.lower().endswith(".dll") and not rel.startswith(("-", "@")) and is_native64(prepared.get(variants64.key(rel), path)):
                at.setdefault(n.lower(), {})[rel.lower()] = rel
    browsers = {os.path.dirname(p) for p in at.get("libcef.dll", {})}
    near = {n: next(p for low, p in paths.items() if os.path.dirname(low) == (beside.lower() if beside != "." else ""))
            for n, paths in at.items() if any(os.path.dirname(low) == (beside.lower() if beside != "." else "") for low in paths)}
    chosen, texts, edges, real, broken = {}, {}, {}, {exe: folder / exe}, set()
    lacks, wanted, microsoft = {}, set(), {}

    def copy(name, asker, raw=""):
        """The one file that this name stands for. The app knows a library by its name alone, so there is one of each."""
        if name not in chosen:
            here = os.path.dirname(asker).lower()
            chosen[name] = near.get(name) or min(at[name].items(), key=lambda p: (
                not (raw and "/" in raw and p[0].endswith(raw)), os.path.dirname(p[0]) != here, p[0].count("/"), p[0]))[1]
        return chosen[name]

    def out(path):
        """Why this library is never suggested, or ''. What the builder takes by itself is asked before this."""
        name = os.path.basename(path).lower()
        return ("steam" if name in build_ios.STEAM64 else "anticheat" if AC.search(path) else
                "browser" if name in CEF or path in broken_by_browser or BROWSER.match(name) and os.path.dirname(path).lower() in browsers else
                "host" if (name.startswith(build_ios.NATIVE64) or variants64.windows(name) and path not in auto) and not HLSL.match(name) else
                "cards" if CARDS.match(name) and path not in auto else "unreadable" if path in broken else "")

    def read(path):
        if path in edges:
            return
        edges[path] = {}
        if prepared and variants64.key(path) in prepared:
            real[path] = prepared[variants64.key(path)]
        try:
            needs, _, _ = variants64.inspect_pe(real[path], path, path == exe, True)
        except Problem:
            broken.add(path)
            return
        finally:
            if progress:
                progress("Finding libraries", len(edges), None)
        asked = {}
        for dll, _, kind in needs:
            if asked.get(dll) != "import":
                asked[dll] = kind
        if path != exe and CEF & asked.keys():      # the builder leaves such a library out
            broken_by_browser.add(path)
            return
        texts[path] = names_in(real[path])
        for dll, kind in asked.items():
            if dll in at:
                edges[path][copy(dll, path)] = kind
            elif dll in microsoft:
                edges[path][dll] = kind
            elif dll.startswith(build_ios.NATIVE64) or variants64.windows(dll) or variants64.windows(dll.replace("-", "_")):
                continue
            elif ms_runtime.CXX.match(dll):
                wanted.add(dll)
                lacks.setdefault(dll, []).append(path)
            elif kind == "import":
                lacks.setdefault(dll, []).append(path)
        own = os.path.basename(path).lower()
        for raw in sorted(texts[path], key=lambda t: (-t.count("/"), t)):
            name = raw.rsplit("/", 1)[-1]
            if name in at and name != own:
                edges[path].setdefault(copy(name, path, raw), "name")

    def follow(starts, stop=()):
        seen, queue = set(), list(starts)
        while queue:
            path = queue.pop(0)
            if path in seen or path in stop:
                continue
            seen.add(path)
            read(path)
            for to in edges[path]:
                real.setdefault(to, folder / to)
                if to in microsoft or not out(to):
                    queue.append(to)
        return seen

    # What the builder finds: imports only, and only beside the program
    auto, queue, broken_by_browser = set(), [exe], set()
    while queue:
        path = queue.pop(0)
        if path in auto:
            continue
        real.setdefault(path, folder / path)
        read(path)
        if path in broken_by_browser:
            continue
        auto.add(path)
        queue += [to for to, kind in edges[path].items() if kind == "import" and near.get(os.path.basename(to).lower()) == to
                  and not os.path.basename(to).lower().startswith(build_ios.NATIVE64)
                  and os.path.basename(to).lower() not in CEF | build_ios.STEAM64 and not AC.search(os.path.basename(to))]
    choice = {p.lower(): on for p, on in (choice or {}).items()}
    added = [rel for paths in at.values() for low, rel in paths.items() if choice.get(low) and chosen.get(os.path.basename(low), rel) == rel and not out(rel)]
    for rel in added:
        chosen[os.path.basename(rel).lower()] = rel
        real[rel] = folder / rel
    build, primary_names = unreal_modules(folder / manifest) if manifest else ("", set())
    others = {}
    if build.strip():
        for other in companions:
            identity, names = unreal_modules(folder / other)
            if identity == build:
                others[other] = names
    managed = {str(m.parent) for m in others}
    listed_by = {}

    def add_modules(group):
        count = len(listed_by)
        for m, names in group.items():
            for name in sorted(names):
                path = at.get(name, {}).get(str(m.parent / name).lower())
                if not path or path in reached or chosen.get(name, near.get(name, path)) != path:
                    continue
                if not out(path) and not (folder / path).is_symlink():
                    chosen[name], listed_by[path] = path, m
                    edges[exe][path] = "manifest"
        return len(listed_by) > count

    before_manifest = before_companions = None
    scripts = {}
    while True:
        reached = follow([exe, *added])
        fresh = wanted - microsoft.keys()
        if fresh:
            for name, (path, source) in ms_runtime.take_wide(folder, sorted(fresh), given, keep).items():
                microsoft[name], real[name] = source, Path(path)
            wanted -= fresh
            for name in fresh & microsoft.keys():
                for asker in lacks.pop(name):
                    edges[asker][name] = "import"
            continue
        # A folder of libraries, one of which the game uses, belongs together: an engine makes some of the names as it runs
        homes, more = {}, False
        for path in reached:
            if path not in microsoft and path not in auto and path not in broken_by_browser and not out(path) and os.path.dirname(path) not in ("", beside if beside != "." else ""):
                homes.setdefault(os.path.dirname(path), []).append(path)
        for home, users in homes.items():
            if home in managed:  # Only listed modules and actual dependencies belong to this build.
                continue
            for name, paths in at.items():
                mate = next((p for p in paths.values() if os.path.dirname(p) == home), None)
                if mate and mate not in reached and chosen.get(name, mate) == mate and name not in near and not out(mate):
                    chosen[name], real[mate], more = mate, folder / mate, True
                    for user in users:
                        edges[user].setdefault(mate, "set")
        if more:
            continue
        # Finish the original graph (including folder groups) before adding
        # runtime modules, so existing DLLs keep their translation positions.
        if before_manifest is None:
            before_manifest = reached
            if manifest and add_modules({manifest: primary_names}):
                continue
        if before_companions is None:
            before_companions = reached
            if add_modules(others):
                continue
        if not scripts and any(Path(p).name.lower() == "unityplayer.dll" for p in reached):
            for name, path, assembly in unity_plugins(folder, exe, at, real):
                if path in reached or out(path) or chosen.get(name, near.get(name, path)) != path:
                    continue
                chosen[name] = path
                managed.add(os.path.dirname(path))
                scripts.setdefault(path, []).append(assembly)
                edges[exe][path] = "managed"
            if scripts:
                continue
        break
    late = reached - before_manifest

    # The games of a collection
    titles, parts, absent_parts = TITLES.get(program.lower(), {}), [], []
    for raw in sorted(texts.get(exe, ())):
        words = raw.split("/")
        if len(words) < 2 or words[-1] != words[-2] + ".dll":
            continue
        path = next((p for low, p in at.get(words[-1], {}).items() if low == raw or low.endswith("/" + raw)), None)
        if path is None:
            absent_parts.append(titles.get(words[-2], words[-2]))
        elif chosen.get(words[-1]) == path and path in reached and edges[exe].get(path) == "name" and not out(path):
            parts.append((path, titles.get(words[-2], Path(path).stem)))
    if not parts or len(parts) + len(absent_parts) < 2:
        parts, absent_parts = [], []

    base = follow([exe, *added], {p for p, _ in parts})
    only = {path: follow([path], {p for p, _ in parts if p != path}) - base for path, _ in parts}
    linked, queue = set(), [exe]
    while queue:
        path = queue.pop()
        if path not in linked:
            linked.add(path)
            queue += [to for to, kind in edges.get(path, {}).items() if kind == "import"]
    askers = {}
    for path in sorted(reached, key=lambda p: (p != exe, p)):
        if path in broken_by_browser:
            continue
        for to, kind in edges[path].items():
            askers.setdefault(to, {}).setdefault(kind, []).extend(scripts[to] if kind == "managed" else [os.path.basename(path)])

    def row(path, **more):
        asked = askers.get(path, {})
        kind = next((k for k in KINDS if k in asked), "")
        who = some(asked[kind]) if kind else ""
        many = kind and len(set(asked[kind])) > 1
        why = {"import": f"{who} need{'' if many else 's'} it to start", "delay": f"{who} ask{'' if many else 's'} for it while the game runs",
               "name": f"{who} open{'' if many else 's'} it by name", "manifest": f"Listed in {listed_by.get(path)} for Unreal to load by name",
               "managed": f"{who} name{'' if many else 's'} it as a Unity plug-in",
               "set": f"It is kept with {who}, which the game uses"}.get(kind, "")
        return {"path": path, "name": os.path.basename(path), "bytes": built_size(real.get(path, folder / path)), "on": True, "fixed": False, "auto": False,
                "reason": kind, "why": why, "asked_by": [n for names in asked.values() for n in names if n], "parts": [], "product": "", "source": "", **more}
    files = []
    for path in sorted(reached - {exe}, key=str.lower):
        if path in microsoft:
            files.append(row(path, fixed=True, product=ms_runtime.product(path, True), source=microsoft[path], parts=[p for p, _ in parts if path in only[p]]))
        elif path in broken_by_browser:
            files.append(row(path, on=False, fixed=True, why=OUT["browser"]))
        elif path in broken and path not in auto:
            files.append(row(path, on=False, fixed=True, why=OUT["unreadable"]))
        else:
            files.append(row(path, auto=path in auto, fixed=path in linked, parts=[p for p, _ in parts if path in only[p]],
                             **({"reason": "chosen", "why": "You added it. Nothing in the game asks for it"} if path in added and path not in askers else {})))
    for f in files:
        if f["path"] in late:
            f["late"] = True
            if f["path"] not in before_companions:
                f["companion"] = True
    listed = {f["path"] for f in files}
    for name in sorted(at):
        for path in sorted(at[name].values()):
            if path in listed:
                continue
            why = out(path)
            text = OUT[why] if why else f"The build uses {chosen[name]}, another file with this name" if chosen.get(name, path) != path else "Nothing that is included mentions it"
            files.append(row(path, on=False, fixed=bool(why and why != "cards") or chosen.get(name, path) != path, why=text, reason=why))
    windows, needs, missing, absent = ms_runtime.windows_libraries(), [], [], []
    for dll, who in sorted(lacks.items()):
        who = [os.path.basename(w).lower() for w in who]
        if ms_runtime.CXX.match(dll):
            needs.append({"name": dll, "product": ms_runtime.product(dll, True), "asked_by": who, "path": "", "source": ms_runtime.coming(dll, True)})
        else:
            (absent if dll.rsplit(".", 1)[0] in windows or ms_runtime.DIRECTX.match(dll) or CARDS.match(dll) else missing).append({"name": dll, "asked_by": who})
    return {"program_bytes": built_size(real[exe]), "files": files, "absent_parts": absent_parts,
            "parts": [{"path": p, "title": t, "bytes": sum(f["bytes"] for f in files if f["parts"] == [p])} for p, t in parts],
            "needs": needs, "missing": missing, "absent": absent,
            "from": {f["name"]: str(real[f["path"]]) for f in files if f["product"]}}


def included(found, choice):
    """The rows of found that go in a build with this setting. None: only what the builder finds by itself, as before.
    app/transplant/Libraries.swift has the same rule for the game's page."""
    if choice is None:
        return [f for f in found["files"] if f["auto"]]
    choice = {p.lower(): on for p, on in choice.items()}
    parts = {p["path"] for p in found["parts"] if choice.get(p["path"].lower(), True)}
    return [f for f in found["files"] if (f["on"] if f["fixed"] else choice.get(f["path"].lower(), f["on"]))
            and (not f["parts"] or parts & set(f["parts"]))]
