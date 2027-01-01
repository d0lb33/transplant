"""A game on a Mac: its launch options and picture settings come from the Transplant app (ios/LaunchOptions.h), and a mod can name the game it is for although
the Transplant app adds it (ios/ModPackage.m). The app's list of mods is checked with mac_mods.sh."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class MacPlay(unittest.TestCase):
    def run_probe(self, source, *more):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / f"mac_play_{Path(source).stem}"
            subprocess.run(["clang", "-fobjc-arc", "-Wall", "-Wno-unused-function", "-DDAISY_MODS=1", f"-I{ROOT / 'ios'}", f"-I{ROOT / 'runtime'}",
                            Path(__file__).with_name(source), *(ROOT / m for m in more), "-framework", "Foundation", "-lz", "-lcompression", "-o", probe], check=True)
            run = subprocess.run([probe, tmp], capture_output=True, text=True, timeout=30)
            self.assertEqual((run.returncode, run.stdout), (0, "ok\n"), run.stderr[-2000:])

    def test_options(self):
        self.run_probe("mac_play.m")

    def test_picture(self):
        """The settings that the Transplant app starts a game with have the names and values that the game saves them by."""
        swift = (ROOT / "app/transplant/GameSettings.swift").read_text()
        keys = re.findall(r'Picture\(key: "(\w+)"', swift)
        game = "".join((ROOT / "ios" / f).read_text() for f in ("TouchController.m", "PerfMonitor.m"))
        self.assertEqual(len(keys), 5)
        for key in keys:
            self.assertIn(f'= @"{key}"', game)
        uncapped = re.search(r"DAISY_UNCAPPED = (\d+)", (ROOT / "ios/PerfMonitor.h").read_text())[1]
        self.assertIn(f"static let uncapped = {uncapped} ", swift)
        # macOS takes the value of an argument that begins with a minus for the next name
        self.assertGreater(int(re.search(r"static let native = ([\d_]+)", swift)[1].replace("_", "")), 10000)

    def test_mod_of_a_game(self):
        self.run_probe("mod_owner.m", "ios/ModPackage.m", "ios/game_import.m", "ios/zip_stream.m", "ios/zip_blocks.c")


if __name__ == "__main__":
    unittest.main()
