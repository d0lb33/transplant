"""What a Mac game writes into its own folder: ios/MacFiles.m keeps it with the saves, over updates of the game. Needs macOS."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


@unittest.skipUnless(sys.platform == "darwin", "needs macOS")
class MacFiles(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.made = tempfile.TemporaryDirectory()
        cls.tool = Path(cls.made.name) / "files"
        subprocess.run(["clang", "-fobjc-arc", "-fsanitize=address,undefined", "-Wall", "-Werror", "-I", ROOT / "ios", ROOT / "tests/ios/mac_files_main.m",
                        ROOT / "ios/MacFiles.m", "-framework", "Foundation", "-o", cls.tool], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.made.cleanup()

    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.at = Path(self.dir.name).resolve()
        self.root = self.at / "root"
        self.kept = self.root / "Game Folder"
        self.game = self.package("one")

    def package(self, version, came=True, **more):
        top = self.at / f"{version}.game"
        for path, text in {"program": "code", "assets/a.txt": version, "config.ini": "sound=1", **more}.items():
            f = top / "Mac/Game" / path
            f.parent.mkdir(parents=True, exist_ok=True)
            f.write_text(text)
        (top / "Info.plist").write_bytes(plistlib.dumps({"TransplantCode": ["game.dylib", "Mac/Game/program"], "TransplantLinks": {"Mac/Game/lib.dylib": "lib.1.dylib"}}))
        if came:
            self.run_("came", top)
        return top

    def run_(self, *args):
        r = subprocess.run([self.tool, *args], capture_output=True, text=True)
        self.assertEqual((r.returncode, r.stderr), (0, ""))

    def play(self, *steps, game=None):
        folder = (game or self.game) / "Mac/Game"
        self.run_("place", folder.parents[1], self.root)
        for step in steps:
            step(folder)
        self.run_("collect", folder.parents[1], self.root)

    @staticmethod
    def write(path, text):
        def step(folder):
            (folder / path).parent.mkdir(parents=True, exist_ok=True)
            (folder / path).write_text(text)
        return step

    def saves(self):
        return {str(p.relative_to(self.kept / "Game")): p.read_text() for p in self.kept.rglob("*") if p.is_file()}

    def test_an_update_keeps_what_the_game_wrote(self):
        os.symlink("lib.1.dylib", self.game / "Mac/Game/lib.dylib")                # made at the first start
        self.play(self.write("userdata/world/1.sav", "w"), self.write("log.txt", "l"), self.write("config.ini", "sound=0"), self.write("assets/cache", "c"))
        saves = {"userdata/world/1.sav": "w", "log.txt": "l", "config.ini": "sound=0", "assets/cache": "c"}
        self.assertEqual(self.saves(), saves)
        two = self.package("two")
        shutil.rmtree(self.game)
        seen = {}
        self.play(lambda f: seen.update({n: (f / n).read_text() for n in [*saves, "assets/a.txt"]}), game=two)
        self.assertEqual(seen, {**saves, "assets/a.txt": "two"})
        self.assertEqual(self.saves(), saves)

    def test_later_runs_change_the_same_files(self):
        self.play(self.write("userdata/1.sav", "a"), self.write("userdata/2.sav", "a"), self.write("top.sav", "a"), self.write("old.sav", "a"))

        def swap(folder):                               # as many games save: a new file, then renamed over the old one
            (folder / "new").write_text("b")
            (folder / "new").rename(folder / "top.sav")
        self.play(self.write("userdata/1.sav", "b"), swap, lambda f: (f / "userdata/2.sav").unlink(), lambda f: (f / "old.sav").unlink())
        self.assertEqual(self.saves(), {"userdata/1.sav": "b", "top.sav": "b"})
        self.play(lambda f: self.assertFalse((f / "old.sav").exists()))
        self.assertEqual(self.saves(), {"userdata/1.sav": "b", "top.sav": "b"})

    def test_restored_and_deleted_saves(self):
        self.play(self.write("config.ini", "sound=0"), self.write("1.sav", "a"))
        (self.kept / "Game/config.ini").write_text("sound=5")                      # a backup, or another device
        (self.kept / "Game/2.sav").write_text("z")
        self.play(lambda f: self.assertEqual(((f / "config.ini").read_text(), (f / "2.sav").read_text()), ("sound=5", "z")))
        shutil.rmtree(self.kept)
        self.play(lambda f: self.assertEqual((f / "config.ini").exists() and [(f / n).is_symlink() for n in ("1.sav", "2.sav")], [False, False]))
        self.assertEqual(self.saves(), {})

    def test_the_app_moved_and_a_run_that_was_cut_off(self):
        self.run_("place", self.game, self.root)
        self.write("userdata/1.sav", "a")(self.game / "Mac/Game")                    # iOS ended the app: nothing was collected
        self.run_("collect", self.game, self.root)
        self.run_("place", self.game, self.root)
        moved = self.at / "elsewhere"
        moved.mkdir()
        shutil.move(self.game, moved / "one.game")
        shutil.move(self.root, moved / "root")
        self.root, self.kept = moved / "root", moved / "root/Game Folder"
        self.play(lambda f: self.assertEqual((f / "userdata/1.sav").read_text(), "a"), game=moved / "one.game")
        self.assertEqual(self.saves(), {"userdata/1.sav": "a"})

    def test_a_package_from_before(self):
        old, new = self.package("old", came=False), self.package("new")
        self.write("userdata/1.sav", "a")(old / "Mac/Game")
        self.run_("collect", old, self.root, new)
        self.assertEqual(self.saves(), {"userdata/1.sav": "a"})

    def test_code_and_the_games_own_files_stay(self):
        (self.game / "Mac/Game/program").write_text("signed again")
        self.play()
        self.assertFalse(self.kept.exists())


if __name__ == "__main__":
    unittest.main()
