"""Keeping only a game's compressed zip (tools/game_kept.py), with made-up games. Their Trash is a folder of the test."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import contextlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import unittest
import unittest.mock
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_game_place import Case, tree  # noqa: E402
import game_data  # noqa: E402
import game_kept  # noqa: E402
import game_place  # noqa: E402
import places  # noqa: E402
import port_setup  # noqa: E402


def exact(folder):
    return {rel: v for rel, v in game_place.listing(folder)[0].items()}


class KeptTest(Case):
    def setUp(self):
        super().setUp()
        self.trash = self.tmp / "Trash"
        self.trash.mkdir()
        self.zip = self.games / "Paddle/Original/Zips/Paddle-files.zip"
        self.dates, self.mark = exact(self.game), game_place.fingerprint(self.game)

    def run_tool(self, *args, **env):
        return super().run_tool(*args, **{"TRANSPLANT_TEST_TRASH": str(self.trash), **env})

    def keep(self, code=0, **env):
        got, out = self.run_tool("keep-zip", self.dest, **env)
        self.assertEqual(got, code, out)
        return out

    def restore(self, code=0, **env):
        got, out = self.run_tool("restore", self.dest, **env)
        self.assertEqual(got, code, out)
        return out

    def rezip(self, change):
        """The same zip with some entries changed. change: (name, bytes) -> bytes, or None to leave it out."""
        other = self.tmp / "other.zip"
        with zipfile.ZipFile(self.zip) as a, zipfile.ZipFile(other, "w") as b:
            for i in a.infolist():
                if (body := change(i.filename, a.read(i))) is not None:
                    b.writestr(i, body)
        os.replace(other, self.zip)

    def beside(self):
        return sorted(p.name for p in self.game.parent.iterdir() if p != self.zip.parent)

    def only_zip(self):
        self.assertFalse(self.game.exists())
        self.assertFalse((self.dest / "unzipped").exists(), "the temporary copy stayed")
        self.assertEqual(game_place.state(self.dest, str(self.game)), ("zip", ""))
        self.assertEqual((self.saves(self.dest) / "slot1.sav").read_bytes(), b"hours of play")

    def test_there_and_back(self):
        out = self.keep()
        self.assertIn('"state": "zip"', out)
        self.only_zip()
        self.assertEqual(tree(self.trash / "Paddle Game"), self.files, "it is in the Trash, whole")
        shutil.rmtree(self.trash / "Paddle Game")
        self.restore()
        self.whole(self.game)
        self.assertEqual(exact(self.game), self.dates)
        self.assertFalse((self.dest / "kept.json").exists())
        self.assertEqual(self.beside(), ["Paddle Game"])

    def test_refuses_when_anything_differs(self):
        good = self.zip.read_bytes()
        spoiled = {"different": lambda n, b: b[:-1] + bytes([b[-1] ^ 1]) if n == "bin/engine.dll" else b,
                   "damaged": lambda n, b: b[:-1] + bytes([b[-1] ^ 1]) if n.endswith(game_data.BLOCKS) else b,
                   "not in the zip": lambda n, b: None if n == "settings.ini" else b}
        for word, change in spoiled.items():
            with self.subTest(word):
                self.zip.write_bytes(good)
                self.rezip(change)
                self.assertIn(word, self.keep(1))
                self.whole(self.game)
                self.assertEqual(list(self.trash.iterdir()), [])
                self.assertFalse((self.dest / "kept.json").exists())
        self.zip.write_bytes(good)
        for name, words in (("Saves/slot1.sav", "slot1.sav is not in the zip"), ("mod.dll", "mod.dll is not in the zip")):      # a game or a mod wrote it here
            (self.game / name).write_bytes(b"new")
            self.assertIn(words, self.keep(1))
            (self.game / name).unlink()
        (self.game / "empty.bin").unlink()
        self.assertIn("empty.bin is only in the zip", self.keep(1))
        (self.game / "empty.bin").touch()
        (self.game / "link").symlink_to("empty.bin")
        self.assertIn("is a link", self.keep(1))
        (self.game / "link").unlink()
        st = (self.game / "settings.ini").stat()
        (self.game / "settings.ini").write_bytes(b"q=2")               # the same size and date: only its contents tell
        os.utime(self.game / "settings.ini", ns=(st.st_atime_ns, st.st_mtime_ns))
        self.assertIn("settings.ini is different", self.keep(1))
        self.zip.write_bytes(good[:len(good) // 2])
        self.assertIn("cannot be read", self.keep(1))
        self.zip.unlink()
        self.assertIn("no compressed zip", self.keep(1))
        self.assertTrue(self.game.is_dir())

    def test_refuses_a_folder_something_needs(self):
        app = places.builds(self.dest, places.MAC) / "Desktop/Paddle.app/Contents/data"
        app.parent.mkdir(parents=True)
        app.symlink_to(self.game)
        self.assertIn("Paddle.app reads the game from it", self.keep(1))
        app.unlink()
        other = self.games / "Other/Settings"
        self.make(other, self.tmp / "Other", "Other")
        port = json.loads((other / "port.json").read_text())
        (other / "port.json").write_text(json.dumps({**port, "folder": str(self.game)}))
        self.assertIn("Other uses it too", self.keep(1))
        self.assertTrue(self.game.is_dir())

    def test_no_trash(self):
        out = self.keep(1, TRANSPLANT_TEST_TRASH=str(self.tmp / "nowhere"))
        self.assertIn("could not be moved to the Trash, so it was not removed", out)
        self.whole(self.game)
        self.assertFalse((self.dest / "kept.json").exists())

    def test_the_real_trash_of_a_drive(self):
        d = self.drive()
        game = d.at / "Paddle Game"
        shutil.copytree(self.game, game)
        self.assertEqual(game_kept.trash(str(game)), str(d.at / f".Trashes/{os.getuid()}/Paddle Game"))
        self.assertEqual(tree(d.at / f".Trashes/{os.getuid()}/Paddle Game"), self.files)

    def test_cut_off(self):
        for point in ("checking", "noted"):
            self.keep(9, TRANSPLANT_TEST_DIE=point)
            self.whole(self.game)
            self.assertEqual(self.run_tool("settle", self.dest)[0], 0)
            self.assertFalse((self.dest / "kept.json").exists())
        self.assertIn("Stopped. The folder was not removed", self.keep(1, TRANSPLANT_TEST_CANCEL="checking"))
        self.whole(self.game)
        self.keep(9, TRANSPLANT_TEST_DIE="trashed")
        self.only_zip()
        self.restore(9, TRANSPLANT_TEST_DIE="unzipping")
        self.assertEqual(self.run_tool("settle", self.dest)[0], 0)
        self.assertEqual(self.beside(), [])
        self.only_zip()
        self.assertIn("Only the zip is kept", self.restore(1, TRANSPLANT_TEST_CANCEL="unzipping"))
        self.assertEqual(self.beside(), [])
        self.restore(9, TRANSPLANT_TEST_DIE="unzipped")
        self.run_tool("settle", self.dest)
        self.only_zip()
        self.restore(9, TRANSPLANT_TEST_DIE="restored")
        self.whole(self.game)
        self.run_tool("settle", self.dest)
        self.assertFalse((self.dest / "kept.json").exists())

    def test_put_back_from_the_trash(self):
        self.keep()
        os.rename(self.trash / "Paddle Game", self.game)
        self.run_tool("settle", self.dest)
        self.assertFalse((self.dest / "kept.json").exists())
        self.whole(self.game)

    def test_the_temporary_copy(self):
        self.keep()
        folder = str(self.game)
        with game_place.held(self.dest), game_kept.at_hand(self.dest, folder) as real:
            self.assertEqual(real, str(self.dest / "unzipped/Paddle Game"))
            self.assertEqual(tree(real), self.files)
            self.assertEqual(exact(real), self.dates)
            self.assertTrue((Path(real) / "Saves").is_dir())
            self.assertEqual(game_place.fingerprint(real), self.mark)
            port = {**port_setup.saved(self.dest), "folder": real}
            self.assertEqual(port_setup.game_zip(self.dest, port, real), (self.zip, False), "the zip would be made again")
        self.only_zip()
        with self.assertRaises(ValueError), game_kept.at_hand(self.dest, folder):
            raise ValueError
        self.only_zip()
        (self.dest / "unzipped/Paddle Game").mkdir(parents=True)        # of a crash
        self.run_tool("settle", self.dest)
        self.only_zip()
        self.rezip(lambda n, b: b"MZ other" if n == "Paddle.exe" else b)
        with self.assertRaisesRegex(game_place.Problem, "different in the zip"), game_kept.at_hand(self.dest, folder):
            pass
        self.only_zip()

    def test_no_space(self):
        self.keep()
        spare, game_kept.SPARE = game_kept.SPARE, 1 << 60
        self.addCleanup(setattr, game_kept, "SPARE", spare)
        with self.assertRaisesRegex(game_place.Problem, "not enough space on this Mac to unzip"), game_kept.at_hand(self.dest, str(self.game)):
            pass
        with self.assertRaisesRegex(game_place.Problem, "not enough space"):
            game_kept.restore(self.dest)
        self.only_zip()

    def test_the_zip_is_away_or_gone(self):
        d = self.drive()
        self.assertEqual(self.move(d.at)[0], 0)
        folder, near = self.folder, d.at / "Trash"
        near.mkdir()
        self.keep(TRANSPLANT_TEST_TRASH=str(near))
        self.assertEqual(tree(near / "Paddle Game"), self.files)
        d.pull()
        self.assertEqual(game_place.state(self.dest, str(folder)), ("away", "Game Drive"))
        for command in ("keep-zip", "restore"):
            self.assertIn("Game Drive is not connected", self.run_tool(command, self.dest)[1])
        self.assertIn("Game Drive is not connected", self.run_tool("build", self.dest, "--for", "mac")[1])
        d.plug()
        code, out = self.move()                                         # only the zip moves
        self.assertEqual(code, 0, out)
        self.assertEqual(self.folder, self.game)
        self.only_zip()
        self.restore()
        self.whole(self.game)
        self.keep()
        self.zip.unlink()
        self.assertIn("put the game's folder back from the Trash", self.run_tool("build", self.dest, "--for", "mac")[1])
        self.assertIn("put the game's folder back from the Trash", self.restore(1))

    def test_a_build_unzips_and_cleans_up(self):
        self.keep()
        seen, real_build = [], port_setup.build_port
        self.addCleanup(setattr, port_setup, "build_port", real_build)

        def build(dest, target, folder, no_zip=False):
            seen.append(folder)
            self.assertEqual(tree(folder), self.files)
            if fails:
                raise port_setup.Problem("no luck")
        port_setup.build_port = build
        for fails in (False, True):
            with self.assertRaisesRegex(port_setup.Problem, "no luck") if fails else contextlib.nullcontext():
                port_setup.build(self.dest, "library")
            self.only_zip()
        self.assertEqual(seen, [str(self.dest / "unzipped/Paddle Game")] * 2)
        self.assertEqual(self.value("progress.json")["error"], "no luck")
        with unittest.mock.patch.dict(os.environ, TRANSPLANT_TEST_CANCEL="unzipping"), self.assertRaises(SystemExit) as stop:
            port_setup.build(self.dest, "library")
        self.assertEqual(stop.exception.code, 130)
        self.assertTrue(self.value("progress.json")["stopped"])
        self.only_zip()

    def test_settings_can_change(self):
        self.keep()
        port = {**port_setup.saved(self.dest), "launch": "-windowed"}
        r = subprocess.run([sys.executable, "-B", str(port_setup.HERE / "tools/port_setup.py"), "save", self.dest], input=json.dumps(port), capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.only_zip()
        self.assertEqual(self.value("port.json")["folder"], str(self.game))


if __name__ == "__main__":
    unittest.main()
