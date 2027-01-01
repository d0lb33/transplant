#!/usr/bin/env python3
"""Random programs, translated and made for this Mac, which have to give the same numbers.

    random_code.py <work dir> [32 | 64] [seed ...]      (needs what patterns.py needs)

certify.py checks one instruction at a time. What works across many is checked here: which registers, flags and lanes are
still read, values that stay where they are around a loop, and functions that hold what comes after their calls. The
programs have loops, branches, switches, recursion, calls of each other through a table, and math with whole numbers,
floats and doubles. Nothing in them is left open by C, so both sides have one right answer."""
import os
from pathlib import Path
import random
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import patterns

KINDS = {"u": "uint32_t", "l": "uint64_t", "f": "float", "d": "double"}
HEAD = """/* made by tests/arm64/random_code.py */
#include <stdint.h>
#ifdef _WIN32
#define OUT __declspec(dllexport)
int _fltused;
void start(void) {}
#else
#define OUT
#endif
#define KEEP __attribute__((noinline))
static uint32_t gu[64], depth; static uint64_t gl[64]; static float gf[64]; static double gd[64]; static uint8_t gb[64];
static uint32_t bits_f(float x) { union { float f; uint32_t u; } v; v.f = x; return x == x ? v.u : 7; }      /* (any NaN) */
static uint64_t bits_d(double x) { union { double d; uint64_t u; } v; v.d = x; return x == x ? v.u : 7; }
static float tame_f(float x) { return x > -1e6f && x < 1e6f ? x : 1.5f; }
static double tame_d(double x) { return x > -1e9 && x < 1e9 ? x : 2.5; }
OUT uint32_t setup(uint32_t n) { uint32_t s = 12345; depth = 0;
    for (int k = 0; k < 64; k++) { s = s * 1664525u + 1013904223u; gu[k] = s >> 3; gl[k] = (uint64_t)s * s; gb[k] = (uint8_t)(s >> 9); gf[k] = (float)(int)(s >> 20) * 0.37f - 300; gd[k] = (double)(int)(s >> 12) * 0.011 - 5000; }
    return n; }
typedef uint32_t (*way)(uint32_t, uint64_t, float, double); extern const way ways[];
"""


class Made:
    def __init__(self, seed, functions=14):
        self.r, self.n = random.Random(seed), functions

    def one(self, kind, deep=0):
        """an expression"""
        r = self.r
        if deep > 3 or r.random() < .25:
            pool = [v for v in self.vars if v[0] == kind] + [f"g{kind}[{self.index()}]"]
            return r.choice(pool + ([str(r.choice([1, 2, 3, 7, 255, 65537, 2147483648, r.getrandbits(31)])) + ("u" if kind == "u" else "ull")] if kind in "ul" else [r.choice(["0.5", "1.25", "-3.0", "0.0"]) + ("f" if kind == "f" else "")]))
        a, b = self.one(kind, deep + 1), self.one(kind, deep + 1)
        if kind in "ul":
            w = 32 if kind == "u" else 64
            return r.choice([f"({a} + {b})", f"({a} - {b})", f"({a} * {b})", f"({a} ^ {b})", f"({a} & {b})", f"({a} | {b})", *(f"({KINDS[kind]})((uint32_t){a} {o} ((uint32_t){b} | 1))" for o in "/%"),
                             f"({a} << ({b} & {w - 1}))", f"({a} >> ({b} & {w - 1}))", f"({a} << {r.randrange(w)} | {b} >> {r.randrange(w)})", f"({self.test(deep)} ? {a} : {b})",
                             f"({KINDS[kind]})(int{w}_t)(int8_t){a}", f"({KINDS[kind]})((int{w}_t){a} >> {r.randrange(w)})", f"({KINDS[kind]}){self.one('l' if kind == 'u' else 'u', deep + 1)}",
                             f"({KINDS[kind]})(int32_t)tame_{'f' if kind == 'u' else 'd'}({self.one('f' if kind == 'u' else 'd', deep + 1)})", f"({KINDS[kind]})__builtin_bswap32((uint32_t){a})"])
        return r.choice([f"({a} + {b})", f"({a} - {b})", f"({a} * {b})", f"({a} / ({b} * {b} + 1))", f"({self.test(deep)} ? {a} : {b})", f"({KINDS[kind]})(int32_t){self.one('u', deep + 1)}",
                         f"({KINDS[kind]})tame_{'d' if kind == 'f' else 'f'}({self.one('d' if kind == 'f' else 'f', deep + 1)})", f"__builtin_sqrt{'f' if kind == 'f' else ''}({a} * {a})"])

    def index(self):
        return self.r.choice([str(self.r.randrange(64)), f"({self.r.choice([v for v in self.vars if v[0] == 'u'])} & 63)"])

    def test(self, deep=0):
        kind, r = self.r.choice("uulfd"), self.r
        a, b = self.one(kind, deep + 1), self.one(kind, deep + 1)
        if kind in "ul" and r.random() < .5:
            a, b = (f"(int{32 if kind == 'u' else 64}_t){x}" for x in (a, b))
        return f"({a} {r.choice(['<', '<=', '>', '>=', '==', '!='])} {b})"

    def call(self):
        args = ", ".join(self.one(k, 2) for k in "ulfd")
        return f"ways[{self.one('u', 2)} % {self.n}]({args})" if self.r.random() < .3 else f"fn{self.r.randrange(self.n)}({args})"

    def some(self, deep, loops):
        """statements"""
        r, out, pad = self.r, [], "    " * (deep + 1)
        for _ in range(r.randint(2, 4)):
            k = r.choice("ulfd")
            v = r.choice([v for v in self.vars if v[0] == k and v[1] != "i"])
            tame = f"tame_{k}" if k in "fd" else ""
            what = r.random()
            if what < .4 or deep > 3:
                out.append(f"{v} = {tame}({self.one(k)});")
            elif what < .52:
                out.append(f"g{k}[{self.index()}] = {tame}({self.one(k)});")
            elif what < .56:
                out.append(f"gb[{self.index()}] += (uint8_t){self.one('u')}; u0 ^= gb[{self.index()}];")
            elif what < .68:
                out.append(f"u{r.randrange(3)} += {self.call()};")
            elif what < .82:
                out.append(f"if {self.test()} {{\n{self.some(deep + 1, loops)}{pad}}}" + (f" else {{\n{self.some(deep + 1, loops)}{pad}}}" if r.random() < .5 else ""))
            elif what < .9 and loops < 2:
                i = f"ui{loops}"
                self.vars.append(i)
                out.append(f"for (uint32_t {i} = 0; {i} < {r.randint(1, 6)}; {i}++) {{\n{self.some(deep + 1, loops + 1)}{pad}" + (f"    if {self.test()} {r.choice(['break', 'continue'])};\n{pad}" if r.random() < .5 else "") + "}")
                self.vars.remove(i)
            else:
                out.append(f"switch ({self.one('u')} % {r.randint(5, 7)}) {{\n" + "".join(f"{pad}case {k}: {{\n{self.some(deep + 2, loops)}{pad}}}{' break;' if r.random() < .8 else ''}\n" for k in range(5)) + pad + "}")
        return "".join(f"{pad}{line}\n" for line in out)

    def text(self):
        out = [HEAD] + [f"KEEP uint32_t fn{k}(uint32_t, uint64_t, float, double);\n" for k in range(self.n)]
        out.append("const way ways[] = {" + ", ".join(f"fn{k}" for k in range(self.n)) + "};\nstatic uint32_t left;\n")
        for k in range(self.n):
            self.vars = ["u0", "u1", "u2", "l0", "l1", "f0", "f1", "d0", "d1"]
            out.append(f"KEEP uint32_t fn{k}(uint32_t u0, uint64_t l0, float f0, double d0) {{\n    if (!left || depth > 12) return u0 ^ (uint32_t)l0;\n    left--; depth++; f0 = tame_f(f0); d0 = tame_d(d0);\n"
                       f"    uint32_t u1 = u0 * 3, u2 = 1; uint64_t l1 = l0 + 9; float f1 = f0 * 0.5f; double d1 = d0 + 1;\n{self.some(0, 0)}"
                       "    depth--; l0 ^= l1 * 31 ^ bits_d(d0) ^ bits_d(d1) * 7; return u0 ^ u1 * 5 ^ u2 * 17 ^ (uint32_t)(l0 ^ l0 >> 32) ^ bits_f(f0) ^ bits_f(f1) * 3;\n}\n")
        for k in range(self.n):
            out.append(f"OUT uint32_t run{k}(uint32_t n) {{ uint32_t h = 0; for (uint32_t k = 0; k < n; k++) {{ left = 400; depth = 0; h = h * 31 + fn{k}(k * 77, gl[k & 63], gf[k & 63], gd[k & 63]); }}\n"
                       "    for (int k = 0; k < 64; k++) h = h * 33 ^ gu[k] ^ gb[k] ^ bits_f(gf[k]) ^ (uint32_t)bits_d(gd[k]) ^ (uint32_t)(gl[k] >> 9); return h; }\n")
        return "".join(out) + "#define KERNELS(X) " + " ".join(f"X(run{k})" for k in range(self.n)) + "\n"


def check(work, bits, seed):
    """what differs, one line each"""
    here = Path(work) / f"{bits}-{seed}"
    here.mkdir(parents=True, exist_ok=True)
    source = here / "program.c"
    source.write_text(Made(seed).text())
    os.environ["ONCE"] = "1"
    native, guest = patterns.both(here, bits, source, level=["-O2", "-O1", "-Os"][seed % 3])
    return [f"{bits}-bit seed {seed} {n}: {said} is {guest[n][0]}" for n, (said, _) in native.items() if guest[n][0] != said]


if __name__ == "__main__":
    which = [int(a) for a in sys.argv[2:] if a in ("32", "64")] or [64, 32]
    seeds = [int(a) for a in sys.argv[2:] if a not in ("32", "64")] or range(4)
    wrong = [line for bits in which for seed in seeds for line in check(Path(sys.argv[1]).resolve(), bits, seed)]
    print("\n".join(wrong) or f"{len(list(seeds)) * len(which)} programs are the same")
    sys.exit(bool(wrong))
