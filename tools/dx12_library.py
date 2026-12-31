#!/usr/bin/env python3
"""Every Direct3D 12 shader in a game's files, converted before anyone has played, in one file for the app.

  dx12_library.py <game folder> <library> --sdk iphoneos|iphonesimulator|maccatalyst [--loose <folder of .dxc>]

Reads the shader libraries in Unreal Engine's archives (tools/unreal_archives.py) and the shaders that
tools/find_d3d11_shaders.py found in other files. Each gets a root signature of its own (tools/dx12_own.py), and Apple's
converter makes a Metal library from it. w64/d3d12_own.h reads the result: an index sorted by the shader's hash, and
Metal libraries packed together in blocks. Reads the game only."""
import argparse
from concurrent.futures import ProcessPoolExecutor
import ctypes
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import dx12_own as own  # noqa: E402
import unreal_archives as unreal  # noqa: E402
from convert_learned_stages import NO_CONVERTER, OS, converter, fnv  # noqa: E402
import places  # noqa: E402

MAGIC, VERSION, BLOCK, LZFSE = b"D12OWN1\0", 1, 256 << 10, 0x801
HEAD, ENTRY, PLACE = struct.Struct("<8s6I"), struct.Struct("<Q4sIIIII"), struct.Struct("<QII")
GROUPS = 48                     # groups of an archive that a worker takes at once


def containers(data):
    """every shader container in data, one after the other"""
    at = -1
    while (at := data.find(b"DXBC", at + 1)) >= 0:
        if at + 36 > len(data):
            return
        size, count = struct.unpack_from("<II", data, at + 24)
        if 1 <= count <= 64 and 32 + 4*count <= size <= len(data) - at:
            yield data[at:at + size]
            at += size - 1


def two_targets(code):
    """A pixel shader that writes SV_Target0 and 1 and no other may blend with both. That needs another conversion."""
    p = own.parts(code) or {}
    sig, size, skip = (p[b"OSG1"], 32, 4) if b"OSG1" in p else (p.get(b"OSGN", b""), 24, 0)      # the second one in DXIL made of DXBC
    if len(sig) < 8:
        return False
    count, at = struct.unpack_from("<II", sig)
    found = set()
    for i in range(count):
        e = at + size*i
        if e + size > len(sig):
            return False
        name, index, system = struct.unpack_from("<III", sig, e + skip)
        if system == 64 or sig[name:name + 10].lower() == b"sv_target\0":
            found.add(index)
    return found == {0, 1}


def groups(archive, wanted):
    """The unpacked groups of shaders of an archive. wanted: [(id, size, packed size)]"""
    box = unreal.Container(archive)
    program = unreal.unpacker()
    oodle = unreal.Oodle(program) if program else None
    try:
        packed = list(box.read([bytes.fromhex(g) for g, _, _ in wanted], oodle))
        yield from unreal.unpack([("oodle" if small != size else "", data, size) if data is not None else ("?", b"", 0)
                                  for data, (_, size, small) in zip(packed, wanted)], oodle)
    finally:
        box.close()
        if oodle:
            oodle.close()


def names(job):
    """What is in the groups of a job, without converting it: for each group the hashes of its DXIL shaders, or None."""
    out = []
    for data in groups(*job):
        out.append(None if data is None else [fnv(c) for c in containers(data) if own.places(c)])
    return out


def pack(data):
    lib = ctypes.CDLL("/usr/lib/libcompression.dylib")
    f = lib.compression_encode_buffer
    f.restype, f.argtypes = ctypes.c_size_t, [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_int]
    out = ctypes.create_string_buffer(len(data))
    n = f(out, len(data), data, len(data), None, LZFSE)
    return out.raw[:n] if n else data       # one that does not get smaller stays as it is


def run(folder, env):
    subprocess.run([env["DAISY_CONV12"], folder, folder / "out"], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=1800)


def convert(shaders, scratch, env):
    """[(hash, code)] to blocks and their entries. One that stops the converter is tried alone, so that it takes no other with it.
    The hash is that of the shader as the game has it, also when that is DXBC and becomes DXIL here."""
    asked, failed = [], []
    with tempfile.TemporaryDirectory(dir=scratch) as tmp:
        folder = Path(tmp)
        for key, code in shaders:
            if (stage := own.older(code)) is not None:
                code = own.modern(code, env) or b""
            if not (known := own.places(code)):
                failed.append(f"{own.KINDS.get(stage, 'xs')}_{key:016x}")
                continue
            kind, found = known
            root = own.root(found)
            name = f"{fnv(root):016x}"
            (folder / f"{key:016x}.dxc").write_bytes(code)
            (folder / f"{name}.rts").write_bytes(root)
            for k in (kind, "pd") if kind == "ps" and two_targets(code) else (kind,):
                (folder / f"{k}_{key:016x}_{name}.req").touch()
                asked.append((f"{k}_{key:016x}_{name}", key, k, found))
        run(folder, env)
        for name, key, _, _ in asked:
            if not (folder / "out" / f"{name}.metallib").exists() and len(asked) > 1:
                alone = folder / "alone"
                alone.mkdir()
                for f in (f"{key:016x}.dxc", f"{name[-16:]}.rts", f"{name}.req"):
                    os.link(folder / f, alone / f)
                run(alone, env)
                for f in (alone / "out").glob("*"):
                    f.replace(folder / "out" / f.name)
                shutil.rmtree(alone)
        blocks, entries, now = [], [], bytearray()
        for name, key, kind, found in asked:
            try:
                lib = (folder / "out" / f"{name}.metallib").read_bytes()
                said = json.loads((folder / "out" / f"{name}.json").read_text())
                note = json.dumps({"EntryPoint": said["EntryPoint"], "state": said.get("state", {}), "own": found}, separators=(",", ":")).encode()
            except (OSError, ValueError, KeyError):
                failed.append(f"{kind}_{key:016x}")
                continue
            if now and len(now) + len(lib) + len(note) > BLOCK:
                blocks.append(bytes(now))
                now = bytearray()
            entries.append((key, kind, len(blocks), len(now), len(lib), len(note)))
            now += lib + note
        if now:
            blocks.append(bytes(now))
        return [(pack(b), len(b)) for b in blocks], entries, failed


def work(job):
    archive, wanted, keep, scratch, env = job
    shaders = []
    for data in groups(archive, wanted):
        for code in containers(data) if data else ():
            if own.places(code) and (key := fnv(code)) in keep:
                keep.discard(key)
                shaders.append((key, code))
    return convert(shaders, Path(scratch), env)


def loose(job):
    files, scratch, env = job
    return convert([(int(p.stem[-16:], 16), p.read_bytes()) for p in map(Path, files)], Path(scratch), env)


def search(game, report):
    """[(archive, [(group, size, packed size)])], the libraries read, and why something was left out."""
    jobs, libraries, why, failed = [], 0, [], ""
    for toc in sorted(Path(game).rglob("*.utoc")):
        try:
            box = unreal.Container(toc)
        except (OSError, unreal.Unreadable, struct.error, IndexError) as e:
            why.append(f"{toc.name}: {e}")
            continue
        chunks = box.of_type(unreal.LIBRARY)
        program = unreal.unpacker()
        if chunks and "oodle" in box.methods and not program and not failed:
            try:
                report("Making the program that unpacks the game's archives")
                program = unreal.make_unpacker()
            except (OSError, unreal.Unreadable) as e:
                failed = str(e)
        if chunks and "oodle" in box.methods and not program:
            why.append(f"{toc.name} is packed with Oodle. {failed}")
            box.close()
            continue
        oodle = unreal.Oodle(program) if program else None
        for data in box.read(chunks, oodle):
            try:
                if data is None:
                    raise unreal.Unreadable("a shader library cannot be unpacked")
                lib = unreal.Library(data)
            except (unreal.Unreadable, struct.error) as e:
                why.append(f"{toc.name}: {e}")
                continue
            libraries += 1
            all_ = [(g.hex(), s[2], s[3]) for g, s in zip(lib.groups, lib.sizes) if g in box.index]
            jobs += [(str(toc), all_[i:i + GROUPS]) for i in range(0, len(all_), GROUPS)]
        if oodle:
            oodle.close()
        box.close()
    return jobs, libraries, why


def write(out, sdk, results, report, total):
    """The library, from each job's blocks and entries as they come."""
    entries, places, failed, done, said = [], [], [], 0, 0
    with tempfile.NamedTemporaryFile(dir=out.parent, delete=False) as body:
        try:
            at = 0
            for blocks, found, bad in results:
                base = len(places)
                for data, size in blocks:
                    body.write(data)
                    places.append((at, len(data), size))
                    at += len(data)
                entries += [(key, kind, base + b, off, lib, note) for key, kind, b, off, lib, note in found]
                failed += bad
                done += len(found) + len(bad)
                if done - said >= 1000:
                    said = done
                    report(f"{done} of {total} Direct3D 12 shaders converted")
            body.close()
            entries.sort(key=lambda e: (e[0], e[1]))
            with tempfile.NamedTemporaryFile(dir=out.parent, delete=False) as whole:
                start = HEAD.size + ENTRY.size*len(entries) + PLACE.size*len(places)
                whole.write(HEAD.pack(MAGIC, VERSION, int(OS.get(sdk, 0)), len(entries), len(places), start, 0))
                whole.writelines(ENTRY.pack(k, kind.encode(), b, off, lib, note, 0) for k, kind, b, off, lib, note in entries)
                whole.writelines(PLACE.pack(start + o, n, size) for o, n, size in places)
                with open(body.name, "rb") as f:
                    shutil.copyfileobj(f, whole, 1 << 20)
            os.chmod(whole.name, 0o644)
            os.replace(whole.name, out)
        finally:
            Path(body.name).unlink(missing_ok=True)
    return len(entries), failed


def build(game, out, sdk, loose_folder=None, kit=None, jobs=0, report=print):
    out = Path(out)
    todo, libraries, why = search(game, report)
    for line in why:
        report(f"Shaders not read: {line}")
    files = sorted(Path(loose_folder).glob("own_*.dxc")) if loose_folder else []
    out.parent.mkdir(parents=True, exist_ok=True)
    jobs = jobs or max(1, (os.cpu_count() or 2) - 2)
    with tempfile.TemporaryDirectory(dir=out.parent) as scratch, ProcessPoolExecutor(jobs) as pool:
        env = converter(scratch, os.environ, sdk)
        for name, tool in (("DAISY_CONV12", "conv12"), ("DAISY_DXBC2DXIL", "dxbc2dxil")):
            env.setdefault(name, str(Path(kit or places.part("kit/sc")) / "bin" / tool))
        if not Path(env["DAISY_CONV12"]).is_file():
            raise SystemExit(NO_CONVERTER)
        seen, tasks, unread = {int(p.stem[-16:], 16) for p in files}, [], 0
        for (archive, wanted), found in zip(todo, pool.map(names, todo)):
            new = {k for keys in found if keys for k in keys} - seen
            unread += sum(keys is None for keys in found)
            seen |= new
            mine = [g for g, keys in zip(wanted, found) if keys and not new.isdisjoint(keys)]
            if mine:
                tasks.append((archive, mine, new, scratch, env))
        if unread:
            report(f"{unread} groups of shaders could not be unpacked")
        report(f"Direct3D 12 shaders in the game's files: {len(seen)}, from {libraries} shader libraries")
        if not seen:
            out.unlink(missing_ok=True)
            return 0
        singles = [([str(p) for p in files[i:i + 128]], scratch, env) for i in range(0, len(files), 128)]

        def results():
            yield from pool.map(loose, singles)
            yield from pool.map(work, tasks)
        count, failed = write(out, sdk, results(), report, len(seen))
    report(f"Direct3D 12 shaders ready for any root signature: {count}, {out.stat().st_size >> 20} MB")
    if failed:
        report(f"{len(failed)} could not be converted: {' '.join(failed[:12])}{' …' if len(failed) > 12 else ''}")
    return count


def read(path, key, kind):
    """(Metal library, what the app is told about it) of one shader, or None. For tests and to look at one."""
    with open(path, "rb") as f:
        magic, version, _, n, blocks, _, _ = HEAD.unpack(f.read(HEAD.size))
        if magic != MAGIC or version != VERSION:
            raise SystemExit(f"{path} is not a shader library")
        table = f.read(ENTRY.size*n)
        for i in range(n):
            k, what, b, off, lib, note, _ = ENTRY.unpack_from(table, ENTRY.size*i)
            if k == key and what.rstrip(b"\0").decode() == kind:
                f.seek(HEAD.size + ENTRY.size*n + PLACE.size*b)
                at, packed, size = PLACE.unpack(f.read(PLACE.size))
                f.seek(at)
                data = f.read(packed)
                if packed != size:
                    c = ctypes.CDLL("/usr/lib/libcompression.dylib").compression_decode_buffer
                    c.restype, c.argtypes = ctypes.c_size_t, [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_int]
                    whole = ctypes.create_string_buffer(size)
                    if c(whole, size, data, packed, None, LZFSE) != size:
                        raise SystemExit(f"{path} is damaged")
                    data = whole.raw
                return data[off:off + lib], json.loads(data[off + lib:off + lib + note])
    return None


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("game", type=Path)
    p.add_argument("out", type=Path)
    p.add_argument("--sdk", choices=["macosx", *OS], required=True)
    p.add_argument("--loose", type=Path)
    p.add_argument("--jobs", type=int, default=0)
    a = p.parse_args()
    build(a.game, a.out, a.sdk, a.loose, jobs=a.jobs, report=lambda line: print(line, flush=True))


if __name__ == "__main__":
    main()
