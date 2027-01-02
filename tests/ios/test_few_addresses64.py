"""An iPhone has about 6 GB of addresses for all of an app. A 64-bit program that reserves much more than it uses gets its reservation, and the unused
end is given back when addresses get few. One large piece is kept aside for a block that fits nowhere else. No block of the program is put there meanwhile: Unreal
tells objects that are never deleted by their address in its reservation. A block that cannot be recorded is refused: Unreal stops when it frees one that Windows does not know."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class FewAddresses(unittest.TestCase):
    def test_few_addresses(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-Wno-everything", "-DW64_TEST_LIST", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", Path(__file__).with_name("few_addresses64.c"), ROOT / "w64/disk_memory.c", "-o", probe], check=True)
            for args, says in (([], "are given back"), (["list"], "no block of the program is there"), (["aside"], "there is no other room"), (["gaps"], "are kept aside"), (["reserved"], "there is no other room"), (["habits"], "keeps its blocks on boundaries of 32 MB"), (["behind"], "addresses are few"), (["phone"], "on a boundary that the program will keep")):
                run = subprocess.run([probe, *args], capture_output=True, text=True, timeout=60, env={**os.environ, "W64_FEW": "2"})
                self.assertEqual((run.returncode, run.stdout), (0, "ok\n"), run.stderr[-2000:])
                self.assertIn(says, run.stderr)


if __name__ == "__main__":
    unittest.main()
