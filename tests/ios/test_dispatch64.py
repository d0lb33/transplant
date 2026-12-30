"""The 64-bit dispatcher's searches and the memory in front of them (w64/a64glue.c)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Dispatch(unittest.TestCase):
    def test_every_block_and_function(self):
        self.check()

    def test_with_the_times_for_the_log(self):
        self.check("-DDAISY_TOUCH_CONTROLLER=1")

    def check(self, *options):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O2", "-g", "-w", *options, *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", Path(__file__).with_name("dispatch64.c"), "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=60)
            self.assertEqual((run.returncode, run.stdout), (0, "passed\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
