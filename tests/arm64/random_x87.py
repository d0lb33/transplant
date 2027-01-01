#!/usr/bin/env python3
"""Random x87 code of many functions, loops, branches and calls, translated to 32-bit ARM64 code and compared.

    random_x87.py <work dir> [seed ...]      (needs what patterns.py needs, and Rosetta)

The translator keeps the x87 registers in locals of a function where it can work out where the top of the stack is
(Lifter.x87_plan), which certify.py, one instruction at a time, hardly sees. An even seed gives code as a compiler could
write it, which runs as x86 code too (Rosetta): the stack, its tags, the top, C0, C2, C3 and what was stored must be the
same. An odd seed gives wild code, which also reads empty registers, goes over the top, meets with the stack at two
depths, frees registers and saves and replaces the whole state. That and every even one must leave exactly the same state,
what is in empty registers included, as the translation that keeps nothing in locals (DAISY_A64_X87=0)."""
import os
from pathlib import Path
import random
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import patterns

DATA = """/* made by tests/arm64/random_x87.py */
#include <stdint.h>
#ifdef _WIN32
#define OUT __declspec(dllexport)
int _fltused;
void start(void) {}
#else
#define OUT
#endif
__attribute__((aligned(16))) uint64_t gd[32]; uint32_t gf[32], gi[32]; uint64_t gl[16]; uint16_t gh[32], gcw[4]; uint32_t left[256]; __attribute__((aligned(16))) uint8_t room[512];
typedef struct { uint32_t cw, sw, tw, more[4]; uint8_t st[8][10]; } state; state now;
static uint64_t d(double x) { union { double d; uint64_t u; } v; v.d = x; return v.u; }
static uint32_t f(float x) { union { float f; uint32_t u; } v; v.f = x; return v.u; }
OUT uint32_t setup(uint32_t n) { uint32_t s = 99 + n * 7;
    for (int k = 0; k < 32; k++) { s = s * 1664525u + 1013904223u; double x = (1 + (s >> 12) / 1048576.0) * (s & 64 ? .5 : 1) * (s & 256 ? -1 : 1);
        gd[k] = d(x); gf[k] = f((float)(x * 1.25)); gi[k] = (s >> 20) - 2000; gh[k] = s >> 16; gl[k & 15] = (int64_t)(int32_t)s; }
    gd[16] = d(0); gd[17] = 1ull << 63; gd[18] = 0x7ffull << 52; gd[19] = 0xfffull << 52; gd[20] = 0x7ff8000000001234ull; gd[21] = 0xfffc000000000077ull; gd[22] = 0x7ff0000000000001ull; gd[23] = d(1e30);
    gf[16] = 0; gf[17] = 1u << 31; gf[18] = 0x7f800000; gf[19] = 0x7fc00123; gf[20] = 0x7f800001; gf[21] = f(3e30f);
    gcw[0] = 0x27f; gcw[1] = 0x67f; gcw[2] = 0xa7f; gcw[3] = 0xe7f; for (int k = 0; k < 512; k++) room[k] = 0; return 0; }
static uint32_t h; static void mix(const void *p, int n) { const uint8_t *b = p; for (int k = 0; k < n; k++) h = (h ^ b[k]) * 16777619u; }
"""
RUN = """
OUT uint32_t run%d(uint32_t n) { h = 2166136261u;
    for (uint32_t k = 0; k < n; k++) { setup(k & 7); uint32_t a = k * 40503u + 7;
        __asm__ volatile("fninit\\n\\tfldcw _gcw%s\\n\\tfldl 24+_gd%s\\n\\tfldl 40+_gd%s\\n\\tfldl 48+_gd%s\\n\\tcall _fn%d\\n\\tfnsave _now%s" : "+d"(a) : : "eax", "ecx", "memory", "cc");
        int top = now.sw >> 11 & 7; uint32_t sw = now.sw & %s, tw = now.tw & 0xffff; mix(&a, 4); mix(&sw, 4);
        for (int r = 0; r < 8; r++) { int empty = (tw >> 2 * r & 3) == 3; mix(&empty, 4); if (!empty || %d) mix(now.st[(r - top) & 7], 10); }
        mix(gd, sizeof gd); mix(gf, sizeof gf); mix(gi, sizeof gi); mix(gl, sizeof gl); mix(gh, sizeof gh); mix(room, 512); }
    return h; }
"""
CC = ["b", "e", "be", "u", "nb", "ne", "nbe", "nu"]


class Made:
    """the functions, as text with {name + offset} for what is in memory"""
    def __init__(self, seed, functions=12):
        self.r, self.n, self.wild = random.Random(seed), functions, seed & 1
        self.labels = self.loops = 0

    def at(self, name, size, count):
        word = {2: "word", 4: "dword", 8: "qword"}[size]
        return f"{word} ptr {{{name}+{size * self.r.randrange(count)}}}"

    def label(self):
        self.labels += 1
        return f"L{self.labels}_"

    def dice(self):
        return ["imul edx, edx, 1103515245", "add edx, 12345", f"test edx, {1 << self.r.randrange(8, 31)}"]

    def real(self):
        return self.at("gd", 8, 24) if self.r.random() < .5 else self.at("gf", 4, 22)

    def near(self):
        """numbers from .5 to 2, by which a product does not grow past what a double holds"""
        return self.at("gd", 8, 16)

    def small(self):
        """(a number of any size into the range of a float, which every later product leaves in the range of a double)"""
        return ["fstp dword ptr {gf+124}", "fld dword ptr {gf+124}"]

    def reg(self, have, least=0):
        return f"st({self.r.randint(least, 7 if self.wild and self.r.random() < .1 else max(least, have - 1))})"

    def one(self, have):
        """(instructions, how many values the stack has after them), with have values on it, two or more"""
        r = self.r; what = r.random(); room = have < 6
        if what < .2 and room: return [r.choice([f"fld {self.real()}", f"fld {self.reg(have)}", "fld1", "fldz", f"fild {self.at('gi', 4, 31)}", f"fild {self.at('gh', 2, 31)}", f"fild {self.at('gl', 8, 15)}"])], have + 1
        if what < .3 and have > 2: return [f"fstp {r.choice([self.at('gd', 8, 16), self.at('gf', 4, 16), self.reg(have)])}"], have - 1
        if what < .36: return [f"fst {r.choice([self.at('gd', 8, 16), self.at('gf', 4, 16), self.reg(have, 1)])}"], have
        if what < .42: return [f"fxch {self.reg(have, 1)}"], have
        if what < .54: return [f"f{r.choice(['add', 'sub', 'subr'])} {r.choice([self.real(), 'st(0), ' + self.reg(have), self.reg(have, 1) + ', st(0)'])}"], have
        if what < .6: return [f"f{r.choice(['mul', 'div', 'divr'])} {self.near()}"] + self.small(), have
        if what < .66: return [f"f{r.choice(['mul', 'div', 'divr'])} st(0), {self.reg(have)}"] + self.small(), have
        if what < .72 and have > 2: return [f"f{r.choice(['add', 'sub', 'subr'])}p {self.reg(have, 1)}, st(0)"], have - 1
        if what < .74 and have > 2: return ["fmulp st(1), st(0)"] + self.small(), have - 1
        if what < .77: return [f"fi{r.choice(['add', 'sub', 'subr'])} {r.choice([self.at('gi', 4, 31), self.at('gh', 2, 31)])}"], have
        if what < .82: return [r.choice(["fchs", "fabs", "fsqrt", "frndint", "fxam", "ftst"])], have
        if what < .86:
            pop = have > 2 and r.random() < .5
            return [f"{r.choice(['fist', 'fistp']) if pop else 'fist'} {r.choice([self.at('gi', 4, 31), self.at('gh', 2, 31)])}"], have
        if what < .88:                          # (a compiler sets another rounding around a conversion; sums and products always round to the nearest here)
            return [f"fldcw {self.at('gcw', 2, 4)}"] + ([r.choice([f"fist {self.at('gi', 4, 31)}", "frndint"]), "fldcw word ptr {gcw+0}"] if not self.wild else []), have
        if what < .91: return self.dice() + [f"fcmov{r.choice(CC)} st(0), {self.reg(have)}"], have
        if what < .93: return [r.choice(["fprem", "fprem1"])], have
        if what < .94 and room: return ["fxtract"], have + 1
        if what < .96: return ["fnstsw ax", "and eax, 0x4500" if not self.wild else "nop", "add edx, eax"], have
        if not self.wild: return ["fscale"] + self.small() if r.random() < .2 else ["fnclex"], have
        return [r.choice(["fincstp", "fdecstp", f"ffree {self.reg(have)}", "fsin", "fcos", "fsincos", "fptan", "fpatan", "fyl2x", "f2xm1", "fldpi", "fldl2e", "fcompp", "fnstcw word ptr {gh+62}",
                          "fld tbyte ptr {room+32}", "fstp tbyte ptr {room+32}"] + ["fninit", "fnstenv {room+64}", "fnsave {room+128}", "frstor {room+128}", "fxsave {room}"] * (r.random() < .15))], have

    def some(self, have, goal, deep, k):
        """statements that leave goal values of have"""
        r, out = self.r, []
        for _ in range(r.randint(2, 7)):
            what = r.random()
            if what < .72 or deep > 2:
                lines, now = self.one(have)
                if lines[0].startswith("fistp"): now -= 1
                out += lines; have = now
            elif what < .84:
                other, end, then = self.label(), self.label(), min(6, max(2, have + r.choice([-1, 0, 0, 1])))
                out += self.test(have) + [f"j{r.choice(['b', 'e', 'be', 'p', 'nb', 'ne', 'nbe', 'np'])} {other}"] + self.some(have, then, deep + 1, k)
                if self.wild and r.random() < .15: out.append(r.choice(["fld1", "fstp st(0)"]))
                out += [f"jmp {end}", f"{other}:"] + self.some(have, then, deep + 1, k) + [f"{end}:"]; have = then
            elif what < .92 and self.loops < 250:
                n, top, end = self.loops, self.label(), self.label(); self.loops += 1
                out.append(f"mov dword ptr {{left+{4 * n}}}, {r.randint(1, 4)}")
                body = self.some(have, have, deep + 1, k)
                if r.random() < .5: out += [f"{top}:"] + body       # the test at the end; with a call in front of it, which comes back to where the function starts
                else: out += [f"jmp {end}", f"{top}:"] + body + (self.call(k) if self.may(have, k) else []) + [f"{end}:"]
                out += [f"sub dword ptr {{left+{4 * n}}}, 1", f"jns {top}"]
            elif self.may(have, k): out += self.call(k)
        while have > goal: out.append(r.choice(["fstp st(0)", "fstp st(1)", "faddp st(1), st(0)"])); have -= 1
        while have < goal: out.append(r.choice(["fld1", "fldz", "fld st(1)"])); have += 1
        return out

    def may(self, have, k):
        """(a function finds three values)"""
        return k + 1 < self.n and (have == 3 or (self.wild and have < 5))

    def call(self, k):
        """(every function leaves as many values as it finds, one more, which goes again here, or one less)"""
        to = self.r.randrange(k + 1, self.n)
        return [f"call _fn{to}"] + {1: [self.r.choice(["fstp st(1)", "faddp st(1), st(0)", f"fstp {self.at('gd', 8, 16)}"])], 0: [], -1: ["fld1"]}[self.gives(to)]

    def gives(self, k): return (1, 0, -1)[k % 3]

    def test(self, have):
        r = self.r; what = r.random()
        if what < .3: return self.dice()
        if what < .6: return [f"fcomi st(0), {self.reg(have)}" if r.random() < .5 else f"fucomi st(0), {self.reg(have)}"]
        if what < .8: return [f"fcom {r.choice([self.real(), self.reg(have)])}", "fnstsw ax", "sahf"]
        return [f"fcom {self.real()}", "fnstsw ax", f"test ah, {r.choice([1, 5, 0x41, 0x44, 0x45])}"]

    def text(self, bits):
        rip = "rip+" if bits == 64 else ""
        where = {n: n for n in ("gd", "gf", "gi", "gl", "gh", "gcw", "left", "room")}
        out = [DATA, '__asm__(".intel_syntax noprefix\\n.text\\n"\n']
        for k, lines in enumerate(self.body):
            for n in where: lines = [ln.replace("{" + n + "+", f"[{rip}_{n}+").replace("{" + n + "}", f"[{rip}_{n}]") for ln in lines]
            out.append(f'".globl _fn{k}\\n.p2align 4\\n_fn{k}:\\n"\n' + "".join(f'"{ln.replace("}", "]")}\\n"\n' for ln in lines))
        out.append('".att_syntax\\n");\n')
        rel = "(%%rip)" if bits == 64 else ""
        for k in range(self.n):
            for name, seen, empty in ((k, "0x7d00", 0), (100 + k, "0xffff", 1)):
                out.append(RUN % (name, rel, rel, rel, rel, k, rel, seen, empty))
        return "".join(out) + "#define KERNELS(X) " + " ".join(f"X(run{h + k})" for k in range(self.n) for h in (0, 100)) + "\n"

    def make(self):
        self.body = [self.some(3, 3 + self.gives(k), 0, k) + ["ret"] for k in range(self.n)]
        # a loop whose call comes back to where its function starts: what the call left on the stack is what the next round has
        self.body.append(["xor eax, eax", f"fsub {self.near()}", "fxch st(1)", "ret"])
        self.body[0] = ["mov dword ptr {left+1016}, 3", "jmp again_", "round_:", f"fadd {self.near()}", "fst dword ptr {gf+88}", "fxch st(2)", f"call _fn{self.n}", "again_:",
                        "fst qword ptr {gd+232}", "sub dword ptr {left+1016}, 1", "jns round_",
                        "fld qword ptr {gd+184}", "fchs", "fld1", "fchs", "fscale", "fstp qword ptr {gd+240}", "fstp st(0)"] + self.body[0]      # (-1 * 2**-1e30 is -0)
        return self


def check(work, seed):
    """what differs, one line each"""
    made, said = Made(seed).make(), {}
    os.environ["ONCE"] = "1"
    for way in ("1", "0"):
        here = Path(work) / f"{seed}-{way}"
        here.mkdir(parents=True, exist_ok=True)
        (here / "program.c").write_text(made.text(32))
        os.environ["DAISY_A64_X87"] = way
        said[way] = patterns.guest(here, 32, here / "program.c")
    out = [f"seed {seed} {n}: {a} is {said['0'][n][0]} without locals" for n, (a, _) in said["1"].items() if said["0"][n][0] != a]
    if not made.wild:
        (here / "x86.c").write_text(made.text(64) + patterns.NATIVE.split("\n", 2)[2])
        patterns.run("clang", "-arch", "x86_64", "-O1", "-w", "-Wl,-no_pie", f"-I{here}", here / "x86.c", "-o", here / "x86")
        x86 = patterns.said(here / "x86")
        out += [f"seed {seed} {n}: {a} is {x86[n][0]} as x86 code" for n, (a, _) in said["1"].items() if int(n[3:]) < 100 and x86[n][0] != a]
    return out


if __name__ == "__main__":
    seeds = [int(a) for a in sys.argv[2:]] or range(6)
    wrong = [line for seed in seeds for line in check(Path(sys.argv[1]).resolve(), seed)]
    print("\n".join(wrong) or f"{len(list(seeds))} programs are the same")
    sys.exit(bool(wrong))
