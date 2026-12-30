"""Real Windows thunks can be reached through their PE export entries."""
import sandbox  # noqa: F401
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class ImageExports(unittest.TestCase):
    def test_call_sorted_exports(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-w", "-undefined", "dynamic_lookup",
                            *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            Path(__file__).with_name("image_exports64.c"),
                            *(ROOT / "w64" / f for f in ("a64glue.c", "k32.c", "loader.c", "natives.c", "disk_memory.c")),
                            "-framework", "CoreFoundation",
                            "-o", probe], check=True)
            for level in ("0", "2"):
                run = subprocess.run([probe], capture_output=True, text=True, timeout=10,
                                     env=dict(os.environ, W64_MODULE_LOG=level))
                self.assertEqual(run.returncode, 0, run.stderr)
                self.assertEqual(run.stderr.count("first access to system image sample.dll"), int(level == "2"))


if __name__ == "__main__":
    unittest.main()
