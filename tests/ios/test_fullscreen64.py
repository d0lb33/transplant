"""A 64-bit game that takes the whole screen in the app gets the size it chose, for its window and the pointer too, and the screen tells it of its own size
(w64/fullscreen.h, runtime/modes.h)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SAYS = """screen ok
1146x720
960x720 1280x720 1200x900 1440x1080
1146x720 1280x720 1434x900 1600x900 1720x1080
1280x720 1600x900 1920x1080
1280x720 1560x720 1600x900 1950x900 1920x1080 2340x1080
1280x720 1600x900 1920x1080 2560x1440 3840x2160
720x1280
861x540
"""


class FullScreen(unittest.TestCase):
    def test_size_and_pointer(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-g", "-fsanitize=address,undefined", "-framework", "Foundation", "-framework", "CoreGraphics", Path(__file__).with_name("fullscreen.m"), "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=60)
            self.assertEqual((run.returncode, run.stdout), (0, SAYS), run.stderr[-2000:])

    def test_the_chosen_resolution_is_set_before_the_game_starts(self):
        """A game reads the sizes of the screen once, while it starts."""
        pad, host = (ROOT / "ios/TouchController.m").read_text(), (ROOT / "ios/AppHost64.m").read_text()
        install = pad[pad.index("void daisy_touch_install("):]
        self.assertIn("[pad applyLines]", install[:install.index("\n}")])
        self.assertIn("daisy_metal_hud(", install[:install.index("\n}")])         # and a Mac loads Apple's HUD at the first use of Metal
        self.assertLess(host.index("daisy_touch_install(self.window)"), host.index("daisy_launch(self.rootVC"))


if __name__ == "__main__":
    unittest.main()
