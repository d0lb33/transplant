"""On a Mac a game in a window is below its title bar, so the title and its buttons cover nothing of the picture (ios/GameArea.h)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class GameArea(unittest.TestCase):
    def test_below_the_title_bar(self):
        sdk = subprocess.run(["xcrun", "--show-sdk-path"], capture_output=True, text=True, check=True).stdout.strip()
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["xcrun", "clang", "-target", "arm64-apple-ios17.0-macabi", "-isysroot", sdk, "-iframework", f"{sdk}/System/iOSSupport/System/Library/Frameworks", "-fobjc-arc",
                            "-framework", "UIKit", "-framework", "Foundation", "-framework", "CoreGraphics", Path(__file__).with_name("game_area.m"), "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=30)
        self.assertEqual((run.returncode, run.stdout), (0, "0 32 1200 718 under 32\n0 0 1200 750 under 0\n"), run.stderr[-2000:])

    def test_both_kinds_of_games_use_it(self):
        wide, narrow = ((ROOT / "ios" / n).read_text() for n in ("AppHost64.m", "AppHost.m"))
        self.assertIn("daisy_place_game(self.view, self.canvasHost); w64_ios_host_sized(", wide)
        self.assertEqual(narrow.count("daisy_place_game(self.view, _windows);"), 2)
        self.assertNotRegex(narrow, r"attach\w*\([^)]*\.view\)")


if __name__ == "__main__":
    unittest.main()
