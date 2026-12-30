"""Threads that wait for events, semaphores, mutexes, addresses and each other: no wake is lost and none taken twice (runtime/parking.h, w64/k32.c)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
PARTS = ("events", "any and all", "mutex", "late", "addresses", "one address", "lock", "all at once", "thread", "time", "names")


class Waits(unittest.TestCase):
    def check(self, *options):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "waits"
            # A thread would look again by itself after a tenth of a second and hide a lost wake. Here it does after 50 s
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-w", "-DPARK_LOOK=50000000000ull", "-undefined", "dynamic_lookup", *options,
                            *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")), Path(__file__).with_name("waits64.c"), "-o", probe], check=True)
            r = subprocess.run([probe], capture_output=True, text=True, timeout=45)
            self.assertEqual((r.returncode, r.stdout), (0, "".join(f"{p} ok\n" for p in PARTS)), r.stderr[-3000:])

    def test_waits(self):
        self.check()

    def test_memory(self):
        self.check("-fsanitize=address,undefined", "-fno-sanitize-recover=all")

    def test_threads(self):
        self.check("-fsanitize=thread")


if __name__ == "__main__":
    unittest.main()
