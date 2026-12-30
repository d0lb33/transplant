#!/usr/bin/env python3
"""Build an iOS project again from what tools/build_ios.py left in its output folder, without translating the game.

  rebuild_ios.py <outdir> build [--ipa NEW.ipa] [--build-number N]
        after a change in ios/, runtime/ or w64/: list new files, run Xcode, pack the IPA
  rebuild_ios.py <outdir> module <name.dll> <new file> <gamedir> [--ipa ...]
        after a change to one DLL: translate and compile that one, relink the guest archive with the other modules'
        objects, list the game's files again, then as build
  rebuild_ios.py <outdir> add <gamedir/path/name.dll> <gamedir> [--ipa ...]
        translate a DLL of the game that the build lacks, at a free address, and relink; the other modules stay as they are
  rebuild_ios.py <outdir> record
        note which CPU headers the build was made with. The other commands do it when it is missing

A build with --launcher has a second set of translated modules, in <outdir>/launcher. build links it again as well, module
changes a DLL there too when both programs use the same file, and add is for the game's own.

It works for 32-bit and 64-bit games. <outdir> is the folder with the .xcodeproj, so for a 32-bit build made with
--sdk both, the folder of one SDK inside it. Keep what is in it: a 64-bit build needs src64, obj64_<sdk> and w64_thk, a
32-bit one its m_* files, and both need the guest archive and Derived.
"""
import argparse
from concurrent.futures import ProcessPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import struct
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(HERE / "tools"), str(HERE)]
import build_ios  # noqa: E402
import dxil_kit  # noqa: E402
import build_jobs  # noqa: E402
import fault_rows  # noqa: E402

build_ios.ensure_capstone()
from pe2mac import pe64  # noqa: E402

daisy_build = build_ios.daisy_build

STATE = "guest64.json"
ABI = [HERE / "runtime/arm64" / h for h in ("x86cpu.h", "pinned.h")]   # the headers of the fork that translated code includes

STATE32 = "guest32.json"
ABI32 = ABI + [HERE / "runtime/pe2.h"]
TOP32 = 0x1e800000   # tools/build_ios.py puts 32-bit modules below this

FULL = "build again with tools/build_ios.py"


def digest(*paths):
    return hashlib.sha256(b"".join(Path(p).read_bytes() for p in paths)).hexdigest()


def modules(src, state=None):
    """(prefix, name, base, size) of each translated module, in load order."""
    out = []
    for pfx in state["modules"] if state else re.findall(r"&(m\d+)_mod\b", re.search(r"app_mods\[\] = \{([^}]*)\}", (src / "mods.c").read_text())[1]):
        t = (src / f"{pfx}.s").read_text()
        base, size = re.search(r"\.quad (0x[0-9a-f]+), (0x[0-9a-f]+), 0x", t).groups()
        name = bytes(int(x) for x in t.rsplit(".byte ", 1)[1].split(",")).rstrip(b"\0").decode("utf-8", "surrogateescape")
        out.append((pfx, name, int(base, 16), int(size, 16)))
    return out


def project(out):
    found = list(out.glob("*.xcodeproj"))
    if len(found) != 1:
        raise SystemExit(f"{out} has no finished Xcode project; let tools/build_ios.py finish first")
    return found[0]


def record(out):
    objs = [d for d in out.glob("obj64_*") if d.is_dir()]
    if len(objs) != 1:
        raise SystemExit("Expected the objects of one SDK")
    src, obj = out / "src64", objs[0]
    order = ["mark_a.c"] + [f"{m[0]}_a64/{c.name}" for m in modules(src) for c in sorted((src / f"{m[0]}_a64").glob("*.c"))] + ["mark_z.c"]
    # tools/build_ios.py numbers the objects in this order
    rows = [[c, f"lift_{i:05d}.o"] for i, c in enumerate(order)]
    have = sorted(p.name for p in obj.glob("lift_[0-9]*.o"))
    if have != [o for _, o in rows]:
        raise SystemExit(f"{len(have)} objects for {len(rows)} sources: this build did not finish")
    late = [c for c, o in rows if (obj / o).stat().st_mtime < (src / c).stat().st_mtime]
    if late:
        raise SystemExit(f"Objects older than their source: {late[:3]}")
    built = min((obj / o).stat().st_mtime for _, o in rows)
    for h in ABI:
        if h.stat().st_mtime > built:
            raise SystemExit(f"{h.name} changed after the objects were compiled")
    archive = list(out.glob("lib*Guest64.a"))
    if len(archive) != 1:
        raise SystemExit("Expected one guest archive")
    info = plistlib.loads((out / "Info.plist").read_bytes())
    state = {"sdk": obj.name[6:], "min_ios": info["MinimumOSVersion"] if "$" not in info.get("MinimumOSVersion", "$") else None,
             "abi": digest(*ABI), "archive": archive[0].name, "modules": [m[0] for m in modules(src)], "objects": rows}
    if not state["min_ios"]:
        text = (project(out) / "project.pbxproj").read_text()
        state["min_ios"] = re.search(r'IPHONEOS_DEPLOYMENT_TARGET = "?([0-9.]+)', text)[1]
    (out / STATE).write_text(json.dumps(state, indent=1))
    print(f"Recorded {len(rows)} objects of {len(modules(src))} modules for {state['sdk']}")


def load(out, wide):
    name, headers = (STATE, ABI) if wide else (STATE32, ABI32)
    if not (out / name).exists():
        (record if wide else record32)(out)
    state = json.loads((out / name).read_text())
    if state["abi"] != digest(*headers):
        raise SystemExit("a header of translated code changed since the game was compiled, so its objects do not fit the runtime any more. "
                         "Restore the header, or build again with tools/build_ios.py")
    return state


def runtime64():
    """The w64/ files that get a thunk file, by name."""
    return [f for f in sorted(os.listdir(HERE / "w64")) if f.endswith((".c", ".m")) and f not in build_ios.W64_SKIP and f != "a64glue.c"]


def unity_references(text, out, libraries):
    """Retarget only an identical set of embedded Mono images, leaving other helpers alone."""
    paths = {p.name: build_ios._pbx_str(os.path.relpath(p, out)) for p in map(Path, libraries)}
    matched = set()

    def replace(match):
        raw = match[2]
        path = Path(json.loads(raw) if raw.startswith('"') else raw)
        if path.parent.name not in ("managed", "runtime"):
            return match[0]
        name = path.name
        if name not in paths or name in matched:
            raise SystemExit(f"Unity AOT libraries changed ({name}). Build the project again with tools/build_ios.py")
        matched.add(name)
        return match[1] + paths[name]

    text = re.sub(r'(isa = PBXFileReference; lastKnownFileType = compiled\.mach-o\.dylib; name = [^\n]+?; path = )'
                  r'("(?:\\.|[^"\\])*"|[^;\n]+)', replace, text)
    if matched != set(paths):
        raise SystemExit("Unity AOT library list changed. Build the project again with tools/build_ios.py")
    return text


def unity_thunks(out, state, sdk, dev):
    bridge = out / "unity64"
    if not (bridge / "unity_gen.json").is_file():
        return
    aot = os.environ.get("DAISY_UNITY_AOT")
    pbx = project(out) / "project.pbxproj"
    old = pbx.read_text()
    # An explicit build may still have an earlier automatic cache on disk.
    # Refresh only images that this project actually embeds.
    if not aot and "unity64/images/runtime/" not in old:
        print("Keeping the existing Unity bridge and images. Set DAISY_UNITY_AOT to refresh them.")
        return
    import unity_gen
    detection_file = (Path(aot) if aot else bridge / "images") / "detect.json"
    if aot or detection_file.is_file():
        detection = json.loads(detection_file.read_text())
        exe = (Path(detection["folder"]) / detection["exe"]).resolve()
    else:
        exe = Path(build_ios.find_exe(str(out / "data"), program(out))).resolve()
    if exe.name.lower() != program(out).lower() or not exe.is_relative_to((out / "data").resolve()):
        raise SystemExit("The requested Unity AOT images belong to a different game")
    manifest = out / build_ios.variants64.MANIFEST
    libraries = build_ios.unity_for_mac(str(exe), out, "maccatalyst", manifest if manifest.exists() else None, os.environ)
    if not libraries:
        raise SystemExit("Unity player changed. Use Build Again to regenerate the project.")
    updated = unity_references(old, out, libraries)
    with tempfile.TemporaryDirectory(dir=out) as tmp:
        unity_gen.gen_all(str(exe), tmp)
        for stem in ("mono_bridge", "mono_thunks"):
            job = (str(Path(tmp) / f"{stem}.c"), str(Path(tmp) / f"{stem}.a64.c"), sdk, state["min_ios"], dev)
            src, _, rc, so, se = build_ios._gen_thunk64(job)
            if rc:
                raise SystemExit(f"a64thunks failed on {src}:\n{so}\n{se}")
        for path in Path(tmp).iterdir():
            dest = bridge / path.name
            if not dest.exists() or path.read_bytes() != dest.read_bytes():
                path.replace(dest)
    if old != updated:
        pbx.write_text(updated)
    print(f"Unity AOT: refreshed the bridge and verified {len(libraries)} libraries", flush=True)


def thunks(out, state):
    """Regenerate every thunk file, and touch only those that differ so Xcode compiles only those."""
    env, sdk = build_ios.xcode_env("iphoneos")
    unity_thunks(out, state, sdk, env.get("DEVELOPER_DIR"))
    thk, new = out / "w64_thk", out / "w64_thk.new"
    shutil.rmtree(new, ignore_errors=True)
    new.mkdir()
    names = runtime64()
    jobs = [(str(HERE / "w64" / f), str(new / f"{Path(f).stem}.a64{Path(f).suffix}"), sdk, state["min_ios"], env.get("DEVELOPER_DIR")) for f in names]
    with ProcessPoolExecutor(max_workers=min(len(jobs), 8)) as ex:
        for src, _, rc, so, se in ex.map(build_ios._gen_thunk64, jobs):
            if rc:
                raise SystemExit(f"a64thunks failed on {src}:\n{so}\n{se}")
    made = {p.name for p in new.iterdir()}
    for p in thk.iterdir():      # of a file that w64 no longer has: refresh took it off the project
        if p.name not in made:
            p.unlink()
    changed = [n for n in sorted(made) if not (thk / n).exists() or (new / n).read_bytes() != (thk / n).read_bytes()]
    for n in changed:
        shutil.copyfile(new / n, thk / n)
    shutil.rmtree(new)
    print(f"Thunks: {len(changed)} of {len(names)} differ{': ' + ', '.join(sorted(changed)) if changed else ''}", flush=True)


def archive(out, state):
    env, sdk = build_ios.xcode_env(state["sdk"])
    obj = out / f"obj64_{state['sdk']}"
    combined, lib = obj / "lifted_all.o", out / state["archive"]
    run = ["xcrun", "--sdk", build_ios.xcrun_sdk(state["sdk"])]
    inputs = fault_rows.link_inputs(obj, ((c, obj / o) for c, o in state["objects"]), partial=True)
    subprocess.run(run + ["clang", "-target", triple(state), "-isysroot", sdk, "-r", "-nostdlib", "-o", combined]
                   + inputs, check=True, env=env)
    fresh = lib.with_suffix(".new.a")
    subprocess.run(run + ["libtool", "-static", "-o", fresh, combined] + [obj / f"{m}.s.o" for m in state["modules"]] + [obj / "mods.o"],
                   check=True, env=env)
    os.replace(fresh, lib)
    print(f"Archived the guest code: {lib}", flush=True)


def triple(state):
    return build_ios.triple(state["sdk"], state["min_ios"])


def translate(out, state, pfx, base, path):
    """Translate and compile one module in a folder of its own: the finished build is untouched until this has worked."""
    env, sdk = build_ios.xcode_env(state["sdk"])
    tmp = out / "module.new"
    shutil.rmtree(tmp, ignore_errors=True)
    tmp.mkdir()
    _, msg, cs, asm = build_ios._lift64((str(path), pfx, base, str(tmp)))
    print(msg, flush=True)
    dev, t = env.get("DEVELOPER_DIR"), triple(state)
    flags = ["-O2", "-fno-strict-aliasing", "-I", str(HERE), "-I", str(HERE / "w64"), "-I", str(HERE / "runtime/arm64")]
    jobs = [(c, str(tmp / f"{pfx}_{n:05d}.o"), state["sdk"], sdk, t, dev, flags) for n, c in enumerate(cs)]
    jobs.append((asm, str(tmp / f"{pfx}.s.o"), state["sdk"], sdk, t, dev, ["-I", str(tmp)]))
    with ProcessPoolExecutor(max_workers=build_jobs.start("compile", len(jobs), state["sdk"])) as ex:
        for c, rc, se in ex.map(build_ios._compile_obj64, jobs):
            if rc:
                raise SystemExit(f"Compile failed for {c}:\n{se[:3000]}")
    return tmp, [[f"{pfx}_a64/{Path(c).name}", f"{pfx}_{n:05d}.o"] for n, c in enumerate(cs)]


def install(out, state, pfx, tmp, rows):
    """Put a translated module in the build, in place of the one with its prefix if there is one."""
    src, obj = out / "src64", out / f"obj64_{state['sdk']}"
    for c, o in state["objects"]:
        if c.startswith(f"{pfx}_a64/"):
            (obj / o).unlink()
    kept = [r for r in state["objects"] if not r[0].startswith(f"{pfx}_a64/")]
    state["objects"] = kept[:-1] + rows + kept[-1:]   # mark_z stays last; between the marks the order is free
    for o in [o for _, o in rows] + [f"{pfx}.s.o"]:
        os.replace(tmp / o, obj / o)
    shutil.rmtree(src / f"{pfx}_a64", ignore_errors=True)
    for n in (f"{pfx}_a64", f"{pfx}.img", f"{pfx}.s"):
        os.replace(tmp / n, src / n)
    shutil.rmtree(tmp)
    (out / STATE).write_text(json.dumps(state, indent=1))


def list_files(out, gamedir, added=None):
    listed = out / build_ios.game_data.MANIFEST
    if listed.exists():
        old = plistlib.loads(listed.read_bytes())
        build_ios.game_data.write_manifest(gamedir, listed, old["name"], [f["path"] for f in old["files"] if f["code"]] + ([added] if added else []))
        print("Listed the game's files again: the app will ask for files it does not have yet", flush=True)


def module(out, state, name, path, gamedir):
    mods = modules(out / "src64", state)
    m = next((m for m in mods if m[1] == name.lower()), None)
    if m is None:
        raise SystemExit(f"{name} is not in this build ({', '.join(m[1] for m in mods)}). To add it, use: add")
    if path.name.lower() != name.lower():
        raise SystemExit(f"{path} must be called {name}")
    pfx, _, base, _ = m
    above = min((m[2] for m in mods if m[2] > base), default=base + (1 << 32))
    if base + pe64.PE64(str(path)).size > above:
        raise SystemExit(f"{name} grew past the next module: {FULL}")
    install(out, state, pfx, *translate(out, state, pfx, base, path))
    archive(out, state)
    list_files(out, gamedir)


def imported(img):
    """The DLLs a translated module's image imports."""
    pe = pe64.PE64.__new__(pe64.PE64)
    pe.img, pe.is64 = bytearray(img), True
    d = struct.unpack_from("<I", pe.img, 0x3c)[0] + 24 + 112
    pe.dirs = [struct.unpack_from("<II", pe.img, d + 8 * i) for i in range(16)]
    return {dll for dll, _ in pe.imports()}


def load_position(name, needs, order):
    """Where name goes among order, [(module, what it imports)] with the program last: after what it needs, before what needs it."""
    after = max((i + 1 for i, (n, _) in enumerate(order) if n in needs), default=0)
    before = min((i for i, (_, imports) in enumerate(order) if name in imports), default=len(order) - 1)
    if after > before:
        raise SystemExit(f"{name} and a module of this build need each other: {FULL}")
    return before


def free_base(size, mods, sdk):
    """An address for one more module that moves none of the others."""
    room = (size + 0x2ffffff) & ~0xffffff
    # a Mac app is where layout64 put it: beside its own modules, wherever those are
    if sdk != "iphoneos" and not any(build_ios.DEVICE_FLOOR64 <= b < build_ios.DEVICE_TOP64 for b, _ in mods):
        return max([build_ios.MAC_BASE64] + [(b + n + 0x2ffffff) & ~0xffffff for b, n in mods])
    floor = build_ios.DEVICE_FLOOR64
    base = (min([build_ios.DEVICE_TOP64] + [b for b, _ in mods if b >= floor]) - room) & ~0xffffff
    if base < floor:
        raise SystemExit(f"No room for {size:#x} bytes below the other modules: {FULL}")
    return base


def add(out, state, path, gamedir):
    name, mods = path.name.lower(), modules(out / "src64", state)
    if gamedir not in path.parents:
        raise SystemExit(f"Put {path.name} in the game folder first: the app loads it by its place there")
    if not name.endswith(".dll") or not build_ios.is_pe64(str(path)):
        raise SystemExit(f"{path.name} is not a 64-bit DLL")
    if name in build_ios.STEAM64:
        raise SystemExit(f"{path.name} is not translated: w64/steam_none.c answers for Steam on iOS")
    if name in [m[1] for m in mods]:
        raise SystemExit(f"{path.name} is already in this build. To replace it, use: module")
    pe = pe64.PE64(str(path))
    needs = {d for d, _ in pe.imports() if d not in build_ios.STEAM64 and not d.startswith(build_ios.NATIVE64)}
    absent = needs & {os.path.basename(f).lower() for f in build_ios.unbuilt64(gamedir, {m[1] for m in mods} | {name})}
    if absent:   # as for the first build, a DLL is loaded after the ones it needs
        raise SystemExit(f"{path.name} needs {', '.join(sorted(absent))}, which this build does not have either. Add that first")
    at = load_position(name, needs, [(m[1], imported((out / "src64" / f"{m[0]}.img").read_bytes())) for m in mods])
    base = free_base(pe.size, [m[2:] for m in mods], state["sdk"])
    pfx = f"m{max(int(m[0][1:]) for m in mods) + 1}"
    tmp, rows = translate(out, state, pfx, base, path)
    regs = [m[0] for m in mods]
    regs.insert(at, pfx)
    env, sdk = build_ios.xcode_env(state["sdk"])
    mods_c = out / "src64/mods.c"
    lines, old = build_ios.mods_source(regs).splitlines(True), mods_c.read_text().splitlines(True)
    lines[1] = old[1]   # app_standins
    (tmp / "mods.c").write_text("".join(lines))
    _, rc, se = build_ios._compile_obj64((str(tmp / "mods.c"), str(tmp / "mods.o"), state["sdk"], sdk, triple(state), env.get("DEVELOPER_DIR"),
                                         ["-O1", "-I", str(HERE), "-I", str(HERE / "w64"), "-I", str(HERE / "runtime/arm64")]))
    if rc:
        raise SystemExit(f"Compile failed for mods.c:\n{se[:3000]}")
    os.replace(tmp / "mods.c", mods_c)
    os.replace(tmp / "mods.o", out / f"obj64_{state['sdk']}" / "mods.o")
    state["modules"] = regs
    install(out, state, pfx, tmp, rows)
    archive(out, state)
    list_files(out, gamedir, path.relative_to(gamedir).as_posix())


class Guest32:
    """The translated modules of a 32-bit build: ios_manifest.c lists them, and beside it are m_<name>.a64 (C files and
    their objects), m_<name>.ios.o (those joined) and m_<name>.a64.ios.base (address, iOS version and SDK)."""

    def __init__(self, out):
        self.out, text = out, (out / "ios_manifest.c").read_text()
        self.data = (out.parent if out.name == "launcher" else out) / "data"
        # (name, prefix, size, path in the game folder), the program first
        self.regs = [(self.text(n), p, int(size, 16), self.text(rel)) for n, p, size, rel in
                     re.findall(r'^    \{("(?:[^"\\]|\\.)*"), &(\w+)_mod, (0x[0-9a-f]+), ("(?:[^"\\]|\\.)*")\},$', text, re.M)]
        stamps = [(out / f"{p}.a64.ios.base").read_text().split(":", 2) for _, p, _, _ in self.regs]
        self.base = {r[1]: int(s[0], 16) for r, s in zip(self.regs, stamps)}
        self.min_ios, self.sdk = stamps[0][1], re.match(r"\('(\w+)'", stamps[0][2])[1]
        value = lambda name: re.search(rf'{name} = (.*);$', text, re.M)[1]
        self.exe, self.app, self.movies, self.bundle_id = (
            self.text(value(n)) for n in ("pe2_program_exe", "pe2_ios_app_name", "pe2_ios_movies_dir", "pe2_ios_bundle_id"))
        self.steam = int(value("pe2_ios_steam_appid").rstrip("u"))

    @staticmethod
    def text(quoted):
        """What build_ios.c_str made of a string, back again."""
        return re.sub(rb"\\(?:([0-7]{3})|(.))", lambda m: bytes([int(m[1], 8)]) if m[1] else m[2],
                      quoted[1:-1].encode()).decode("utf-8", "surrogateescape")

    def end(self, skip=None):
        """The end of the highest module."""
        return max(self.base[p] + size for _, p, size, _ in self.regs if p != skip)

    def install(self, reg, base, path):
        """Translate path as the module reg, in place of the one with its prefix if there is one, and relink. The finished
        build is untouched until the translation has worked."""
        env, sdk = build_ios.xcode_env(self.sdk)
        pfx, tmp = reg[1], self.out / "module.new"
        shutil.rmtree(tmp, ignore_errors=True)
        tmp.mkdir()
        build_ios.lift_and_compile_all_32([(str(path), pfx, base, str(tmp / pfx), (self.sdk, sdk), self.min_ios, env.get("DEVELOPER_DIR", ""))])
        if not (tmp / f"{pfx}.ios.o").exists():
            raise SystemExit(f"{path.name} was not translated; the build is as it was")
        shutil.rmtree(self.out / f"{pfx}.a64", ignore_errors=True)
        for n in (f"{pfx}.a64", f"{pfx}.a64.ios.base", f"{pfx}.ios.o"):
            os.replace(tmp / n, self.out / n)
        shutil.rmtree(tmp)
        self.base[pfx] = base
        self.regs = [reg if r[1] == pfx else r for r in self.regs] + ([] if any(r[1] == pfx for r in self.regs) else [reg])
        files = [(str(path) if r[1] == pfx else self.data.parent / build_ios.RUNTIME / r[0] if r[3].startswith("/") else self.data / r[3],) for r in self.regs]
        build_ios.write_manifest(str(self.out), self.app, self.bundle_id, self.exe, self.regs, files, self.steam, self.movies)
        lib = self.out / f"lib{build_ios.file_stem(self.app)}Guest.a"
        fresh = lib.with_suffix(".new.a")
        subprocess.run(["xcrun", "--sdk", build_ios.xcrun_sdk(self.sdk), "libtool", "-static", "-o", fresh]
                       + [self.out / f"{r[1]}.ios.o" for r in self.regs], check=True, env=env)
        os.replace(fresh, lib)
        print(f"Archived the guest code: {lib}", flush=True)


def programs32(out):
    """The program of a 32-bit build, and the launcher that comes before it if the build has one."""
    return [Guest32(d) for d in (out, out / "launcher") if (d / "ios_manifest.c").exists()]


def program(out):
    """The name of the game's EXE."""
    if (out / "ios_manifest.c").exists():
        return os.path.basename(Guest32(out).exe)
    names = json.loads((out / STATE).read_text())["modules"] if (out / STATE).exists() else [m[0] for m in modules(out / "src64")]
    return modules(out / "src64", {"modules": names[-1:]})[0][1]       # it is loaded last


def record32(out):
    project(out)
    g = Guest32(out)
    objs = [p.out / f"{r[1]}.ios.o" for p in programs32(out) for r in p.regs]
    late = [o.name for o in objs if not o.exists()]
    if late:
        raise SystemExit(f"This build did not finish: {', '.join(late)} missing")
    for h in ABI32:
        if h.stat().st_mtime > min(o.stat().st_mtime for o in objs):
            raise SystemExit(f"{h.name} changed after the objects were compiled")
    (out / STATE32).write_text(json.dumps({"abi": digest(*ABI32)}))
    print(f"Recorded {len(objs)} modules for {g.sdk}")


def size32(path):
    """The size in memory of a 32-bit DLL or program."""
    b = path.read_bytes()[:4096]
    pe = struct.unpack_from("<I", b, 0x3c)[0] if b[:2] == b"MZ" else len(b)
    if b[pe:pe + 6] != b"PE\0\0\x4c\x01":
        raise SystemExit(f"{path.name} is not a 32-bit x86 program or DLL")
    return struct.unpack_from("<I", b, pe + 24 + 56)[0]


def module32(out, name, path, gamedir):
    programs = programs32(out)
    found = [(g, r) for g in programs for r in g.regs if r[0].lower() == name.lower()]
    if not found:
        raise SystemExit(f"{name} is not in this build ({', '.join(r[0] for g in programs for r in g.regs)}). To add it, use: add")
    if path.name.lower() != name.lower():
        raise SystemExit(f"{path} must be called {name}")
    if len({r[3] for _, r in found}) > 1:       # the launcher and the game each have a copy
        found = [(g, r) for g, r in found if gamedir / r[3] == path]
        if not found:
            raise SystemExit(f"The launcher and the game have a {name} each. Put the new one in the game folder, in place of the one it replaces")
    if found[0][1][3].startswith("/"):
        raise SystemExit(f"{name} is not one of the game's files. The app has its own copy: {FULL}")
    size = size32(path)
    for g, reg in found:
        base = g.base[reg[1]]
        if base + size > min([b for b in g.base.values() if b > base], default=TOP32):
            raise SystemExit(f"{name} grew past the next module: {FULL}")
    for g, reg in found:
        g.install((reg[0], reg[1], size, reg[3]), g.base[reg[1]], path)
    list_files(out, gamedir)


def add32(out, path, gamedir):
    g, name = Guest32(out), path.name.lower()
    if gamedir not in path.parents:
        raise SystemExit(f"Put {path.name} in the game folder first: the app loads it by its place there")
    size, pfx = size32(path), daisy_build.prefix(name)
    if pfx in g.base:
        raise SystemExit(f"{path.name} is already in this build. To replace it, use: module")
    if name == "steam_api.dll":
        raise SystemExit(f"{path.name} changes how the app answers for Steam: {FULL}")
    base = (max(g.end(), 0x01000000) + 0xffff) & ~0xffff
    if base + size > TOP32:
        raise SystemExit(f"No room for {size:#x} bytes above the other modules: {FULL}")
    rel = path.relative_to(gamedir).as_posix()
    g.install((path.name, pfx, size, rel), base, path)   # the loader finds modules by name, so the order does not matter
    list_files(out, gamedir, rel)


def refresh(out, art=None, host=None):
    """Give the project the runtime files and defines a new one has: a build made by an older checkout lists others.

    host: (path, flags) of the files it should list, by default the ios/ files of a 64-bit app."""
    pbx = project(out) / "project.pbxproj"
    text = old = pbx.read_text()
    host = [(str(HERE / "ios" / n), flags) for n, flags in build_ios.HOST64] if host is None else host
    # per folder: a file that every project lists, whose entries a new one copies
    like = {"ios": "game_import.m", "runtime": "loader.c"}
    folders, listed = {}, {}
    for folder in {Path(p).parent.name for p, _ in host} & set(like):
        path = re.search(r'isa = PBXFileReference;[^\n]* path = "?([^";\n]*/' + folder + '/)' + re.escape(like[folder]) + '"?;', text)
        if not path:
            raise SystemExit("This project is too old for a rebuild; " + FULL)
        folders[folder] = path[1]
        listed |= {(folder, n): i for i, n in re.findall(
            r'\t([0-9A-F]{24}) /\* [^*]* \*/ = \{isa = PBXFileReference;[^\n]* path = "?' + re.escape(path[1]) + r'(\w+\.[mc])"?;', text)}
    wanted = {(Path(p).parent.name, Path(p).name): flags for p, flags in host if Path(p).parent.name in like}
    # a 64-bit app: the thunk files that thunks() makes of w64/
    thunk = {n: i for i, n in re.findall(r'\t([0-9A-F]{24}) /\* [^*]* \*/ = \{isa = PBXFileReference;[^\n]* path = "?w64_thk/(\w+\.a64\.[mc])"?;', text)}
    if thunk:
        like["w64_thk"] = "natives.a64.c"
        listed |= {("w64_thk", n): i for n, i in thunk.items()}
        wanted |= {("w64_thk", f"{Path(f).stem}.a64{Path(f).suffix}"): "-fno-objc-arc -w" if f.endswith(".m") else "-w" for f in runtime64()}

    def drop(ref):
        nonlocal text
        ids = [ref] + re.findall(r'\t([0-9A-F]{24}) /\* [^*]* \*/ = \{isa = PBXBuildFile; fileRef = ' + ref, text)
        text = "".join(line for line in text.splitlines(True) if not any(i in line for i in ids))

    def add(name, like, flags="", kind=None):
        """name, everywhere the file `like` is listed."""
        nonlocal text
        ids = {}
        for i in re.findall(r'\t([0-9A-F]{24}) /\* ' + re.escape(like) + r' \*/ = ', text):
            ids[i] = build_ios._uid(f"{i}:{name}")
        lines = []
        for line in text.splitlines(True):
            lines.append(line)
            if any(i in line for i in ids):
                for i, new in ids.items():
                    line = line.replace(i, new)
                line = re.sub(r" settings = \{.*?\}; ?\};", " };", line.replace(like, name))
                if flags and "PBXBuildFile" in line:
                    line = line.replace(" };", f" settings = {{COMPILER_FLAGS = {build_ios._pbx_str(flags)}; }}; }};")
                lines.append(re.sub("lastKnownFileType = [^;]+", f"lastKnownFileType = {kind}", line) if kind else line)
        text = "".join(lines)

    added, gone = [n for n in wanted if n not in listed], [n for n in listed if n not in wanted]
    for folder, n in added:
        add(n, like[folder], wanted[folder, n], "sourcecode.c.c" if n.endswith(".c") else "sourcecode.c.objc")
    for n in gone:
        drop(listed[n])
    for d in build_ios.HOST_DEFINES:
        text = re.sub(r'(GCC_PREPROCESSOR_DEFINITIONS = \("\$\(inherited\)")(?![^\n]*"' + re.escape(d) + '")', rf'\1, "{d}"', text)
    if art:
        (image, _), = build_ios.launcher_art(art, out)
        image = Path(image).name
        for ref in re.findall(r'\t([0-9A-F]{24}) /\* LauncherArt\.\w+ \*/ = \{isa = PBXFileReference', text):
            drop(ref)
        add(image, "GameFiles.plist", kind="file")
    if text != old:
        pbx.write_text(text)
        names = [", ".join(n for _, n in some) for some in (added, gone)]
        print(f"Project: added {names[0] or 'no files'}{'; removed ' + names[1] if gone else ''}", flush=True)


def build(out, state, ipa, number, art=None):
    """state: of a 64-bit build, or None."""
    proj = project(out)
    if (out / "helper/SteamProfile.plist").is_file():       # the Cache folder can have been emptied since
        build_ios.steam_tables()
    if state:
        sdk = state["sdk"]
        refresh(out, art)
        thunks(out, state)
        for lib in out.glob("libdxilmetal-*.a"):        # an app that makes Direct3D 12 shaders (--device-shaders)
            dxil_kit.put(lib.stem.split("-", 1)[1], out)
    else:
        g = Guest32(out)
        sdk = g.sdk
        refresh(out, art, build_ios.host32(build_ios.uses_guest_api(g.steam, g.regs)))
        for launcher in programs32(out)[1:]:
            env, path = build_ios.xcode_env(sdk)
            build_ios.launcher_library(str(launcher.out), str(launcher.out / f"lib{build_ios.file_stem(launcher.app)}Guest.a"),
                                       (sdk, path), launcher.min_ios, env.get("DEVELOPER_DIR", ""))
    if ipa and sdk != "iphoneos":
        raise SystemExit(f"--ipa needs a build for iphoneos, and this one is for {sdk}")
    if number:
        info = plistlib.loads((out / "Info.plist").read_bytes())
        info["CFBundleVersion"] = str(number)
        (out / "Info.plist").write_bytes(plistlib.dumps(info))
        pbx = proj / "project.pbxproj"
        pbx.write_text(re.sub(r"(CURRENT_PROJECT_VERSION = )[^;]+;", rf"\g<1>{number};", pbx.read_text()))
    env, _ = build_ios.xcode_env(sdk)
    build_ios.run_xcode(out, proj.stem, (out / "data").resolve(), sdk, env, (out / build_ios.game_data.MANIFEST).exists(), ipa, quiet=True)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("outdir", type=Path)
    sub = p.add_subparsers(dest="what", required=True)
    sub.add_parser("record")
    for what in ("build", "module", "add"):
        s = sub.add_parser(what)
        if what == "module":
            s.add_argument("name")
        if what != "build":
            s.add_argument("file", type=Path)
            s.add_argument("gamedir", type=Path)
        s.add_argument("--ipa", type=Path)
        s.add_argument("--build-number", type=int)
        s.add_argument("--launcher-art", metavar="IMAGE", help="as in tools/build_ios.py")
    a = p.parse_args()
    out = a.outdir.resolve()
    wide = (out / "src64").is_dir()
    if not wide and not (out / "ios_manifest.c").exists():
        built = [d.name for d in out.glob("*") if (d / "ios_manifest.c").exists()]
        raise SystemExit(f"{out} is not a build of tools/build_ios.py" + (f"; there is one in: {', '.join(built)}" if built else ""))
    if a.what == "record":
        return (record if wide else record32)(out)
    if (out / "prepared-build.json").is_file():
        # A prepared folder exists only for the duration of the build.
        import port_setup
        note = json.loads((out / "prepared-build.json").read_text())
        target, sdk = note["target"], note["sdk"]
        home = out.parents[2]
        dest = home / build_ios.places.SETTINGS
        if not (dest / "port.json").is_file():
            dest = home
        if (a.what != "build" or a.ipa or a.build_number or a.launcher_art or target not in ("mac", "iphone", "library")
                or out != port_setup.app_folder(dest, target, sdk) or not (dest / "port.json").is_file()
                or build_ios.variants64.active(dest)[0]):
            raise SystemExit("Build the original file set in Transplant to prepare its current modules")
        if target == "library" and sdk:
            os.environ["TRANSPLANT_LIBRARY_SDK"] = sdk
        return port_setup.build(dest, target, no_zip=note["no_zip"])
    if (out / "variant-build.json").exists() or wide and (out / build_ios.variants64.MANIFEST).exists():
        if a.what != "build":
            raise SystemExit("Change the file set in Transplant first. Replacing just one object would leave its provider plan stale")
        if (out / "variant-build.json").exists():
            import port_setup
            # The derived view was removed after packaging. Resolve the current selection and use
            # the shared lift and compilation caches, including for a moved or zip-only game.
            note = json.loads((out / "variant-build.json").read_text())
            places = build_ios.places
            platform = places.MAC if note["target"] == "mac" else places.IOS
            dest = places.settings_for_set(out, platform, build_ios.variants64.variant_id(note["name"]))
            if (a.ipa or a.build_number or a.launcher_art or not dest or out.parents[1].name != note["target"]
                    or note["target"] not in ("mac", "iphone", "library")
                    or out.name != port_setup.app_folder(dest, note["target"], note["sdk"]).name
                    or note["name"] != build_ios.variants64.active(dest)[0]):
                raise SystemExit("Select this file set and build it from its port in Transplant")
            if note["target"] == "library" and note["sdk"]:
                os.environ["TRANSPLANT_LIBRARY_SDK"] = note["sdk"]
            # A project that was built without a zip (--no-zip) lies in "none" and stays one
            return port_setup.build(dest, note["target"], no_zip=out.parent.name == "none")
        raise SystemExit("Regenerate the file set with tools/build_ios.py --providers64 and its current input folder")
    if a.ipa and any(os.path.lexists(str(a.ipa) + e) for e in ("", ".sha256", ".symbols")):
        raise SystemExit("Archive or sidecar already exists. Choose a new --ipa name")
    state = load(out, wide)
    if wide and a.what == "build" and len(state["modules"]) > 1:
        # A project that failed at the final link still has all its objects.
        # The first member is lifted_all.o. Older archives either had one
        # section per module or combined them but lost the subsection flag.
        sections = subprocess.check_output(["xcrun", "otool", "-hv", "-l", out / state["archive"]], text=True)
        header = sections.partition("Load command 0")[0]
        if "sectname __a64rows" not in sections or "SUBSECTIONS_VIA_SYMBOLS" not in header:
            archive(out, state)
    if a.what == "module":
        where = (a.name, a.file.resolve(), a.gamedir.resolve())
        module(out, state, *where) if wide else module32(out, *where)
    elif a.what == "add":
        where = (a.file.resolve(), a.gamedir.resolve())
        add(out, state, *where) if wide else add32(out, *where)
    build(out, state if wide else None, a.ipa, a.build_number, a.launcher_art)


if __name__ == "__main__":
    main()
