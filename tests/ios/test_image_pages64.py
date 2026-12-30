"""Translated image pages keep their individual Windows access modes."""
import sandbox  # noqa: F401
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class ImagePages(unittest.TestCase):
    def test_page_modes(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "pages"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-framework", "CoreFoundation", "-undefined", "dynamic_lookup",
                            *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            Path(__file__).with_name("image_pages64.c"), "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=10)
            self.assertEqual(run.returncode, 0, run.stderr)


if __name__ == "__main__":
    unittest.main()
