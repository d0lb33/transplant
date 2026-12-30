"""The Windows functions that large 64-bit games' engines ask for (w64/engines.c), found by name as a game finds them."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Engines(unittest.TestCase):
    def test_configuration_manager_provider(self):
        import variants64
        self.assertTrue(variants64.windows("cfgmgr32.dll"))

    def test_each_function(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-w", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", Path(__file__).with_name("engines64.c"), ROOT / "w64/engines.c", ROOT / "w64/gap.c", ROOT / "w64/acm.c", ROOT / "w64/disk_memory.c",
                            ROOT / "w64/shell.c", "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=60)
            self.assertEqual((run.returncode, run.stdout), (0, "passed\n"), run.stderr[-2000:])
            self.assertNotIn("MissingWithoutTrace", run.stderr)
            self.assertIn("getprocaddress failed for kernel32.dll!missingwithtrace", run.stderr.lower())


if __name__ == "__main__":
    unittest.main()
