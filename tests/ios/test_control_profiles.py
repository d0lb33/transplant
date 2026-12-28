"""Control profiles: the store in ios/ControlProfiles.m, and what a build says about its game. Needs macOS for the store."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "tools"), str(ROOT)]
import build_ios  # noqa: E402


class Profiles(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "needs Foundation")
    def test_store(self):
        with tempfile.TemporaryDirectory() as t:
            exe = Path(t) / "profiles"
            subprocess.run(["clang", "-fobjc-arc", "-fsanitize=address,undefined", "-Wall", "-Wextra", "-Werror", str(ROOT / "tests/ios/control_profiles_main.m"),
                            str(ROOT / "ios/ControlProfiles.m"), "-framework", "Foundation", "-o", str(exe)], check=True)
            subprocess.run([exe], check=True, timeout=60)

    def test_build_says_what_the_game_is(self):
        with tempfile.TemporaryDirectory() as t:
            info = lambda **kw: plistlib.loads(Path(build_ios.write_info_plist(t, "Probe", "local.daisy.Probe", 0, **kw)).read_bytes())
            self.assertFalse({"DaisyProgram", "DaisyControlsStart"} & info().keys())
            got = info(program="/Users/someone/game/bin/Game.exe", controls="wasd")
            self.assertEqual((got["DaisyProgram"], got["DaisyControlsStart"]), ("Game.exe", "wasd"))

    def test_starts_exist(self):
        """What can be recommended is a preset of the deck, and a game in games/ is recommended what its settings say."""
        deck, table = (ROOT / "ios/TouchDeck.m").read_text(), (ROOT / "ios/ControlProfiles.m").read_text()
        starts = dict(re.findall(r'^    \{"([^"]+\.exe)", "(\w+)"', table, re.M))
        self.assertTrue(starts)
        for name in {*starts.values(), *build_ios.CONTROLS}:
            self.assertIn(name, build_ios.CONTROLS)
            self.assertIn(f'@"{name}"', deck)
        for path in sorted((ROOT / "games").glob("*.args")):
            lines = path.read_text().splitlines()
            if "--controls" in lines:
                with self.subTest(path.name):
                    self.assertEqual(starts[lines[0].lower()], lines[lines.index("--controls") + 1])


if __name__ == "__main__":
    unittest.main()
