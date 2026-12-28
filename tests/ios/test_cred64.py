"""Windows' saved sign-ins for 64-bit games (w64/cred.m). Made-up ones, in a file of the test's own and never the Keychain."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import os
import stat
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class SavedSignIns(unittest.TestCase):
    def test_kept_for_the_next_launch(self):
        for check in ([], ["-fsanitize=address,undefined", "-mllvm", "-asan-globals=0"]):
            with tempfile.TemporaryDirectory() as tmp:
                probe, kept = Path(tmp) / "probe", Path(tmp) / "kept.plist"
                subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-w", *check, *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")), "-undefined", "dynamic_lookup",
                                Path(__file__).with_name("cred64.c"), ROOT / "w64/cred.m", "-framework", "Foundation", "-framework", "Security", "-o", probe], check=True)
                for part in ("keep", "again"):
                    run = subprocess.run([probe, part], capture_output=True, text=True, timeout=60, env={**os.environ, "W64_CRED_FILE": str(kept)})
                    self.assertEqual((run.returncode, run.stdout, run.stderr), (0, "passed\n", ""), run.stderr[-3000:])
                    self.assertEqual(stat.S_IMODE(kept.stat().st_mode), 0o600)


if __name__ == "__main__":
    unittest.main()
