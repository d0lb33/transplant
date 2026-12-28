"""Check Win64 event lifetime and signaling with the actual runtime under sanitizers."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class EventHandles(unittest.TestCase):
    def test_waits_io_and_concurrent_close(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "events"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-fsanitize=address,undefined",
                            "-fno-sanitize-recover=all", "-undefined", "dynamic_lookup",
                            *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            Path(__file__).with_name("event_handles64.c"), "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stderr)


if __name__ == "__main__":
    unittest.main()
