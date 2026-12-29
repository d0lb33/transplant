"""A 64-bit game on a Mac takes the mouse and lets it go without the pointer jumping: it stays where it is, and goes where the
program has its own."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class MousePlace(unittest.TestCase):
    def test_one_pointer(self):
        handlers = "\n".join(re.findall(r"^- \(void\)on(?:Hover:|Scroll:|Left).*?^}", (ROOT / "w64/user32.m").read_text(), re.M | re.S))
        text = Path(__file__).with_name("mouse_place64.m").read_text().replace("../../w64", f"{ROOT}/w64").replace("\nHANDLERS\n", f"\n{handlers}\n")
        sdk = subprocess.run(["xcrun", "--show-sdk-path"], capture_output=True, text=True, check=True).stdout.strip()
        with tempfile.TemporaryDirectory() as tmp:
            source, probe = Path(tmp) / "m.m", Path(tmp) / "m"
            source.write_text(text)
            subprocess.run(["xcrun", "clang", "-target", "arm64-apple-ios17.0-macabi", "-isysroot", sdk, "-iframework", f"{sdk}/System/iOSSupport/System/Library/Frameworks", "-w",
                            *(x for f in ("UIKit", "Foundation", "CoreGraphics", "QuartzCore") for x in ("-framework", f)), source, "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=30)
            self.assertEqual((run.returncode, run.stdout), (0, "ok\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
