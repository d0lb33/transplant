"""Which programs are offered AVX (runtime/arm64/x86cpu.h, a64_avx_of): only one that was made for it as a whole, since SSE is faster here."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT), str(ROOT / "tools")]
LLVM = Path(os.environ.get("LLVM_WIN", "/opt/homebrew/opt/llvm/bin"))
LINK = shutil.which(os.environ.get("LLD_LINK", "lld-link"))
try:
    from pe2mac import lift_a64
except ImportError:
    lift_a64 = None

PROGRAM = "int _fltused; static volatile double in[2], out;\n" + "".join(
    f"__attribute__((noinline)) static double f{n}(double a, double b) {{ return (a * b + {n}) / (b - a * {n + 2}) - a * a + b * {n}.5 - (a + {n}) * (b - {n}); }}\n" for n in range(100)) + \
    "int start(void) { double s = 0; " + " ".join(f"s += f{n}(in[0], in[1]);" for n in range(100)) + " out = s; return 0; }\n"


class AvxOffer(unittest.TestCase):
    def test_who_is_offered_it(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "t.c"
            src.write_text("""#include <stdio.h>
#include "x86cpu.h"
int main(void) { uint32_t some = 0, made = A64_MADE_FOR_AVX, left = A64_MADE_FOR_AVX | A64_NOVEX;
    printf("%d%d%d %d%d%d %d%d%d", a64_avx_of(some, 0), a64_avx_of(made, 0), a64_avx_of(left, 0), a64_avx_of(some, "1"), a64_avx_of(made, "1"), a64_avx_of(left, "1"),
           a64_avx_of(some, "0"), a64_avx_of(made, "0"), a64_avx_of(left, "0")); }
""")
            subprocess.run(["clang", "-w", "-DGUEST64=1", f"-I{ROOT / 'runtime/arm64'}", f"-I{ROOT / 'runtime'}", src, "-o", Path(tmp) / "t"], check=True)
            self.assertEqual(subprocess.run([Path(tmp) / "t"], capture_output=True, text=True, check=True).stdout, "010 110 000")

    @unittest.skipUnless(lift_a64 and LINK and (LLVM / "clang").exists(), "needs LLVM with lld-link, and Capstone")
    def test_what_an_image_says(self):
        for flags, says in (((), 0), (("-mavx2",), 2)):
            with tempfile.TemporaryDirectory() as tmp:
                tmp = Path(tmp)
                (tmp / "p.c").write_text(PROGRAM)
                subprocess.run([LLVM / "clang", "-target", "x86_64-pc-windows-msvc", "-O2", "-ffp-contract=off", *flags, "-c", tmp / "p.c", "-o", tmp / "p.obj"], check=True)
                subprocess.run([LINK, "/nodefaultlib", "/subsystem:console", "/entry:start", f"/out:{tmp / 'p.exe'}", tmp / "p.obj"], check=True, capture_output=True)
                (tmp / "out").mkdir()
                lift_a64.lift(str(tmp / "p.exe"), "t", str(tmp / "out"), 0x140000000)
                found = re.search(r"a64_mod64 t_mod = \{\w+, \d+u, (\d)u", (tmp / "out/t_map.c").read_text())
                self.assertEqual(int(found[1]), says, flags)


if __name__ == "__main__":
    unittest.main()
