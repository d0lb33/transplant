"""A 64-bit program that asks for the mouse as pointer messages, as Unity 6 does, gets them, and the older ones from DefWindowProc."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class MousePointer(unittest.TestCase):
    def test_messages(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-Wall", "-Wno-unused", "-fsanitize=address,undefined", Path(__file__).with_name("mouse_pointer64.c"), "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=30)
            self.assertEqual((run.returncode, run.stdout), (0, "ok\n"), run.stderr[-2000:])

    def test_every_mouse_message_goes_through_it(self):
        text = (ROOT / "w64/win.h").read_text()
        self.assertEqual(text.count("as_pointer(o, sx, sy); return 1;"), 2)   # the wheel, and the rest
        self.assertIn("from_pointer(w, m, wp, lp, &was) ? wsend(", text)


if __name__ == "__main__":
    unittest.main()
