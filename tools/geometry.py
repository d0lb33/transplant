"""Geometry shaders of a Direct3D 11 or 12 game, and tessellation in Direct3D 12, ready before anyone has played.

Metal has no geometry stage, so a vertex and a geometry shader become one shader that reads its own vertices (tools/gsmerge.py). It
used to need the vertex layout of the draw and, in Direct3D 12, the root signature: only a run of the game shows them. Here the pairs
come from the game's files and are made for any layout. The app gives the shader the layout when it draws (w64/d3d12.h merged12). In
Direct3D 12 they also get a root signature of their own, as other shaders do (tools/dx12_own.py), so that they fit any. What a Mac run
records still goes into the next build, for that draw alone (tools/dx12_merged.py), and the app takes that one first.

A vertex, a hull and a domain shader of Direct3D 12 become an amplification and a mesh shader in the same way, and one vertex shader for
devices without those. Direct3D 11 draws tessellation with Metal's own (w64/d3d11_tess.h) and needs none of these."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile

from convert_learned_stages import NO_CONVERTER, NO_MERGER, SETTINGS, converter, drop_old, fnv, keep_new
from dx12_merged import folded_name, mark
import dx12_library
import dx12_own as own
import places
import unreal_archives as unreal

MOST = 600                  # pairs. A build with more would take many minutes
ANYWHERE = 64               # vertex shaders for a Direct3D 12 geometry shader, where the game's files do not say which belong to it
VERTEX, GEOMETRY, HULL, DOMAIN = 1, 2, 3, 4     # stages as DXIL numbers them
SEEN_BY = {VERTEX: 1, HULL: 2, DOMAIN: 3, GEOMETRY: 4}      # and as a root signature does
TOOLS = [Path(__file__).with_name(f) for f in ("geometry.py", "gsmerge.py", "stagemerge.py", "tessellate.hlsl")] + [SETTINGS]
MADE_BY_SYSTEM = ("SV_PRIMITIVEID", "SV_ISFRONTFACE", "SV_SAMPLEINDEX", "SV_COVERAGE")


def root():
    """The root signature of every Direct3D 11 draw that goes this way, byte for byte as w64/d3d12.h d11rs writes it: for each stage
    a table of 14 constant buffers and 128 resources, and one of 16 samplers."""
    head, tables, at = b"", b"", 24 + 12 * 10
    for space in (1, 0, 2, 3, 4):           # vertex, pixel, geometry, hull, domain
        for ranges in ([(2, 14, 0, space, 0), (0, 128, 0, space, 14)], [(3, 16, 0, space, 0)]):
            head += struct.pack("<3I", 0, 0, at)
            table = struct.pack("<2I", len(ranges), at + 8) + b"".join(struct.pack("<5I", *r) for r in ranges)
            tables += table
            at += len(table)
    rts = struct.pack("<6I", 1, 10, 24, 0, at, 1) + head + tables
    return b"DXBC" + bytes(16) + struct.pack("<4I", 1, 44 + at, 1, 36) + b"RTS0" + struct.pack("<I", at) + rts


def signature(code, chunks):
    """{(name, index, register)} of what a shader takes (ISGN) or hands on (OSGN)"""
    count, = struct.unpack_from("<I", code, 28)
    for o in struct.unpack_from(f"<{count}I", code, 32):
        if code[o:o + 4] in chunks:
            size = {b"ISGN": 24, b"OSGN": 24, b"PCSG": 24, b"OSG5": 28}.get(code[o:o + 4], 32)
            found = set()
            for i in range(struct.unpack_from("<I", code, o + 8)[0]):
                name, index, _, _, register = struct.unpack_from("<5I", code, o + 16 + size * i + (4 if size > 24 else 0))
                found.add((code[o + 8 + name:code.index(b"\0", o + 8 + name)].decode("ascii", "replace").upper(), index, register))
            return found
    return set()


def takes(code):
    return {e for e in signature(code, (b"ISGN", b"ISG1")) if e[0] not in MADE_BY_SYSTEM}


def gives(code):
    return signature(code, (b"OSGN", b"OSG5", b"OSG1"))


def pairs(group):
    """([(vertex, geometry)], {pixel}) of the (kind, bytecode) in group that fit each other. The closest fits are first."""
    of = {k: sorted(code for kind, code in group if kind == k) for k in ("vs", "gs", "ps")}
    out = {vs: gives(vs) for vs in of["vs"]} if of["gs"] else {}
    found, pixels, needs = [], set(), None
    for gs in of["gs"]:
        want = takes(gs)
        fits = [(len(have - want), vs) for vs, have in out.items() if want <= have]
        found += [(extra, vs, gs) for extra, vs in fits]
        if fits:
            needs = needs or {ps: takes(ps) for ps in of["ps"]}
            have = gives(gs)
            pixels |= {ps for ps, want in needs.items() if want <= have}
    return [(vs, gs) for _, vs, gs in sorted(found, key=lambda f: f[0])], pixels


def patches(group):
    """[(vertex, hull, domain)] of the (kind, bytecode) in group that fit each other, the closest fits first. What a hull shader says
    of a whole patch (PCSG) has to be there too."""
    of = {k: sorted(code for kind, code in group if kind == k) for k in ("vs", "hs", "ds")}
    if not of["hs"] or not of["ds"]:
        return []
    out = {vs: gives(vs) for vs in of["vs"]}
    whole = (b"PCSG", b"PSG1")
    there = {hs: (takes(hs), gives(hs), signature(hs, whole)) for hs in of["hs"]}
    found = []
    for ds in of["ds"]:
        want, patch = takes(ds), signature(ds, whole)
        for hs, (first, have, says) in there.items():
            if want <= have and patch <= says:
                found += [(len(given - first) + len(have - want), vs, hs, ds) for vs, given in out.items() if first <= given]
    return [(vs, hs, ds) for _, vs, hs, ds in sorted(found, key=lambda f: f[0])]


def write(groups, out, twelve=False):
    """Requests for tools/gsmerge.py in the new folder out. groups: sets of (kind, bytecode) that a draw may put together.
    twelve: the game gives them to Direct3D 12 too, so find12 needs to know what its tessellation puts together.
    Returns how many pairs there are and how many were left out."""
    both, pixels, tiles = {}, set(), {}
    for group in groups:
        some, ps = pairs(group)
        both.update(dict.fromkeys(some))
        pixels |= ps
        if twelve:
            tiles.update(dict.fromkeys(patches(group)))
    if not both and not tiles:
        return 0, 0
    out.mkdir(parents=True)
    rs, names = root(), {}

    def name(code, end=".dxc"):
        if code not in names:
            names[code] = f"{fnv(code):016x}"
            (out / (names[code] + end)).write_bytes(code)
        return names[code]
    for three in list(tiles)[:MOST]:
        (out / ("_".join(map(name, three)) + ".patch")).touch()
    if not both:
        return 0, 0
    base = name(rs, ".rts")
    chosen = list(both)[:MOST]
    for vs, gs in chosen:
        v, g = name(vs), name(gs)
        text = f"{v} {g} - - 0\n*\n"        # w64/d3d12.h merged12 makes the same name
        (out / f"{fnv(text.encode()):016x}_{base}.reqx").write_text(text)
        folded = folded_name(v, g, base).split("_")[1]      # one that only copies its triangle becomes part of the vertex shader
        (out / f"{folded}_{v}_{g}_{base}.reqm").touch()
    for ps in sorted(pixels)[:4 * MOST]:
        (out / f"ps_{name(ps)}_{base}.req").touch()
    return len(chosen), len(both) - len(chosen)


def stage(code):
    """the number of a shader's stage, or None"""
    if (older := own.older(code)) is not None:
        return older
    dxil = (own.parts(code) or {}).get(b"DXIL", b"")
    return struct.unpack_from("<H", dxil, 2)[0] if len(dxil) >= 24 else None


def uses(code):
    """What dx12_own.places says a shader of a merged stage uses. It knows only the vertex stage of these, but the list has one form for all."""
    count, = struct.unpack_from("<I", code, 28)
    at = next(o for o in struct.unpack_from(f"<{count}I", code, 32) if code[o:o + 4] == b"DXIL") + 10
    found = own.places(code[:at] + struct.pack("<H", VERTEX) + code[at + 2:])
    return None if found is None else found[1]


def root12(*codes):
    """(root signature, its places with the stage that each is for) of the shaders together, or None"""
    both = [(uses(code), SEEN_BY.get(stage(code))) for code in codes]
    if any(found is None or seen is None for found, seen in both):
        return None
    found = [(*place, seen) for some, seen in both for place in some]
    if len(found) > 60:                 # the hidden buffers of merged stages come after them
        return None
    data = bytearray(own.root([place[:4] for place in found]))
    for i, place in enumerate(found):
        struct.pack_into("<I", data, 44 + 24 + 12*i + 4, place[4])
    return bytes(data), found


def closest(gs, some, exact=False):
    """those of some that give the geometry shader what it takes, the closest first. exact: and nothing else"""
    want = takes(gs)
    out = {vs: gives(vs) for vs in some}
    return sorted((vs for vs, have in out.items() if (have == want if exact else want <= have)), key=lambda vs: (len(out[vs]), vs))


def archived(game):
    """[(geometry shader, its vertex shaders)] in Unreal Engine's archives, whose shader maps say which are used together."""
    alone, found, every = set(), {}, set()
    for toc in sorted(Path(game).rglob("*.utoc")):
        try:
            box = unreal.Container(toc)
        except (OSError, unreal.Unreadable, struct.error, IndexError):
            continue                    # tools/dx12_library.py says so
        program = unreal.unpacker()
        chunks = box.of_type(unreal.LIBRARY)
        if chunks and "oodle" in box.methods and not program:
            chunks = []
        oodle = unreal.Oodle(program) if chunks and program else None
        libraries = []
        for data in box.read(chunks, oodle):
            try:
                libraries.append(unreal.Library(data))
            except (TypeError, unreal.Unreadable, struct.error):
                continue
        there = box.index
        for lib in libraries:
            # kind (0 vertex, 4 geometry), group, place in it
            entries = [(e & 15, e >> 4 & (1 << 30) - 1, e >> 34) for e in lib.shaders]
            maps = [[entries[i] for i in lib.indices[at:at + n]] for at, n in lib.map_entries]
            maps = [m for m in maps if any(e[0] == 4 for e in m)]

            def unpacked(groups):
                groups = [g for g in sorted(groups) if lib.groups[g] in there]
                jobs = [(lib.groups[g].hex(), lib.sizes[g][2], lib.sizes[g][3]) for g in groups]
                return zip(groups, dx12_library.groups(str(toc), jobs)) if jobs else ()
            held = dict(unpacked({e[1] for m in maps for e in m if e[0] in (0, 4)}))

            def code(entry):
                data = held.get(entry[1]) or b""
                return next(dx12_library.containers(data[entry[2]:]), None)
            for m in maps:
                some = {k: [c for e in m if e[0] == k and (c := code(e)) and stage(c) == want] for k, want in ((0, VERTEX), (4, GEOMETRY))}
                for gs in some[4]:
                    fits = closest(gs, set(some[0]))
                    found.setdefault(gs, set()).update(fits)
                    if not fits:
                        alone.add(gs)
            if alone:                   # their vertex shaders are in other maps
                for _, data in unpacked({e[1] for e in entries if e[0] == 0}):
                    every.update(c for c in dx12_library.containers(data or b"") if stage(c) == VERTEX)
        if oodle:
            oodle.close()
        box.close()
    for gs in alone:
        if not found[gs]:
            found[gs].update(some if len(some := closest(gs, every, exact=True)) <= ANYWHERE else ())
    return sorted((gs, sorted(some)) for gs, some in found.items())


def find12(game, library, report=print):
    """The pairs of a Direct3D 12 game: those in Unreal's archives, and those that tools/find_d3d11_shaders.py saw in other files."""
    out, note = library / "geometry12", library / "geometry12.json"
    loose = sorted((library / "dxil").glob("*_*.dxc"))
    eleven = sorted((library / "geometry").glob("*.reqx"))       # these pairs too, if the game gives its older shaders to Direct3D 12
    tiles = sorted((library / "geometry").glob("*.patch"))      # and its tessellation
    env = {**os.environ, "DAISY_DXBC2DXIL": os.environ.get("DAISY_DXBC2DXIL", str(places.part("kit/sc") / "bin/dxbc2dxil"))}
    archives = [(str(p.relative_to(game)), p.stat().st_size) for p in sorted(Path(game).rglob("*.utoc"))]
    mark = hashlib.sha256(repr((archives, [p.name for p in loose], [p.name for p in (*eleven, *tiles)], bool(unreal.unpacker()), Path(env["DAISY_DXBC2DXIL"]).is_file())).encode() + Path(__file__).read_bytes()).hexdigest()
    try:
        if note.read_text() == mark:
            return
    except OSError:
        pass
    shutil.rmtree(out, ignore_errors=True)
    if not loose and not archives:
        note.unlink(missing_ok=True)
        return
    vertex = [c for p in loose if p.name.startswith("own_") and stage(c := p.read_bytes()) == VERTEX]
    found = archived(game) if archives else []
    found += [(gs, closest(gs, vertex, exact=True)[:ANYWHERE]) for gs in (p.read_bytes() for p in loose if p.name.startswith("gs_"))]
    names, together = {p.name for p in loose}, {}
    for vs, gs, *_ in (p.read_text().split() for p in eleven):
        if f"own_{vs}.dxc" in names:
            together.setdefault(gs, []).append(vs)
    found += [((library / "geometry" / f"{gs}.dxc").read_bytes(), [(library / "geometry" / f"{vs}.dxc").read_bytes() for vs in some])
              for gs, some in together.items()]
    both = list(dict.fromkeys((vs, gs) for gs, some in found for vs in some))[:MOST]
    threes = [tuple((library / "geometry" / f"{h}.dxc").read_bytes() for h in p.stem.split("_")) for p in tiles if f"own_{p.stem[:16]}.dxc" in names][:MOST]
    both += threes
    old = [code for code in dict.fromkeys(c for pair in both for c in pair) if own.older(code) is not None]
    with ThreadPoolExecutor(max(1, min(6, (os.cpu_count() or 2) - 2))) as pool:
        new = dict(zip(old, pool.map(lambda code: own.modern(code, env), old)))
    pairs = {}
    for codes in both:
        ready = [new.get(c, c) for c in codes]
        if all(ready) and (made := root12(*ready)):
            pairs[codes] = made
    if pairs:
        out.mkdir(parents=True)
    for codes, (rts, where) in pairs.items():
        for code in codes:
            (out / f"{fnv(code):016x}.dxc").write_bytes(new.get(code, code))        # by the name of what the game gives
        vs, *rest = (f"{fnv(code):016x}" for code in codes)
        text = " ".join((vs, *(("-", *rest) if len(rest) == 2 else (*rest, "-", "-")), "0")) + "\n*\n"
        rs = f"{fnv(rts):016x}"
        (out / f"{rs}.rts").write_bytes(rts)
        (out / f"{rs}.own").write_text(json.dumps(where, separators=(",", ":")))
        (out / f"{fnv(text.encode()):016x}_{rs}.reqx").write_text(text)
    library.mkdir(parents=True, exist_ok=True)
    note.write_text(mark)
    if found:
        without = sum(not some for _, some in found)
        report(f"Direct3D 12 geometry shaders in the game's files: {len(found)}, with {sum(len(codes) == 2 for codes in pairs)} vertex shaders" + (f". {without} without one that is known" if without else ""))
    if threes:
        report(f"Tessellation in the game's files, for Direct3D 12: {len(threes)} sets of a vertex, a hull and a domain shader, {sum(len(codes) == 3 for codes in pairs)} of them usable")


def requests(folder):
    """{the request: (its files, the names of what it may become)}"""
    found = {}
    for req in sorted(folder.glob("*.req")):
        kind, code, rs = req.stem.split("_")
        found[req] = [folder / f"{code}.dxc", folder / f"{rs}.rts"], [req.stem]
    for req in sorted(folder.glob("*.reqx")):
        vs, gs, hs, ds, *_ = req.read_text().split()
        merged, rs = req.stem.split("_")
        if (folder / f"{rs}.own").is_file():        # Direct3D 12: any root signature, so its name has none
            found[req] = [*(folder / f"{f}.dxc" for f in (vs, gs, hs, ds) if f != "-"), folder / f"{rs}.rts"], ["own_" + merged]
            continue
        name = folded_name(vs, gs, rs)
        fold = folder / f"{name.split('_')[1]}_{vs}_{gs}_{rs}.reqm"
        found[req] = [folder / f"{vs}.dxc", folder / f"{gs}.dxc", folder / f"{rs}.rts", fold], ["vx_" + req.stem, name]
    return found


def make(source, out, env, conv):
    """tools/convert_learned_stages.py stops at the first pair that cannot be made. Here the others are kept."""
    (source / "out").mkdir()
    subprocess.run([sys.executable, "-I", "-B", Path(__file__).with_name("gsmerge.py"), source], env=env, check=True)
    if subprocess.run([env["DAISY_CONV12"], source, source / "out"], env=conv).returncode:
        # one that stops the converter is tried alone, so that it takes no other with it
        waiting = [r for r in sorted(source.glob("*.req")) if not (source / "out" / f"{r.stem}.metallib").exists()]
        for req in waiting:
            req.rename(req.with_suffix(".later"))
        for req in waiting:
            req.with_suffix(".later").rename(req)
            subprocess.run([env["DAISY_CONV12"], source, source / "out"], env=conv)
            req.unlink()
    out.mkdir()
    for lib in (source / "out").glob("*.metallib"):
        note, pull = lib.with_suffix(".json"), lib.with_suffix(".pull")
        said = json.loads(note.read_text()) if note.is_file() else {}
        if not lib.stat().st_size or not said.get("EntryPoint") or lib.name.startswith("vx_") and not pull.is_file():
            continue
        name, where = lib.stem, source / f"{lib.stem.split('_')[-1]}.own"
        if where.is_file():             # the app finds the program's arguments with this list (w64/d3d12_own.h)
            said["own"], name = json.loads(where.read_text()), "own_" + name.split("_")[1]
            note.write_text(json.dumps(said, separators=(",", ":")))
        for f in (lib, note, pull):
            if f.is_file():
                f.replace(out / (name + f.suffix))


def prepare(library, sdk, report=print):
    """Convert what write and find12 left beside a game's library, for the Mac and for iPhone and iPad alike. What is there already
    stays, and what these tools cannot do is not tried again until one of them changes."""
    folders, stages, note = [library / "geometry", library / "geometry12"], library / "sc", library / "geometry.json"
    every = {}
    for folder in folders:
        every.update(requests(folder))
    if not every:
        return
    drop_old(stages)
    tools = hashlib.sha256(b"".join(f.read_bytes() for f in TOOLS)).hexdigest()
    try:
        last = json.loads(note.read_text())
    except (OSError, ValueError):
        last = {}
    same = last.get("tools") == tools
    failed = set(last.get("failed", ())) if same else set()

    def ready(name):
        return all((stages / (name + end)).is_file() for end in (".metallib", ".json", *([".pull"] if name.startswith(("vx_", "own_")) else [])))
    todo = [r for r, (_, names) in every.items() if r.name not in failed and not (same and any(map(ready, names)))]
    if not todo:
        return
    kit, env = places.part("kit/sc"), os.environ.copy()
    there = all(Path(env.setdefault("DAISY_" + name, str(kit / path))).is_file() for name, path in
                (("DXC", "bin/dxc"), ("DXASM", "bin/dxasm"), ("DXBC2DXIL", "bin/dxbc2dxil"), ("DXLIB", "lib/libdxcompiler.dylib")))
    if not Path(env.setdefault("DAISY_CONV12", str(kit / "bin/conv12"))).is_file() or not there:
        report(NO_MERGER if not there else NO_CONVERTER)       # they may be there for the next build
        return
    report(f"Preparing {len(todo)} geometry and tessellation shaders and what they draw with")
    jobs = max(1, min(6, (os.cpu_count() or 2) - 2))
    batches = []                # one folder at a time: the same shader can be in both, in two forms
    for folder in folders:
        mine = [r for r in todo if r.parent == folder]
        parts = min(len(mine), max(jobs, len(mine) // 40))
        batches += [mine[i::parts] for i in range(parts)]
    with tempfile.TemporaryDirectory(dir=library.parent) as tmp:
        conv = converter(tmp, env, sdk)

        def some(i):
            source, out = Path(tmp) / f"in{i}", Path(tmp) / f"out{i}"
            source.mkdir()
            for req in batches[i]:
                for f in (req, *every[req][0]):
                    if not (source / f.name).exists():
                        shutil.copyfile(f, source / f.name)
                    if f.suffix == ".rts" and f.with_suffix(".own").is_file():
                        shutil.copyfile(f.with_suffix(".own"), source / (f.stem + ".own"))
            make(source, out, env, conv)
            return out
        with ThreadPoolExecutor(jobs) as pool:
            for work in [pool.submit(some, i) for i in range(len(batches))]:
                try:
                    keep_new(work.result(), stages)
                except (OSError, subprocess.CalledProcessError) as e:
                    report(f"Some geometry and tessellation shaders could not be prepared: {e}")
    if stages.is_dir():
        merged, now = mark(stages)
        merged.write_text(now)
    failed |= {r.name for r in todo if not any(map(ready, every[r][1]))}
    note.write_text(json.dumps({"tools": tools, "failed": sorted(failed)}))
    pairs = [r for r in every if r.suffix == ".reqx"]
    fast = [r for r in pairs if r.parent.name == "geometry12" and len(r.read_text().split()) > 3 and r.read_text().split()[2] != "-"]
    def quick(r):
        return all(ready(f"own_{int(r.stem[:16], 16) ^ x:016x}") for x in (0x6d65736873686472, 0x616d706c69667921))      # gsmerge.py MESH, AMPLIFY
    if slow := sum(not quick(r) for r in fast):
        report(f"Tessellation in Direct3D 12: {slow} of {len(fast)} sets have only the slower form")
    report(f"Geometry and tessellation shaders ready for any vertex layout: {sum(any(map(ready, every[r][1])) for r in pairs)} of {len(pairs)}")
