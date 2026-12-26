"""Opt-in 64-bit file sets. Only the port knows where the game and the imported originals live."""
from contextlib import contextmanager
from functools import lru_cache
import os
from pathlib import Path
import re
import shutil
import struct
import tempfile
import unicodedata

import game_data
import game_place
import port_config
from game_place import Problem
import steamstub

SETTINGS = port_config.SETS
MANIFEST = "Providers64.json"
STEAM = {"steam_api64.dll", "steamclient64.dll", "steamclient.dll"}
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
                os.replace(tmp.name, given(dest, sha))
            finally:
                Path(tmp.name).unlink(missing_ok=True)
        old = next((p for p in choice["files"] if key(p) == key(path)), path)
        choice["files"][old] = sha


def edit(dest, port, request):
    state = read(dest)
    if port["bits"] != 64:
        raise Problem("File sets are for 64-bit games only")
    variants = state["variants"]
    op, value = request.get("op", "show"), request.get("value", "")
    if "expected" in request and request["expected"] != state["active"]:
        raise Problem("The file set changed. Reopen the file list before editing.")
    # The first edit from Original and its new set are a single write under the port lock.
    # A failed import or an invalid choice must leave the selection alone.
    automatic = not state["active"] and op in ("steam", "provider", "import")
    if op == "new" or automatic:
        taken = {key(n) for n in variants} | {"original"}
        name = value.strip() if not automatic else "Custom"
        if automatic:
            i = 2
            while key(name) in taken:
                name = f"Custom {i}"
                i += 1
        if not name or not name.isprintable() or key(name) in taken:
            raise Problem("Choose a new name for the file set")
        variants[name] = {"exe": port["exe"], "files": {}, "choices": {}, "steam": port["steam"],
                          "appID": port["steam_app_id"]}
        state["active"] = name
    if op == "use":
        if value and value not in variants:
            raise Problem("Unknown file set")
        state["active"] = value
    elif op not in ("new", "show", "check"):
        if not state["active"]:
            raise Problem("Create a file set first")
        v = variants[state["active"]]
        if op == "import":
            add(dest, v, value, request.get("path", ""))
        elif op == "exe":
            v["exe"] = logical(value)
        elif op == "appid":
            if not re.fullmatch(r"[0-9]{1,10}", str(value)) or not 0 < int(value) <= 0xffffffff:
                raise Problem("Enter a valid Steam App ID")
            v["appID"] = int(value)
        elif op == "remove":
            v["files"].pop(value, None)
        elif op == "provider" and value in ("host", "guest", "absent", "auto", "data"):
            path = key(logical(request["path"]))
            if value == "auto":
                v["choices"].pop(path, None)
            else:
                v["choices"][path] = value
            if Path(path).name in STEAM:
                v["steam"] = "custom"
        elif op == "steam" and value in ("off", "game", "account", "none", "bridge"):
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
def materialize(dest, folder, choice):
    view, empty = inputs(dest, folder, choice)
    with tempfile.TemporaryDirectory(prefix="view64-", dir=dest) as temp:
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


def resolve(view, name, choice):
    """The order in modules is also the index of each module in app_mods. No local source paths leave here."""
    from anticheat import AC
    exe = key(logical(choice["exe"]))
    modes, steam = choice["choices"], choice["steam"]
    if steam not in ("off", "game", "none", "account", "custom", "bridge"):
        raise Problem("Unknown Steam choice")
    supplied = {key(p) for p in choice["files"]}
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
            raise Problem("The game’s Steam files need steam_api64.dll. Add it in Edit Files or choose another Steam option.")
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

    def provider(dll):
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
        raise Problem(f"Missing dependency {dll}")

    def visit(p, reason):
        if p in seen:
            return
        if p not in view:
            raise Problem(f"Missing {p}")
        rel, src = view[p]
        logical(rel)
        dll = Path(p).name
        if dll in ("libcef.dll", "chrome_elf.dll") or AC.search(dll):
            raise Problem(f"{rel} is unsupported by the translator")
        if windows(dll) and dll not in ROUTABLE:
            raise Problem(f"Cannot route all Windows calls through {rel}")
        info = steamstub.inspect(src)
        if info and info.get("protected"):
            if steam != "account" or not info.get("supported"):
                raise Problem(f"{rel} needs supported SteamStub preparation and verified Steam ownership")
            protected.append(rel)
        needs, exports[p], hints = inspect_pe(src, rel, p == exe, rel in protected)
        likely.update(hints)
        seen[p] = reason
        for dll_name, fn, kind in needs:
            try:
                dep = provider(dll_name)
            except Problem as e:
                raise Problem(f"{rel} needs {dll_name}!{fn}. {e}") from e
            edges.append((p, dep, dll_name, fn))
            if dep:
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

    visit(exe, "program")
    for paths in selected.values():
        for p in paths:
            visit(p, "plug-in")
    order.remove(exe)
    order.append(exe)
    if len(order) > 1024:
        raise Problem("More than 1024 translated modules")
    for p, dep, dll, fn in edges:
        if dep and fn not in exports[dep]:
            raise Problem(f"{p} needs missing export {dll}!{fn}")
    for edge in forwarding:
        chain = set()
        while edge in forwarding:
            if edge in chain or len(chain) >= 32:
                raise Problem(f"Forwarding loop or too many forwards at {edge[0]}!{edge[1]}")
            chain.add(edge)
            edge = forwarding[edge]
    suggestions = sorted(rel for p, (rel, _) in view.items() if p not in seen and Path(p).name in likely
                         and p not in modes and Path(p).name not in host | blocked)
    limits = ["Translated libraries stay loaded until this game exits."]
    if steam == "bridge":
        limits.append("The Mac Steam client bridge requires the desktop builder. It cannot run in Catalyst or on iOS.")
    return {"version": 1, "name": name, "steam": steam, "exe": view[exe][0], "absent": sorted(blocked),
            "host": sorted(host), "protected": protected,
            "modules": [{"path": view[p][0], "sha256": game_data.sha256(view[p][1]), "reason": seen[p],
                         "supplied": p in supplied, "forwards": {f: d for f, d in exports[p].items() if d}}
                        for p in order],
            "files": choice["files"], "choices": modes,
            "limits": limits, "suggestions": suggestions}


def resolve_folder(folder, name, choice):
    root = Path(folder)
    view = {key(p): (p, root / p) for p in game_data.scan(root)[0]}
    for p, sha in choice["files"].items():
        if key(p) not in view or game_data.sha256(view[key(p)][1]) != sha:
            raise Problem(f"Changed or missing supplied file {p}")
    return resolve(view, name, choice)
