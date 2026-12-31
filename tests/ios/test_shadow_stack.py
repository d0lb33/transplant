"""Reading the shadow stack pointer (rdsspd, rdsspq) does nothing, as on a processor without one (pe2mac/lift_a64.py).

longjmp of Microsoft's C library puts 0 in a register, reads into it, and calls the unwinder if it is no longer 0."""
import sandbox  # noqa: F401  first: no test uses a person's folders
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

BASE = 0x140000000
CODE = """
    mov r10, 7
    xor r10, r10
    rdsspq r10
    test r10, r10
    jne 2f
    mov rax, 0x1122334455667788
    rdsspd eax
    ret
2:  mov eax, 1
    ret
"""
HARNESS = """
#include <stdio.h>
#include <stdlib.h>
#include "t.h"
void START(cpu_t *c);
void a64_go(cpu_t *c) {}
void a64_spin(cpu_t *c) {}
void a64_safepoint(cpu_t *c) {}
void a64_unimpl(cpu_t *c, greg_t a, const char *w) { fprintf(stderr, "not lifted: %s\\n", w); exit(4); }
void a64_trap(cpu_t *c, greg_t a, int k) { exit(5); }
int main(void) { static cpu_t c; static uint64_t stack[64]; c.mxcsr = 0x1f80; c.r[4] = (uint64_t)&stack[32]; START(&c); printf("%llx %llx", c.r[0], c.r[10]); }
"""


@unittest.skipUnless(capstone, "needs capstone")
class ShadowStack(unittest.TestCase):
    def test_reading_it_changes_nothing(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "t.s").write_text(f".intel_syntax noprefix\n.text\n{CODE}")
            subprocess.run(["clang", "-target", "x86_64-apple-macos11", "-c", tmp / "t.s", "-o", tmp / "t.o"], check=True)
            subprocess.run(["xcrun", "segedit", tmp / "t.o", "-extract", "__TEXT", "__text", tmp / "t.bin"], check=True)
            code = (tmp / "t.bin").read_bytes()

            class Module:
                cs = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_64)
                cs.detail = True
                pe, import_targets = type("PE", (), {"base": BASE, "img": code}), ()
                entries = {0}
            Module.insns = {i.address - BASE: i for i in Module.cs.disasm(code, BASE)}
            self.assertEqual([i.mnemonic for i in Module.insns.values() if i.mnemonic.startswith("rdssp")], ["rdsspq", "rdsspd"])
            lf = lift_a64.Lifter(Module(), 64)
            files = lf.emit("t", str(tmp / "out"))
            self.assertFalse(lf.unimpl)
            (tmp / "main.c").write_text(HARNESS)
            subprocess.run(["clang", "-arch", "arm64", "-O2", "-w", "-fno-strict-aliasing", f"-I{tmp / 'out'}", f"-I{ROOT / 'runtime/arm64'}",
                            f"-DSTART={lf.B(0)}", tmp / "main.c", *files, "-o", tmp / "run"], check=True)
            run = subprocess.run([tmp / "run"], capture_output=True, text=True, timeout=30)
            self.assertEqual((run.returncode, run.stdout), (0, "1122334455667788 0"), run.stderr)


if __name__ == "__main__":
    unittest.main()
