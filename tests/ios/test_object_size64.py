"""A Direct3D 11 object takes little memory (Halo: Reach has 98,000 of them, and at 5 KB each they took half a gigabyte), and a
game is told the same amount of graphics memory whichever way it asks."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class ObjectSize(unittest.TestCase):
    def test_size_and_memory(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-Wno-everything", "-fsanitize=address", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)),
                            Path(__file__).with_name("object_size64.m"), ROOT / "w64/disk_memory.c", "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=60, env={**os.environ, "ASAN_OPTIONS": "detect_leaks=0"})
            if "no GPU" in run.stdout:
                self.skipTest("no GPU")
            self.assertEqual((run.returncode, run.stdout), (0, "ok\n"), run.stderr[-2000:])
            self.assertRegex(run.stderr, r"d3d12: memory: buffers \d+ MB in 1, upload buffers 1 MB in 1, readback buffers 1 MB in 1, drawn textures 1 MB in 1, other textures 1 MB in 2, of all these 64 KB or less 0 MB in 1; Metal counts \d+ MB")


if __name__ == "__main__":
    unittest.main()
