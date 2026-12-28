"""A Direct3D 11 object made where a released one was is not taken for it (w64/d3d11.m)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class StaleLayout(unittest.TestCase):
    def test_made_again(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)),
                            Path(__file__).with_name("stale_layout64.m"), "-o", probe], check=True)
            for _ in range(20):   # the system decides whether an address is given out again
                run = subprocess.run([probe], capture_output=True, text=True, timeout=60)
                if run.returncode != 2:
                    break
            self.assertEqual((run.returncode, run.stdout), (0, "ok\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
