"""Sound and frames stop when the app leaves the screen, and go on when it is back or an interruption ends."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import unittest

HERE = Path(__file__).resolve().parent


class BackgroundTest(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin" and platform.machine() == "arm64", "needs Mac Catalyst")
    def test_leave_and_return(self):
        sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / "background"
            subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-target", "arm64-apple-ios18.0-macabi",
                            "-isystem", sdk + "/System/iOSSupport/usr/include",
                            "-iframework", sdk + "/System/iOSSupport/System/Library/Frameworks",
                            "-fobjc-arc", "-Wall", "-Werror", "-DDAISY_TOUCH_CONTROLLER=1", "-DAWAY_FRAME=2",
                            "-framework", "UIKit", "-framework", "Foundation", "-framework", "AVFoundation",
                            "-framework", "AudioToolbox", "-framework", "QuartzCore",
                            HERE / "background.m", HERE.parents[1] / "ios" / "Background.m", "-o", exe], check=True)
            subprocess.run([exe], check=True, timeout=60)

    def test_every_output_is_covered(self):
        """A file that starts an Audio Queue must include Background.h, or its sound goes on in the background."""
        root = HERE.parents[1]
        for folder in ("runtime", "w64", "ios"):
            for path in (root / folder).rglob("*.[cm]"):
                text = path.read_text(errors="replace")
                if "AudioQueueStart(" in text and path.name != "Background.m":
                    self.assertIn("Background.h", text, path)


if __name__ == "__main__":
    unittest.main()
