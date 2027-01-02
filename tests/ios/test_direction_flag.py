"""The state saved for an exception has the direction flag as the program set it (w64/a64glue.c to_ctx).

A call does not bring the flags of its caller (runtime/arm64/pinned.h, A64_BL), so in a function of Windows, such as
RaiseException, what they are made from can be anything. The saved state has all flags in one number. A bit of that in the
place of the direction flag makes every later fill and copy of the thread go backwards, once a handler has gone on from there."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
# every kind of operation the flags can come from, and every single bit in each of its operands
HARNESS = """
#include <stdio.h>
#include <string.h>
#include "x86cpu.h"
TO_CTX
int main(void) {
    static cpu_t c; static _Alignas(16) uint8_t x[0x4d0]; int wrong = 0;
    for (uint32_t op = 0; op < 64; op++) for (int bit = -1; bit < 64; bit++) for (uint32_t df = 0; df < 2; df++) {
        uint64_t v = bit < 0 ? ~0ull : 1ull << bit; memset(&c, 0, sizeof c);
        c.fop = op; c.fres = c.fa = c.fb = v; c.fcf = (uint32_t)v; c.df = df;
        to_ctx(&c, x, 0, 0); uint32_t fl = *(uint32_t *)(x + 0x44);
        if ((fl & ~FL_ARITH) != (0x202u | df << 10) && !wrong++) printf("%08x, direction flag %u\\n", fl, df); }
    printf("%d wrong", wrong); }
"""


class DirectionFlag(unittest.TestCase):
    def test_flags_that_a_call_left_do_not_set_it(self):
        saved = re.search(r"#define CTX_REG.*?^static void to_ctx\(.*?^\}\n", (ROOT / "w64/a64glue.c").read_text(), re.M | re.S)[0]
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "main.c"
            src.write_text(HARNESS.replace("TO_CTX", saved))
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-w", "-fno-strict-aliasing", "-DGUEST64=1", f"-I{ROOT / 'runtime/arm64'}",
                            f"-I{ROOT / 'runtime'}", src, "-o", Path(tmp) / "run"], check=True)
            run = subprocess.run([Path(tmp) / "run"], capture_output=True, text=True, timeout=30)
        self.assertEqual((run.returncode, run.stdout), (0, "0 wrong"), run.stderr)


if __name__ == "__main__":
    unittest.main()
