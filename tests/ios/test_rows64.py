"""The fault tables of a 64-bit game stay in its library's file, because an iPhone has few addresses (w64/fault_rows.h)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
LIBRARY = """
.text
.globl _code
.p2align 2
_code: .space 2400000
.section __TEXT,__a64rows,regular,no_dead_strip
.p2align 2
.globl _rows, _rows_end
_rows:
.set i, 0
.rept 600000
.if i % 1000 == 7 || i % 1000 == 8
.long 1, i
.else
.long _code + 4 * i - ., i
.endif
.set i, i + 1
.endr
_rows_end:
.section __TEXT,__const
.space 40000, 5
"""


class Rows(unittest.TestCase):
    def test_from_the_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe, library, source = (Path(tmp) / n for n in ("probe", "game.dylib", "game.s"))
            source.write_text(LIBRARY)
            subprocess.run(["clang", "-arch", "arm64", "-dynamiclib", source, "-o", library], check=True)
            sdk = subprocess.run(["xcrun", "--sdk", "macosx", "--show-sdk-path"], capture_output=True, text=True, check=True).stdout.strip()
            subprocess.run(["clang", "-target", "arm64-apple-ios18.0-macabi", "-isysroot", sdk, "-O1", "-g", "-w", "-DDAISY_LIBRARY_HOST=1",
                            "-include", ROOT / "runtime/game_library.h", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", Path(__file__).with_name("rows64.c"), "-o", probe], check=True)
            run = subprocess.run([probe, library], capture_output=True, text=True, timeout=60)
            self.assertEqual((run.returncode, run.stdout), (0, "passed\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
