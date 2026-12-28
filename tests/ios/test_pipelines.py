import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


@unittest.skipUnless(sys.platform == "darwin", "needs Metal")
class PipelineCacheTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.exe = Path(cls.tmp.name) / "pipeline_cache"
        subprocess.run(["clang", "-w", "-g", "-fno-objc-arc", "-fsanitize=address,undefined", "-DDAISY_IOS_D3D9",
                        "-I", ROOT / "runtime", "-o", cls.exe, ROOT / "tests/ios/pipeline_cache.m",
                        ROOT / "runtime/d3d9_shader.c", ROOT / "runtime/d3d9_ff.c",
                        "-framework", "Foundation", "-framework", "Metal", "-framework", "QuartzCore"], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def play(self, root, run):
        r = subprocess.run([self.exe, root, run], capture_output=True, text=True, timeout=120)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        return r.stderr

    def test_second_run_makes_nothing_while_drawing(self):
        with tempfile.TemporaryDirectory() as root:
            self.assertIn("compiled", self.play(root, "first"))
            self.assertIn("4 of 4 pipelines ready", self.play(root, "again"))

    def test_new_pipelines_do_not_hold_up_the_game(self):
        with tempfile.TemporaryDirectory() as root:
            self.play(root, "later")
            self.assertIn("6 of 6 pipelines ready", self.play(root, "later-again"))

    def test_new_shaders_do_not_hold_up_the_game(self):
        with tempfile.TemporaryDirectory() as root:
            said = self.play(root, "new")
            self.assertEqual(said.count("cannot translate"), 1)
            self.assertEqual(said.count("compiled"), 6)   # each function once
            self.assertIn("3 of 3 pipelines ready", self.play(root, "later-again"))

    def test_damaged_records_are_dropped(self):
        with tempfile.TemporaryDirectory() as root:
            self.play(root, "first")
            cache = Path(root) / "pipelines.cache"
            whole = cache.read_bytes()
            size = len(whole) // 4
            # one flipped byte, then a write cut short by the app being killed
            cache.write_bytes(whole[:40] + bytes([whole[40] ^ 1]) + whole[41:] + whole[:size // 2])
            self.assertIn("preparing 3 pipelines", self.play(root, "damaged"))
            self.assertEqual(len(cache.read_bytes()), 4 * size)

    def test_damaged_recipe_is_not_used(self):
        with tempfile.TemporaryDirectory() as root:
            self.play(root, "first")
            for recipe in (Path(root) / "learn/d3d9").glob("*.recipe"):
                recipe.write_bytes(recipe.read_bytes()[:-8])
            self.assertIn("0 of 4 pipelines ready", self.play(root, "damaged"))


@unittest.skipUnless(sys.platform == "darwin", "needs Metal")
class DrawTest(unittest.TestCase):
    def run_fixture(self, name, sources, *args):
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / name
            subprocess.run(["clang", "-w", "-g", "-O1", "-fno-objc-arc", "-fsanitize=address,undefined", "-DDAISY_IOS_D3D9",
                            "-I", ROOT / "runtime", "-o", exe, ROOT / f"tests/ios/{name}.m",
                            *(ROOT / "runtime" / s for s in sources), "-framework", "Foundation", "-framework", "Metal",
                            "-framework", "QuartzCore", "-Wl,-undefined,dynamic_lookup"], check=True)
            r = subprocess.run([exe, *args], capture_output=True, text=True, timeout=120,
                               env={**os.environ, "MTL_DEBUG_LAYER": "1"})
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_unchanged_state_can_be_left_out(self):
        self.run_fixture("draw_state", ["d3d9_shader.c", "d3d9_ff.c"], "check", "100")

    def test_unlock_copies_what_was_locked(self):
        self.run_fixture("buffer_lock", ["d3d9_shader.c", "d3d9_ff.c"])

    def test_volume_locks_and_pixel_counts(self):
        self.run_fixture("volume_query", ["d3d9_shader.c", "d3d9_ff.c", "com.c", "lowheap.c"])

    def test_clears_and_alpha_stay_with_their_target(self):
        self.run_fixture("targets", ["d3d9_draw.m", "d3d9_shader.c", "d3d9_ff.c", "com.c", "lowheap.c"])

    def test_released_resources_are_freed(self):
        self.run_fixture("release", ["d3d9_shader.c", "d3d9_ff.c", "com.c", "lowheap.c"])


if __name__ == "__main__":
    unittest.main()
