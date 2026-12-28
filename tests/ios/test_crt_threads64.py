"""Threads that the C runtime starts, and the speed of the processor's counter, in 64-bit programs."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Threads(unittest.TestCase):
    def test_start_end_and_clock(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-w", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", Path(__file__).with_name("crt_threads64.c"), "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=60)
            self.assertEqual((run.returncode, run.stdout), (0, "passed\n"), run.stderr[-2000:])

    def test_both_engines_use_it(self):
        for path in ("w64/a64glue.c", "runtime/m64/m64glue.c"):
            self.assertIn("uint64_t a64_rdtsc(void) { return tsc_3ghz(); }", (ROOT / path).read_text())


if __name__ == "__main__":
    unittest.main()
