"""Moving a game's files on a device: ios/GameMove.m, with a made-up game. The drives are disk images. Needs macOS."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unicodedata
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import game_data  # noqa: E402
from test_game_place import Drive  # noqa: E402


@unittest.skipUnless(sys.platform == "darwin", "needs macOS")
class GameMove(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.made = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.made.cleanup)
        flags = ["-fobjc-arc", "-DDAISY_ZIP=1", "-fsanitize=address,undefined", "-Wall", "-Wextra", "-Werror", "-I", str(ROOT / "ios"), "-I", str(ROOT / "runtime")]
        parts = [str(ROOT / "ios" / n) for n in ("game_import.m", "zip_stream.m", "zip_blocks.c")]
        cls.tool, cls.saves = Path(cls.made.name) / "move", Path(cls.made.name) / "saves"
        for out, own in ((cls.tool, ["tests/ios/game_move_main.m", "ios/GameMove.m", "ios/GameSource.m"]), (cls.saves, ["tests/ios/saves_main.m", "ios/Saves.m"])):
            subprocess.run(["clang", *flags, *(str(ROOT / f) for f in own), *parts, "-framework", "Foundation", "-lz", "-lcompression", "-o", str(out)], check=True)

    def setUp(self):
        self.tmp = Path(os.path.realpath(tempfile.mkdtemp(prefix="transplant move ")))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.docs, self.root, self.game = self.tmp / "Documents", self.tmp / "Library/Game", self.tmp / "Paddle"
        self.docs.mkdir()
        self.files = {"Paddle.exe": b"MZ" + os.urandom(2 << 20), "Data/one.pak": os.urandom(3 << 20), "Data/two.pak": b"level " * 500000, "Data/Café.pak": os.urandom(2 << 20),
                      "small.txt": b"small", "settings.ini": b"q=1"}
        for rel, body in self.files.items():
            (self.game / rel).parent.mkdir(parents=True, exist_ok=True)
            (self.game / rel).write_bytes(body)
            os.utime(self.game / rel, (1.6e9, 1.6e9))      # a zip's times are 2 s apart: what is played now must not look as old
        self.manifest = self.tmp / "GameFiles.plist"
        game_data.write_manifest(self.game, self.manifest, "Paddle", ["Paddle.exe"])
        self.zip = self.docs / "Paddle-files.zip"

    def drive(self, *a, **k):
        d = Drive(self.tmp, *a, **k)
        self.addCleanup(lambda: subprocess.run(["hdiutil", "detach", "-quiet", "-force", d.at], capture_output=True))
        return d

    def run_(self, what, *more, code=0, **env):
        r = subprocess.run([self.tool, what, self.root, self.manifest, *map(str, more)], capture_output=True, env={**os.environ, "DAISY_TEST_DOCUMENTS": str(self.docs), **env})
        self.assertNotIn(b"Sanitizer", r.stderr)
        self.assertNotIn(b"runtime error", r.stderr)
        self.assertEqual(r.returncode, code, r.stdout[-600:] + r.stderr[-600:])
        return r.stdout if what == "read" else r.stdout.decode().strip()

    def install(self, zipped):
        if zipped:
            game_data.write_zip(self.game, self.zip)
        self.run_("import", self.zip if zipped else self.game, int(zipped))
        self.play()

    def play(self):
        """What a game leaves in its folder: a save, changed settings, a mod, a program that it updated, and a large file that it changed."""
        data = self.root / "data"
        self.wrote = {"Saves/slot1.sav": b"hours of play", "settings.ini": b"q=2", "mods/hat.dll": b"MZ a mod", "Paddle.exe": b"MZ patched by a mod" * 99999, "Data/two.pak": b"edited" * 400000}
        for rel, body in self.wrote.items():
            p = data / rel
            p.parent.mkdir(exist_ok=True)
            if p.exists():
                p.unlink()
            p.write_bytes(body)

    def state(self):
        return self.run_("state").split("\n")

    def whole(self):
        """Every file reads as the game expects it, and nothing that it wrote is lost."""
        for rel, body in {**self.files, **self.wrote}.items():
            self.assertEqual(hashlib.sha256(self.run_("read", rel)).digest(), hashlib.sha256(body).digest(), rel)
        saved = subprocess.run([self.saves, "files", self.root, self.manifest], capture_output=True, text=True, check=True).stdout.split("\n")
        self.assertIn("data/Saves/slot1.sav", saved)
        self.assertIn("data/settings.ini", saved)
        self.assertFalse([p for p in saved if "one.pak" in p])
        for rel in self.wrote:                                          # in the app itself, not only through the zip
            self.assertEqual((self.root / "data" / rel).read_bytes(), self.wrote[rel])

    def parts(self, *folders):
        return [p.name for f in folders for p in Path(f).iterdir() if ".transplant-moving-" in p.name]

    def test_a_zip_there_and_back(self):
        self.install(True)
        for fs in ("APFS", "ExFAT"):
            with self.subTest(fs):
                d = self.drive(fs + " Drive", fs=fs)
                self.assertEqual(self.run_("move", d.at), "moved")
                self.assertEqual(self.state(), ["zip", fs + " Drive", str(d.at / "Paddle-files.zip")])
                self.assertFalse(self.zip.exists())
                self.whole()
                d.pull()
                self.assertEqual(self.state()[0], "away")
                self.assertIn("is not connected", self.run_("move", "-", code=1))
                self.assertEqual((self.root / "data/Saves/slot1.sav").read_bytes(), b"hours of play")
                d.plug()
                self.whole()
                self.assertEqual(self.run_("move", "-"), "moved")
                self.assertEqual(self.state(), ["zip", "-", str(self.zip)])
                self.whole()
                self.assertEqual([p.name for p in d.at.iterdir() if not p.name.startswith(".")], [])

    def test_backups_after_a_move(self):
        def saves(what, *more):
            return subprocess.run([self.saves, what, self.root, self.manifest, *map(str, more)], capture_output=True, text=True, check=True).stdout.strip()
        self.install(True)
        before = saves("files")
        self.assertNotIn("Café.pak", unicodedata.normalize("NFC", before), "a file of the game, whatever way iOS spells it")
        old = saves("backup", self.tmp)
        d = self.drive()
        self.run_("move", d.at)
        self.assertEqual(saves("files"), before, "a backup and save sync go by these")
        d.pull()                                                        # and the drive is not needed for them
        self.assertEqual(saves("files"), before)
        new = saves("backup", self.docs)
        with zipfile.ZipFile(old) as a, zipfile.ZipFile(new) as b:
            self.assertEqual({n: a.read(n) for n in a.namelist() if n.startswith("data/")}, {n: b.read(n) for n in b.namelist() if n.startswith("data/")})
        saves("delete")
        self.assertFalse((self.root / "data/Saves/slot1.sav").exists())
        saves("restore", old)
        d.plug()
        self.whole()

    def test_restored_settings_outlive_the_next_start(self):
        def saves(what, *more):
            return subprocess.run([self.saves, what, self.root, self.manifest, *map(str, more)], capture_output=True, text=True, check=True).stdout.strip()
        self.install(True)
        old = saves("backup", self.tmp)
        saves("delete", "originals")
        self.assertFalse((self.root / "data/settings.ini").exists())
        saves("restore", old)
        self.run_("import", self.zip, 1)                                # as each start does: it brings what is missing
        for rel in ("Saves/slot1.sav", "settings.ini", "Data/two.pak"):
            self.assertEqual((self.root / "data" / rel).read_bytes(), self.wrote[rel], rel)
            self.assertIn("data/" + rel, saves("files").split("\n"))

    def test_unpacked_files_go_in_a_zip(self):
        self.install(False)
        d = self.drive()
        self.assertEqual(self.run_("move", d.at), "moved")
        at = d.at / "Paddle- The Game-files.zip"
        self.assertEqual(self.state(), ["zip", "Game Drive", str(at)])
        with zipfile.ZipFile(at) as z:                                  # any zip program opens it, and changed files and code are not in it
            self.assertIsNone(z.testzip())
            self.assertEqual({n: z.read(n) for n in z.namelist()}, {n: self.files[n] for n in ("Data/one.pak", "Data/Café.pak")})
        self.assertLess((self.root / "data/Data/one.pak").stat().st_blocks, 100)
        self.whole()
        self.assertEqual(self.run_("move", "-"), "moved")
        self.whole()
        self.assertFalse(at.exists())
        self.run_("import", self.state()[2], 0)                         # and unpacked again
        self.assertEqual(self.state()[0], "unpacked")
        self.whole()

    def test_cut_off_anywhere(self):
        for zipped in (True, False):
            self.root = self.tmp / f"Library/Game {zipped}"
            self.install(zipped)
            for point in ("copying", "copied", "named", "switched"):
                for pulled in (False, True):
                    with self.subTest(point, zipped=zipped, pulled=pulled):
                        d = self.drive(f"{point} {zipped} {pulled}") if not pulled else d
                        self.run_("move", d.at, code=9, DAISY_TEST_DIE=point)
                        if pulled and point != "switched":
                            d.pull()
                        self.whole()                                    # before anything is cleaned up
                        self.run_("settle")
                        self.whole()
                        if pulled and point != "switched":
                            self.assertIn("not finished", self.run_("move", self.tmp, code=1))
                            d.plug()
                            self.run_("settle")
                        self.assertEqual(self.parts(d.at, self.docs), [])
                        self.assertFalse((self.root / ".daisy-move.plist").exists())
                        moved = point == "switched"
                        self.assertEqual(self.state()[1], d.at.name[6:] if moved else "-")
                        self.assertEqual([p.name for p in d.at.iterdir() if p.suffix == ".zip" and not p.name.startswith(".")] != [], moved)
                        self.whole()
                        if moved:
                            if zipped:
                                self.assertFalse(self.zip.exists())
                            self.run_("move", "-")
                            if not zipped:
                                self.run_("import", self.state()[2], 0)
                                (self.root / ".daisy-zip.plist").unlink()
                            self.whole()
                d.pull()

    def test_canceled_and_no_space(self):
        self.install(True)
        d = self.drive("Small", size="203m", fs="ExFAT")
        self.assertIn("not enough space on Small", self.run_("move", d.at, code=1))
        d = self.drive()
        for limit in (1000, self.zip.stat().st_size + 1000):            # while it copies, and while it checks
            self.assertIn("Stopped", self.run_("move", d.at, f"cancel={limit}", code=1))
            self.assertEqual(self.parts(d.at), [])
            self.assertEqual(self.state(), ["zip", "-", str(self.zip)])
            self.whole()

    def test_other_files_stay(self):
        self.install(True)
        d = self.drive()
        (d.at / "Paddle-files.zip").write_bytes(b"someone else's")
        self.assertEqual(self.run_("move", d.at, "shared"), "moved")
        self.assertTrue(self.zip.exists(), "another game reads from it")
        self.assertEqual((d.at / "Paddle-files.zip").read_bytes(), b"someone else's")
        self.assertEqual(self.state()[2], str(d.at / "Paddle-files 2.zip"))
        self.whole()
        self.assertIn("in that folder already", self.run_("move", d.at, code=1))

    def test_a_zip_that_was_picked_by_itself(self):
        d = self.drive()
        self.zip = d.at / "Mine.zip"
        self.install(True)
        self.assertEqual(self.run_("move", "-"), "moved")
        self.assertEqual(self.state(), ["zip", "-", str(self.docs / "Mine.zip")])
        self.assertFalse(self.zip.exists())
        self.whole()

    def test_nothing_to_move(self):
        self.assertIn("missing", self.run_("move", self.tmp, code=1))
        self.install(False)
        self.assertIn("on this device already", self.run_("move", "-", code=1))
        for n in ("one", "Café"):
            (self.root / f"data/Data/{n}.pak").write_bytes(b"changed")
        self.assertIn("nothing to move", self.run_("move", self.tmp, code=1))


if __name__ == "__main__":
    unittest.main()
