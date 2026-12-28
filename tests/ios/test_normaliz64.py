"""Exercise the registered 64-bit Windows function, including its guest last error."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Normaliz(unittest.TestCase):
    def test_idn_to_ascii(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp, "probe")
            subprocess.run(["clang", "-Wall", "-Werror", "-O2", "-I", ROOT / "runtime/arm64",
                            ROOT / "tests/ios/normaliz64.c", "-o", probe], check=True)
            subprocess.run([probe], check=True)


if __name__ == "__main__":
    unittest.main()
