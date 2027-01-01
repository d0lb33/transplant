"""A garbage collector that pauses all threads of a 64-bit program never waits for one of them (w64/k32.c: SuspendThread, GetThreadContext)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Pauses(unittest.TestCase):
    def test_paused_threads(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "pauses"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-w", "-undefined", "dynamic_lookup", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            Path(__file__).with_name("pauses64.c"), "-o", probe], check=True)
            r = subprocess.run([probe], capture_output=True, text=True, timeout=45)
            self.assertEqual((r.returncode, r.stdout), (0, "go on ok\nlate ok\nend ok\n"), r.stderr[-3000:])


if __name__ == "__main__":
    unittest.main()
