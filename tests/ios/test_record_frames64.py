"""A recording of a running game's frames, and the comparison that finds the draw that made one of them differ (w64/d3d11_record.h, tools/record_frames.py)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import contextlib
import io
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class RecordFrames(unittest.TestCase):
    def test_finds_the_draw(self):
        try:
            import numpy  # noqa: F401
        except ImportError:
            self.skipTest("the tool needs NumPy")
        sys.path.insert(0, str(ROOT / "tools"))
        import record_frames
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-w", f"-I{ROOT / 'w64'}", f"-I{ROOT / 'runtime'}", f"-I{ROOT / 'runtime/arm64'}", "-undefined", "dynamic_lookup",
                            "-framework", "Cocoa", "-framework", "Metal", "-framework", "QuartzCore", Path(__file__).with_name("record_frames64.m"), "-o", tmp / "probe"], check=True)
            (tmp / "record").write_text("12\n")
            run = subprocess.run([tmp / "probe", tmp], capture_output=True, text=True, timeout=60)
            if "no GPU" in run.stdout:
                self.skipTest("no GPU")
            self.assertEqual(run.returncode, 0, run.stderr[-2000:])
            self.assertFalse((tmp / "record").exists())
            text = io.StringIO()
            with contextlib.redirect_stdout(text):
                first = record_frames.compare(tmp / "Recording", tmp / "out")
            self.assertEqual(list(first), [5, 7], text.getvalue())
            self.assertIn("ps_colour", text.getvalue())
            self.assertIn("(there c0=", text.getvalue())
            self.assertRegex(text.getvalue(), r"changed before the GPU was done: frame 7 pass \d+ ps_colour c0=\d+ from byte 8 of 16: 0.9, was 0.4")
            self.assertTrue((tmp / "out/shown-005.png").exists())


if __name__ == "__main__":
    unittest.main()
