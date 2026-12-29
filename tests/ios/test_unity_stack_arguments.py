"""Small arguments on the stack between Unity's scripts and a Windows engine (tools/unity.py, tools/unity_gen.py).

Apple's arm64 convention packs the arguments after the eighth by size: a bool takes one byte and an int four. Windows
gives each eight bytes. A thunk that takes every integer as 64 bits reads parts of the next arguments."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import pathlib
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import unity_gen

BURST = "Engine.Loader/Work_0000156F$PostfixBurstDelegate"
SHAPE = "v(iiiiiiiibwiwi)"   # a bool, an int, an object, an int and an object after eight registers
DRIVER = r"""
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "w64.h"
const void *unity_icall_bind(const char *, const void *);
const void *unity_ftnptr_to_native(const char *, const void *);
const void *unity_ftnptr_from_native(const char *, const void *);
static uint64_t seen[32], answer, last; static int count;
uint64_t a64_call64(uint64_t f, int n, const uint64_t *v) { last = f; count = n; memcpy(seen, v, 8 * n); return answer; }
double a64_fault_x0(void) { return 0; }
uint8_t *w64_teb(void) { static uint8_t block[256]; return block; }
void *a64_cbm(void *p, unsigned mask) { return p; }
typedef void (*scripts)(void *, int, void *, void *, void *, int, void *, int, bool, int, void *, int, void *);
#define P(n) ((void *)0x11112222333344##n)
static int right(void) {
    return count == 13 && (uint8_t)seen[8] == 1 && (int32_t)seen[9] == -7 && seen[10] == (uint64_t)P(55) &&
           (int32_t)seen[11] == 9 && seen[12] == (uint64_t)P(66);
}
void unity_burst_method(uint64_t object, char *out, size_t size) { snprintf(out, size, "%s", (const char *)object); }
static int back;
static void callback(void *a, int b, void *c, void *d, void *e, int f, void *g, int h, bool i, int j, void *k, int l, void *m) {
    back = i && j == -7 && k == P(55) && l == 9 && m == P(66);
}
int main(void) {
    scripts call = (scripts)unity_icall_bind("Engine.Draw::Indirect", (void *)0x1000);
    call(0, 1, 0, 0, 0, 2, 0, 3, true, -7, P(55), 9, P(66));
    if (!right()) { puts("internal call"); return 1; }
    memset(seen, 0, sizeof seen);
    call = (scripts)unity_ftnptr_from_native("Engine.Callback", (void *)0x2000);
    call(0, 1, 0, 0, 0, 2, 0, 3, true, -7, P(55), 9, P(66));
    if (!right()) { puts("function pointer"); return 2; }
    /* Windows code leaves anything above a small argument in its eight bytes */
    uint64_t dirt = 0xabcdef0100000000ull;
    void (*native)(uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t) =
        unity_ftnptr_to_native("Engine.Callback", (void *)callback);
    native(0, 1, 0, 0, 0, 2, 0, 3, dirt | 1, dirt | (uint32_t)-7, (uint64_t)P(55), dirt | 9, (uint64_t)P(66));
    if (!back) { puts("callback"); return 3; }
    /* Burst: the method, then its address by number. The thunks run no Windows code here, so that address is 0x3000 */
    uint64_t (*compile)(const char *, uint64_t) = unity_icall_bind(COMPILE, (void *)0x4000);
    uint64_t (*address)(uint64_t) = unity_icall_bind(GET, (void *)0x5000);
    answer = 7; compile("Engine.Loader::Work", 0);
    answer = 0x3000; call = (scripts)address(7); answer = 0;
    if ((uint64_t)call == 0x3000) { puts("Burst entry"); return 4; }
    memset(seen, 0, sizeof seen);
    call(0, 1, 0, 0, 0, 2, 0, 3, true, -7, P(55), 9, P(66));
    if (!right() || last != 0x3000) { puts("Burst call"); return 5; }
    answer = 8; compile("Engine.Loader::Other", 0);
    answer = 0x3000;
    if (address(8) != 0x3000 || address(7) != 0x3000) { puts("another Burst method"); return 6; }
    return 0;
}
"""


class StackArguments(unittest.TestCase):
    def test_small_arguments_keep_their_places_both_ways(self):
        with tempfile.TemporaryDirectory() as home:
            home = pathlib.Path(home)
            text, report = unity_gen.thunks_c([("Engine.Draw::Indirect", SHAPE), (unity_gen.BURST_COMPILE, "i(ii)"), (unity_gen.BURST_GET, "i(i)")], [],
                                               delegates=[("Engine.Callback", SHAPE), (BURST, SHAPE)])
            self.assertEqual((report["burst_long"], report["burst_overloads"]), (1, []))
            self.assertEqual(report["icalls_undecidable"], [])
            (home / "thunks.c").write_text(text)
            (home / "driver.c").write_text(DRIVER)
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-Wno-everything", f'-DCOMPILE="{unity_gen.BURST_COMPILE}"', f'-DGET="{unity_gen.BURST_GET}"', f"-I{ROOT / 'w64'}", f"-I{ROOT / 'runtime/arm64'}",
                            "-o", home / "t", home / "driver.c", home / "thunks.c"], check=True)
            done = subprocess.run([home / "t"], capture_output=True, text=True)
            self.assertEqual(done.returncode, 0, done.stdout + done.stderr)

    def test_overloads_that_differ_are_not_guessed(self):
        types = {"A.B/F_00000001$PostfixBurstDelegate": (0, SHAPE), "A.B/F_00000002$PostfixBurstDelegate": (1, "v(iiiiiiiiii)"),
                 "A.B/Short_00000003$PostfixBurstDelegate": (2, "v(ii)"), "A.B/G_00000004$PostfixBurstDelegate": (0, SHAPE)}
        self.assertEqual(unity_gen.burst_methods(types), ({"A.B::G": SHAPE}, ["A.B::F"]))


if __name__ == "__main__":
    unittest.main()
