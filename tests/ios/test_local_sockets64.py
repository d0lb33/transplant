"""Sockets on the Mac's own address, as libcurl's name lookup makes them in 64-bit games."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class LocalSockets(unittest.TestCase):
    def test_pair_and_udp(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-w", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", Path(__file__).with_name("local_sockets64.c"), "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=60)
            self.assertEqual((run.returncode, run.stdout), (0, "passed\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
