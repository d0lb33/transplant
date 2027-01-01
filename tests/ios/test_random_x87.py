"""The older math of 32-bit programs (x87), whose registers are kept in locals of a function: random code with loops, branches
and calls leaves the stack, its tags and the memory as x86 does, and exactly as without the locals
(tests/arm64/random_x87.py)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
LLVM = Path(os.environ.get("LLVM_WIN", "/opt/homebrew/opt/llvm/bin"))
PYTHON = os.environ.get("PYTHON", sys.executable)
READY = (LLVM / "clang").exists() and shutil.which(os.environ.get("LLD_LINK", "lld-link")) and \
    subprocess.run([PYTHON, "-c", "import capstone"], capture_output=True).returncode == 0 and \
    subprocess.run(["/usr/bin/arch", "-x86_64", "/usr/bin/true"], capture_output=True).returncode == 0


@unittest.skipUnless(READY, "needs LLVM with lld-link, Capstone and Rosetta")
class RandomX87(unittest.TestCase):
    def test_the_same_state(self):
        with tempfile.TemporaryDirectory() as tmp, ThreadPoolExecutor(4) as pool:
            def one(seed):
                return subprocess.run([PYTHON, "-B", ROOT / "tests/arm64/random_x87.py", tmp, str(seed)], capture_output=True, text=True)
            for seed, r in enumerate(pool.map(one, range(8))):
                self.assertEqual(r.returncode, 0, f"seed {seed}: {(r.stdout + r.stderr)[-2000:]}")
            # the locals are there at all, in code as a compiler writes it
            made = "".join(f.read_text() for f in Path(tmp, "0-1", "out").glob("t_*.c"))
            self.assertGreater(made.count("uint32_t top_ ="), 20)
            self.assertNotIn("top_", "".join(f.read_text() for f in Path(tmp, "0-0", "out").glob("t_*.c")))


if __name__ == "__main__":
    unittest.main()
