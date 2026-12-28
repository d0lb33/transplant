"""VerifyVersionInfo of 64-bit programs compares, and agrees with the version that GetVersionExW names."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
HEAD = r'''
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#define K(name, ret, ...) static ret name(__VA_ARGS__)
static uint32_t last; static void err(uint32_t e) { last = e; }
'''
TAIL = r'''
static int is(uint32_t maj, uint32_t min, uint32_t build, uint32_t t, int c) {
    uint32_t v[71] = {284, maj, min, build, 2}; uint64_t m = 0; for (int i = 0; i < 8; i++) if (t & 1 << i) m = VerSetConditionMask(m, 1 << i, c); return VerifyVersionInfoW((uint8_t *)v, t, m); }
int main(void) {
    enum { EQ = 1, GT, GE, LT, LE };
    assert(is(6, 1, 0, 3, GE) && is(10, 0, 0, 3, GE) && is(10, 0, 0, 3, EQ) && is(6, 3, 0, 3, GT));       /* 6.3 is older, though 3 is more than 0 */
    assert(!is(6, 1, 0, 3, LE) && last == 1150 && !is(6, 1, 0, 3, EQ) && !is(11, 0, 0, 3, GE) && !is(10, 0, 0, 3, LT));
    assert(is(10, 0, 19041, 7, GE) && !is(10, 0, 22000, 7, GE) && is(10, 0, 0, 0x33, GE) && !is(0, 0, 0, 0, GE) && last == 87);
    puts("passed"); }
'''


class Version(unittest.TestCase):
    def test_it_compares(self):
        source = (ROOT / "w64/k32.c").read_text()
        start = source.index("K(VerSetConditionMask,")
        body = source[start:source.index("\n", source.index("K(VerifyVersionInfoW,", start))]
        self.assertIn("o[1] = 10; o[2] = 0; o[3] = 19045", source)
        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, "f.c").write_text(HEAD + body + TAIL)
            subprocess.run(["clang", "-w", "-fsanitize=address,undefined", f"{tmp}/f.c", "-o", f"{tmp}/f"], check=True)
            run = subprocess.run([f"{tmp}/f"], capture_output=True, text=True, timeout=30)
            self.assertEqual((run.returncode, run.stdout), (0, "passed\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
