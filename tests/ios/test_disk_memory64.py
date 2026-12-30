"""A 64-bit program's large blocks are files that the system may write out, so they do not count against the limit iOS has for an app
(Halo: Reach fills 1.1 GB of one block). Without room on the disk they are ordinary memory."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class DiskMemory(unittest.TestCase):
    def test_large_blocks(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")), "-undefined", "dynamic_lookup",
                            Path(__file__).with_name("disk_memory64.c"), ROOT / "w64/disk_memory.c", "-o", probe], check=True)
            files = Path(tmp) / "files"
            files.mkdir()
            for args, env, want in (([], {"TMPDIR": str(files)}, "counted 0\nsmall counted 0\nreserved counted 0\nheap counted 0\nok\n"), (["off"], {"W64_DISK_MEMORY": "0"}, "ordinary 1\nsmall ordinary 1\nreserved ordinary 1\nok\n"),
                                    (["off"], {"TMPDIR": "/nowhere"}, "ordinary 1\nsmall ordinary 1\nreserved ordinary 1\nok\n")):
                run = subprocess.run([probe, *args], capture_output=True, text=True, timeout=60, env={**os.environ, **env})
                self.assertEqual((run.returncode, run.stdout), (0, want), run.stderr[-2000:])
            self.assertEqual(list(files.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
