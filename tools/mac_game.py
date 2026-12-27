#!/usr/bin/env python3
"""Relink a thin arm64 macOS SDL executable as an embedded iOS game library.

Keep text, data, callbacks and compact unwind at their original relative offsets.
The iOS loader rebases the image, initializes thread locals and calls constructors.
Only for trusted games whose Mac-specific Cocoa classes belong to the replaced
SDL backend. No code is generated at runtime.
"""
import argparse
from pathlib import Path
import struct
import sys
import subprocess
import os

sys.path.insert(0, str(Path(__file__).resolve().parent))
from mac_arm64 import Image, lines


def pack(*values):
    return struct.pack("<" + "I" * len(values), *values)


def aligned(n, unit=8):
    return (n + unit - 1) & -unit


def leb(n):
    if n < 0:
        raise ValueError("expected nonnegative offset")
    return bytes([n]) if n < 128 else bytes([128 | (n & 127)]) + leb(n >> 7)


def dependency(name, cmd=0xc):
    path = name.encode() + b"\0"
    size = aligned(24 + len(path))
    return pack(cmd, size, 24, 0, 65536, 65536) + path.ljust(size - 24, b"\0")


def symtab(image, mode):
    for line in lines("llvm-objdump", ("--macho", "--" + mode), image.path):
        parts = line.split()
        if parts and parts[0].startswith("__"):
            yield int(parts[2], 16), parts[3:]


def fixups(image):
    rebases = {addr for addr, _ in symtab(image, "rebase")}
    binds = {}
    weak = set()
    for addr, fields in symtab(image, "bind"):
        if fields[-1:] == ["(weak_import)"]:
            weak.add(addr)
            fields = fields[:-1]
        kind, delta, lib, name = fields
        if kind != "pointer" or not 0 <= int(delta) < 64:
            raise ValueError(f"unsupported bind at {addr:#x}")
        binds[addr] = lib, name, int(delta)
    for addr, fields in symtab(image, "lazy-bind"):
        lib, name = fields
        binds[addr] = lib, name, 0
    if not rebases:
        raise ValueError("need classic dyld rebases")
    return rebases - binds.keys(), binds, weak


def segments(image):
    data = image.data
    pos = 32
    result = {}
    for _ in range(struct.unpack_from("<I", data, 16)[0]):
        cmd, size = struct.unpack_from("<II", data, pos)
        if cmd == 0x19:
            seg = bytearray(data[pos:pos+size])
            name = bytes(seg[8:24]).rstrip(b"\0").decode()
            if name != "__PAGEZERO":
                result[name] = seg
        elif cmd == 0x80000034:
            raise ValueError("chained fixups not supported yet")
        pos += size
    layout = ["__TEXT", "__DATA_CONST", "__DATA", "__LINKEDIT"]
    # Some linkers emit a zero-length marker before LINKEDIT. Preserve it
    # verbatim. It occupies no addresses and adds no new fixup locations.
    if "__RESTRICT" in result:
        marker = result["__RESTRICT"]
        if struct.unpack_from("<Q", marker, 32)[0] or struct.unpack_from("<Q", marker, 48)[0]:
            raise ValueError("expected an empty __RESTRICT marker")
        layout.insert(-1, "__RESTRICT")
    if list(result) != layout:
        raise ValueError(f"unexpected segment layout {list(result)}")
    return result


def prepare(seg):
    # New binding stream resolves stubs eagerly. No indirect symbol table.
    lo, hi = 1 << 64, 0
    for off in range(72, len(seg), 80):
        name = bytes(seg[off:off+16]).rstrip(b"\0")
        addr, size = struct.unpack_from("<QQ", seg, off+32)
        lo, hi = min(lo, addr), max(hi, addr + size)
        if seg[off+64] in (6, 7, 8):
            seg[off+64] = 0
            seg[off+68:off+80] = bytes(12)
        # Do not register the desktop window classes and categories on iOS.
        if name in (b"__objc_classlist", b"__objc_catlist", b"__objc_protolist"):
            seg[off+2:off+6] = b"mac_"
    return lo, hi


def bridge(body, image, targets, binds, code, table, base):
    # The guest calls even statically linked SDL entry points through the iOS
    # executable's exports. Each veneer uses the arm64 linker scratch register.
    for src, dst in targets.items():
        addr = image.address(src)
        if addr not in image.starts or addr + 4 > image.text[1]:
            raise ValueError(f"{src} is not a function")
        delta = (table >> 12) - (code >> 12)
        if abs(addr - code) >= 1 << 27 or not 0 <= delta < 1 << 20:
            raise ValueError("SDL bridge out of range")
        struct.pack_into("<I", body, addr-base, 0x14000000 | (((code-addr) >> 2) & 0x3ffffff))
        struct.pack_into("<III", body, code-base, 0x90000010 | ((delta & 3) << 29) | ((delta >> 2) << 5),
                         0xf9400210 | (((table & 4095) >> 3) << 10), 0xd61f0200)
        binds[table] = "host", dst, 0
        code += 12
        table += 8


def lua_interpreter(body, image, base, wrapper):
    """After luaL_openlibs, set LUAJIT_MODE_ENGINE | LUAJIT_MODE_OFF."""
    openlibs = image.address("_luaL_openlibs")
    mode = image.address("_luaJIT_setmode")
    lo, end, fileoff = image.text
    if lo - base != fileoff:
        raise ValueError("unexpected text mapping")
    count = 0
    for addr in range(lo, end, 4):
        word = struct.unpack_from("<I", body, addr-base)[0]
        if word == (0x94000000 | (((openlibs-addr) >> 2) & 0x3ffffff)):
            struct.pack_into("<I", body, addr-base, 0x94000000 | (((wrapper-addr) >> 2) & 0x3ffffff))
            count += 1
    if not count:
        raise ValueError("no direct luaL_openlibs call")
    # Save the state and LR, open libraries, restore them and tail-call setmode.
    struct.pack_into("<6I", body, wrapper-base, 0xa9bf7be0,
                     0x94000000 | (((openlibs-wrapper-4) >> 2) & 0x3ffffff),
                     0xa8c17be0, 0x52800001, 0x52800002,
                     0x14000000 | (((mode-wrapper-20) >> 2) & 0x3ffffff))
    print(f"LuaJIT interpreter mode at {count} openlibs calls")


def unbound(path):
    """Require exact library and symbol pairs for unreachable desktop imports."""
    result = set()
    if path:
        for line in path.read_text().splitlines():
            pair = tuple(line.partition("#")[0].split())
            if not pair:
                continue
            if len(pair) != 2 or pair in result or pair[0] == "host":
                raise ValueError(f"invalid unbound import: {line}")
            result.add(pair)
    return result


def redirects(path):
    """Map an exact imported library/symbol pair to an executable export."""
    result = {}
    if path:
        for row in path.read_text().splitlines():
            fields = row.partition("#")[0].split()
            if not fields:
                continue
            key = tuple(fields[:2])
            if len(fields) != 3 or key in result or fields[0] == "host":
                raise ValueError(f"invalid import mapping: {row}")
            result[key] = fields[2]
    return result


def link(image, targets, simulator, offline=frozenset(), imports=None, *, package=False):
    imports = imports or {}
    if imports.keys() & offline:
        raise ValueError("cannot both redirect and omit an import")
    used = set()
    segs = segments(image)
    text, const, data, linkedit = (segs[k] for k in ("__TEXT", "__DATA_CONST", "__DATA", "__LINKEDIT"))
    base = struct.unpack_from("<Q", text, 24)[0]
    linkoff = struct.unpack_from("<Q", linkedit, 40)[0]
    for segment in (text, const, data):
        addr, vmsize, offset, length = struct.unpack_from("<QQQQ", segment, 24)
        if addr - base != offset or length > vmsize or offset + length > linkoff:
            raise ValueError("need matching virtual and file offsets")
    if linkoff > len(image.data):
        raise ValueError("truncated executable")
    body = bytearray(image.data[:linkoff])
    header_end = prepare(text)[0] - base
    slots = aligned(prepare(const)[1])
    prepare(data)
    if slots + 8 * len(targets) > base + sum(struct.unpack_from("<QQ", const, 40)):
        raise ValueError("not enough space for host table")
    if targets:
        const.extend(struct.pack("<16s16sQQ8I", b"__host", b"__DATA_CONST", slots, 8 * len(targets),
                                 slots - base, 3, 0, 0, 0, 0, 0, 0))
        struct.pack_into("<I", const, 4, len(const))
        struct.pack_into("<I", const, 64, (len(const) - 72) // 80)
    body[:header_end] = bytes(header_end)
    rebases, binds, weak = fixups(image)
    bridge_start = header_end - 12 * len(targets)
    if bridge_start < 32 + 24:
        raise ValueError("not enough space for host entry points")
    bridge(body, image, targets, binds, base + bridge_start, slots, base)

    if "_luaJIT_setmode" in image.names:
        bridge_start -= 24
        lua_interpreter(body, image, base, base + bridge_start)

    libraries = {"libSystem": "/usr/lib/libSystem.B.dylib", "libc++": "/usr/lib/libc++.1.dylib",
                 "libobjc": "/usr/lib/libobjc.A.dylib"}
    for name in ("CoreFoundation", "Foundation", "Security", "SystemConfiguration", "CoreGraphics", "CoreVideo", "Metal"):
        libraries[name] = f"/System/Library/Frameworks/{name}.framework/{name}"
    for framework in ("AudioToolbox", "CoreAudio", "QuartzCore"):
        if any(lib == framework for lib, _, _ in binds.values()):
            libraries[framework] = f"/System/Library/Frameworks/{framework}.framework/{framework}"
    if package:
        libraries["host"] = "@loader_path/../game.dylib"
    starts = [struct.unpack_from("<QQ", seg, 24) for seg in (text, const, data)]

    def location(addr, op):
        for idx, (vmaddr, size) in enumerate(starts):
            if vmaddr <= addr <= vmaddr + size - 8:
                return bytes([op | idx]) + leb(addr - vmaddr)
        raise ValueError(f"fixup outside image at {addr:#x}")

    rebase = bytearray(b"\x11")
    for addr in sorted(rebases):
        rebase += location(addr, 0x20) + b"\x51"
    rebase += b"\0"
    bind = bytearray(b"\x51")
    omitted = set()
    for addr, (lib, name, delta) in sorted(binds.items()):
        if (lib, name) in offline:
            if not 0 <= addr - base <= linkoff - 8:
                raise ValueError(f"unbound slot outside file at {addr:#x}")
            omitted.add((lib, name))
            struct.pack_into("<Q", body, addr-base, 0)
            continue
        if (lib, name) in imports:
            used.add((lib, name))
            lib, name = "host", imports[(lib, name)]
        # macOS also re-exports this SystemConfiguration API via IOKit.
        if (lib, name) == ("IOKit", "_SCDynamicStoreCopyValue"):
            print("iOS provider:", name, "IOKit -> SystemConfiguration")
            lib = "SystemConfiguration"
        # macOS CoreServices re-exports these C library functions.
        if lib == "CoreServices" and name in ("_feholdexcept", "_fesetenv", "_modff", "_nan"):
            lib = "libSystem"
        if lib == "host" and not package:
            ordinal = 0x3f  # BIND_SPECIAL_DYLIB_MAIN_EXECUTABLE
        elif lib in libraries:
            ordinal = 0x11 + list(libraries).index(lib)
        else:
            raise ValueError(f"unsupported import {lib} {name}")
        # BIND_SYMBOL_FLAGS_WEAK_IMPORT lets the system leave an optional
        # entry null when this version of the OS lacks the symbol.
        bind += bytes([ordinal, 0x41 if addr in weak else 0x40]) + name.encode() + b"\0\x60" + bytes([delta])
        bind += location(addr, 0x70) + b"\x90"
    bind += b"\0"
    if imports.keys() - used:
        raise ValueError(f"unused import mappings: {sorted(imports.keys() - used)}")
    for key in sorted(used):
        print("iOS host import:", *key, "->", imports[key])
    if offline - omitted:
        raise ValueError(f"unused unbound imports: {sorted(offline - omitted)}")
    for lib, name in sorted(omitted):
        print("Unbound desktop import:", lib, name)
    print(f"{len(rebases)} rebases, {len(binds)} binding slots including {len(targets)} host entries")
    print("iOS host providers:", " ".join(f"{src}={dst}" for src, dst in targets.items()))

    entry = image.address("_main")
    export_name = b"_transplant_main\0"
    terminal = b"\0" + leb(entry-base)
    trie = b"\0\x01" + export_name + leb(3+len(export_name)) + leb(len(terminal)) + terminal + b"\0"
    def add(blob):
        offset = len(body)
        body.extend(blob)
        body.extend(bytes(aligned(len(body)) - len(body)))
        return offset, len(blob)
    info = pack(0x80000022, 48, *add(rebase), *add(bind), 0, 0, 0, 0, *add(trie))
    syms = add(struct.pack("<IBBHQ", 1, 0xf, 1, 0, entry))[0]
    strings = add(b"\0" + export_name)
    linksize = len(body) - linkoff
    struct.pack_into("<Q", linkedit, 32, aligned(linksize, 16384))
    struct.pack_into("<Q", linkedit, 48, linksize)
    sdk = "iphonesimulator" if simulator else "iphoneos"
    version = subprocess.check_output(["xcrun", "--sdk", sdk, "--show-sdk-version"], text=True).strip()
    major, minor, patch = (list(map(int, version.split("."))) + [0, 0])[:3]
    commands = [*segs.values(), info, pack(2, 24, syms, 1, *strings),
                pack(0xb, 80, 0, 0, 0, 1, 1, 0, *([0]*12)),
                dependency("@rpath/MacGame.dylib", 0xd), pack(0x1b, 24) + os.urandom(16),
                pack(0x32, 24, 7 if simulator else 2, 18<<16, (major << 16) | (minor << 8) | patch, 0)]
    commands.extend(dependency(path) for path in libraries.values())
    raw = b"".join(commands)
    header = pack(0xfeedfacf, 0x100000c, 0, 6, len(commands), len(raw), 0x800085, 0) + raw
    if len(header) + 128 > bridge_start:
        raise ValueError("not enough space for host veneers")
    body[:len(header)] = header
    return body


def providers(path):
    targets = {}
    for row in path.read_text().splitlines():
        names = row.partition("#")[0].split()
        if not names:
            continue
        if len(names) > 2 or names[0] in targets:
            raise ValueError(f"ambiguous host mapping: {row}")
        targets[names[0]] = names[-1]
    return targets


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("app", type=Path)
    p.add_argument("out", type=Path)
    p.add_argument("--host", type=Path, required=True)
    p.add_argument("--sdk", choices=["iphoneos", "iphonesimulator"], required=True)
    p.add_argument("--unbound", type=Path, help="reviewed, unreachable Mac imports, one library and symbol per line")
    p.add_argument("--redirect", type=Path, help="Mac library, imported symbol and host export per line")
    args = p.parse_args()
    binary = link(Image(args.app), providers(args.host), args.sdk == "iphonesimulator",
                  unbound(args.unbound), redirects(args.redirect))
    with args.out.open("xb") as f:
        f.write(binary)
