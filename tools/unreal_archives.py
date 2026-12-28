"""Read files of an Unreal Engine game's archives (.utoc/.ucas and .pak). Only what is stored openly: an encrypted archive is left alone."""
import hashlib
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import threading
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parent))
import places  # noqa: E402

OODLE = Path(__file__).resolve().parent / "oodle"
LIBRARY, CODE = 8, 9        # EIoChunkType: a shader library, and the code of a group of shaders


class Unreadable(Exception):
    pass


def cache():
    """Where the unpacker of tools/oodle is kept, by what it is made from."""
    mark = hashlib.sha256(b"".join((OODLE / n).read_bytes() for n in ("Cargo.toml", "Cargo.lock", "src/main.rs"))).hexdigest()[:16]
    return Path(os.environ.get("DAISY_OODLE_CACHE") or places.cache("oodle")) / mark / "unpack-oodle"


def unpacker():
    """The program that unpacks Oodle, which Unreal uses for most games, or None when it was not made yet (make_unpacker)."""
    found = [os.environ.get("DAISY_OODLE"), places.support() / "unpack-oodle", cache()]
    return next((Path(p) for p in found if p and Path(p).is_file()), None)


def cargo():
    """Rust's builder. An app that was started from the Dock does not have its folder in PATH."""
    found = [shutil.which("cargo"), Path.home() / ".cargo/bin/cargo", "/opt/homebrew/bin/cargo", "/usr/local/bin/cargo"]
    return next((Path(p) for p in found if p and Path(p).is_file()), None)


def make_unpacker():
    """Make it from tools/oodle. Cargo fetches the library it uses, at the versions in Cargo.lock."""
    tool, out = cargo(), cache()
    if not tool:
        raise Unreadable("Unpacking it needs Rust: install it from https://rustup.rs and build again")
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out.parent) as tmp:
        r = subprocess.run([tool, "build", "--release", "--locked", "--manifest-path", OODLE / "Cargo.toml", "--target-dir", tmp],
                           env={**os.environ, "PATH": f"{tool.parent}:{os.environ.get('PATH', '/usr/bin:/bin')}"}, capture_output=True, text=True, errors="replace")
        if r.returncode:
            said = [line for line in r.stderr.splitlines() if line.startswith("error")] or r.stderr.splitlines()[-1:] or ["no reason given"]
            raise Unreadable(f"The program that unpacks it could not be made: {said[0]}")
        os.replace(Path(tmp) / "release/unpack-oodle", out)
    return out


class Oodle:
    """One running unpacker: packed blocks in, whole blocks out, in the same order."""

    def __init__(self, program):
        self.run = subprocess.Popen([program], stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def __call__(self, blocks):
        def feed():
            try:
                for packed, size in blocks:
                    self.run.stdin.write(struct.pack("<II", len(packed), size) + packed)
                self.run.stdin.flush()
            except BrokenPipeError:
                pass
        writer = threading.Thread(target=feed)
        writer.start()
        out = []
        for _ in blocks:
            head = self.run.stdout.read(4)
            size = struct.unpack("<I", head)[0] if len(head) == 4 else 0
            out.append(self.run.stdout.read(size) if size else None)
        writer.join()
        return out

    def close(self):
        self.run.stdin.close()
        self.run.stdout.close()
        self.run.wait()


def unpack(blocks, oodle):
    """blocks: (method, packed bytes, size). None for one that cannot be read."""
    out = [None] * len(blocks)
    wait = []
    for i, (method, data, size) in enumerate(blocks):
        if not method or method == "none":
            out[i] = data[:size]
        elif method == "zlib":
            try:
                out[i] = zlib.decompress(data)
            except zlib.error:
                pass
        elif method == "oodle" and oodle:
            wait.append(i)
    if wait:
        for i, data in zip(wait, oodle([(blocks[i][1], blocks[i][2]) for i in wait])):
            out[i] = data
    return out


class Container:
    """A .utoc with its .ucas files."""

    def __init__(self, toc):
        self.path = Path(toc)
        d = self.path.read_bytes()
        if d[:16] != b"-==--==--==--==-" or len(d) < 144:
            raise Unreadable("not an Unreal container")
        self.version = d[16]
        head, n, blocks, width, methods, name, self.size, _, self.parts = struct.unpack_from("<9I", d, 20)
        flags, seeds, self.part, extra = d[80], *struct.unpack_from("<IQI", d, 84)
        if flags & 2:
            raise Unreadable("encrypted")
        if self.version < 3 or width != 12 or not self.size:
            raise Unreadable(f"container version {self.version}")
        ids = head
        self.where = ids + 12 * n
        at = self.where + 10 * n + 4 * seeds + 4 * extra
        self.table, names = at, at + 12 * blocks
        if names + methods * name > len(d):
            raise Unreadable("cut short")
        self.methods = [""] + [d[names + name*i:names + name*(i+1)].split(b"\0")[0].decode("ascii", "replace").lower() for i in range(methods)]
        self.data, self.count = d, n
        self.index = {d[ids + 12*i:ids + 12*i + 12]: i for i in range(n)}
        self.files = {}

    def of_type(self, kind):
        return [c for c in self.index if c[11] == kind]

    def blocks(self, chunk):
        """The packed blocks of a chunk, and where in them it begins and how long it is."""
        i = self.index[chunk]
        w = self.data[self.where + 10*i:self.where + 10*i + 10]
        at, length = int.from_bytes(w[:5], "big"), int.from_bytes(w[5:], "big")
        out = []
        for b in range(at // self.size, (at + length + self.size - 1) // self.size if length else at // self.size):
            e = self.data[self.table + 12*b:self.table + 12*b + 12]
            off, packed, size, method = int.from_bytes(e[:5], "little"), int.from_bytes(e[5:8], "little"), int.from_bytes(e[8:11], "little"), e[11]
            part = off // self.part if self.part and self.part != 2**64 - 1 else 0
            if part not in self.files:
                self.files[part] = open(self.path.with_name(self.path.stem + (f"_s{part}" if part else "") + ".ucas"), "rb")
            data = os.pread(self.files[part].fileno(), packed, off - part * self.part if part else off)
            out.append((self.methods[method] if method < len(self.methods) else "?", data, size))
        return out, at % self.size, length

    def read(self, chunks, oodle):
        """The bytes of each chunk, None for one that cannot be read."""
        lists = [self.blocks(c) for c in chunks]
        got = iter(unpack([b for blocks, _, _ in lists for b in blocks], oodle))
        for blocks, start, length in lists:
            parts = [next(got) for _ in blocks]
            yield b"".join(parts)[start:start + length] if None not in parts else None

    def close(self):
        for f in self.files.values():
            f.close()


class Library:
    """A shader library of a container: which shaders lie in which group, and how each group is packed."""

    def __init__(self, data):
        at = 4
        self.version = struct.unpack_from("<I", data)[0]

        def array(width):
            nonlocal at
            n = struct.unpack_from("<I", data, at)[0]
            if at + 4 + n * width > len(data):
                raise Unreadable("a shader library that Transplant does not know")
            v = data[at + 4:at + 4 + n * width]
            at += 4 + n * width
            return [v[width*i:width*(i+1)] for i in range(n)]
        self.maps, self.hashes, self.groups = array(20), array(20), array(12)
        self.map_entries = [struct.unpack("<II", e) for e in array(8)]
        self.shaders = [struct.unpack("<Q", e)[0] for e in array(8)]
        self.sizes = [struct.unpack("<4I", e) for e in array(16)]       # first shader index, shaders, size, packed size
        self.indices = [struct.unpack("<I", e)[0] for e in array(4)]
        if len(self.groups) != len(self.sizes) or len(self.hashes) != len(self.shaders):
            raise Unreadable("a shader library that Transplant does not know")
