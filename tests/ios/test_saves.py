"""Backups of saves: ios/Saves.m finds what a game wrote, zips it, and puts it back in another copy of the game. Needs macOS."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import json
import os
import plistlib
import subprocess
import sys
import tempfile
import unittest
import unittest.mock
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


@unittest.skipUnless(sys.platform == "darwin", "needs macOS")
class Saves(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.made = tempfile.TemporaryDirectory()
        cls.tool = Path(cls.made.name) / "saves"
        subprocess.run(["clang", "-fobjc-arc", "-fsanitize=address,undefined", "-Wall", "-Werror", "-I", str(ROOT / "ios"), "-I", str(ROOT / "runtime"),
                        str(ROOT / "tests/ios/saves_main.m"), *(str(ROOT / "ios" / n) for n in ("Saves.m", "game_import.m", "zip_stream.m", "zip_blocks.c")),
                        "-framework", "Foundation", "-lz", "-lcompression", "-o", str(cls.tool)], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.made.cleanup()

    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.at = Path(self.dir.name).resolve()
        self.manifest = self.at / "GameFiles.plist"
        self.shipped = {"game.exe": b"MZ program", "maps/one.map": b"map" * 100, "settings.ini": b"sound=1"}
        self.manifest.write_bytes(plistlib.dumps({"format": 1, "files": [{"path": k, "size": len(v), "sha256": "0"} for k, v in self.shipped.items()]}))

    def game(self, name, apart=True):
        root = self.at / name
        notes = {}
        for path, data in self.shipped.items():
            self.write(root, "data/" + path, data)
            st = (root / "data" / path).stat()
            is_ = [st.st_size, st.st_mtime_ns // 10**9, st.st_mtime_ns % 10**9]
            notes[path] = (["0"] if apart else []) + is_
        (root / (".daisy-import.plist" if apart else ".daisy-seed.plist")).write_bytes(plistlib.dumps(notes))
        (root / ".daisy-seeded").write_text("stamp")
        return root

    def write(self, root, path, data, when=None):
        f = root / path
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_bytes(data)
        if when:
            os.utime(f, (when, when))

    def run_(self, what, root, *more, manifest=True, ok=True):
        r = subprocess.run([self.tool, what, root, self.manifest if manifest else "-", *more], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0 if ok else 1, r.stdout + r.stderr)
        self.assertNotIn("Sanitizer", r.stderr)
        self.assertNotIn("runtime error", r.stderr)
        return r.stdout.strip()

    def played(self, name="ipad", **k):
        root = self.game(name, **k)
        self.write(root, "drive_c/Documents and Settings/Player/My Documents/My Games/Test/slot1.sav", os.urandom(700000), 1700000000)
        self.write(root, "registry.txt", b"HKCU\\Test\tname\t1\tx\n")
        self.write(root, "data/.daisy-registry", b"wide game")
        self.write(root, "data/save/Größe 2.sav", b"two", 1600000000)
        self.write(root, "data/save/empty", b"")
        self.write(root, "data/settings.ini", b"sound=0 changed")
        self.write(root, "data/patched.dll", b"MZ not a save")
        self.write(root, "data/half.daisy-tmp", b"")
        self.write(root, ".hidden/ours", b"no")
        return root

    SAVES = ["data/.daisy-registry", "data/save/Größe 2.sav", "data/save/empty", "data/settings.ini",
             "drive_c/Documents and Settings/Player/My Documents/My Games/Test/slot1.sav", "registry.txt"]

    def test_a_mac_games_own_folders(self):
        with unittest.mock.patch.dict(os.environ, MAC_GAME="1"):
            one, other = self.at / "one", self.at / "other"
            other.mkdir()
            saves = [".config/game/save.txt", ".gamerc", "Library/Application Support/Game/Level: 2?.sav", "Library/Preferences/game.plist"]
            for path in saves + [".daisy-seeded", "Library/Caches/shaders"]:
                self.write(one, path, path.encode())
            self.assertEqual(self.run_("files", one, manifest=False).splitlines(), saves)
            self.run_("backup", one, self.at / "out", manifest=False)
            self.run_("restore", other, next((self.at / "out").glob("*.zip")), manifest=False)
            self.assertEqual(self.run_("files", other, manifest=False).splitlines(), saves)
            self.assertEqual((other / saves[2]).read_text(), saves[2])

    def test_only_what_the_game_wrote(self):
        self.assertEqual(self.run_("files", self.played()).splitlines(), self.SAVES)
        self.assertEqual(self.run_("files", self.played("inside", apart=False), manifest=False).splitlines(), self.SAVES)
        self.assertIn("has not saved anything yet", self.run_("backup", self.game("new"), self.at / "out", ok=False))

    def test_an_ordinary_zip_that_restores_elsewhere(self):
        one = self.played()
        made = Path(self.run_("backup", one, self.at / "out"))
        self.assertRegex(made.name, r"^Test Game Saves \d{4}-\d\d-\d\d \d\d\.\d\d\.\d\d\.zip$")
        subprocess.run(["unzip", "-tq", made], check=True, capture_output=True)
        with zipfile.ZipFile(made) as z:
            self.assertIsNone(z.testzip())
            self.assertEqual(z.namelist()[0], "Transplant Save.json")
            self.assertEqual(sorted(z.namelist()[1:]), sorted(self.SAVES))
            self.assertEqual(json.loads(z.read("Transplant Save.json"))["game"], "test.game")
        two = self.game("iphone")
        self.write(two, "data/Save/newer.sav", b"goes")
        self.write(two, "data/Save/Grösse 3.sav", b"other file")
        self.write(two, "data/Save/größe 2.SAV", b"same file, spelled as this game did")
        self.run_("restore", two, made)
        for path in self.SAVES:
            there = two / path.replace("data/save/Größe 2.sav", "data/Save/größe 2.SAV").replace("data/save/", "data/Save/")
            self.assertEqual(there.read_bytes(), (one / path).read_bytes(), path)
            self.assertEqual(int(there.stat().st_mtime), int((one / path).stat().st_mtime), path)
        self.assertEqual(sorted(p.name for p in (two / "data/Save").iterdir()), ["empty", "größe 2.SAV"])
        self.assertEqual((two / "data/game.exe").read_bytes(), b"MZ program")
        self.assertFalse(list(two.glob(".restore-*")))

    def test_delete(self):
        root = self.played()
        self.run_("delete", root)
        self.assertEqual(self.run_("files", root).splitlines(), ["data/settings.ini"])      # it came with the game, and there is no zip to get it from
        self.assertFalse((root / "drive_c").exists())
        self.assertEqual((root / "data/maps/one.map").read_bytes(), self.shipped["maps/one.map"])
        self.assertTrue((root / "data/patched.dll").exists())
        self.run_("delete", root, "originals")
        self.assertFalse((root / "data/settings.ini").exists())
        self.assertNotIn("settings.ini", plistlib.loads((root / ".daisy-import.plist").read_bytes()))

    def test_restored_files_are_the_players(self):
        """Settings as large as the game's own, and of the same second, are in the next backup, also after all was deleted."""
        root = self.game("ipad")
        notes = plistlib.loads((root / ".daisy-import.plist").read_bytes())
        notes["settings.ini"] = ["0", 7, 1700000000, 0]                       # as from a zip, whose times are whole seconds
        (root / ".daisy-import.plist").write_bytes(plistlib.dumps(notes))
        self.write(root, "data/settings.ini", b"sound=0", 1700000000.5)
        made = self.run_("backup", root, self.at / "out")
        for more in ([], ["originals"]):
            with self.subTest(more):
                self.run_("delete", root, *more)
                self.run_("restore", root, made)
                self.assertEqual((root / "data/settings.ini").read_bytes(), b"sound=0")
                self.assertEqual(self.run_("files", root).splitlines(), ["data/settings.ini"])
                self.run_("backup", root, self.at / "again")
        row = plistlib.loads((root / ".daisy-import.plist").read_bytes())["settings.ini"]
        self.assertEqual((row[0], row[3]), ("0", -1))
        self.run_("delete", root, "originals")
        self.assertFalse((root / "data/settings.ini").exists())

    def rewritten(self, made, change=lambda name, data: (name, data), info=lambda i: None, more=()):
        bad = self.at / "bad.zip"
        with zipfile.ZipFile(made) as a, zipfile.ZipFile(bad, "w") as b:
            for n in a.namelist():
                data = a.read(n)
                if n == "Transplant Save.json":
                    d = json.loads(data)
                    info(d)
                    data = json.dumps(d).encode()
                name, data = change(n, data)
                if name:
                    b.writestr(name, data)
            for name, data in more:
                b.writestr(name, data)
        return bad

    def test_a_bad_backup_changes_nothing(self):
        made = Path(self.run_("backup", self.played(), self.at / "out"))
        root = self.played("other")
        before = {p: p.read_bytes() for p in root.rglob("*") if p.is_file()}
        cut = self.at / "cut.zip"
        cut.write_bytes(made.read_bytes()[:-40000])
        flipped = bytearray(made.read_bytes())
        flipped[len(flipped) // 2] ^= 255
        damaged = self.at / "damaged.zip"
        damaged.write_bytes(flipped)
        plain = self.at / "plain.zip"
        with zipfile.ZipFile(plain, "w") as z:
            z.writestr("data/save/x", b"x")
        bad = [cut, damaged, plain]
        for z in bad:
            self.assertIn("error:", self.run_("restore", root, z, ok=False))
        self.assertIn("not of", self.run_("restore", root, self.rewritten(made, info=lambda i: i.update(game="other.game")), ok=False))
        self.assertIn("not all there", self.run_("restore", root, self.rewritten(made, change=lambda n, d: (None if n == "registry.txt" else n, d)), ok=False))
        self.assertIn("error:", self.run_("restore", root, self.rewritten(made, more=[("../../outside", b"x")]), ok=False))
        self.assertIn("damaged", self.run_("restore", root, self.rewritten(made, info=lambda i: i["files"].update({"registry.txt": "x"})), ok=False))
        self.assertEqual({p: p.read_bytes() for p in root.rglob("*") if p.is_file()}, before)
        self.assertFalse((self.at.parent / "outside").exists())

    def test_programs_and_our_notes_are_never_written(self):
        made = Path(self.run_("backup", self.played(), self.at / "out"))
        root = self.game("other")
        names = {"data/game.exe": b"MZ evil", "data/new.DLL": b"MZ evil", ".daisy-import.plist": b"evil"}
        notes = (root / ".daisy-import.plist").read_bytes()
        bad = self.rewritten(made, info=lambda i: i["files"].update({n: [len(d), 1] for n, d in names.items()}), more=[*names.items(), ("data/unlisted.sav", b"x")])
        self.run_("restore", root, bad)
        self.assertEqual((root / "data/game.exe").read_bytes(), b"MZ program")
        self.assertFalse((root / "data/new.DLL").exists())
        self.assertFalse((root / "data/unlisted.sav").exists())
        self.assertEqual((root / ".daisy-import.plist").read_bytes(), notes)


if __name__ == "__main__":
    unittest.main()
