"""A mouse button does not stay down in a 64-bit game on a Mac when its release goes elsewhere, as it does for the click on the
title bar that brings the game back to the front."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class MouseRelease(unittest.TestCase):
    def test_a_lost_release(self):
        up = re.search(r"^static void buttons_up\(.*$", (ROOT / "w64/user32.m").read_text(), re.M)[0]
        text = Path(__file__).with_name("mouse_release64.m").read_text().replace("\nUP\n", f"\n{up}\n").replace("../../w64", f"{ROOT}/w64")
        sdk = subprocess.run(["xcrun", "--show-sdk-path"], capture_output=True, text=True, check=True).stdout.strip()
        with tempfile.TemporaryDirectory() as tmp:
            source, probe = Path(tmp) / "m.m", Path(tmp) / "m"
            source.write_text(text)
            subprocess.run(["xcrun", "clang", "-target", "arm64-apple-ios17.0-macabi", "-isysroot", sdk, "-iframework", f"{sdk}/System/iOSSupport/System/Library/Frameworks", "-w",
                            *(x for f in ("UIKit", "Foundation", "CoreGraphics") for x in ("-framework", f)), source, "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=30)
            self.assertEqual((run.returncode, run.stdout), (0, "ok\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
