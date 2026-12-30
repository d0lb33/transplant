"""Opt-in file sets, for 64-bit and 32-bit games. Only the port knows where the game and the imported originals live."""
from contextlib import contextmanager
import copy
from functools import lru_cache
import hashlib
import os
from pathlib import Path
import re
import shutil
import struct
import tempfile
import unicodedata

import game_data
import game_place
import places
import port_config
from game_place import Problem
import steamstub

SETTINGS = port_config.SETS
MANIFEST = "Providers64.json"
STEAM = {"steam_api64.dll", "steamclient64.dll", "steamclient.dll"}
STEAM32 = "steam_api.dll"
# Only replace Windows libraries whose calls can all go through the import table or GetProcAddress.
ROUTABLE = {"version.dll", "winmm.dll", "xinput1_3.dll", "xinput1_4.dll", "xinput9_1_0.dll"}
ALIASES = {"kernel32.dll", "kernelbase.dll", "ntdll.dll", "msvcrt.dll", "ucrtbase.dll",
           "combase.dll", "shfolder.dll", "security.dll", "ws2_32.dll", "user32.dll", "gdi32.dll"}


def logical(path):
    path = path.replace("\\", "/")
    if (not path.isprintable() or len(path.encode()) > 480 or path.startswith(("-", "@"))
            or any(not part or part.endswith((" ", ".")) or re.search(r'[:*?"<>|]', part) for part in path.split("/"))):
        raise Problem(f"Choose a game-relative Windows path for {path!r}")
    return path


def key(path):
    return unicodedata.normalize("NFC", path).lower()


def read(dest):
    port, sets = port_config.load(dest)
    name = port["activeFileSet"]
    return {"active": "" if name == "Original" else name, "variants": sets["variants"]}


def active(dest):
    state = read(dest)
    name = state["active"]
    return name, state["variants"].get(name)


def given(dest, sha):
    if not re.fullmatch("[0-9a-f]{64}", sha):
        raise Problem("Invalid imported file identity")
    return dest / "supplied64" / sha


def add(dest, choice, source, into):
    """A directory contributes its contents. An individual file may also be renamed."""
    source = Path(source).absolute()
    if source.is_symlink() or not (source.is_file() or source.is_dir()):
        raise Problem("Choose a regular file or folder")
    if source.is_dir():
        if dest.is_relative_to(source.resolve()):
            raise Problem("Choose a folder outside the port")
        prefix = logical(into) + "/" if into else ""
        incoming = [(logical(prefix + rel), source / rel) for rel in game_data.scan(source)[0]]
    else:
        incoming = [(logical(into or source.name), source)]
    store = dest / "supplied64"
    store.mkdir(exist_ok=True)
    for path, src in incoming:
        with tempfile.NamedTemporaryFile(dir=store, delete=False) as tmp:
            try:
                with src.open("rb") as source_file:
                    shutil.copyfileobj(source_file, tmp)
                tmp.close()
                sha = game_data.sha256(tmp.name)
                kept = given(dest, sha)
                # A build adds the libraries that the game lacks each time. A new date would make the whole game look changed
                if not (kept.is_file() and not kept.is_symlink() and game_data.sha256(kept) == sha):
                    os.replace(tmp.name, kept)
            finally:
                Path(tmp.name).unlink(missing_ok=True)
        old = next((p for p in choice["files"] if key(p) == key(path)), path)
        choice["files"][old] = sha


def variant_id(name):
    """Builds and zips are kept under this, so a set's first name stays in the settings and a new one is only its label."""
    return hashlib.sha256(name.encode()).hexdigest()[:16]


def plain(name, choice, port):
    """A set that was made only to hold a Steam choice: the game's own program and files, and nothing else."""
    return (port["bits"] == 64 and re.fullmatch(r"Custom( \d+)?", name) and not choice.get("label")
            and choice["steam"] in ("game", "off", "bridge") and not choice["files"] and not choice["choices"]
            and key(choice["exe"]) == key(port["exe"]))


def built(dest, name):
    try:
        return max(p.stat().st_mtime for p in (places.game(dest) / places.BUILDS).glob(f"*/Sets/{variant_id(name)}"))
    except ValueError:                      # none
        return 0


def edit(dest, port, request):
    state = read(dest)
    variants, wide = state["variants"], port["bits"] == 64
    op, value = request.get("op", "show"), request.get("value", "")
    if "expected" in request and request["expected"] != state["active"]:
        raise Problem("The file set changed. Reopen the file list before editing.")
    # The first edit from Original and its new set are a single write under the port lock.
    # A failed import or an invalid choice must leave the selection alone.
    active_set = variants.get(state["active"])
    if op == "steam" and wide and (not active_set or plain(state["active"], active_set, port)):
        # The same Steam choice again is the same set again, with what was built from it.
        same = [n for n, v in variants.items() if plain(n, v, port) and v["steam"] == value]
        if same:
            state["active"] = max(same, key=lambda n: (n == state["active"], built(dest, n)))
            return state
        if value in ("game", "off", "bridge"):
            state["active"] = ""
    automatic = not state["active"] and op in ("steam", "provider", "import")
    taken = {key(n) for n in variants} | {key(v["label"]) for v in variants.values() if v.get("label")} | {"original"}
    if op in ("rename", "duplicate", "delete") and not state["active"]:
        raise Problem("Choose the file set first")
    if op == "rename":
        label = value.strip()
        mine = {key(state["active"]), key(active_set.get("label", ""))}
        if not label or not label.isprintable() or key(label) in taken - mine:
            raise Problem("Choose a name that no other file set has")
        active_set["label"] = label
        if label == state["active"]:
            del active_set["label"]
        return state
    if op == "delete":
        # Imported copies and builds stay, so an earlier configuration still works when it is restored.
        del variants[state["active"]]
        state["active"] = ""
        return state
    if op in ("new", "duplicate") or automatic:
        name = value.strip() if not automatic else "Custom"
        if automatic:
            i = 2
            while key(name) in taken:
                name = f"Custom {i}"
                i += 1
        if not name or not name.isprintable() or key(name) in taken:
            raise Problem("Choose a new name for the file set")
        if op == "duplicate":
            variants[name] = {**copy.deepcopy(active_set)}
            variants[name].pop("label", None)
        else:
            variants[name] = {"exe": port["exe"], "files": {}, "choices": {}, "steam": port["steam"],
                              "appID": port["steam_app_id"]}
        state["active"] = name
    if op == "use":
        if value and value not in variants:
            raise Problem("Unknown file set")
        state["active"] = value
    elif op not in ("new", "duplicate", "show", "check"):
        if not state["active"]:
            raise Problem("Create a file set first")
        v = variants[state["active"]]
        if op == "import":
            add(dest, v, value, request.get("path", ""))
        elif op == "exe":
            if not wide:
                raise Problem("The program of a 32-bit game is the same for all of its file sets")
            v["exe"] = logical(value)
        elif op == "appid":
            if not re.fullmatch(r"[0-9]{1,10}", str(value)) or not 0 < int(value) <= 0xffffffff:
                raise Problem("Enter a valid Steam App ID")
            v["appID"] = int(value)
        elif op == "remove":
            v["files"].pop(value, None)
        elif op == "provider" and value in ("host", "guest", "absent", "auto", "data"):
            path = key(logical(request["path"]))
            if not wide and (value in ("host", "absent") or Path(path).name == STEAM32):
                raise Problem("The Steam choice decides about steam_api.dll" if Path(path).name == STEAM32
                              else "Choose to use this file or to keep it as data")
            if value == "auto":
                v["choices"].pop(path, None)
            else:
                v["choices"][path] = value
            if wide and Path(path).name in STEAM:
                v["steam"] = "custom"
        elif op == "steam" and value in (("off", "game", "account", "none", "bridge") if wide else ("game", "account", "none")):
            v["steam"] = value
            v["choices"] = {p: c for p, c in v["choices"].items() if Path(p).name not in STEAM}
        else:
            raise Problem("Unknown file set change")
    return state


def inputs(dest, folder, choice):
    """Map case-insensitive Windows paths to (spelling, real file). Reject ambiguous trees before copying."""
    root = Path(folder)
    if dest.is_relative_to(root.resolve()):
        raise Problem("Keep the port outside the game folder")
    paths, empty = game_data.scan(root)
    view = {key(p): (p, root / p) for p in paths}
    dirs = {key(p): p for p in empty}
    for p in paths + empty:
        for parent in Path(p).parents:
            dirs[key(str(parent))] = str(parent)
    for name, sha in choice["files"].items():
        p = logical(name)
        src = given(dest, sha)
        if src.is_symlink() or not src.is_file() or game_data.sha256(src) != sha:
            raise Problem(f"{p} is missing or changed in the port. Import it again or remove it")
        if key(p) in dirs:
            raise Problem(f"{p} conflicts with a folder")
        parent = Path()
        for part in Path(p).parts[:-1]:
            parent /= part
            if key(str(parent)) in view:
                raise Problem(f"{p} conflicts with the file {parent}")
            parent = Path(dirs.setdefault(key(str(parent)), str(parent)))
        view[key(p)] = (str(parent / Path(p).name), src)
    return view, empty


@contextmanager
def materialize(dest, folder, choice, *, snapshot=None):
    view, empty = snapshot or inputs(dest, folder, choice)
    home = places.game(dest) / places.BUILDS
    home.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="view64-", dir=home) as temp:
        root = Path(temp)
        for name in empty:
            (root / name).mkdir(parents=True, exist_ok=True)
        for name, src in view.values():
            out = root / name
            out.parent.mkdir(parents=True, exist_ok=True)
            if not game_place.clone(src, out):
                shutil.copy2(src, out)
        yield str(root)


@lru_cache(maxsize=1)
def hosts():
    names = ALIASES | ROUTABLE | {"xinput1_1.dll", "xinput1_2.dll"}
    for p in (Path(__file__).resolve().parent.parent / "w64").iterdir():
        if p.suffix in (".c", ".h", ".m") and p.name != "steam64.m":
            text = p.read_text(errors="replace")
            names.update(n.lower() + ".dll" for n in re.findall(r'\bW64(?:ADDRN?|ALIAS)?\(\s*(\w+)\s*,', text))
            names.update(n.lower() + ".dll" for n in re.findall(r'W64ALIAS\(\w+,\s*(\w+),', text))
    return names - STEAM - {"dll.dll", "dll2.dll", "d.dll", "n.dll"}


def windows(name):
    return name in hosts() or name.startswith(("api-ms-", "ext-ms-"))


def inspect_pe(path, name, exe, preparing=False):
    from pe2mac import packers
    from pe2mac.pe64 import PE64
    try:
        # Reject other machine types before allocating a mapped image from its header.
        with path.open("rb") as source:
            header = source.read(64)
            if header[:2] != b"MZ":
                raise Problem(f"{name} is not a Windows image")
            offset = struct.unpack_from("<I", header, 60)[0]
            source.seek(offset)
            nt = source.read(26)
        if nt[:4] != b"PE\0\0" or nt[4:6] != b"\x64\x86" or nt[24:26] != b"\x0b\x02":
            raise Problem(f"{name} must be an x86-64 Windows image")
        pe = PE64(str(path))
        for kind, tool, why in packers.identify(str(path), pe.b):
            if preparing and tool == "SteamStub":
                continue
            raise Problem(f"{name} cannot be translated as supplied ({tool or kind}, {why})")
        if bool(struct.unpack_from("<H", pe.b, offset + 22)[0] & 0x2000) == exe:
            raise Problem(f"{name} must be " + ("an executable" if exe else "a DLL"))
        if pe.dirs[14][0]:
            raise Problem(f"{name} requires a managed runtime")
        needs = [(dll, fn, "import") for dll, fn in pe.imports()]
        r = pe.dirs[13][0]
        while r:
            attrs, nm, _, _, table = struct.unpack_from("<5I", pe.img, r)
            if not nm:
                break
            def rva(v):
                return v - pe.base if not attrs & 1 and v >= pe.base else v
            dll, t = pe.cstr(rva(nm)).lower(), rva(table)
            while (v := struct.unpack_from("<Q", pe.img, t)[0]):
                needs.append((dll, f"#{v & 65535}" if v >> 63 else pe.cstr(rva(v) + 2), "delay"))
                t += 8
            r += 32
        exports = {}
        r, size = pe.dirs[0]
        if r:
            base, count, named, funcs, names, ords = struct.unpack_from("<6I", pe.img, r + 16)
            for i in range(count):
                addr = struct.unpack_from("<I", pe.img, funcs + i * 4)[0]
                if addr:
                    exports[f"#{base + i}"] = pe.cstr(addr) if r <= addr < r + size else ""
            for i in range(named):
                ordinal = base + struct.unpack_from("<H", pe.img, ords + i * 2)[0]
                exports[pe.cstr(struct.unpack_from("<I", pe.img, names + i * 4)[0])] = exports[f"#{ordinal}"]
        # Names in a string table are suggestions, never additional selections.
        hints = set()
        # Anchor on the suffix first. Trying 120 possible lengths at every byte can make a
        # large Unity image take longer to preview than to read from disk.
        for match in re.finditer(rb"(?i)\.(?:dll|asi)\x00", pe.b):
            prefix = pe.b[max(0, match.start() - 120):match.start()]
            start = re.search(rb"(?i)[a-z0-9_+.-]+\Z", prefix)
            if start:
                hints.add((start[0] + match[0][:-1]).decode("ascii").lower())
        return needs, exports, hints
    except Problem:
        raise
    except (SystemExit, ValueError, KeyError, IndexError, OverflowError, struct.error) as e:
        raise Problem(f"Cannot inspect {name} as a Windows image: {e}") from e


def resolve(view, name, choice, *, imports_only=(), added=(), progress=None):
    """Reuse the PE metadata only within this plan. Never cache a provider decision across file sets."""
    exe = key(logical(choice["exe"]))
    records, errors = {}, {}
    first_pass = True
    if automatic := {*choice.get("automatic", ()), *added}:
        choice = {**choice, "automatic": sorted(automatic)}

    def inspect(path):
        if path in records:
            return records[path]
        if path in errors:
            raise Problem(errors[path])
        rel, src = view[path]
        try:
            info = steamstub.inspect(src)
            protected = bool(info and info.get("protected"))
            if protected and (choice["steam"] != "account" or not info.get("supported")):
                raise Problem(f"{rel} needs supported SteamStub preparation and verified Steam ownership")
            records[path] = protected, inspect_pe(src, rel, path == exe, protected)
        except Problem as e:
            errors[path] = str(e)
            raise
        if progress and first_pass:
            progress("Checking dependencies", len(records), None)
        return records[path]

    try:
        return _resolve(view, name, choice, inspect, imports_only, progress=progress)
    except Problem:
        if not added:
            raise

    # An automatic plug-in may depend on another one. Keep all providers visible to
    # imports, even when testing whether to load each library as a root.
    first_pass = False
    optional, limits = _resolve(view, name, choice, inspect, set(added), trials=added, progress=progress)
    # Revisit the accepted roots in the original order. Failed trials must leave
    # no hints, host providers, or changes to module addresses in the final plan.
    plan = _resolve(view, name, choice, inspect, optional, progress=progress)
    plan["choices"] = {p: m for p, m in plan["choices"].items() if p not in optional}
    if "automatic" in plan:
        plan["automatic"] = [p for p in plan["automatic"] if p not in optional]
    if layout := {p: v for p, v in plan.pop("unity_layout", {}).items() if p not in optional}:
        plan["unity_layout"] = layout
    plan["limits"] += limits
    return plan


def _resolve(view, name, choice, inspect, imports_only, *, trials=(), progress=None):
    """The order in modules is also the index of each module in app_mods. No local source paths leave here."""
    from anticheat import AC
    exe = key(logical(choice["exe"]))
    modes, steam = choice["choices"], choice["steam"]
    if steam not in ("off", "game", "none", "account", "custom", "bridge"):
        raise Problem("Unknown Steam choice")
    supplied = {key(p) for p in choice["files"]}
    layout = choice.get("unity_layout", {})
    if any(modes.get(p) != "guest" or not isinstance(row, dict)
           or any(type(row.get(k)) is not bool for k in ("automatic", "late"))
           or (row["automatic"] and p in supplied) for p, row in layout.items()):
        raise Problem("Invalid Unity library selection")
    # What the build found by itself, and not the person
    auto = {p for p, row in layout.items() if row["automatic"]} | set(choice.get("automatic", ())) - supplied
    loose, unavailable = set(auto), set()
    imports = {}
    blocked = set(STEAM)
    host = set()
    if steam in ("none", "account"):
        blocked.remove("steam_api64.dll")
        host.add("steam_api64.dll")
    selected = {}
    for path, mode in modes.items():
        dll = Path(path).name
        if mode == "absent":
            blocked.add(dll)
        elif mode == "host":
            if not windows(dll):
                raise Problem(f"Transplant has no Windows provider for {dll}. Use a Steam preset for Steam")
            host.add(dll)
        elif mode == "guest":
            if path not in view:
                raise Problem(f"Missing selected module {path}")
            selected.setdefault(dll, []).append(path)
        elif mode != "data":
            raise Problem(f"Unknown choice for {path}")
    parent = Path(exe).parent
    if steam in ("game", "bridge"):
        if steam == "bridge":
            blocked.remove("steamclient64.dll")
            host.add("steamclient64.dll")
        for dll in sorted(STEAM - host):
            paths = [p for p in view if Path(p).name == dll]
            if len(paths) > 1:
                raise Problem(f"Select the exact path for {dll} in Custom")
            if paths:
                selected[dll] = paths
        if "steam_api64.dll" not in selected:
            raise Problem("The game’s Steam files need steam_api64.dll. Add it under Added Files, or choose another Steam option.")
    for dll in selected:
        if dll in STEAM and steam in ("game", "custom", "bridge") and not any(
                Path(p).name == dll and mode == "absent" for p, mode in modes.items()):
            blocked.discard(dll)
        if dll in host or dll in blocked:
            raise Problem(f"Conflicting providers for {dll}")
    if any(windows(d) and d not in ROUTABLE for d in blocked):
        raise Problem("A required Windows service cannot be disabled")
    if blocked & host:
        raise Problem(f"Conflicting providers for {sorted(blocked & host)[0]}")
    order, seen, exports, edges, forwarding = [], {}, {}, [], {}
    protected, likely = [], set()

    def provider(dll, optional=False):
        dll = key(logical(dll))
        base = Path(dll).name
        if base in blocked:
            raise Problem(f"{dll} is required but absent")
        if base in host:
            return None
        if base in selected:
            paths = selected[base]
            beside = str(parent / base)
            if "/" in dll and dll in paths:
                return dll
            if "/" not in dll and (len(paths) == 1 or beside in paths):
                return beside if beside in paths else paths[0]
            raise Problem(f"Ambiguous or missing path for {dll}")
        for p in (str(parent / dll), dll):
            if p in view and modes.get(p) != "data" and not windows(base):
                return p
        if windows(base):
            host.add(base)
            return None
        # As in a build without a file set, keep a library that was found
        # by itself and asks for one that is not there: often it is for
        # another graphics card, or loaded only when it is called. Without it
        # all that need it would go too, which in an Unreal game is nearly
        # everything. The loader reports each unresolved import and traps if
        # it is called. Explicit providers, exclusions and missing exports
        # remain strict.
        if optional and dll == base:
            unavailable.add(base)
            return None
        raise Problem(f"Missing dependency {dll}")

    def visit(p, reason):
        if p in seen:
            return
        if p not in view:
            raise Problem(f"Missing {p}")
        rel = view[p][0]
        logical(rel)
        dll = Path(p).name
        if dll in ("libcef.dll", "chrome_elf.dll") or AC.search(dll):
            raise Problem(f"{rel} is unsupported by the translator")
        if windows(dll) and dll not in ROUTABLE:
            raise Problem(f"Cannot route all Windows calls through {rel}")
        guarded, (needs, exports[p], hints) = inspect(p)
        if guarded:
            protected.append(rel)
        likely.update(hints)
        seen[p] = reason
        for dll_name, fn, kind in needs:
            try:
                dep = provider(dll_name, p in loose)
            except Problem as e:
                raise Problem(f"{rel} needs {dll_name}!{fn}. {e}") from e
            edges.append((p, dep, dll_name, fn))
            if dep:
                if p in loose and dep not in supplied and dep not in modes:
                    loose.add(dep)
                if layout and kind == "import":
                    imports.setdefault(p, {})[dll_name] = dep
                visit(dep, kind)
        for fn, dest in exports[p].items():
            if not dest:
                continue
            lib, dot, symbol = dest.rpartition(".")
            if not dot or not symbol or not lib:
                raise Problem(f"Invalid forwarder {rel}!{fn} to {dest}")
            dll_name = lib.lower() if lib.lower().endswith(".dll") else lib.lower() + ".dll"
            if dll_name == dll and dll in ROUTABLE:
                dep = None   # explicit self-forward to the Windows implementation
            else:
                dep = provider(dll_name)
            forwarding[p, fn] = dep, symbol
            edges.append((p, dep, dll_name, symbol))
            if dep:
                visit(dep, "forward")
        order.append(p)

    def validate(start=0):
        if len(seen) > 1024:
            raise Problem("More than 1024 translated modules")
        for i in range(start, len(edges)):
            p, dep, dll, fn = edges[i]
            if dep and fn not in exports[dep]:
                raise Problem(f"{p} needs missing export {dll}!{fn}")
        for edge in forwarding:
            chain = set()
            while edge in forwarding:
                if edge in chain or len(chain) >= 32:
                    raise Problem(f"Forwarding loop or too many forwards at {edge[0]}!{edge[1]}")
                chain.add(edge)
                edge = forwarding[edge]

    roots = [p for paths in selected.values() for p in paths if p not in imports_only]
    visit(exe, "program")
    for p in roots:
        visit(p, "plug-in")
    validate()
    if trials:
        omitted, limits = set(), []
        if progress:
            progress("Checking optional libraries", 0, len(trials))
        for i, path in enumerate(trials, 1):
            if path not in seen:
                # Only new modules can add edges. A failed visit can have
                # reached part of a cycle, so discard every new node and forward.
                before, start, forwards = len(seen), len(edges), len(forwarding)
                try:
                    visit(path, "plug-in")
                    validate(start)
                except Problem as e:
                    while len(seen) > before:
                        seen.popitem()
                    while len(forwarding) > forwards:
                        forwarding.popitem()
                    del edges[start:]
                    omitted.add(path)
                    limits.append(f"{view[path][0]} is left out of this file set: {e}")
            if progress:
                progress("Checking optional libraries", i, len(trials))
        return omitted, limits

    order.remove(exe)
    if layout:
        # Match build_ios_64's normal traversal. New providers go after
        # the original plug-ins so they do not renumber every translation.
        placed, original = set(), []
        def place(p):
            if p in placed or p not in seen:
                return
            placed.add(p)
            for _, dep in sorted(imports.get(p, {}).items()):
                if dep in layout or (dep not in supplied and Path(dep).name not in selected):
                    place(dep)
            if p != exe:
                original.append(p)
        for p, row in layout.items():
            if not row["late"]:
                place(p)
        place(exe)
        for p in layout:
            place(p)
        order = original + [p for p in order if p not in placed]
    order.append(exe)

    def module(p, index):
        rel, src = view[p]
        digest = game_data.sha256(src)
        if progress:
            progress("Hashing modules", index, len(order))
        return {"path": rel, "sha256": digest, "reason": seen[p], "supplied": p in supplied,
                "forwards": {f: d for f, d in exports[p].items() if d}}

    suggestions = sorted(rel for p, (rel, _) in view.items() if p not in seen and Path(p).name in likely
                         and p not in modes and Path(p).name not in host | blocked)
    limits = ["Translated libraries stay loaded until this game exits."]
    if "wintrust.dll" in host:
        limits.append("Transplant can report unsigned files through WinTrust. Authenticode signature verification is unavailable.")
    limits.extend(f"{dll} is not available. A library that calls it can stop the game."
                  for dll in sorted(unavailable))
    if steam == "bridge":
        limits.append("The Mac Steam client bridge requires the desktop builder. It cannot run in Catalyst or on iOS.")
    return {"version": 1, "name": name, "steam": steam, "exe": view[exe][0], "absent": sorted(blocked),
            **({"unity_layout": layout} if layout else {}),
            **({"automatic": choice["automatic"]} if choice.get("automatic") else {}),
            "host": sorted(host), "protected": protected,
            "modules": [module(p, i) for i, p in enumerate(order, 1)],
            "files": choice["files"], "choices": modes,
            "limits": limits, "suggestions": suggestions}


def resolve32(view, name, choice, port, near=False):
    """What a file set of a 32-bit game translates: the files that are on for the game, with the set's own ones. The builder
    finds a library by its file name (tools/build.py, lib_index), so this says which copy of a name that is.
    near: the program's folder goes first, as in a build with a launcher."""
    from anticheat import AC
    exe = key(logical(port["exe"]))
    if exe not in view:
        raise Problem(f"Missing {port['exe']}")
    parent, supplied, limits = str(Path(exe).parent), {key(p) for p in choice["files"]}, []

    def reach(p):
        folders = Path(p).parts[:-1]
        return (near and str(Path(p).parent) == parent) or (
            len(folders) < 3 and not {"x64", "linux64", "osx64", "_commonredist", "redist", "sdk"} & set(folders))

    def is32(p):
        with view[p][1].open("rb") as f:
            head = f.read(64)
            if len(head) < 64 or head[:2] != b"MZ":
                return False
            f.seek(struct.unpack_from("<I", head, 60)[0])
            return f.read(6) == b"PE\0\0\x4c\x01"
    first = {}
    for p in sorted((p for p in view if p.endswith((".dll", ".asi", ".mfx")) and reach(p)),
                    key=lambda p: (not (near and str(Path(p).parent) == parent), len(Path(p).parts), Path(p).parts)):
        first.setdefault(Path(p).name, p)
    names = [n.lower() for n in port["files"] if n.lower() != STEAM32]
    for p in sorted(supplied | set(choice["choices"])):
        base, mode, rel = Path(p).name, choice["choices"].get(p, "auto"), view.get(p, (p,))[0]
        if not base.endswith((".dll", ".asi", ".mfx")) or base == STEAM32:
            continue
        if mode == "data":
            names = [n for n in names if n != base]
            continue
        if p not in view:
            raise Problem(f"Missing selected module {p}")
        why = ("it is not a 32-bit Windows library" if not is32(p) else
               "32-bit builds look for libraries at most two folders deep" if not reach(p) else
               f"the build finds {view[first[base]][0]} first" if first[base] != p else "")
        if why:
            if mode == "guest" or base in names:
                raise Problem(f"{rel} cannot be used: {why}")
            limits.append(f"{rel} is kept as data only: {why}.")
            continue
        if AC.search(base):
            raise Problem(f"{rel} is unsupported by the translator")
        if base not in names:
            names.append(base)
    if choice["steam"] == "game" and STEAM32 not in first:
        raise Problem("The game has no steam_api.dll of its own. Add it, or choose another Steam option.")
    used = [first[n] for n in names if n in first]
    if choice["steam"] == "game":
        used.append(first[STEAM32])
    return {"version": 1, "name": name, "steam": choice["steam"], "exe": view[exe][0], "absent": [], "host": [], "protected": [],
            "modules": [{"path": view[p][0], "reason": "program" if p == exe else "library", "supplied": p in supplied,
                         "forwards": {}} for p in [exe, *used]],
            "names": names, "files": choice["files"], "choices": choice["choices"], "limits": limits, "suggestions": []}


def resolve_folder(folder, name, choice):
    root = Path(folder)
    view = {key(p): (p, root / p) for p in game_data.scan(root)[0]}
    for p, sha in choice["files"].items():
        if key(p) not in view or game_data.sha256(view[key(p)][1]) != sha:
            raise Problem(f"Changed or missing supplied file {p}")
    return resolve(view, name, choice)
