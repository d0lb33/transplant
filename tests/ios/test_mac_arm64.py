"""Link a small Mac program's arm64 code against a different host, without a game."""
import os
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
TOOL = ROOT / "tools/mac_arm64.py"
BUNDLED = Path("/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3")
PYTHON = os.environ.get("PYTHON", str(BUNDLED) if BUNDLED.exists() else sys.executable)

# _draw has a page reference, local branch, direct call and tail call.
SOURCE = """
.text
.globl _main, _draw, _emit, _finish, _indirect, _literal
_main:
    mov w0, #0
    ret
_draw:
    stp x29, x30, [sp, #-16]!
    adrp x9, _optind@GOTPAGE
    ldr x9, [x9, _optind@GOTPAGEOFF]
    adrp x8, _pixel@PAGE
    ldr w0, [x8, _pixel@PAGEOFF]
    cbz w0, 1f
    bl _abs
    bl _emit
1:  ldp x29, x30, [sp], #16
    b _finish
_emit:
    ret
_finish:
    ret
_indirect:
    br x0
_literal:
    adr x0, _literal
    ret
.data
.p2align 12
.space 72
.globl _pixel
_pixel:
    .long 100
"""
HOST = """
extern int pixel, draw(void);
int emit(int x) { return x * 3; }
int finish(int x) { return x + 5; }
int main(void) {
    if (pixel != 0 || draw() != 5) return 1;
    pixel = -7;
    return draw() != 26;
}
"""


@unittest.skipUnless(sys.platform == "darwin" and platform.machine() == "arm64", "requires Apple silicon")
class MacArm64(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if subprocess.call([PYTHON, "-I", "-B", "-c", "import capstone"], stderr=subprocess.DEVNULL):
            raise unittest.SkipTest("set PYTHON to a Python with Capstone")
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.work = Path(tmp.name)
        (cls.work / "source.s").write_text(SOURCE)
        (cls.work / "host.c").write_text(HOST)
        subprocess.run(["xcrun", "clang", "-arch", "arm64", "source.s", "-o", "guest"], cwd=cls.work, check=True)

    def tool(self, *args):
        return subprocess.run([PYTHON, "-I", "-B", TOOL, *args], cwd=self.work, text=True, capture_output=True)

    def test_relink(self):
        r = self.tool("guest", "--function", "_draw", "--host", "_emit", "--host", "_finish",
                      "--zero", "_pixel", "--import", "_abs", "--import", "_optind", "-o", "linked.s")
        self.assertEqual(r.returncode, 0, r.stderr)
        for sdk, target in (("macosx", "macosx14.0"), ("iphonesimulator", "ios18.0-simulator"), ("iphoneos", "ios18.0")):
            with self.subTest(sdk=sdk):
                subprocess.run(["xcrun", "--sdk", sdk, "clang", "-target", "arm64-apple-" + target,
                                "linked.s", "host.c", "-o", sdk], cwd=self.work, check=True)
        subprocess.run([self.work / "macosx"], check=True, timeout=10)
        r = self.tool("iphoneos")
        self.assertIn("need macOS", r.stderr)

    def test_incomplete_relocations(self):
        for name, extras, message in [
            ("_draw", [], "undeclared data page"),
            ("_draw", ["--import", "_optind", "--zero", "_pixel"], "undeclared branch target"),
            ("_draw", ["--import", "_optind", "--import", "_abs", "--zero", "_pixel"], "undeclared branch target"),
            ("_indirect", [], "indirect branch"),
            ("_literal", [], "unsupported PC-relative data"),
            ("_missing", [], "need one named symbol"),
        ]:
            with self.subTest(message=message):
                r = self.tool("guest", "--function", name, *extras, "-o", "bad.s")
                self.assertNotEqual(r.returncode, 0)
                self.assertIn(message, r.stderr)
                self.assertFalse((self.work / "bad.s").exists())


if __name__ == "__main__":
    unittest.main()
