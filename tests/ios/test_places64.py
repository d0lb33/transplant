"""The app that holds many games loads a game's library although it holds the few addresses an iPhone has (w64/places.h)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Places(unittest.TestCase):
    def test_a_library_has_room(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe, lib = Path(tmp) / "probe", Path(tmp) / "game.dylib"
            subprocess.run(["clang", "-arch", "arm64", "-dynamiclib", "-x", "c", "-", "-o", lib], check=True, text=True,
                           input="char places_mark = 7, places_big[90 << 20] = {1};\n")
            other = Path(tmp) / "other.dylib"
            shutil.copyfile(lib, other)
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-Wall", "-Wno-unused-function", Path(__file__).with_name("places64.c"), "-o", probe], check=True)
            run = subprocess.run([probe, lib, other], capture_output=True, text=True, timeout=60)
            if run.stdout.startswith("skipped"):
                self.skipTest(run.stdout)
            self.assertEqual((run.returncode, run.stdout), (0, "places: passed\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
