"""Processor group queries and affinity masks seen by a 64-bit Windows engine."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Processors(unittest.TestCase):
    def test_topology(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-undefined", "dynamic_lookup",
                            "-Wno-empty-body", "-Wno-deprecated-declarations", "-Dsysctlbyname=probe_sysctl",
                            *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            Path(__file__).with_name("processors64.c"),
                            *(ROOT / "w64" / f for f in ("k32.c", "gap.c", "pro.c")),
                            "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=10)
            self.assertEqual(run.returncode, 0, run.stderr)


if __name__ == "__main__":
    unittest.main()
