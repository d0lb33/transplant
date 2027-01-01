"""A very large texture of Direct3D 11 or 12 that starts empty is a cache that a program fills in parts. It gets memory for what was written and
not for all of it: a city builder's two caches took 980 MB at the first page. It holds the same as an ordinary texture."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class LargeTextures(unittest.TestCase):
    def test_memory_for_what_is_written(self):
        self.check("large_textures64.m")

    def test_direct3d_12(self):
        self.check("large_textures12.m")

    def check(self, source):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)),
                            Path(__file__).with_name(source), ROOT / "w64/disk_memory.c", "-o", probe], check=True)
            for off in (False, True):
                run = subprocess.run([probe, *(["off"] if off else [])], capture_output=True, text=True, timeout=90, env={**os.environ, "W64_TILES": "0" if off else "1"})
                if "no GPU" in run.stdout:
                    self.skipTest("no GPU with placement sparse textures")
                if os.environ.get("SHOW"):
                    print(run.stderr[-900:])
                self.assertEqual((run.returncode, run.stdout), (0, f"one page: {'all of it' if off else 'a part'}\nok\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
