"""A failure on the GPU names its pass, and Direct3D 11 goes on in a new queue (w64/d3d11.m)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class GPUFails(unittest.TestCase):
    def test_says_where_and_goes_on(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)),
                            Path(__file__).with_name("gpu_fails64.m"), "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=60)
            if run.stdout in ("no GPU\n", "nothing failed\n"):
                self.skipTest(run.stdout.strip())
            self.assertEqual((run.returncode, run.stdout), (0, "ok\n"), run.stderr[-2000:])
            self.assertIn("d3d11: GPU error: ", run.stderr)
            self.assertRegex(run.stderr, r"pass \d+, 16x16, targets 70, 1 pipelines: vs_all\+ps_reads")
            self.assertEqual(run.stderr.count("drawing goes on in a new queue"), 1)


if __name__ == "__main__":
    unittest.main()
