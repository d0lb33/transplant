"""Random programs of many functions, loops, branches and calls give the same numbers translated as compiled for this Mac
(tests/arm64/random_code.py)."""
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
    subprocess.run([PYTHON, "-c", "import capstone"], capture_output=True).returncode == 0


@unittest.skipUnless(READY, "needs LLVM with lld-link, and Capstone")
class RandomCode(unittest.TestCase):
    def test_the_same_numbers(self):
        with tempfile.TemporaryDirectory() as tmp, ThreadPoolExecutor(4) as pool:
            def one(case):
                return subprocess.run([PYTHON, "-B", ROOT / "tests/arm64/random_code.py", tmp, *map(str, case)], capture_output=True, text=True)
            cases = [(bits, seed) for seed in range(4) for bits in (64, 32)]
            for case, r in zip(cases, pool.map(one, cases)):
                self.assertEqual(r.returncode, 0, f"{case}: {(r.stdout + r.stderr)[-2000:]}")


if __name__ == "__main__":
    unittest.main()
