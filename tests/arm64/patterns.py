#!/usr/bin/env python3
"""How much slower translated code is than the same code made for ARM64, for the kinds of code that games are made of.

    patterns.py <work dir> [32 | 64] [name ...]         (needs Capstone, clang and lld-link, as tests/arm64/build.sh)

patterns.c is compiled for Windows, translated as a game is and run without the Windows layer, and compiled for this Mac.
Each kind runs from the same state in both, and has to give the same number. Times are the best of 7 runs, in
processor cycles for a round. The last column is how many times as long the translated code takes."""
import os
from pathlib import Path
import re
import struct
import subprocess
import sys

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT), str(ROOT / "tools")]
os.environ.setdefault("DAISY_A64_ORDER", "light")           # as tools/build_ios.py
CLANG = Path(os.environ.get("LLVM_WIN", "/opt/homebrew/opt/llvm/bin")) / "clang"
import buildcache  # noqa: E402
CPU = ["-arch", "arm64", "-mcpu=apple-a14", "-O2", "-fno-strict-aliasing", "-w"]
BASE = {64: 0x7200000000, 32: 0x400000}
TIMED = r"""
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <libproc.h>
#include <unistd.h>
/* cycles of this process and not time: other programs on the Mac change them less */
static uint64_t clock_(void) { struct rusage_info_v4 r; proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&r); return r.ri_cycles; }
typedef struct { const char *name; uint32_t (*run)(uint32_t); } one;
static void time_all(const one *all, int n, uint32_t (*setup)(uint32_t), int argc, char **argv) {
    for (int k = 0; k < n; k++) {
        int wanted = argc < 2; for (int a = 1; a < argc; a++) wanted |= !strcmp(argv[a], all[k].name); if (!wanted) continue;
        setup(0); uint32_t said = all[k].run(37), rounds = 64; uint64_t t;
        if (getenv("ONCE")) { printf("%s %u 0\n", all[k].name, said); fflush(stdout); continue; }       /* only the result */
        for (;;) { t = clock_(); all[k].run(rounds); t = clock_() - t; if (t > 30000000) break; rounds *= 2; }
        double best = 1e18; for (int r = 0; r < 7; r++) { t = clock_(); all[k].run(rounds); t = clock_() - t; if (t < best) best = t; }
        printf("%s %u %.3f\n", all[k].name, said, best / rounds); fflush(stdout);
    }
}
"""
NATIVE = r"""
#include "patterns.c"
#include "timed.h"
#define ONE(n) {#n, n},
static const one all[] = {KERNELS(ONE)};
int main(int argc, char **argv) { time_all(all, sizeof all / sizeof *all, setup, argc, argv); }
"""
GUEST = r"""
#include <setjmp.h>
#include <pthread.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/mman.h>
#include <stdint.h>
#include "t.h"
#include "timed.h"
#ifdef GUEST64
#define M_ (uint8_t *)0
#define FN fn
typedef a64_entry64 entry; extern const a64_mod64 t_mod;
#else
#include "pe2.h"
#undef printf
uint8_t *pe2_mem;
#define M_ pe2_mem
#define FN neu
typedef pe2_entry entry; extern const pe2_moddesc t_mod;
#endif
A64_WAYS;
static cpu_t c;
/* the block of an address: the table is filled as the program goes, as the runtime does */
static a64_blk find(uint64_t a) { const entry *m = (const entry *)t_mod.map; size_t lo = 0, hi = t_mod.count; while (lo < hi) { size_t k = (lo + hi) / 2; if (m[k].orig < a) lo = k + 1; else hi = k; }
    if (lo == t_mod.count || m[lo].orig != a) return 0; a64_blk f = (a64_blk)(uintptr_t)m[lo].FN; a64_way_write(a64_way_of(a), a, f); return f; }
A64_BLOCK void a64_leave(A64_PARAMS) { A64_LOCALS a64_blk f = find(c->eip); if (f) MUSTTAIL return f(A64_ARGS); A64_RET(c->eip); }
void a64_go(cpu_t *c) {} void a64_spin(cpu_t *c) {} void a64_safepoint(cpu_t *c) {} volatile uint32_t a64_stopping;
void a64_unimpl(cpu_t *c, greg_t a, const char *w) { fprintf(stderr, "not translated: %s\n", w); exit(4); }
void a64_trap(cpu_t *c, greg_t a, int k) { fprintf(stderr, "trap at %llx\n", (unsigned long long)a); exit(5); }
static uint32_t call(uint64_t at, uint32_t n) {
    c.r[4] = STACK - 64; c.r[1] = n;
#ifdef GUEST64
    memset((void *)(uintptr_t)c.r[4], 0, 64);
#else
    uint32_t a[2] = {0, n}; memcpy(M_ + (uint32_t)c.r[4], a, 8);
#endif
    /* (a call of a function that reads its caller's flags comes back here, as in the runtime: a64_go) */
    do a64_enter(&c, find(at)); while ((at = c.eip)); return (uint32_t)c.r[0]; }
CALLS
int main(int argc, char **argv) {
#ifndef GUEST64
    uint8_t *w = mmap(0, 8ull << 30, PROT_NONE, MAP_ANON | MAP_PRIVATE | MAP_NORESERVE, -1, 0); pe2_mem = (uint8_t *)(((uintptr_t)w + (4ull << 30) - 1) & ~((4ull << 30) - 1));
#endif
    if (mmap(M_ + BASE, SIZE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_FIXED | MAP_ANON, -1, 0) == MAP_FAILED) return 2;
    int f = open(IMAGE, O_RDONLY); if (read(f, M_ + BASE, SIZE) <= 0) return 3;
#ifndef GUEST64
    static uint32_t quiet; c.poll = (void *)&quiet;         /* no one asks for a stop */
#endif
    c.mxcsr = 0x1f80; c.fcw = 0x27f; time_all(all, sizeof all / sizeof *all, run_setup, argc, argv); }
"""


def run(*command):
    r = subprocess.run([str(c) for c in command], capture_output=True, text=True)
    if r.returncode:
        raise SystemExit(f"{' '.join(str(c) for c in command)[:300]}\n{(r.stdout + r.stderr)[-3000:]}")
    return r.stdout


def translated(work, bits, source, level="-O2"):
    from pe2mac import lift_a64
    target = "x86_64-pc-windows-msvc" if bits == 64 else "i686-pc-windows-msvc"
    run(CLANG, "-target", target, level, "-fno-stack-protector", "-fno-vectorize", "-fno-slp-vectorize", *(["-mno-sse", "-march=i686"] if bits == 32 and os.environ.get("X87") else ["-msse2"]), "-fno-math-errno",
        "-fno-builtin", "-ffp-contract=off", "-w", "-c", source, "-o", work / "p.obj")
    run(os.environ.get("LLD_LINK", "lld-link"), "/nodefaultlib", "/subsystem:console", "/entry:start", "/opt:noref", "/opt:noicf", f"/base:{BASE[bits]:#x}", "/fixed:no",
        f"/out:{work / 'p.exe'}", work / "p.obj")
    out = work / "out"
    out.mkdir(exist_ok=True)
    for old in out.iterdir():
        old.unlink()
    pe, rw, lf, files = lift_a64.lift(str(work / "p.exe"), "t", str(out), BASE[bits])
    if lf.unimpl and source.name == "patterns.c":       # (elsewhere it counts when the program gets there: a64_unimpl)
        raise SystemExit(f"not translated: {dict(lf.unimpl)}")
    if bits == 64:
        image = bytes(pe.img[:pe.size])
    else:
        image = bytearray(pe.size_of_image)
        image[:1024] = pe.b[:1024]
        for _, at, _, size, where, _ in pe.sections:
            image[at:at + size] = pe.b[where:where + size]
        image = bytes(image[:pe.size_of_image])
    (work / "p.img").write_bytes(image)
    return pe.base, image, files


def exports(b):
    head = struct.unpack_from("<I", b, 0x3c)[0] + 24
    table = struct.unpack_from("<I", b, head + (112 if struct.unpack_from("<H", b, head)[0] == 0x20b else 96))[0]
    count, funcs, names, order = (struct.unpack_from("<I", b, table + o)[0] for o in (24, 28, 32, 36))
    out = {}
    for k in range(count):
        n = struct.unpack_from("<I", b, names + 4 * k)[0]
        out[b[n:b.index(0, n)].decode().lstrip("_")] = struct.unpack_from("<I", b, funcs + 4 * struct.unpack_from("<H", b, order + 2 * k)[0])[0]
    return out


def said(program, *only):
    """{name: (result, time)}"""
    return {n: (told, float(t)) for n, told, t in (ln.split() for ln in run(program, *only).splitlines())}


def guest(here, bits, source, only=(), level="-O2"):
    """what the translated program says"""
    names = re.findall(r"X\((\w+)\)", source.read_text().rsplit("#define KERNELS(X)", 1)[1])
    here.mkdir(parents=True, exist_ok=True)
    (here / "timed.h").write_text("#include <stdint.h>\n" + TIMED)
    base, image, files = translated(here, bits, source, level)
    at = exports(image)
    calls = "".join(f"static uint32_t run_{n}(uint32_t n) {{ return call({base + at[n]:#x}ull, n); }}\n" for n in ["setup", *names])
    (here / "guest.c").write_text(GUEST.replace("CALLS", calls + "static const one all[] = {" + "".join(f'{{"{n}", run_{n}}},' for n in names) + "};"))
    size = (len(image) + 0xffff & ~0xffff) + 0x40000
    run("clang", *CPU, *buildcache.GUEST_CC, f"-DBASE={base:#x}ull", f"-DSIZE={size:#x}", f"-DSTACK={base + size - 4096:#x}ull", f'-DIMAGE="{here / "p.img"}"',
        f"-I{here}", f"-I{here / 'out'}", f"-I{ROOT / 'runtime/arm64'}", f"-I{ROOT / 'runtime'}", here / "guest.c", *files, "-o", here / "guest")
    return said(here / "guest", *only)


def both(here, bits, source, only=(), level="-O2"):
    """what the program says made for this Mac, and translated"""
    here.mkdir(parents=True, exist_ok=True)
    (here / "timed.h").write_text("#include <stdint.h>\n" + TIMED)
    (here / "native.c").write_text(NATIVE.replace("patterns.c", source.name))
    run("clang", *CPU, "-ffp-contract=off", "-fno-math-errno", "-fno-vectorize", "-fno-slp-vectorize", "-fno-builtin", f"-I{source.parent}", f"-I{here}", here / "native.c", "-o", here / "native")
    return said(here / "native", *only), guest(here, bits, source, only, level)


def main():
    work = Path(sys.argv[1]).resolve()
    which = [int(a) for a in sys.argv[2:] if a in ("32", "64")] or [64, 32]
    only = [a for a in sys.argv[2:] if a not in ("32", "64")]
    bad = 0
    for bits in which:
        native, guest = both(work / str(bits), bits, ROOT / "tests/arm64/patterns.c", only)
        print(f"{bits}-bit      native  translated   times")
        for n, (said, t) in native.items():
            other, g = guest[n]
            wrong = said != other
            bad += wrong
            print(f"{n:<10}{t:9.1f}{g:12.1f}{g / (t or 1):8.2f}" + (f"   WRONG: {said} {other}" if wrong else ""))
    return bool(bad)


if __name__ == "__main__":
    sys.exit(main())
