"""A 64-bit program's WASAPI sound without gaps on a device that takes 20 to 25 ms at once: Windows takes 10 ms at a time and wakes the program
after each. Woken once for three of those, a program with a short buffer left a gap many times a second, a steady tick (w64/game.m, pace)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class SoundSteps(unittest.TestCase):
    def test_no_gaps(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-w", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")), "-undefined", "dynamic_lookup",
                            Path(__file__).with_name("sound_steps64.m"), *(x for f in ("AudioToolbox", "Foundation", "GameController", "AppKit") for x in ("-framework", f)), "-o", probe], check=True)
            # frames the device takes at once, frames the program writes, the buffer it asks for (100 ns), only one write each time it is woken
            cases = [(512, 512, 306666, 0), (1024, 512, 306666, 0), (1200, 512, 306666, 0), (1024, 480, 300000, 1), (1200, 480, 300000, 1), (1024, 1024, 513333, 0)]
            runs = [(case, subprocess.Popen([probe, *map(str, case)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)) for case in cases]
            for case, run in runs:
                out, err = run.communicate(timeout=60)
                with self.subTest(case):
                    self.assertEqual(run.returncode, 0, err[-2000:])
                    self.assertRegex(out, r"^gaps 0 lost 0 first after \d\d? ms\n$", err[-2000:])


if __name__ == "__main__":
    unittest.main()
