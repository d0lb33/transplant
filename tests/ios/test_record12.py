"""Two frames of a Direct3D 12 program, step by step, and the first one with numbers that are not numbers (w64/d3d12_record.h, tools/read_steps.py)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Record12(unittest.TestCase):
    def test_finds_the_step(self):
        try:
            import numpy as np
        except ImportError:
            self.skipTest("the tool needs NumPy")
        sys.path.insert(0, str(ROOT / "tools"))
        import read_steps
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-fsanitize=address", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")), "-undefined", "dynamic_lookup",
                            *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)), Path(__file__).with_name("d3d12_record.m"), ROOT / "w64/disk_memory.c", "-o", tmp / "probe"], check=True)
            (tmp / "record").write_text("1\n")
            run = subprocess.run([tmp / "probe", tmp], capture_output=True, text=True, timeout=60, env={"MTL_DEBUG_LAYER": "1"})
            if "no GPU" in run.stdout:
                self.skipTest("no GPU")
            self.assertEqual(run.returncode, 0, run.stderr[-3000:])
            self.assertFalse((tmp / "record").exists())
            x, y, z = (line.split()[1] for line in run.stdout.splitlines())
            got = read_steps.steps(tmp / "Recording")
            # in the order they ran, not the order they were recorded; the textures that are gone are not there
            self.assertEqual([(s["frame"], s["id"], s["names"], s["reads"]) for s in got], [step for f in (0, 1) for step in ((f, x, ["cs_good:MainCS"], [x]), (f, y, ["ps_broken"], []), (f, z, ["cs_after"], [y]))], run.stderr[-2000:])
            self.assertEqual([(s["nan"], s["inf"], s["black"]) for s in got[:3]], [(0, 0, 128 * 256), (30, 6 * 256, 0), (30, 6 * 256, 0)])
            self.assertTrue(np.isnan(got[1]["pic"][0, 0]).all() and np.isnan(got[1]["pic"][1, 4]).all() and got[1]["pic"][64, 64, 0] == .25)      # thin ones are in the small picture
            self.assertRegex(run.stderr, rf"step \d+\.\d+ wrote 30 not-a-number and 1536 infinite of 65536: pass 0 {y} ")
            self.assertIn("2 textures with broken numbers", run.stderr)
            tool = subprocess.run([sys.executable, ROOT / "tools/read_steps.py", tmp / "Recording", "--bad", "--out", tmp / "out"], capture_output=True, text=True, check=True)
            self.assertEqual([line.split()[4] for line in tool.stdout.splitlines()], [y, z])
            self.assertEqual(len(list((tmp / "out").glob("*.png"))), 2)


if __name__ == "__main__":
    unittest.main()
