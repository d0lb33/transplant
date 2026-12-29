"""A shader finds the stencil of a depth buffer in green, as in Direct3D 11 and 12 (w64/d3d11.m, w64/d3d12.h)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class StencilViews(unittest.TestCase):
    def test_green(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)),
                            Path(__file__).with_name("stencil_views.m"), ROOT / "w64/disk_memory.c", "-o", probe], check=True)
            for layer in ({}, {"MTL_DEBUG_LAYER": "1"}):      # as a program runs, and with Metal checking each call
                run = subprocess.run([probe], capture_output=True, text=True, timeout=60, env={**os.environ, **layer})
                if "no GPU" in run.stdout:
                    self.skipTest("no GPU")
                self.assertEqual((run.returncode, run.stdout), (0, "11 ok\n12 ok\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
