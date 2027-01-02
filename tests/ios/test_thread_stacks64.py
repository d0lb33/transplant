"""Addresses are few on an iPhone or iPad: stacks of 64-bit programs' threads, a refused allocation, and a window without a picture."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class ThreadStacks(unittest.TestCase):
    def test_size_and_end(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-w", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", Path(__file__).with_name("thread_stacks64.c"),
                            *(ROOT / "w64" / f for f in ("a64glue.c", "k32.c", "loader.c", "disk_memory.c")), "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=120)
            self.assertEqual((run.returncode, run.stdout), (0, "passed\n"), run.stderr[-2000:])
            said = [x for x in run.stderr.splitlines() if x.startswith("vm: a test of 8192 KB was refused; ")]
            self.assertEqual(len(said), 4, run.stderr[-2000:])
            self.assertRegex(said[0], r"MB of memory in use, \d+ MB left; addresses: \d+ MB free, \d+ MB of it in one part \(under 1 MB: \d+, under 16: \d+, under 64: \d+\); used in \d+ parts")

    def test_in_the_gaps_between_modules(self):
        """Where addresses are few, the usual stacks leave the large free part whole, have the size that the program names, and are never refused while
        something is kept aside."""
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-w", "-DSTACK_USUAL=(8ull<<20)", "-Dmmap=mmap_or_full", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", Path(__file__).with_name("thread_stacks64.c"),
                            *(ROOT / "w64" / f for f in ("a64glue.c", "k32.c", "loader.c", "disk_memory.c")), "-o", probe], check=True)
            run = subprocess.run([probe, "gaps"], capture_output=True, text=True, timeout=120, env={**os.environ, "W64_FEW": "1"})
            self.assertEqual((run.returncode, run.stdout), (0, "passed\n"), run.stderr[-2000:])
            self.assertRegex(run.stderr, r"vm: \d+ gaps of \d+ MB in all are for the threads' stacks")

    def test_a_window_without_memory_for_its_picture(self):
        """Every drawing call asks w64_surface first, and leaves when there is none."""
        line = next(x for x in (ROOT / "w64/draw.h").read_text().splitlines() if x.startswith("static int srf("))
        self.assertIn("calloc((size_t)W * H, 4); if (!n) return -1;", line)


if __name__ == "__main__":
    unittest.main()
