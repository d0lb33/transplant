#!/usr/bin/env python3
"""Inspect an Apple silicon Mac executable or relink selected routines for a native probe.

Accept trusted, unencrypted thin macOS arm64 executables. No guest image is mapped.
Keep local instruction offsets, emit linker relocations for declared calls and ADRP
references, and require the host to initialize any opted-in zero-filled data pages.
This is for small, audited functions with a known ABI, not an application loader.
"""
import argparse
import bisect
import collections
import plistlib
import re
import struct
import subprocess
from pathlib import Path


def executable(path):
    if not path.is_dir():
        return path
    contents = path / "Contents"
    with (contents / "Info.plist").open("rb") as f:
        name = plistlib.load(f).get("CFBundleExecutable")
    if not name or Path(name).name != name:
        raise ValueError("invalid CFBundleExecutable")
    return contents / "MacOS" / name


def lines(tool, option, path):
    options = (option,) if isinstance(option, str) else option
    return subprocess.check_output(["xcrun", tool, *options, path], text=True).splitlines()


class Image:
    def __init__(self, path):
        self.path = executable(path).resolve()
        self.data = data = self.path.read_bytes()
        magic, cpu, subtype, kind, count, size = struct.unpack_from("<6I", data)
        if (magic, cpu, subtype & 0xffffff, kind) != (0xfeedfacf, 0x100000c, 0, 2):
            raise ValueError("expected a thin arm64 macOS executable (no arm64e)")
        pos = 32
        platform = None
        self.writable = []
        self.text = None
        for _ in range(count):
            cmd, length = struct.unpack_from("<II", data, pos)
            if length < 8 or pos + length > min(len(data), 32 + size):
                raise ValueError("invalid Mach-O load command")
            if cmd == 0x32:  # LC_BUILD_VERSION
                platform = struct.unpack_from("<I", data, pos + 8)[0]
            elif cmd == 0x2c and struct.unpack_from("<I", data, pos + 16)[0]:
                raise ValueError("encrypted executable")
            elif cmd == 0x19:  # LC_SEGMENT_64
                nsects = struct.unpack_from("<I", data, pos + 64)[0]
                if length != 72 + 80 * nsects:
                    raise ValueError("invalid segment size")
                for i in range(nsects):
                    sect, seg, addr, n, off = struct.unpack_from("<16s16sQQI", data, pos + 72 + i * 80)
                    seg, sect = seg.rstrip(b"\0"), sect.rstrip(b"\0")
                    if (seg, sect) == (b"__TEXT", b"__text"):
                        if off + n > len(data):
                            raise ValueError("truncated text")
                        self.text = (addr, addr + n, off)
                    if seg == b"__DATA" and sect in (b"__common", b"__bss", b"__data"):
                        self.writable.append((addr, addr + n))
            pos += length
        if platform != 1 or not self.text:
            raise ValueError("need macOS LC_BUILD_VERSION and __TEXT,__text")
        self.names = collections.defaultdict(list)
        for line in lines("nm", "-n", self.path):
            parts = line.split(maxsplit=2)
            if len(parts) == 3 and re.fullmatch("[0-9a-fA-F]+", parts[0]):
                self.names[parts[2]].append(int(parts[0], 16))
        self.starts = sorted({int(m[1], 16) for line in lines("dyld_info", "-function_starts", self.path)
                              if (m := re.match(r"\s*(0x[0-9a-fA-F]+)\b", line))})

    def address(self, name):
        if not re.fullmatch(r"_[A-Za-z0-9_]+", name) or len(self.names[name]) != 1:
            raise ValueError(f"need one named symbol with a plain Mach-O name: {name}")
        return self.names[name][0]

    def imports(self, names):
        """Only redirect named symbol stubs and GOT entries. Leave local binds alone."""
        stubs, got = {}, {}
        if names:
            table = None
            for line in lines("llvm-objdump", ("--macho", "--indirect-symbols"), self.path):
                if line.startswith("Indirect symbols for"):
                    table = stubs if ",__stubs)" in line else got if ",__got)" in line else None
                elif table is not None:
                    fields = line.split()
                    if len(fields) == 3 and fields[1].isdigit() and fields[2] in names:
                        table[int(fields[0], 16)] = fields[2]
            missing = set(names) - set(stubs.values()) - set(got.values())
            if missing:
                raise ValueError("no import stub or GOT entry for " + ", ".join(sorted(missing)))
        return stubs, got

    def summary(self):
        print(f"{self.path.name}: macOS arm64, {len(self.starts)} function starts")
        imports = collections.Counter()
        for line in lines("dyld_info", "-imports", self.path):
            if m := re.search(r"\(from ([^)]+)\)", line):
                imports[m[1]] += 1
        for library, count in sorted(imports.items()):
            print(f"  {library}: {count} imports")

    def function(self, start):
        base, end, off = self.text
        i = bisect.bisect_left(self.starts, start)
        if not base <= start < end or self.starts[i:i + 1] != [start]:
            raise ValueError(f"not a known function start: {start:#x}")
        if i + 1 < len(self.starts):
            end = min(end, self.starts[i + 1])
        return self.data[off + start - base:off + end - base]


def routine(code, start, targets, pages, got):
    import capstone as cs
    from capstone.arm64 import ARM64_OP_IMM
    md = cs.Cs(cs.CS_ARCH_ARM64, cs.CS_MODE_LITTLE_ENDIAN)
    md.detail = True
    end = start + len(code)
    out = []
    instructions = list(md.disasm(code, start))
    got_loads = {}
    local_targets = set()
    for index, ins in enumerate(instructions):
        op, args = ins.mnemonic, ins.operands
        line = f".long 0x{int.from_bytes(ins.bytes, 'little'):08x}"
        where = f"{ins.address:#x}: {op} {ins.op_str}"
        if op == "adrp":
            page = args[1].imm
            reg = ins.reg_name(args[0].reg)
            if page in pages:
                line = f"adrp {reg}, Lmac_{page:x}@PAGE"
            else:
                # Only an adjacent 64-bit load that consumes the page register.
                # A later use of that page would otherwise address the new GOT.
                load = instructions[index + 1] if index + 1 < len(instructions) else None
                # LDR Xt, [Xn, #unsigned-offset] without writeback.
                if load is None or (int.from_bytes(load.bytes, "little") & 0xffc00000) != 0xf9400000:
                    raise ValueError(f"{where}: undeclared data page")
                dst, src = load.operands
                entry = got.get(page + src.mem.disp)
                if not entry or src.mem.base != args[0].reg or dst.reg != args[0].reg:
                    raise ValueError(f"{where}: undeclared data page or unsupported GOT reference")
                line = f"adrp {reg}, {entry}@GOTPAGE"
                got_loads[index + 1] = f"ldr {reg}, [{reg}, {entry}@GOTPAGEOFF]"
        elif index in got_loads:
            line = got_loads[index]
        elif op == "adr" or (op in ("ldr", "ldrsw", "prfm") and args[-1].type == ARM64_OP_IMM):
            raise ValueError(f"{where}: unsupported PC-relative data")
        elif ins.group(cs.CS_GRP_JUMP) or ins.group(cs.CS_GRP_CALL):
            if not args or args[-1].type != ARM64_OP_IMM:
                raise ValueError(f"{where}: indirect branch")
            dest = args[-1].imm
            if start <= dest < end:
                local_targets.add(dest)
            else:
                if op not in ("b", "bl") or dest not in targets:
                    raise ValueError(f"{where}: undeclared branch target")
                line = f"{op} {targets[dest]}"
        elif ins.group(cs.CS_GRP_INT) or op in ("udf", "eret"):
            raise ValueError(f"{where}: unsupported instruction")
        out.append("  " + line)
    if not out or len(out) * 4 != len(code):
        raise ValueError(f"incomplete arm64 disassembly at {start:#x}")
    if any(instructions[i].address in local_targets for i in got_loads):
        raise ValueError(f"branch into GOT load pair at {start:#x}")
    if op not in ("b", "ret"):
        raise ValueError(f"{where}: possible fallthrough past the function")
    return out


def assembly(image, functions, hosts, globals_, imports):
    pages = collections.defaultdict(dict)
    if not all(re.fullmatch(r"_[A-Za-z0-9_]+", name) for name in imports):
        raise ValueError("expected plain Mach-O import names")
    targets, got = image.imports(imports)
    for name in functions + hosts:
        addr = image.address(name)
        if addr in targets:
            raise ValueError(f"duplicate target: {name}")
        targets[addr] = name
    for name in globals_:
        addr = image.address(name)
        if not any(lo <= addr < hi for lo, hi in image.writable):
            raise ValueError(f"expected a data symbol: {name}")
        labels = pages[addr & ~4095]
        if (addr & 4095) in labels:
            raise ValueError(f"duplicate data symbol: {name}")
        labels[addr & 4095] = name
    out = [".text"]
    for name in functions:
        addr = image.address(name)
        code = image.function(addr)
        out += [".p2align 2", f".globl {name}", f"{name}:"]
        out += routine(code, addr, targets, pages, got)
        print(f"  {name}: {len(code)} bytes")
    # ADRP uses 4 KiB even on a device with 16 KiB VM pages. Preserve page offsets
    # for all loads using that register, including across calls and branches.
    for page, labels in pages.items():
        out += [".data", ".p2align 12", f"Lmac_{page:x}:"]
        cursor = 0
        for offset, name in sorted(labels.items()):
            if offset > cursor:
                out.append(f".space {offset - cursor}")
            out += [f".globl {name}", f"{name}:"]
            cursor = offset
        out.append(f".space {4096 - cursor}")
    return "\n".join(out) + "\n"


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("app", type=Path)
    p.add_argument("--function", action="append", default=[], help="Mac symbol to include")
    p.add_argument("--host", action="append", default=[], help="function provided by the host at link time")
    p.add_argument("--import", dest="imports", action="append", default=[], help="relink a named system import")
    p.add_argument("--zero", action="append", default=[], help="global on a new zeroed 4 KiB page, no initializers")
    p.add_argument("-o", type=Path, help="new assembly file for the target SDK")
    a = p.parse_args()
    if bool(a.function) != bool(a.o) or ((a.host or a.zero or a.imports) and not a.function):
        p.error("give --function and -o together to emit assembly")
    try:
        image = Image(a.app)
        image.summary()
        if a.o:
            source = assembly(image, a.function, a.host, a.zero, a.imports)
            with a.o.open("x") as f:
                f.write(source)
    except (ImportError, OSError, ValueError, struct.error, subprocess.CalledProcessError) as e:
        p.error(str(e))


if __name__ == "__main__":
    main()
