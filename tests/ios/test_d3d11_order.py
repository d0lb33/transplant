"""Direct3D 11 results stay the same while clears join the next pass, staging writes do not wait for the GPU and discarded buffers are used again (w64/d3d11.m)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Order(unittest.TestCase):
    def test_clears_and_staging(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)),
                            Path(__file__).with_name("d3d11_order.m"), "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=60, env={"MTL_DEBUG_LAYER": "1"})
            self.assertEqual((run.returncode, run.stdout), (0, "clears ok\nstaging ok\nqueries ok\ndiscards ok\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
