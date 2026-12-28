"""Circular imports must be callable from the first TLS callback and DllMain."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Loader(unittest.TestCase):
    def test_circular_imports(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O2",
                            *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            Path(__file__).with_name("loader64.c"), ROOT / "w64/loader.c",
                            "-o", probe], check=True)
            for mode in ("direct", "delay", "defer", "plan", "plan-delay", "plan-defer"):
                with self.subTest(mode=mode):
                    run = subprocess.run([probe, mode], capture_output=True, text=True, timeout=10)
                    self.assertEqual((run.returncode, run.stdout), (0, "passed\n"), run.stderr)
                    self.assertNotIn("w64: missing ", run.stderr)
                    if "plan" in mode:
                        self.assertEqual(run.stderr.count("provider broken.dll failed"), 1)


if __name__ == "__main__":
    unittest.main()
