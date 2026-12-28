"""Loops written as one function, and vector data without fences (pe2mac/lift_a64.py): the same results, and the same
registers at a fault in the middle of a round, as one function per block with every access ordered."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
import re
from pathlib import Path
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

BASE, SLOT = 0x140000000, 1024
# rcx samples, rdx how many, r8 output, r11 rounds. Two loops, one inside the other, with branches in the inner one
NESTED = """
    xor eax, eax
    xor r10d, r10d
    xorps xmm0, xmm0
2:  xor r9d, r9d
3:  movss xmm1, dword ptr [rcx + r9*4]
    comiss xmm1, xmm0
    jbe 4f
    movaps xmm0, xmm1
    inc eax
4:  test r9b, 1
    jne 5f
    add r10, r9
5:  mulss xmm1, xmm0
    movss dword ptr [r8 + r9*4], xmm1
    inc r9
    cmp r9, rdx
    jb 3b
    dec r11
    jne 2b
    ret
"""
# a loop of too many blocks for one function, around a small one of two blocks
LARGE = "    xor eax, eax\n2:\n" + "".join(f"    test r11b, {1 << k % 7}\n    je {k % 90 + 10}f\n    add rax, {k + 1}\n{k % 90 + 10}:\n" for k in range(60)) + """
    xor r9d, r9d
3:  test r9b, 1
    je 4f
    add r10, rax
4:  inc r9
    cmp r9, 9
    jb 3b
    dec r11
    jne 2b
    ret
"""

HARNESS = """
#include <setjmp.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include "t.h"
#ifdef A64_PINNED_REGS
A64_BLOCK void NESTED(A64_PARAMS); A64_BLOCK void MIDDLE(A64_PARAMS); A64_BLOCK void LARGE(A64_PARAMS);
A64_BLOCK void a64_leave(A64_PARAMS) { A64_LOCALS A64_SYNC A64_RET(0); }
A64_WAYS;
extern const a64_mod64 t_mod;
#else
void NESTED(cpu_t *c); void MIDDLE(cpu_t *c); void LARGE(cpu_t *c);
static void a64_enter(cpu_t *c, a64_blk f) { f(c); }
#endif
void a64_go(cpu_t *c) {}
void a64_spin(cpu_t *c) {}
void a64_safepoint(cpu_t *c) {}
void a64_unimpl(cpu_t *c, greg_t a, const char *w) { fprintf(stderr, "not lifted: %s\\n", w); exit(4); }
void a64_trap(cpu_t *c, greg_t a, int k) { exit(5); }
static cpu_t cc; static sigjmp_buf back; static uint64_t stack[64];
static void fault(int s, siginfo_t *i, void *u) {
#ifdef A64_PINNED_REGS
    _STRUCT_MCONTEXT64 *m = ((ucontext_t *)u)->uc_mcontext;
    if (!a64_faulted(&cc, t_mod.rows, t_mod.rows_end, BASE, m->__ss.__pc, m->__ss.__x, m->__ns.__v)) exit(6);   /* (no access of these loops needs its registers stored) */
#endif
    siglongjmp(back, 1); }
int main(void) {
    struct sigaction a = {.sa_sigaction = fault, .sa_flags = SA_SIGINFO}; sigaction(SIGSEGV, &a, 0); sigaction(SIGBUS, &a, 0);
    float *in = mmap(0, 32768, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0), out[4200];
    mprotect((char *)in + 16384, 16384, PROT_NONE);          /* reading sample 4096 faults */
    for (int i = 0; i < 4096; i++) in[i] = (i * 37 % 1000) * .25f;
    static const a64_blk f[] = {NESTED, NESTED, MIDDLE, LARGE};
    static const int count[] = {4096, 4100, 100, 0};
    for (int k = 0; k < 4; k++) {
        cpu_t *c = &cc; memset(c, 0, sizeof *c); memset(out, 0, sizeof out);
        c->mxcsr = 0x1f80; c->r[4] = (uint64_t)&stack[32]; c->r[1] = (uint64_t)in; c->r[8] = (uint64_t)out; c->r[2] = count[k]; c->r[11] = 3;
        int faulted = sigsetjmp(back, 1); if (!faulted) a64_enter(c, f[k]); else c->fres = c->fa = c->fb = 0;   /* (a fault gives no flags) */
        double sum = 0; for (int i = 0; i < 4200; i++) sum += out[i];
        printf("%d %d eip %llx rax %llu r9 %llu r10 %llu r11 %llu flags %llx %llx %llx xmm0 %g xmm1 %g out %.17g\\n", k, faulted, faulted ? (long long)c->eip : 0,
               c->r[0], c->r[9], c->r[10], c->r[11], (long long)c->fres, (long long)c->fa, (long long)c->fb, c->x[0].f[0], c->x[1].f[0], sum);
    }
}
"""


def module(tmp):
    (tmp / "t.s").write_text(f".intel_syntax noprefix\n.text\n{NESTED}\n.p2align 10, 0xcc\n{LARGE}\n.p2align 10, 0xcc\n")
    subprocess.run(["clang", "-target", "x86_64-apple-macos11", "-c", tmp / "t.s", "-o", tmp / "t.o"], check=True)
    subprocess.run(["xcrun", "segedit", tmp / "t.o", "-extract", "__TEXT", "__text", tmp / "t.bin"], check=True)
    code = (tmp / "t.bin").read_bytes()

    class Module:
        cs = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_64)
        cs.detail = True
        pe, import_targets = type("PE", (), {"base": BASE, "img": code}), ()
        insns, entries = {}, {0, SLOT}

    for start in sorted(Module.entries):
        for i in Module.cs.disasm(code[start:start + SLOT], BASE + start):
            Module.insns[i.address - BASE] = i
            if i.mnemonic == "ret":
                break
    # code elsewhere may enter a loop in the middle: at its part for even samples
    Module.entries.add(next(a for a, i in Module.insns.items() if i.mnemonic == "test"))
    return Module


@unittest.skipUnless(capstone, "needs capstone")
class Loops(unittest.TestCase):
    def build(self, tmp, mod, loops, order, pinned=False):
        out = tmp / f"{order}{loops}{pinned}"
        old = {k: os.environ.get(k) for k in ("DAISY_A64_LOOPS", "DAISY_A64_ORDER")}
        os.environ.update(DAISY_A64_LOOPS=loops, DAISY_A64_ORDER=order)
        try:
            lf = lift_a64.Lifter(mod(), 64)
            if pinned:
                lf.pin()
            files = lf.emit("t", str(out))
        finally:
            for k, v in old.items():
                os.environ.pop(k) if v is None else os.environ.update({k: v})
        self.assertFalse(lf.unimpl)
        (out / "main.c").write_text(HARNESS)
        names = dict(NESTED=lf.B(0), MIDDLE=lf.B(min(mod.entries - {0})), LARGE=lf.B(SLOT))
        subprocess.run(["clang", "-arch", "arm64", "-O2", "-w", "-fno-strict-aliasing", f"-I{out}", f"-I{ROOT / 'runtime/arm64'}",
                        *(f"-D{k}={v}" for k, v in names.items()), f"-DBASE={BASE:#x}", "-mcpu=apple-a13", out / "main.c", *files, "-o", out / "run"], check=True)
        run = subprocess.run([out / "run"], capture_output=True, text=True, timeout=30)
        self.assertEqual(run.returncode, 0, run.stderr)
        return lf, run.stdout, (out / "t_000.c").read_text()

    def test_same_results_and_fault_state(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            mod = module(tmp)
            plain, want, text = self.build(tmp, mod, "0", "tso")
            self.assertEqual(plain.loops, {})
            self.assertEqual([line.split()[1] for line in want.splitlines()], ["0", "1", "0", "0"], want)
            self.assertIn("LD32ok", text)
            for order in ("tso", "light"):
                lf, got, text = self.build(tmp, mod, "1", order)
                self.assertEqual(got, want, order)
                self.assertEqual(sorted(len(v) for v in lf.loops.values()), [3, 7])
                # the samples are read and written in order only under tso
                self.assertEqual("LD32ok" in text or "ST32o" in text, order == "tso")
            # registers that stay in host registers, with none stored for a fault
            for loops, order in (("0", "tso"), ("1", "tso"), ("1", "light")):
                lf, got, text = self.build(tmp, mod, loops, order, True)
                flags = lambda t: re.sub("flags .* xmm0", "xmm0", t)          # (a return hands no flags on)
                self.assertEqual(flags(got), flags(want), (loops, order))
                self.assertNotIn("c->eip = 0x10", text)

    def test_cycles(self):
        self.assertEqual(sorted(map(sorted, lift_a64.cycles({1: [2], 2: [3, 9], 3: [2, 4], 4: [4], 5: [1]}))), [[2, 3], [4]])


if __name__ == "__main__":
    unittest.main()
