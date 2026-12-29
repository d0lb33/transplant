"""Slim reader/writer locks of 64-bit programs: who may be inside together, nobody left asleep, and a turn for everyone (w64/slim_lock.h)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
PARTS = ("writers", "mixed", "readers together", "everyone's turn", "a writer among readers", "conditions", "tries")


class SlimLocks(unittest.TestCase):
    def check(self, *options):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "slim"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-w", "-undefined", "dynamic_lookup", *options,
                            *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")), Path(__file__).with_name("slim64.c"), "-o", probe], check=True)
            r = subprocess.run([probe], capture_output=True, text=True, timeout=60)
            self.assertEqual((r.returncode, r.stdout), (0, "".join(f"{p} ok\n" for p in PARTS)), r.stderr[-3000:])

    def test_locks(self):
        self.check()

    def test_no_looking(self):
        # Threads sleep at once, so every wait goes through the list
        self.check("-DSLIM_LOOKS=1")

    def test_memory(self):
        self.check("-fsanitize=address,undefined", "-fno-sanitize-recover=all")

    def test_threads(self):
        self.check("-fsanitize=thread")


if __name__ == "__main__":
    unittest.main()
