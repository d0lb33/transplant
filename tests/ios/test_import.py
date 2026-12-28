"""First-launch game import: ios/game_import.m against archives from tools/game_data.py and hostile ones. Needs macOS."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import game_data
from test_zip_stream import lifelike

BIG = 3 * game_data.STREAM_ABOVE + 12345


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("clang"), "needs clang on macOS")
class ImportTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.build = tempfile.TemporaryDirectory()
        cls.exe = Path(cls.build.name) / "import"
        subprocess.run(["clang", "-fobjc-arc", "-g", "-Wall", "-Wextra", "-Werror", "-Wno-implicit-fallthrough", "-fsanitize=address,undefined",
                        ROOT / "ios/game_import.m", ROOT / "ios/zip_stream.m", ROOT / "ios/zip_blocks.c", ROOT / "tests/ios/game_import_main.m",
                        "-framework", "Foundation", "-lz", "-o", cls.exe], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.build.cleanup()

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.game = self.tmp / "Game"
        self.root = self.tmp / "Root"
        self.data = self.root / "data"
        for rel, body in {"Game.exe": b"MZ code", "bin/Audio.dll": b"MZ dll", "Data/Maps/one.txt": b"map " * 9999,
                          "Data/big.pak": os.urandom(BIG), "Data/sound.bank": lifelike(BIG), "Data/Café.txt": b"name", "settings.ini": b"q=1", "none.bin": b""}.items():
            p = self.game / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(body)
        (self.game / "Saves").mkdir()
        (self.game / ".DS_Store").write_bytes(b"finder")
        self.manifest = self.tmp / "GameFiles.plist"
        self.describe()
        self.zip = self.tmp / "game.zip"
        game_data.write_zip(self.game, self.zip)

    def describe(self):
        game_data.write_manifest(self.game, self.manifest, "Test", ["Game.exe", "bin/Audio.dll"])
        self.all = {f["path"] for f in plistlib.loads(self.manifest.read_bytes())["files"]}

    def test_many_files_take_little_memory(self):
        """Left 4 Dead 2 has 59,000. What was kept for each of them ended the app that adds a game, after 8 GB had come in."""
        game, root, zipped = self.tmp / "Many", self.tmp / "ManyRoot", self.tmp / "many.zip"
        name = "a folder with a name as long as games have them"
        for d in range(100):
            (game / name / str(d)).mkdir(parents=True)
            for i in range(200):
                (game / name / str(d) / f"{i:04} {name}.txt").write_bytes(b"%d" % i)
        (game / "Game.exe").write_bytes(b"MZ")
        game_data.write_manifest(game, self.manifest, "Many", ["Game.exe"])
        with zipfile.ZipFile(zipped, "w") as z:
            for p in game.rglob("*"):
                if p.is_file():
                    z.write(p, p.relative_to(game))
        plain = self.tmp / "plain"                          # self.exe has a sanitizer, which keeps what is freed
        subprocess.run(["clang", "-fobjc-arc", "-O1", str(ROOT / "tests/ios/game_import_main.m"), *(str(ROOT / "ios" / n) for n in ("game_import.m", "zip_stream.m", "zip_blocks.c")),
                        "-I", str(ROOT / "ios"), "-framework", "Foundation", "-lz", "-o", plain], check=True)
        r = subprocess.run(["/usr/bin/time", "-l", plain, self.manifest, root, zipped], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        peak = int(re.search(r"(\d+) +peak memory footprint", r.stderr)[1]) >> 20
        self.assertLess(peak, 70, f"{peak} MB")

    def run_import(self, *args):
        r = subprocess.run([self.exe, self.manifest, self.root, *map(str, args)], capture_output=True, text=True)
        self.assertIn(r.returncode, (0, 1), r.stderr)
        return r.returncode, r.stdout

    def missing(self):
        code, out = self.run_import()
        self.assertEqual(code, 0, out)
        return set(out.split("\n")) - {""}

    def assert_installed(self):
        self.assertEqual(self.missing(), set())
        for rel in self.all:
            self.assertEqual((self.data / rel).read_bytes(), (self.game / rel).read_bytes(), rel)
        self.assertTrue((self.data / "Saves").is_dir())
        self.assertFalse((self.root / ".daisy-import.tmp").exists())

    def rezip(self, change=lambda name, body: (name, body), method=zipfile.ZIP_DEFLATED, extra=()):
        out = self.tmp / "other.zip"
        with zipfile.ZipFile(self.zip) as src, zipfile.ZipFile(out, "w", method) as dst:
            for i in src.infolist():
                pair = change(i.filename, src.read(i))
                if pair:
                    dst.writestr(*pair, zipfile.ZIP_STORED if pair[0].lower().endswith(game_data.BLOCKS) else None)
            for name, body in extra:
                dst.writestr(name, body)
        return out

    def test_zip(self):
        self.assertEqual(self.missing(), self.all)
        self.assertEqual(self.run_import(self.zip), (0, ""))
        self.assert_installed()
        self.assertEqual(int((self.data / "Game.exe").stat().st_mtime), int((self.game / "Game.exe").stat().st_mtime))

    def test_folder_and_parent_folder(self):
        loose = self.tmp / "Extracted"
        with zipfile.ZipFile(self.zip) as z:
            z.extractall(loose)
        self.assertTrue((loose / ("Data/sound.bank" + game_data.BLOCKS)).exists())
        for source in (self.game, loose, self.tmp):
            shutil.rmtree(self.root, ignore_errors=True)
            self.assertEqual(self.run_import(source), (0, ""))
            self.assert_installed()

    def test_loose_layout(self):
        z = self.rezip(lambda n, b: ("Downloads/My Game/" + n.upper(), b), extra=[("readme.txt", "x"), ("__MACOSX/._x", "x")])
        self.assertEqual(self.run_import(z), (0, ""))
        self.assert_installed()

    def test_cannot_write_outside(self):
        z = self.rezip(extra=[("../../evil.txt", "x"), ("/evil.txt", "x"), ("../Game.exe", "bad")])
        self.assertEqual(self.run_import(z), (0, ""))
        self.assert_installed()
        self.assertFalse(list(self.tmp.rglob("evil.txt")))

    def test_wrong_files_named_and_good_kept(self):
        def change(n, b):
            if n == "Game.exe":
                return n, b"MZ CODE"
            if n == "settings.ini":
                return n, b"q=12345678"
            return None if n == "Data/big.pak" else (n, b)
        code, out = self.run_import(self.rezip(change))
        self.assertEqual(code, 1)
        for text in ("built from a different version of:\nGame.exe", "another version:\nsettings.ini", "Missing from other.zip:\nData/big.pak"):
            self.assertIn(text, out)
        self.assertEqual(self.missing(), {"Game.exe", "settings.ini", "Data/big.pak"})
        self.assertFalse((self.data / "Game.exe").exists())
        self.assertEqual(self.run_import(self.zip), (0, ""))
        self.assert_installed()

    def test_broken_archives(self):
        whole = self.zip.read_bytes()
        bad = self.tmp / "bad.zip"
        for body in (b"", b"not a zip", whole[:len(whole) // 2], whole[len(whole) // 2:]):
            bad.write_bytes(body)
            self.assertEqual(self.run_import(bad)[0], 1)
        damaged = bytearray(whole)
        damaged[whole.index((self.game / "Data/big.pak").read_bytes()[:64]) + 9000] ^= 1
        bad.write_bytes(damaged)
        code, out = self.run_import(bad)
        self.assertEqual(code, 1)
        self.assertEqual(self.missing(), {"Data/big.pak"}, out)
        with zipfile.ZipFile(self.zip) as z, zipfile.ZipFile(bad, "w", zipfile.ZIP_DEFLATED) as twice:
            for n in z.namelist():
                twice.writestr(n, z.read(n))
        shutil.rmtree(self.root)
        self.assertIn("sound.bank was zipped again", self.run_import(bad)[1])
        shutil.rmtree(self.root)
        self.assertIn("compression method", self.run_import(self.rezip(method=zipfile.ZIP_LZMA))[1])
        with zipfile.ZipFile(bad, "w") as z:
            z.writestr("holiday.jpg", b"x")
        self.assertIn("does not contain this game", self.run_import(bad)[1])

    def test_random_damage_never_crashes(self):
        import random
        rng = random.Random(7)
        with zipfile.ZipFile(self.tmp / "small.zip", "w", zipfile.ZIP_DEFLATED) as z:
            for rel in self.all - {"Data/big.pak", "Data/sound.bank"}:
                z.write(self.game / rel, rel)
            with zipfile.ZipFile(self.zip) as whole:
                name = "Data/sound.bank" + game_data.BLOCKS
                z.writestr(name, whole.read(name), zipfile.ZIP_STORED)
        body = (self.tmp / "small.zip").read_bytes()
        start = body.index(b"DAISYZ1")
        for i in range(150):
            b = bytearray(body)
            for _ in range(rng.randint(0, 2)):         # the header and table of the file in blocks
                b[start + rng.randrange(230)] = rng.randrange(256)
            for _ in range(rng.randint(1, 6)):
                b[rng.randrange(len(b))] = rng.randrange(256)
            (self.tmp / "fuzz.zip").write_bytes(b)
            shutil.rmtree(self.root, ignore_errors=True)
            self.run_import(self.tmp / "fuzz.zip")
            for rel in self.all:
                if (self.data / rel).exists():
                    self.assertEqual((self.data / rel).read_bytes(), (self.game / rel).read_bytes())

    def test_cancel_and_continue(self):
        code, out = self.run_import(self.zip, 2 << 20)
        self.assertEqual((code, out), (1, "Import cancelled.\n"))
        left = self.missing()
        self.assertTrue(left)
        self.assertLess(len(left), len(self.all))
        self.assertEqual(self.run_import(self.zip), (0, ""))
        self.assert_installed()

    def test_update_asks_only_for_changes(self):
        self.run_import(self.zip)
        (self.data / "settings.ini").write_bytes(b"player's own")
        (self.data / "Saves/slot1").write_bytes(b"save")
        (self.data / "none.bin").unlink()
        self.assertEqual(self.missing(), set())
        (self.game / "settings.ini").write_bytes(b"q=2")
        (self.game / "Game.exe").write_bytes(b"MZ code 2")
        self.describe()
        self.assertEqual(self.missing(), {"Game.exe"})
        patch = self.tmp / "patch.zip"
        with zipfile.ZipFile(patch, "w") as z:
            z.write(self.game / "Game.exe", "Game.exe")
        self.assertEqual(self.run_import(patch), (0, ""))
        self.assertEqual((self.data / "settings.ini").read_bytes(), b"player's own")
        self.assertEqual((self.data / "Saves/slot1").read_bytes(), b"save")

    def test_adopts_a_bundled_install(self):
        """Files a full IPA seeded are used in place; one the program changed is kept."""
        shutil.copytree(self.game, self.data)
        seed = {}
        for rel in self.all:
            st = (self.data / rel).stat()
            seed[rel] = [st.st_size, st.st_mtime_ns // 10**9, st.st_mtime_ns % 10**9]
        (self.root / ".daisy-seed.plist").write_bytes(plistlib.dumps(seed))
        (self.data / "settings.ini").write_bytes(b"player's own")
        self.assertEqual(self.missing(), set())
        self.assertEqual((self.data / "settings.ini").read_bytes(), b"player's own")

    def test_zip64(self):
        """Sizes and offsets past 4 GB, using a sparse file."""
        with open(self.game / "Data/huge.pak", "wb") as f:
            f.truncate((4 << 30) + 4097)
            f.seek(4 << 30)
            f.write(b"end")
        (self.game / "zz-after.txt").write_bytes(b"beyond 4 GB")
        self.describe()
        big = self.tmp / "big.zip"
        with zipfile.ZipFile(big, "w") as z:            # stored, or it would all fit below 4 GB
            for p in sorted(self.game.rglob("*")):
                if p.is_file() and p.name != ".DS_Store":
                    z.write(p, p.relative_to(self.game))
        self.assertEqual(self.run_import(big), (0, ""))
        self.assertEqual(self.missing(), set())
        self.assertEqual((self.data / "zz-after.txt").read_bytes(), b"beyond 4 GB")


class PackerTest(unittest.TestCase):
    def test_tells_how_far_it_is(self):
        """Bytes of the game as it is, also in the middle of a large file and of one that does not shrink."""
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp).resolve()
            game = tmp / "Game"
            game.mkdir()
            part = 256 * (256 << 10)                       # what tools/pack_blocks.c reads at once
            (game / "large.bin").write_bytes(bytes(range(256)) * ((part + part // 2) // 256))
            (game / "noise.bin").write_bytes(os.urandom(BIG))
            (game / "small.txt").write_bytes(b"map " * 9999)
            (game / "empty").write_bytes(b"")
            total, before = sum(p.stat().st_size for p in game.iterdir()), {p.name: game_data.sha256(p) for p in game.iterdir()}
            for blocks in (True, False):
                with self.subTest(blocks=blocks):
                    told, zipped = [], tmp / f"{blocks}.zip"
                    game_data.write_zip(game, zipped, blocks, lambda *a: told.append(a))
                    stages = [s for s, _, _ in told]
                    self.assertEqual(sorted(set(stages), key=stages.index), ["small", "large", "check"])
                    for stage in ("small", "large"):
                        self.assertTrue(all(all_of == total for s, _, all_of in told if s == stage))
                    large, check = [d for s, d, _ in told if s == "large"], [(d, t) for s, d, t in told if s == "check"]
                    self.assertEqual(large, sorted(large))
                    self.assertEqual(large[-1], total)
                    self.assertIn(39996 + part, large) if blocks else self.assertGreater(len(large), 10)
                    self.assertEqual(check[-1][0], check[-1][1])
                    game_data.unzip(zipped, tmp / f"out {blocks}")
                    self.assertEqual({p.name: game_data.sha256(p) for p in (tmp / f"out {blocks}").iterdir()}, before)

    def test_damage_is_found(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "a.zip"
            with zipfile.ZipFile(path, "w") as z:
                z.writestr("good", b"1" * 5000)
                z.writestr("bad", b"2" * 5000)
            data = bytearray(path.read_bytes())
            data[data.index(b"2222") + 9] ^= 1
            path.write_bytes(data)
            with zipfile.ZipFile(path) as z:
                self.assertEqual(game_data.damaged(z, lambda n: None), z.testzip())

    def test_refuses(self):
        with tempfile.TemporaryDirectory() as t:
            tmp = Path(t)
            game = tmp / "Game"
            game.mkdir()
            (game / "a.exe").write_bytes(b"MZ")
            for dest in (game / "in.zip", tmp / "x.txt"):
                with self.assertRaises(SystemExit):
                    game_data.write_zip(game, dest)
            game_data.write_zip(game, tmp / "ok.zip")
            with self.assertRaises(SystemExit):
                game_data.write_zip(game, tmp / "ok.zip")
            with self.assertRaises(SystemExit):
                game_data.write_manifest(game, tmp / "m.plist", "x", ["missing.dll"])
            game_data.write_manifest(game, tmp / "m.plist", "x", ["A.EXE"])
            game_data.check_manifest(tmp / "m.plist", game)
            (game / "b").write_bytes(b"")
            with self.assertRaises(SystemExit):
                game_data.check_manifest(tmp / "m.plist", game)
            (game / "link").symlink_to("a.exe")
            with self.assertRaises(SystemExit):
                game_data.scan(game)


if __name__ == "__main__":
    unittest.main()
