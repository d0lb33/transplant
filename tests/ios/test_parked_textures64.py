"""Textures that a game keeps and does not use leave its memory, and come back as they were when something uses them (Halo: Reach
has 1180 MB of textures loaded and one view of it uses 115)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class ParkedTextures(unittest.TestCase):
    def test_leave_and_come_back(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)),
                            Path(__file__).with_name("parked_textures64.m"), ROOT / "w64/disk_memory.c", "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=120, env={**os.environ, "W64_PARK_TEXTURES": "1", "W64_PARK_AFTER": "1", "MTL_DEBUG_LAYER": os.environ.get("MTL_DEBUG_LAYER", "0")})
            if "no GPU" in run.stdout:
                self.skipTest("no GPU")
            self.assertEqual((run.returncode, run.stdout), (0, "ok\n"), run.stderr[-2000:])
            env = {k: v for k, v in os.environ.items() if k != "W64_PARK_TEXTURES"}
            loads = subprocess.run([probe, "loads"], capture_output=True, text=True, timeout=100, env=env)
            self.assertEqual((loads.returncode, loads.stdout), (0, "ok\n"), loads.stderr[-2000:])
            if os.environ.get("SHOW"):
                print(run.stderr[-900:], loads.stderr[-300:])


if __name__ == "__main__":
    unittest.main()
