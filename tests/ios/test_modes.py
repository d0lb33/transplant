"""Every version of Direct3D, DirectDraw and Windows' own calls say the same of the screen, up to the Resolution of the app's settings (runtime/modes.h)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SMALL = "640x480 800x600 1024x768"
AUTO = f"{SMALL} 1152x864 1280x720 1280x768 1280x800 1280x960 1280x1024 1360x768 1440x900 1600x900 1600x1200 1680x1050 1920x1080"
UP_TO_1440 = AUTO.replace("1920x1080", "1920x1080 2304x1440")
OLD = "320x200 320x240 640x400 640x480 800x600 1024x768 1152x864 1280x720 1280x800 1280x960 1280x1024 1366x768 1600x900 1600x1200 1680x1050 1920x1080"
SAYS = f"""Auto: {AUTO}
DirectDraw: {OLD}
540: 640x480 800x600 960x540 1024x768 1280x720 1280x768 1360x768
1440: {UP_TO_1440}
Native: {AUTO} 2560x1440 3616x2260
DirectDraw 1440: {OLD} 2560x1440
DXGI 1440: 1148x720 1280x720 1434x900 1600x900 1720x1080 1920x1080 2294x1440
"""


class Modes(unittest.TestCase):
    def test_one_list(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-Wall", "-Werror", "-fsanitize=address,undefined", Path(__file__).with_name("modes.c"), "-o", probe], check=True)
            self.assertEqual(subprocess.run([probe], capture_output=True, text=True, check=True).stdout, SAYS)

    def test_nobody_has_a_list_of_its_own(self):
        for name in ("w64/user32.m", "w64/d3d11.m", "runtime/d3d9_api.m", "runtime/ddraw.m", "runtime/user32.m", "ios/user32_uikit.m"):
            text = (ROOT / name).read_text()
            self.assertIn("modes.h\"", text, name)
            self.assertRegex(text, r"\b(usual|screen)_modes\(", name)
            self.assertNotRegex(text, r"\{ ?1600, ?900\}", name)


if __name__ == "__main__":
    unittest.main()
