"""Where the system allows little memory, Direct3D 12 keeps detailed textures without their largest level, as Direct3D 11 does (half12 in w64/d3d12.h).
The program sees the texture that it made, and every other level stays where it was."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class HalfTextures12(unittest.TestCase):
    def test_every_level_but_the_largest(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-fsanitize=address", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)),
                            Path(__file__).with_name("half_textures12.m"), ROOT / "w64/disk_memory.c", "-o", probe], check=True)
            for off in (False, True):
                with self.subTest(off=off):
                    run = subprocess.run([probe, *(["off"] if off else [])], capture_output=True, text=True, timeout=90,
                                         env={**os.environ, "MTL_DEBUG_LAYER": "1", "W64_HALF_TEXTURES": "0" if off else "1"})
                    if "no GPU" in run.stdout:
                        self.skipTest("no GPU")
                    self.assertEqual((run.returncode, run.stdout), (0, "".join(f"{k} ok\n" for k in ("made", "levels", "shaders", "copies", "others"))), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
