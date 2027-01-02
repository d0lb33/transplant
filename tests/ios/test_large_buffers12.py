"""Large Direct3D 12 buffers have memory of their own. It goes with them, or to a file while nothing uses them, and is back before the GPU reads it (w64/d3d12_lots.h, w64/d3d12_park.h)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class LargeBuffers12(unittest.TestCase):
    def test_memory_of_their_own(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-fsanitize=address", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)),
                            Path(__file__).with_name("d3d12_large.m"), ROOT / "w64/disk_memory.c", "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=240, env={**os.environ, "MTL_DEBUG_LAYER": "1"})
            for no in ("no GPU", "no pages"):
                if no in run.stdout:
                    self.skipTest(no)
            self.assertEqual((run.returncode, run.stdout), (0, "".join(f"{k} ok\n" for k in ("memory", "leave", "ways", "tables", "lists", "destroy", "threads", "load", "addresses"))), run.stderr[-3000:])
            if os.environ.get("SHOW"):
                print(run.stderr[-1500:])


if __name__ == "__main__":
    unittest.main()
