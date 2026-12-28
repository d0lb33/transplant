"""A 64-bit program's DirectInput mouse reports movement, the wheel and its buttons (w64/dinput.c), and user32.m tells it of them."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class DInputMouse(unittest.TestCase):
    def test_movement(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-Wno-everything", f"-I{ROOT / 'w64'}", f"-I{ROOT / 'runtime'}", f"-I{ROOT / 'runtime/arm64'}",
                            "-undefined", "dynamic_lookup", Path(__file__).with_name("dinput_mouse64.c"), "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=30)
            self.assertEqual((run.returncode, run.stdout), (0, "ok\n"), run.stderr[-2000:])

    def test_is_told_before_raw_input_is_asked_for(self):
        """Both windows, Mac and iOS: a program that reads DirectInput never registers for raw input."""
        lines = [x for x in (ROOT / "w64/user32.m").read_text().splitlines() if x.startswith("static void rawpush(")]
        self.assertEqual(len(lines), 2)
        for line in lines:
            self.assertLess(line.index("w64_mouse_moved("), line.index("return;"))


if __name__ == "__main__":
    unittest.main()
