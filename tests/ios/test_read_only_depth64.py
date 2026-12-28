"""What a Direct3D 11 read-only depth view promises: nothing is written through it, and a shader may read the buffer it tests against (w64/d3d11.m)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class ReadOnlyDepth(unittest.TestCase):
    def test_views(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)),
                            Path(__file__).with_name("d3d11_readonly.m"), "-o", probe], check=True)
            for layer in ({}, {"MTL_DEBUG_LAYER": "1"}):      # as a program runs, and with Metal checking each call
                run = subprocess.run([probe], capture_output=True, text=True, timeout=60, env=layer)
                if "no GPU" in run.stdout:
                    self.skipTest("no GPU")
                self.assertEqual((run.returncode, run.stdout), (0, "depth only ok\nwith a stencil ok\nhalves ok\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
