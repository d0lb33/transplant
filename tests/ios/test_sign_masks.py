"""Translated code clears a number's sign in the floating-point mode programs run in (tools/sign_masks.py)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os, subprocess, sys, tempfile, unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
import sign_masks

SOURCE = r'''
#include "x86cpu.h"
#include <stdio.h>
uint8_t *pe2_mem;
#define BLOCK __attribute__((noinline))
BLOCK xmm_t shifts(xmm_t a) { a.vq = a.vq << 1; a.vq = a.vq >> 1; return a; }          /* psllq 1, psrlq 1 */
BLOCK xmm_t mask(xmm_t a) { a.vq &= (uint64_t)INT64_MAX; return a; }
BLOCK xmm_t either(xmm_t a, int way) { for (int k = 0; k < way; k++) { a.vq = a.vq + 1; a.vq = a.vq << 1; a.vq = a.vq >> 1; } return a; }
BLOCK xmm_t words(xmm_t a) { a.vd &= 0x7fffffffu; return a; }
int main(void) {
    xmm_t a = {.g = {-60.0, -1.5}}, f = {.f = {-1, -2, -3, -4}}, r[4];
    uint64_t was = a64_fpcr(); a64_fpmode(was | A64_AH);
    int on = (a64_fpcr() & A64_AH) != 0;
    r[0] = shifts(a); r[1] = mask(a); r[2] = either(a, 1); r[3] = words(f);
    a64_fpmode(was);
    int ok = r[0].g[0] == 60 && r[0].g[1] == 1.5 && r[1].g[0] == 60 && r[1].g[1] == 1.5 && r[2].g[0] > 0 && r[2].g[1] > 0
        && r[3].f[0] == 1 && r[3].f[3] == 4;
    printf("mode %d ok %d\n", on, ok); return !ok;
}
'''


class SignMasks(unittest.TestCase):
    def test_translated_code(self):
        with tempfile.TemporaryDirectory() as d:
            src, obj, exe = (os.path.join(d, n) for n in ('t.c', 't.o', 't'))
            with open(src, 'w') as f: f.write(SOURCE)
            cc = ['clang', '-arch', 'arm64', '-O2', '-w', '-fno-strict-aliasing', '-DA64_PINNED_REGS=1',
                  '-I', os.path.join(ROOT, 'runtime', 'arm64'), '-I', os.path.join(ROOT, 'runtime')]
            r = sign_masks.compile(cc, src, obj); self.assertEqual(r.returncode, 0, r.stderr)
            subprocess.run([*cc, obj, '-o', exe], check=True)
            r = subprocess.run([exe], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stdout)
            self.assertFalse(os.path.exists(obj + '.s'))

    def test_constants(self):
        for before, after in (
            ('\tmovi.2d\tv0, #0xffffffffffffffff\n\tfneg.2d\tv1, v0', ['\tshl.2d\tv1, v0, #1', '\tushr.2d\tv1, v1, #1']),
            ('\tmovi.2d\tv0, #0000000000000000\n\tfneg.2d\tv0, v0', None),                              # a zero is no NaN
            ('\tmvni.4s\tv0, #128, lsl #24\n\tfneg.4s\tv0, v0', ['\tmvn.16b\tv0, v0', '\tshl.4s\tv0, v0, #1', '\tushr.4s\tv0, v0, #1', '\tmvn.16b\tv0, v0']),
            ('\tfadd.2d\tv0, v1, v2\n\tfneg.2d\tv0, v0', None),
            ('\tmovi.2d\tv0, #0xffffffffffffffff\n\tb\tL2\nL1:\n\tret\nL2:\n\tfneg.2d\tv0, v0', ['\tshl.2d\tv0, v0, #1', '\tushr.2d\tv0, v0, #1']),
        ):
            with self.subTest(before):
                out, n = sign_masks.fix('_f:\n' + before + '\n\tret')
                self.assertEqual(n, after is not None)
                if after: self.assertIn('\n'.join(after), out)
                else: self.assertIn(before, out)

    def test_unlike_lanes(self):
        """A constant with a NaN in some lanes only, as clang makes for a number with a zero beside it."""
        for before, words in (
            ('\tmovi\td0, #0x000000ffffffff\n\tfneg.2s\tv0, v0', (0x800000007fffffff, 0)),
            ('\tmovi.2d\tv3, #0x000000ffffffff\n\tfneg.4s\tv0, v3', (0x800000007fffffff, 0x800000007fffffff)),
            ('\tmovi\td0, #0xffffffffffffffff\n\tfneg.2d\tv0, v0', (0x7fffffffffffffff, 0x8000000000000000)),
        ):
            with self.subTest(before), tempfile.TemporaryDirectory() as d:
                asm, n = sign_masks.fix('\t.section\t__TEXT,__text,regular,pure_instructions\n\t.globl\t_f\n\t.p2align\t2\n_f:\n' + before + '\n\tret\n\t.subsections_via_symbols\n')
                self.assertEqual(n, 1)
                s, c, exe = (os.path.join(d, x) for x in ('f.s', 'm.c', 'm'))
                with open(s, 'w') as f: f.write(asm)
                with open(c, 'w') as f: f.write('''
#include "x86cpu.h"
#include <arm_neon.h>
#include <stdio.h>
uint8_t *pe2_mem;
uint64x2_t f(void);
int main(void) {
    uint64_t was = a64_fpcr(); a64_fpmode(was | A64_AH);
    uint64x2_t v = f();
    a64_fpmode(was); printf("%llx %llx", v[0], v[1]); return 0;
}''')
                subprocess.run(['clang', '-arch', 'arm64', '-w', '-DA64_PINNED_REGS=1', '-I', os.path.join(ROOT, 'runtime', 'arm64'),
                                '-I', os.path.join(ROOT, 'runtime'), s, c, '-o', exe], check=True)
                self.assertEqual(subprocess.run([exe], capture_output=True, text=True).stdout, '%x %x' % words)

    def test_two_ways(self):
        with self.assertRaises(ValueError):
            sign_masks.fix('_f:\n\tcbz\tw0, L1\n\tmovi.2d\tv0, #0xffffffffffffffff\n\tb\tL2\nL1:\n\tfadd.2d\tv0, v1, v2\nL2:\n\tfneg.2d\tv0, v0\n\tret')


if __name__ == '__main__':
    unittest.main()
