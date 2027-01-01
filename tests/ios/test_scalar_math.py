"""Scalar math in SSE registers (pe2mac/lift_a64.py: low, lanes_alive, lanes_zero, cond, nearby, placed).

The lanes above a scalar are left alone only where something still reads them, a comparison goes straight to its branch,
constants share one address, and a fault finds xmm6 to xmm15 in host registers. Each holds over many instructions, so
tests/arm64/certify.py, which takes them one at a time, does not see a mistake: here random programs run as x86 code and as
ARM64 code, and every bit of every register has to be the same at their end, or at a fault in front of it."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import random
import re
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
try:
    import capstone
    from pe2mac import lift_a64
except ImportError:
    capstone = None

BASE, SLOT, PROGRAMS, DATA = 0x7200000000, 2048, 400, 0x100000
# (a float constant and a double one every 16 bytes, where rip-relative operands find them)
COMMON = """
#include <setjmp.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/mman.h>
typedef struct { uint64_t r[16]; uint8_t x[16][16]; uint8_t m[256]; } state;
static _Alignas(16) uint8_t mem[256], stack[4096]; static state s;
static sigjmp_buf back; static char *gone;
static void run(int k, int faults); static void caught(void *u);
static void fault(int n, siginfo_t *i, void *u) { caught(u); siglongjmp(back, 1); }
int main(int argc, char **argv) {
    int f = open(argv[1], O_RDONLY); size_t n = lseek(f, 0, SEEK_END); if (mmap((void *)BASE, n, PROT_READ | PROT_WRITE | RUN, MAP_PRIVATE | MAP_FIXED | MAP_ANON, -1, 0) != (void *)BASE) return 2;
    pread(f, (void *)BASE, n, 0); gone = mmap(0, 65536, PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0);
    struct sigaction a = {.sa_sigaction = fault, .sa_flags = SA_SIGINFO}; sigaction(SIGSEGV, &a, 0); sigaction(SIGBUS, &a, 0);
    for (int k = 0; k < PROGRAMS; k++) for (int t = 0; t < 4; t++) {
        srandom(k * 4 + t); memset(&s, 0, sizeof s);
        for (int i = 0; i < 16; i++) { float v[4]; for (int j = 0; j < 4; j++) v[j] = (float)(random() % 4001 - 2000) / 16; if (t == 3) for (int j = 0; j < 4; j++) { uint32_t w = (uint32_t)random() * 2; memcpy(v + j, &w, 4); } memcpy(s.x[i], v, 16); }
        for (int i = 0; i < 256; i += 4) { float v = (float)(random() % 2001 - 1000) / 8; memcpy(mem + i, &v, 4); }
        s.r[0] = random(); s.r[1] = random(); s.r[2] = random();
        int faults = t & 1, f = sigsetjmp(back, 1); if (!f) run(k, faults);
        memcpy(s.m, mem, 256); s.r[3] = s.r[4] = s.r[6] = 0; s.r[15] = f; fwrite(&s, 1, sizeof s, stdout); }
}
"""
X86 = """
#define RUN PROT_EXEC
#include "common.h"
void go(void);
__asm__(".text\\n_go: push %rbx\\npush %rbp\\npush %rsi\\n"
        "lea _s(%rip), %r11\\n"
        ".irp n, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15\\nmovups 128+16*\\\\n(%r11), %xmm\\\\n\\n.endr\\n"
        "mov (%r11), %rax\\nmov 8(%r11), %rcx\\nmov 16(%r11), %rdx\\nmov 24(%r11), %rbx\\nmov 48(%r11), %rsi\\ncall *120(%r11)\\n"
        "lea _s(%rip), %r11\\n.irp n, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15\\nmovups %xmm\\\\n, 128+16*\\\\n(%r11)\\n.endr\\n"
        "mov %rax, (%r11)\\nmov %rcx, 8(%r11)\\nmov %rdx, 16(%r11)\\npop %rsi\\npop %rbp\\npop %rbx\\nret\\n");
__attribute__((used)) static void *keep = &s;
static void run(int k, int faults) { s.r[3] = (uint64_t)mem; s.r[6] = faults ? (uint64_t)gone : (uint64_t)mem; s.r[15] = BASE + SLOT * k; __asm__ volatile("call _go" : : : "rax", "rcx", "rdx", "rdi", "r8", "r9", "r10", "r11", "r12", "r13", "r14", "r15", "memory", "cc",
    "xmm0", "xmm1", "xmm2", "xmm3", "xmm4", "xmm5", "xmm6", "xmm7", "xmm8", "xmm9", "xmm10", "xmm11", "xmm12", "xmm13", "xmm14", "xmm15"); }
static void caught(void *u) { _STRUCT_MCONTEXT64 *m = ((ucontext_t *)u)->uc_mcontext; s.r[0] = m->__ss.__rax; s.r[1] = m->__ss.__rcx; s.r[2] = m->__ss.__rdx; memcpy(s.x, &m->__fs.__fpu_xmm0, 256); }
"""
ARM = """
#define RUN 0
#include "common.h"
#include "t.h"
A64_WAYS;
A64_BLOCK void a64_leave(A64_PARAMS) { A64_LOCALS a64_blk f = a64_known(c->eip); if (f) MUSTTAIL return f(A64_ARGS); A64_SYNC A64_RET(0); }
void a64_go(cpu_t *c) {} void a64_spin(cpu_t *c) {} void a64_safepoint(cpu_t *c) {}
void a64_unimpl(cpu_t *c, greg_t a, const char *w) { fprintf(stderr, "not lifted: %s\\n", w); exit(4); }
void a64_trap(cpu_t *c, greg_t a, int k) { exit(5); }
STARTS
extern const a64_mod64 t_mod; static cpu_t c;
static void out(void) { memcpy(s.r, c.r, 24); memcpy(s.x, c.x, 256); }
static void run(int k, int faults) { uint64_t fp = a64_fpcr(); memset(&c, 0, sizeof c); c.mxcsr = 0x1f80; memcpy(c.r, s.r, 128); memcpy(c.x, s.x, 256);
    c.r[3] = (uint64_t)mem; c.r[6] = faults ? (uint64_t)gone : (uint64_t)mem; c.r[4] = (uint64_t)stack + 2048; memset(stack, 0, sizeof stack);
    a64_fpmode(fp | A64_AH); a64_enter(&c, starts[k]); a64_fpmode(fp); out(); }
static void caught(void *u) { _STRUCT_MCONTEXT64 *m = ((ucontext_t *)u)->uc_mcontext; if (!a64_faulted(&c, t_mod.rows, t_mod.rows_end, BASE, m->__ss.__pc, m->__ss.__x, m->__ns.__v)) exit(6); out(); }
"""
ARITH = ["add", "sub", "mul", "div", "min", "max"]
SCALAR = [f"{a}{k}" for a in ARITH for k in ("ss", "sd")] + ["sqrtss", "sqrtsd", "cvtss2sd", "cvtsd2ss", "movss", "movsd", "cmpltss", "cmplesd"]
PACKED = [f"{a}{k}" for a in ARITH for k in ("ps", "pd")] + ["andps", "orps", "xorps", "andnps", "pand", "por", "pxor", "paddd", "psubd", "cvtdq2ps", "sqrtps", "movaps", "movaps",
          "movaps", "movdqa", "movupd", "unpcklps", "unpckhps", "unpcklpd", "unpckhpd", "movq", "cvtps2pd", "cvtpd2ps", "cvttps2dq", "punpckldq", "pcmpeqd", "haddps"]


def program(rnd, k):
    """an instruction at a time, each with registers of few, so that one works on what another left"""
    some = rnd.sample(range(16), rnd.choice((3, 5, 8))); x = lambda: f"xmm{rnd.choice(some)}"   # noqa: E731
    at = lambda n: f"[rbx + {rnd.randrange(0, 256 // n) * n}]"                                   # noqa: E731
    own = lambda: f"[rip + data + {16 * rnd.randrange(64) + 65536 * rnd.randrange(2)} - {SLOT * k} - DONE]"   # noqa: E731
    lines, label = [], 0
    def source(n):
        kind = rnd.random()
        return x() if kind < .6 else ("dword", "qword", "xmmword")[(4, 8, 16).index(n)] + " ptr " + (at(n) if kind < .8 else own())
    for _ in range(rnd.randrange(8, 45)):
        kind = rnd.random()
        if kind < .5:
            op = rnd.choice(SCALAR); lines.append(f"{op} {x()}, {source(8 if op.endswith('sd') and op != 'cvtss2sd' or op == 'cvtsd2ss' else 4)}")
        elif kind < .68:
            op = rnd.choice(PACKED); n = 8 if op in ("movq", "cvtps2pd") else 16; lines.append(f"{op} {x()}, {source(n)}")
        elif kind < .74: lines.append(f"{rnd.choice(('shufps', 'pshufd', 'shufpd'))} {x()}, {x()}, {rnd.randrange(256)}".replace("shufpd", "shufps"))
        elif kind < .8:
            n = rnd.choice((4, 8, 16)); lines.append({4: f"movss dword ptr {at(4)}, {x()}", 8: f"{rnd.choice(('movsd', 'movlps', 'movhps'))} qword ptr {at(8)}, {x()}", 16: f"movaps xmmword ptr {at(16)}, {x()}"}[n])
        elif kind < .82:                            # at any address, which an ordered store may not have
            n = rnd.randrange(3); lines.append(f"{rnd.choice(('mov', 'mov', 'add'))} {('word', 'dword', 'qword')[n]} ptr [rbx + {rnd.randrange(249)}], {('dx', 'ecx', 'rdx')[n]}")
        elif kind < .84: lines.append(f"{rnd.choice(('movlps', 'movhps'))} {x()}, qword ptr {at(8)}")
        elif kind < .88: lines.append(rnd.choice((f"movd {x()}, ecx", f"movq {x()}, rdx", f"cvtsi2ss {x()}, ecx", f"cvtsi2sd {x()}, rdx", f"movd eax, {x()}", f"movq rcx, {x()}", f"cvttss2si eax, {x()}", f"cvttsd2si rcx, {x()}")))
        elif kind < .9: r = x(); lines.append(f"xorps {r}, {r}")
        else:
            d = rnd.choice("sd"); cc = rnd.choice(("a", "ae", "b", "be", "e", "ne", "p", "np")); label += 1
            lines.append(f"{rnd.choice(('comis', 'ucomis'))}{d} {x()}, {source(4 if d == 's' else 8)}")
            lines.append(rnd.choice((f"set{cc} al", f"cmov{cc} ecx, edx", f"j{cc} {label}f")))
            if lines[-1][0] == "j":
                lines += [f"{rnd.choice(SCALAR[:12])} {x()}, {x()}" for _ in range(rnd.randrange(1, 4))] + ([f"jmp {label + 50}f", f"{label}:", f"movaps {x()}, {x()}", f"{label + 50}:"] if rnd.random() < .5 else [f"{label}:"])
    return lines + ["test dword ptr [rsi], eax", "ret"]      # (a register that is written next is not kept at a fault, and this writes none)


@unittest.skipUnless(capstone, "needs capstone")
class ScalarMath(unittest.TestCase):
    def test_random_programs(self):
        for order, seed in ("light", 5), ("tso", 6):
            with self.subTest(order=order): self.compare(order, random.Random(seed))

    def compare(self, order, rnd):
        texts = [program(rnd, k) for k in range(PROGRAMS)]; code = ""
        for k, lines in enumerate(texts):
            out = []
            for n, ln in enumerate(lines):      # a constant's place from its own instruction's end, whose size the assembler knows
                out.append(re.sub(r"\[rip \+ data \+ (\d+) - \d+ - DONE\]", lambda m: f"[rip + Ldata{int(m[1]) >> 16} + {int(m[1]) & 65535}]", ln))
            code += f".p2align 11, 0xcc\n" + "\n".join(out) + "\n"
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp); values = [rnd.uniform(-90, 90) for _ in range(256)]
            (tmp / "t.s").write_text(f".intel_syntax noprefix\n.text\nstart:\n{code}\n.p2align 11, 0xcc\n" + "".join(
                f".p2align 14, 0xcc\nLdata{n}:\n" + "".join(f".float {values[(i + n) % 256]}, {values[i // 2 % 256]}\n.double {values[(i * 3 + n) % 256]}\n" for i in range(66)) for n in range(2)))
            subprocess.run(["clang", "-target", "x86_64-apple-macos11", "-c", tmp / "t.s", "-o", tmp / "t.o"], check=True)
            subprocess.run(["xcrun", "ld", "-r", "-arch", "x86_64", tmp / "t.o", "-o", tmp / "l.o"], check=True)
            subprocess.run(["xcrun", "segedit", tmp / "l.o", "-extract", "__TEXT", "__text", tmp / "t.bin"], check=True)
            image = (tmp / "t.bin").read_bytes(); self.assertEqual(len(image) % 16, 0)

            class Module:
                cs = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_64)
                cs.detail = True
                pe, import_targets = type("PE", (), {"base": BASE, "img": image, "secs": [(".text", 0, len(image), len(image), 0, 0x60000020)]}), ()
                insns, entries = {}, {SLOT * k for k in range(PROGRAMS)}
            for a in Module.entries:
                for i in Module.cs.disasm(image[a:a + SLOT], BASE + a):
                    Module.insns[i.address - BASE] = i
                    if i.mnemonic == "ret": break
            lf = lift_a64.Lifter(Module(), 64); lf.order = order; lf.pin()
            files = lf.emit("t", str(tmp / "out")); self.assertFalse(lf.unimpl)
            names = [lf.B(SLOT * k) for k in range(PROGRAMS)]
            flags = ["-w", f"-DBASE={BASE:#x}ull", f"-DSLOT={SLOT}", f"-DPROGRAMS={PROGRAMS}", f"-I{tmp}"]
            (tmp / "common.h").write_text(COMMON); (tmp / "x86.c").write_text(X86)
            (tmp / "arm.c").write_text(ARM.replace("STARTS", "".join(f"A64_BLOCK void {n}(A64_PARAMS);\n" for n in names) + f"static const a64_blk starts[] = {{{', '.join(names)}}};"))
            a = subprocess.Popen(["clang", "-arch", "x86_64", "-O1", *flags, tmp / "x86.c", "-o", tmp / "x86"])
            subprocess.run(["clang", "-arch", "arm64", "-mcpu=apple-a14", "-O2", "-fno-strict-aliasing", *flags, f"-I{tmp / 'out'}", f"-I{ROOT / 'runtime/arm64'}", tmp / "arm.c", *files, "-o", tmp / "arm"], check=True)
            self.assertEqual(a.wait(), 0)
            runs = [subprocess.run([tmp / n, tmp / "t.bin"], capture_output=True, timeout=60) for n in ("x86", "arm")]
            for r in runs: self.assertEqual(r.returncode, 0, r.stderr[-500:])
            want, got = (r.stdout for r in runs); size = 128 + 256 + 256
            self.assertEqual((len(want), len(got)), (size * 4 * PROGRAMS,) * 2)
            bad = []
            for k in range(4 * PROGRAMS):
                w, g = want[k * size:(k + 1) * size], got[k * size:(k + 1) * size]
                if w != g: bad.append((len(texts[k // 4]), k, [("r" if n < 16 else "xmm") + str(n if n < 16 else (n - 16) // 2) if n < 48 else f"mem {8 * n - 384}" for n in range(size // 8) if w[8 * n:8 * n + 8] != g[8 * n:8 * n + 8]]))
            if bad:
                n, k, what = min(bad)
                self.fail(f"{len(bad)} of {4 * PROGRAMS} runs differ; program {k // 4}, state {k % 4}: {what}\n" + "\n".join(texts[k // 4]))


if __name__ == "__main__":
    unittest.main()
