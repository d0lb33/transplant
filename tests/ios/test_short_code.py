"""Translated code has nothing twice that is needed once (runtime/arm64/pinned.h, x86cpu.h): the return address of a call, what stores the
registers for an error of the program, and who holds the lock of misaligned locked instructions."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import buildcache  # noqa: E402


class ShortCode(unittest.TestCase):
    def code(self, body, wide=True):
        """the instructions of a block"""
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "f.c"
            src.write_text('#include "x86cpu.h"\nA64_BLOCK void other(A64_PARAMS);\nA64_BLOCK void f(A64_PARAMS) { A64_LOCALS %s }\n' % body)
            text = subprocess.run(["clang", "-arch", "arm64", "-O2", "-w", *buildcache.GUEST_CC, "-DA64_PINNED_REGS=1", *(["-DGUEST64=1"] if wide else []),
                                   f"-I{ROOT / 'runtime/arm64'}", f"-I{ROOT / 'runtime'}", "-S", "-o", "-", src], check=True, capture_output=True, text=True).stdout
        lines = [ln.split(";")[0].split() for ln in text.split("\n_f:", 1)[1].split(".cfi_endproc")[0].splitlines()]
        return [ln for ln in lines if ln and ln[0][0] not in ".LI" and not ln[0].endswith(":")]

    def test_return_address_is_made_once(self):
        for wide, at in ((True, "0x7212345678ull"), (False, "0x12345678u")):
            code = self.code(f"A64_FROM_HERE({at}) A64_CALL(other) A64_CALLED(A64_ARGS_NF) A64_RET(5);", wide)
            self.assertEqual(sum(ln[0] == "movk" for ln in code), 2 if wide else 1, code)
            self.assertFalse([ln for ln in code if "x29" in " ".join(ln)], "the compiler made a frame as well")
            self.assertEqual([ln[0] for ln in code if "[sp" in " ".join(ln)], ["stp", "ldp"])

    def test_an_error_leaves_its_address_and_goes(self):
        code = self.code("A64_STOP(0x7212345678ull, 0)")
        self.assertEqual(code[-1], ["b", "_a64_stop0"])
        self.assertLessEqual(len(code), 5, code)

    def test_lock_asks_for_no_variable_of_the_thread(self):
        code = self.code("if (rax & 3) { a64_ulock(c); rbx++; a64_uunlock(); } A64_RET(rax);")
        self.assertFalse([ln for ln in code if ln[0] == "blr" or "[sp" in " ".join(ln)], code)

    def test_a_field_is_not_checked_for_alignment_again(self):
        reads = " + ".join(f"LD32o(M, rax + {k})" for k in range(0, 20, 4))
        code = self.code(f"uint32_t v = {reads}; A64_RET(v);")
        tests = [ln for ln in code if ln[0] in ("tst", "ands", "tbnz", "tbz", "cbz", "cbnz")]
        self.assertLessEqual(len(tests), 2, code)


if __name__ == "__main__":
    unittest.main()
