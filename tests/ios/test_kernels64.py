"""A Direct3D 11 program does not stop when it creates a compute shader, and a dispatch still has its result (w64/d3d11_kernels.h)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import random
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Kernels(unittest.TestCase):
    def test_compute_shaders(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)),
                            Path(__file__).with_name("d3d11_kernels.m"), "-o", probe], check=True)
            run = subprocess.run([probe, str(random.randrange(1 << 32))], capture_output=True, text=True, timeout=60, env={"MTL_DEBUG_LAYER": "1"})
            if "no GPU" in run.stdout:
                self.skipTest("no GPU")
            self.assertEqual((run.returncode, run.stdout), (0, "create ok\ndispatch ok\nlater ok\nshared ok\nmissing ok\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
