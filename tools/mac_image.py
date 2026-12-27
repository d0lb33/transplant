"""Read a Mac game's Mach-O files, and make each one a library that iOS loads.

The instructions and data of the game stay as they are. Only its load commands change: an executable becomes a
library, the platform becomes iOS, and every library of the Mac's is looked up in the package's game.dylib. That is
Transplant's own library (macios/kit). It re-exports what iOS has and holds what only a Mac has."""
from collections import namedtuple
from functools import lru_cache
import os
from pathlib import Path
import re
import struct
import subprocess

FAT = (b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf")
THIN = b"\xcf\xfa\xed\xfe"
ARM64, X86_64 = 0x100000C, 0x1000007
CPUS = {ARM64: "arm64", X86_64: "x86_64"}
EXECUTE, DYLIB, BUNDLE = 2, 6, 8
SEGMENT, MAIN, BUILD, MIN_MAC, RPATH = 0x19, 0x80000028, 0x32, 0x24, 0x8000001C
LINKS = {0xC: False, 0x80000018: True, 0x8000001F: False, 0x20: False, 0x80000023: False}     # command: weak
IOS, SIMULATOR = 2, 7
SYSTEM = ("/System/", "/usr/lib/")
HOST = "game.dylib"

# What the kit re-exports, so a game finds all of it in one place. The rest of iOS is not offered to games.
FRAMEWORKS = """Accelerate AudioToolbox AVFAudio AVFoundation CFNetwork CoreAudio CoreBluetooth CoreFoundation
CoreGraphics CoreHaptics CoreImage CoreMedia CoreMotion CoreText CoreVideo Foundation GameController GameKit
ImageIO IOKit IOSurface JavaScriptCore MediaPlayer Metal MetalKit MetalPerformanceShaders MobileCoreServices
Network OpenAL QuartzCore Security StoreKit SystemConfiguration UIKit UniformTypeIdentifiers UserNotifications
VideoToolbox WebKit""".split()
LIBRARIES = "System objc c++ z iconv resolv sqlite3 compression bz2 xml2".split()


class Unreadable(ValueError):
    pass


Import = namedtuple("Import", "name library weak")


def slices(path):
    """{architecture: (offset, size)} of a Mach-O file, or {} for any other file."""
    try:
        with open(path, "rb") as f:
            head = f.read(4096)
            size = os.fstat(f.fileno()).st_size
    except OSError:
        return {}
    if head[:4] == THIN and len(head) >= 32:
        cpu, sub = struct.unpack_from("<II", head, 4)
        return {name(cpu, sub): (0, size)}
    if head[:4] in FAT and len(head) >= 8:
        count = struct.unpack_from(">I", head, 4)[0]
        wide = head[:4] == FAT[1]
        row = 32 if wide else 20
        if not 0 < count < 20 or 8 + count * row > len(head):      # a Java class file has the same first bytes
            return {}
        found = {}
        for i in range(count):
            cpu, sub = struct.unpack_from(">II", head, 8 + i * row)
            offset, length = struct.unpack_from(">QQ" if wide else ">II", head, 16 + i * row)
            if offset + length > size:
                raise Unreadable(f"{Path(path).name} is cut off")
            found[name(cpu, sub)] = offset, length
        return found
    return {}


def name(cpu, sub):
    if cpu == ARM64 and sub & 0xFFFFFF == 2:
        return "arm64e"
    return CPUS.get(cpu, f"cpu {cpu:#x}")


def commands(data):
    if data[:4] != THIN or len(data) < 32:
        raise Unreadable("not a 64-bit Mac file")
    count, size = struct.unpack_from("<II", data, 16)
    pos, end = 32, 32 + size
    if end > len(data):
        raise Unreadable("cut off")
    for _ in range(count):
        if pos + 8 > end:
            raise Unreadable("invalid load commands")
        cmd, length = struct.unpack_from("<II", data, pos)
        if length < 8 or length % 4 or pos + length > end:
            raise Unreadable("invalid load command")
        yield cmd, bytearray(data[pos:pos + length])
        pos += length


def text_of(raw, at=8):
    offset = struct.unpack_from("<I", raw, at)[0]
    if offset >= len(raw):
        raise Unreadable("invalid load command")
    return raw[offset:].split(b"\0")[0].decode("utf-8", "replace")


class Image:
    """One architecture of a file."""
    def __init__(self, path, arch="arm64"):
        self.path, self.arch = Path(path), arch
        found = slices(path)
        if arch not in found:
            raise Unreadable(f"{self.path.name} has no {arch} code")
        offset, size = found[arch]
        with open(path, "rb") as f:
            f.seek(offset)
            self.data = f.read(size)
        self.kind = struct.unpack_from("<I", self.data, 12)[0]
        self.links, self.rpaths, self.encrypted, self.entry, self.platform = [], [], False, None, None
        for cmd, raw in commands(self.data):
            if cmd in LINKS:
                self.links.append((text_of(raw), LINKS[cmd]))
            elif cmd == RPATH:
                self.rpaths.append(text_of(raw))
            elif cmd == MAIN:
                self.entry = struct.unpack_from("<Q", raw, 8)[0]
            elif cmd == 0x2C:
                self.encrypted = struct.unpack_from("<I", raw, 16)[0] != 0
            elif cmd == BUILD:
                self.platform = struct.unpack_from("<I", raw, 8)[0]

    def imports(self):
        """Every symbol the file takes from another library."""
        out = subprocess.run(["xcrun", "dyld_info", "-arch", self.arch, "-imports", self.path], capture_output=True, text=True)
        if out.returncode:
            raise Unreadable(f"{self.path.name}: {out.stderr.strip()[-300:]}")
        found = []
        for line in out.stdout.splitlines():
            m = re.match(r"\s+(?:0x[0-9A-Fa-f]+\s+)?(\S+)\s*(.*?)\s*\(from (.*)\)\s*$", line)
            if m:
                found.append(Import(m[1], m[3], "weak" in m[2]))
        return found

    def called(self):
        """Names of the imports that code calls through a stub. The others may be data."""
        out = subprocess.run(["xcrun", "otool", "-arch", self.arch, "-Iv", self.path], capture_output=True, text=True, errors="replace").stdout
        names, on = set(), False
        for line in out.splitlines():
            if line.startswith("Indirect symbols"):
                on = "stubs" in line
            elif on and (m := re.match(r"0x[0-9a-f]+\s+\d+\s+(\S+)", line)):
                names.add(m[1])
        return names


def convert(image, dest, simulator, link, up):
    """Writes image as an iOS library. link(name): the path that replaces a library's name. up: from the folder of dest to
    the folder of game.dylib. Returns the offset of the program's start, or None."""
    data = bytearray(image.data)
    if image.encrypted:
        raise Unreadable(f"{image.path.name} is encrypted")
    if image.kind not in (EXECUTE, DYLIB, BUNDLE):
        raise Unreadable(f"{image.path.name} is not a program or library")
    out, room, end, linkedit, identity = [], len(data), len(data), None, False
    for cmd, raw in commands(image.data):
        if cmd == SEGMENT:
            segment = bytes(raw[8:24]).rstrip(b"\0")
            if segment == b"__PAGEZERO":        # a library has none. Its place keeps the numbers of the other segments
                struct.pack_into("<QQ", raw, 24, 0x100000000 - 0x4000, 0x4000)
            elif segment == b"__LINKEDIT":
                linkedit = raw
            for i in range(struct.unpack_from("<I", raw, 64)[0]):
                size, offset = struct.unpack_from("<QI", raw, 72 + 80 * i + 40)
                if size and offset:
                    room = min(room, offset)
        elif cmd == 0x1D:                       # the Mac's signature. The device makes its own
            end = struct.unpack_from("<I", raw, 8)[0]
            continue
        elif cmd in (0x2B, 0x2A, RPATH):        # signing requirements, source version, search paths
            continue
        elif cmd in (0xE, 0xD):                 # an executable's loader is where a library says its name
            if not identity:
                out.append(library(0xD, "@rpath/M", 0x10000))
                identity = True
            continue
        elif cmd in LINKS:
            old = text_of(raw)
            new = link(old)
            if new != old:
                raw = library(cmd, new, *struct.unpack_from("<II", raw, 16))
        elif cmd == BUILD:
            # An SDK from before dyld refused two library names with one path, which is what the kit's are
            struct.pack_into("<IIII", raw, 8, SIMULATOR if simulator else IOS, 16 << 16, 17 << 16, 0)
            raw = raw[:24]
            struct.pack_into("<I", raw, 4, 24)
        elif cmd == MIN_MAC:
            raw = bytearray(struct.pack("<6I", BUILD, 24, SIMULATOR if simulator else IOS, 16 << 16, 17 << 16, 0))
        out.append(raw)
    path = ("@loader_path/" + up).rstrip("/").encode() + b"\0"
    out.append(bytearray(struct.pack("<III", RPATH, padded(12 + len(path)), 12) + path.ljust(padded(12 + len(path)) - 12, b"\0")))
    if not identity and image.kind != BUNDLE:
        out.append(library(0xD, "@rpath/M", 0x10000))
    if linkedit is not None and end < len(data):
        start = struct.unpack_from("<Q", linkedit, 40)[0]
        if not start <= end:
            raise Unreadable(f"{image.path.name} has an unusual signature")
        struct.pack_into("<Q", linkedit, 48, end - start)
        del data[end:]
    raw = b"".join(out)
    if 32 + len(raw) + 16 > room:               # and the command of the signature
        raise Unreadable(f"{image.path.name} has no room for iOS's load commands")
    flags = struct.unpack_from("<I", data, 24)[0]
    kind = DYLIB if image.kind == EXECUTE else image.kind
    struct.pack_into("<IIII", data, 12, kind, len(out), len(raw), flags & ~0x200000 | 0x100000 | 0x85)
    data[32:room] = raw.ljust(room - 32, b"\0")
    with open(dest, "wb") as f:
        f.write(data)
    return image.entry


def padded(n):
    return (n + 7) & ~7


def library(cmd, path, current, compatibility=0x10000):
    path = path.encode() + b"\0"
    size = padded(24 + len(path))
    return bytearray(struct.pack("<6I", cmd, size, 24, 2, current, compatibility) + path.ljust(size - 24, b"\0"))


# ---- what iOS has --------------------------------------------------------------------------------------------------

def sdk_root(sdk):
    return Path(subprocess.check_output(["xcrun", "--sdk", sdk, "--show-sdk-path"], text=True).strip())


def also(sdk, links):
    """(frameworks, libraries) that a game links to and iOS has, beyond those that every game gets."""
    root, frameworks, libraries = sdk_root(sdk), set(), set()
    for name in links:
        if m := re.fullmatch(r"/System/Library/Frameworks/(\w+)\.framework/.*", name):
            if m[1] not in FRAMEWORKS and (root / f"System/Library/Frameworks/{m[1]}.framework/{m[1]}.tbd").is_file():
                frameworks.add(m[1])
        elif m := re.fullmatch(r"/usr/lib/lib([\w+-]+)[\w.+-]*\.dylib", name):
            if m[1] not in LIBRARIES and (root / f"usr/lib/lib{m[1]}.tbd").is_file():
                libraries.add(m[1])
    return tuple(sorted(frameworks)), tuple(sorted(libraries))


@lru_cache
def ios_exports(sdk, frameworks=(), libraries=()):
    """The names that the re-exported libraries of an iOS SDK offer."""
    root = sdk_root(sdk)
    files = [root / f"System/Library/Frameworks/{f}.framework/{f}.tbd" for f in (*FRAMEWORKS, *frameworks)]
    files += [root / f"usr/lib/lib{n}.tbd" for n in (*LIBRARIES, *libraries)]
    names, seen = set(), set()
    kinds = {"symbols": "", "weak-symbols": "", "thread-local-symbols": "", "objc-classes": "_OBJC_CLASS_$_",
             "objc-eh-types": "_OBJC_EHTYPE_$_", "objc-ivars": "_OBJC_IVAR_$_"}
    while files:
        file = files.pop()
        if file in seen or not file.is_file():
            continue
        seen.add(file)
        text = file.read_text(errors="replace")
        for path in re.findall(r"libraries:\s*\[(.*?)\]", text, re.S):
            files += [root / (p.strip(" '\"\n").lstrip("/").removesuffix(".dylib") + ".tbd") for p in path.split(",")]
        for key, prefix in kinds.items():
            for found in re.findall(rf"(?<![\w-]){key}:\s*\[(.*?)\]", text, re.S):
                for n in found.split(","):
                    if n := n.strip(" '\"\n"):
                        names.add(prefix + n)
                        if key == "objc-classes":
                            names.add("_OBJC_METACLASS_$_" + n)
    return frozenset(names)


@lru_cache
def swift_libraries(sdk):
    """The libraries of Swift that iOS has. A game keeps its links to them."""
    root = sdk_root(sdk)
    return frozenset("/usr/lib/swift/" + f.stem + ".dylib" for f in (root / "usr/lib/swift").glob("*.tbd"))


def exports(path):
    out = subprocess.run(["xcrun", "dyld_info", "-exports", path], capture_output=True, text=True, check=True).stdout
    return {line.split()[1] for line in out.splitlines() if re.match(r"\s+0x", line)}
