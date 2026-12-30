"""Unity's C# heap gives empty blocks back at a full collection: a city builder's menu kept 231 MB of them. Unity's copy of the
collector had a fixed number of collections in place of the one that was asked for. The heap can also be in files, for iOS. The runtime takes minutes to build, so this needs one:
UNITY_MONO_RUNTIME is the libmono-2.0.dylib of a build, in its unity64/images/runtime."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
RUNTIME = os.environ.get("UNITY_MONO_RUNTIME", "")


class EmptyBlocks(unittest.TestCase):
    def test_runtime_asks_for_it(self):
        patch = (ROOT / "tools/unity_patches/unity-2022.3-mbe/34-return-empty-blocks.patch").read_text()
        self.assertIn("+\tGC_set_force_unmap_on_gcollect (1);", patch)

    @unittest.skipUnless(RUNTIME, "UNITY_MONO_RUNTIME is not set")
    def test_blocks_go_back(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-Wno-everything", Path(__file__).with_name("unity_empty_blocks.c"),
                            ROOT / "w64/disk_memory.c", "-o", probe], check=True)
            for files in ([], ["files"]):
                run = subprocess.run([probe, RUNTIME, *files], capture_output=True, text=True, timeout=60)
                self.assertEqual((run.returncode, run.stdout), (0, "ok\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
