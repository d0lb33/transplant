"""Exercise the XInput snapshot without requiring UIKit or a controller."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile
import unittest


class ControllerTest(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin" and platform.machine() == "arm64", "needs Mac Catalyst")
    def test_controls(self):
        subprocess.run(["sh", Path(__file__).with_name("touch_ui.sh"), "mac"], check=True, timeout=120)

    @unittest.skipUnless(shutil.which("cc"), "needs a C compiler")
    def test_sampling(self):
        source = Path(__file__).with_name("touch.c")
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / "touch"
            subprocess.run(["cc", "-std=c11", "-Wall", "-Werror", source,
                            "-o", exe, "-lm"], check=True)
            subprocess.run([exe], check=True)
