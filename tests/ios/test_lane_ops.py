"""Packed instructions that Apple's chips have one or a few of their own for: pshufb, packs, blends by a mask, psadbw and movmsk.

Written as a loop over the lanes, the compiler made up to 145 instructions of one (pe2mac/lift_a64.py: tops, pack, blendv).
tests/arm64/certify.py compares every form with an x86 processor; here are the results in Python, and the size of the code."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import random
import struct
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

BASE = 0x140000000
HARNESS = """
#include <stdio.h>
#include <stdlib.h>
#include "t.h"
void a64_go(cpu_t *c) {}
void a64_spin(cpu_t *c) {}
void a64_safepoint(cpu_t *c) {}
void a64_unimpl(cpu_t *c, greg_t a, const char *w) { fprintf(stderr, "not lifted: %s\\n", w); exit(4); }
void a64_trap(cpu_t *c, greg_t a, int k) { exit(5); }
STARTS
int main(void) {
    static cpu_t c; static uint64_t stack[64]; static _Alignas(16) uint8_t in[48], out[16];
    while (fread(in, 1, 48, stdin) == 48) for (int k = 0; k < sizeof f / sizeof *f; k++) {
        c.mxcsr = 0x1f80; c.r[4] = (uint64_t)&stack[32]; c.r[7] = (uint64_t)in; c.r[6] = (uint64_t)out; f[k](&c); fwrite(out, 1, 16, stdout); }
}
"""


def lanes(b, f): return struct.unpack("<" + f, b)
def held(v, lo, hi): return max(lo, min(hi, v))
def blend(n): return lambda d, s, m: b"".join((s if m[i + n - 1] & 128 else d)[i:i + n] for i in range(0, 16, n))
def tops(n): return lambda d, s, m: struct.pack("<2Q", sum((d[i + n - 1] >> 7) << i // n for i in range(0, 16, n)), 0)
def pack(f, to, lo, hi): return lambda d, s, m: struct.pack("<" + to, *(held(v, lo, hi) for v in lanes(d, f) + lanes(s, f)))


OPS = {     # the instruction, its result for (xmm1, xmm2, xmm0), and the most instructions it may take
    "pshufb xmm1, xmm2": (lambda d, s, m: bytes(0 if i & 128 else d[i & 15] for i in s), 6),
    "packssdw xmm1, xmm2": (pack("4i", "8h", -32768, 32767), 6),
    "packusdw xmm1, xmm2": (pack("4i", "8H", 0, 65535), 6),
    "packsswb xmm1, xmm2": (pack("8h", "16b", -128, 127), 6),
    "packuswb xmm1, xmm2": (pack("8h", "16B", 0, 255), 6),
    "pblendvb xmm1, xmm2, xmm0": (blend(1), 6),
    "blendvps xmm1, xmm2, xmm0": (blend(4), 6),
    "blendvpd xmm1, xmm2, xmm0": (blend(8), 6),
    "psadbw xmm1, xmm2": (lambda d, s, m: struct.pack("<2Q", *(sum(abs(a - b) for a, b in zip(d[i:i + 8], s[i:i + 8])) for i in (0, 8))), 6),
    "pmovmskb eax, xmm1": (tops(1), 11),
    "movmskps eax, xmm1": (tops(4), 11),
    "movmskpd eax, xmm1": (tops(8), 11),
}


@unittest.skipUnless(capstone, "needs capstone")
class LaneOps(unittest.TestCase):
    def test_results_and_size(self):
        rnd = random.Random(1); edge = [0, 1, 0x7f, 0x80, 0xff, 0x8f, 0x0f]
        data = [bytes(rnd.choice(edge) if t % 2 else rnd.randrange(256) for _ in range(48)) for t in range(400)]
        rows = [*OPS, "nop"]; code = ""
        for k, op in enumerate(rows):
            end = "movd xmm1, eax\n" if " eax" in op else ""
            code += (".p2align 4\nmovdqu xmm1, [rdi]\nmovdqu xmm2, [rdi + 16]\nmovdqu xmm0, [rdi + 32]\n" + op + "\n" + end + "movdqu [rsi], xmm1\nret\n.p2align 6\n")
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "t.s").write_text(f".intel_syntax noprefix\n.text\n{code}")
            subprocess.run(["clang", "-target", "x86_64-apple-macos11", "-c", tmp / "t.s", "-o", tmp / "t.o"], check=True)
            subprocess.run(["xcrun", "segedit", tmp / "t.o", "-extract", "__TEXT", "__text", tmp / "t.bin"], check=True)
            image = (tmp / "t.bin").read_bytes()

            class Module:
                cs = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_64)
                cs.detail = True
                pe, import_targets = type("PE", (), {"base": BASE, "img": image}), ()
                entries = {64 * k for k in range(len(rows))}
            Module.insns = {i.address - BASE: i for i in Module.cs.disasm(image, BASE)}
            lf = lift_a64.Lifter(Module(), 64)
            files = lf.emit("t", str(tmp / "out"))
            self.assertFalse(lf.unimpl)
            names = [lf.B(64 * k) for k in range(len(rows))]
            (tmp / "main.c").write_text(HARNESS.replace("STARTS", "".join(f"void {n}(cpu_t *c);\n" for n in names) + f"static void (*const f[])(cpu_t *) = {{{', '.join(names)}}};"))
            flags = ["clang", "-arch", "arm64", "-O2", "-w", "-fno-strict-aliasing", f"-I{tmp / 'out'}", f"-I{ROOT / 'runtime/arm64'}"]
            subprocess.run([*flags, tmp / "main.c", *files, "-o", tmp / "run"], check=True)
            r = subprocess.run([tmp / "run"], input=b"".join(data), capture_output=True, timeout=30)
            self.assertEqual(r.returncode, 0, r.stderr)
            for t, b in enumerate(data):
                for k, (op, (want, _)) in enumerate(OPS.items()):
                    at = 16 * (t * len(rows) + k)
                    self.assertEqual(r.stdout[at:at + 16], want(b[:16], b[16:32], b[32:]), f"{op} of {b.hex()}")
            size, name = {}, None
            for line in subprocess.run(["otool", "-tv", tmp / "run"], capture_output=True, text=True, check=True).stdout.splitlines():
                if line.startswith("_"): name = line[1:-1]; size[name] = 0
                elif name and line[:8].strip(): size[name] += 1
            for op, n in zip(OPS, names):
                with self.subTest(op=op): self.assertLessEqual(size[n] - size[names[-1]], OPS[op][1])


if __name__ == "__main__":
    unittest.main()
