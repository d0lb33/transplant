"""Direct3D 12 textures that nothing uses leave the memory and come back as they were when a table names them or a list copies them (w64/d3d12_park.h)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class ParkedTextures12(unittest.TestCase):
    def test_leave_and_come_back(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-fsanitize=address", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)),
                            Path(__file__).with_name("d3d12_parked.m"), ROOT / "w64/disk_memory.c", "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=120, env={**os.environ, "MTL_DEBUG_LAYER": "1"})
            if "no GPU" in run.stdout:
                self.skipTest("no GPU")
            self.assertEqual((run.returncode, run.stdout), (0, "".join(f"{k} ok\n" for k in ("leave", "draw", "copy", "write", "destroy", "threads", "drawn", "load", "places", "lists", "speed"))), run.stderr[-2000:])
            if os.environ.get("SHOW"):
                print(run.stderr[-900:])


if __name__ == "__main__":
    unittest.main()
