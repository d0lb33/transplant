"""Moving a game's files to another folder or drive and back (tools/game_place.py), with made-up games. The drives are disk images."""
import contextlib
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unicodedata
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import game_data  # noqa: E402
import game_place  # noqa: E402
import port_setup  # noqa: E402

TOOL = [sys.executable, "-B", str(ROOT / "tools/port_setup.py")]


class Drive:
    """A disk image. It can be pulled out and put back."""

    def __init__(self, folder, name="Game Drive", size="1g", fs="APFS"):
        self.image, self.at = folder / f"{name}.sparseimage", folder / f"mount {name}"
        subprocess.run(["hdiutil", "create", "-quiet", "-size", size, "-type", "SPARSE", "-fs", fs, "-volname", name, self.image], check=True)
        self.at.mkdir()
        self.plug()

    def plug(self):
        subprocess.run(["hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", self.at, self.image], check=True)

    def pull(self):
        for _ in range(20):
            if not subprocess.run(["hdiutil", "detach", "-quiet", "-force", self.at], capture_output=True).returncode:
                return
            time.sleep(0.2)
        raise AssertionError("the image stays attached")


def tree(folder):
    return {unicodedata.normalize("NFC", p.relative_to(folder).as_posix()): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in sorted(Path(folder).rglob("*")) if p.is_file() and not p.name.startswith("._") and p.name != ".DS_Store"}


@unittest.skipUnless(sys.platform == "darwin", "needs macOS")
class Case(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(os.path.realpath(tempfile.mkdtemp(prefix="transplant place ")))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.games = self.tmp / "games"
        self.dest = self.games / "paddle" / "work" / "app"
        self.game = self.games / "paddle" / "source" / "Paddle Game"
        self.make(self.dest, self.game, "Paddle: The Game")
        self.files = tree(self.game)

    def make(self, dest, game, title):
        for rel, body in {"Paddle.exe": b"MZ" + os.urandom(5000), "bin/engine.dll": b"MZ" + os.urandom(3000), "Data/level.pak": os.urandom(3 << 20),
                          "Data/words.pak": b"the same words again " * 100000, "Data/Café.txt": b"name", "empty.bin": b"", "settings.ini": b"q=1"}.items():
            (game / rel).parent.mkdir(parents=True, exist_ok=True)
            (game / rel).write_bytes(body)
            os.utime(game / rel, ns=(1_600_000_000_123_456_789, 1_600_000_000_123_456_789 + len(body)))
        (game / "Saves").mkdir()
        dest.mkdir(parents=True)
        port = {"folder": str(game), "exe": "Paddle.exe", "title": title, "bits": 32, "files": ["engine.dll"], "steam": "none", "steam_app_id": 0,
                "launch": "", "touch": "xinput", "menu_escape": False, "game_files": "blocks"}
        zipped = dest.parent.parent / "zips" / "Paddle-files.zip"
        game_data.write_zip(game, zipped)
        mark = game_place.fingerprint(game)
        for name, value in {"port.json": port, "scan.json": {"folder": str(game), "title": title, "port": str(dest)}, "zip.json": {"blocks": {"zip": str(zipped), "game": mark}},
                            "shaders.json": [mark, "code"], "done-library.json": {"zip": str(zipped)}, "progress.json": {"done": {"zip": str(zipped)}}}.items():
            (dest / name).write_text(json.dumps(value))
        (dest / "mac" / "Paddle.app" / "Contents").mkdir(parents=True)
        (dest / "mac" / "data" / "Saves").mkdir(parents=True)          # an older 64-bit desktop build has the saves beside it
        (dest / "mac" / "data" / "Saves" / "slot1.sav").write_bytes(b"hours of play")

    def drive(self, *a, **k):
        d = Drive(self.tmp, *a, **k)
        self.addCleanup(lambda: subprocess.run(["hdiutil", "detach", "-quiet", "-force", d.at], capture_output=True))
        return d

    def run_tool(self, *args, **env):
        r = subprocess.run([*TOOL, *map(str, args)], capture_output=True, text=True, env={**os.environ, "TRANSPLANT_GAMES": str(self.games), **env})
        return r.returncode, r.stdout + r.stderr

    def move(self, to=None, **env):
        return self.run_tool("move", self.dest, *(["--to", to] if to else ["--back"]), **env)

    def value(self, name):
        return json.loads((self.dest / name).read_text())

    @property
    def folder(self):
        return Path(self.value("port.json")["folder"])

    def whole(self, folder=None):
        """The game that the settings name is all there, and so is what every record names."""
        folder = folder or self.folder
        self.assertEqual(self.folder, folder)
        self.assertEqual(tree(folder), self.files)
        self.assertTrue((folder / "Saves").is_dir())
        self.assertEqual(self.value("scan.json")["folder"], str(folder))
        zipped = self.value("zip.json")["blocks"]
        self.assertEqual({self.value("done-library.json")["zip"], self.value("progress.json")["done"]["zip"]}, {zipped["zip"]})
        self.assertIn(zipped["game"], game_place.marks(folder), "the zip would be made again")
        self.assertIn(self.value("shaders.json")[0], game_place.marks(folder), "the shaders would be looked for again")
        port = self.value("port.json")
        self.assertEqual(port_setup.game_zip(self.dest, port, folder), (Path(zipped["zip"]), False))
        self.assertEqual((self.dest / "mac/data/Saves/slot1.sav").read_bytes(), b"hours of play")

    def leftover(self, *folders):
        return [str(p) for f in folders for p in Path(f).rglob("*") if ".transplant-moving-" in p.name]


class MoveTest(Case):
    def test_to_a_drive_and_back(self):
        for fs in ("APFS", "ExFAT"):                                    # exFAT keeps dates to 10 ms, and makes ._ files
            with self.subTest(fs):
                d = self.drive(fs + " Drive", fs=fs)
                code, out = self.move(d.at)
                self.assertEqual(code, 0, out)
                self.assertIn("@DONE ", out)
                self.whole(d.at / "Paddle- The Game" / "Paddle Game")
                self.assertFalse(self.game.exists())
                self.assertFalse((self.games / "paddle/zips/Paddle-files.zip").exists())
                self.assertFalse((self.dest / "moving.json").exists())
                self.assertEqual(self.value("files.json")["drive"]["name"], fs + " Drive")
                code, out = self.move()
                self.assertEqual(code, 0, out)
                self.whole(self.game)
                self.assertTrue((self.games / "paddle/zips/Paddle-files.zip").is_file())
                self.assertFalse((self.dest / "files.json").exists())
                self.assertEqual(os.stat(self.game / "Paddle.exe").st_mtime_ns // 10**9, 1_600_000_000)
                self.assertEqual([p.name for p in d.at.iterdir() if not p.name.startswith(".")], [])

    def test_on_the_same_disk_and_on_to_another_place(self):
        a, b = self.tmp / "a", self.tmp / "b"
        a.mkdir(), b.mkdir()
        self.assertEqual(self.move(a)[0], 0)
        self.whole(a / "Paddle- The Game" / "Paddle Game")
        self.assertIn("there already", self.move(a)[1])
        self.assertEqual(self.move(b)[0], 0)
        self.whole(b / "Paddle- The Game" / "Paddle Game")
        self.assertEqual(list(a.iterdir()), [])
        self.assertEqual(self.move()[0], 0)
        self.whole(self.game)

    def test_cut_off_anywhere(self):
        """The game is whole after a crash at any point, before anything is cleaned up and after."""
        for point, before in (("copying", True), ("copied", True), ("named", True), ("switched", False), ("removing", False)):
            with self.subTest(point):
                d = self.drive(point)
                there = d.at / "Paddle- The Game" / "Paddle Game"
                self.assertEqual(self.move(d.at, TRANSPLANT_TEST_DIE=point)[0], 9)
                self.assertEqual(tree(self.folder), self.files, "right after the crash")
                self.assertEqual(self.folder, self.game if before else there)
                code, out = self.run_tool("settle", self.dest)
                self.assertEqual(code, 0, out)
                self.whole(there if point not in ("copying", "copied") else self.game)
                self.assertEqual(self.leftover(d.at, self.games), [])
                self.assertFalse((self.dest / "moving.json").exists())
                self.assertEqual(self.game.exists(), point in ("copying", "copied"))
                if point not in ("copying", "copied"):
                    self.assertEqual(self.move()[0], 0)
                self.whole(self.game)
                d.pull()

    def test_drive_is_gone_after_a_crash(self):
        """The unfinished copy goes when the drive is back, and until then the original plays and builds."""
        for point in ("copying", "copied", "named"):
            with self.subTest(point):
                d = self.drive("gone " + point)
                self.assertEqual(self.move(d.at, TRANSPLANT_TEST_DIE=point)[0], 9)
                d.pull()
                self.assertEqual(self.run_tool("settle", self.dest)[0], 0)
                self.whole(self.game)
                self.assertFalse((self.dest / "files.json").exists())
                d.plug()
                self.assertEqual(self.run_tool("settle", self.dest)[0], 0)
                self.assertEqual(self.leftover(d.at), [])
                self.assertFalse((self.dest / "leftovers.json").exists())
                self.whole(self.game)
                d.pull()

    def test_drive_is_pulled_out_while_copying(self):
        with open(self.game / "Data/huge.pak", "wb") as f:
            for _ in range(60):
                f.write(os.urandom(4 << 20))
        self.files = tree(self.game)
        (self.dest / "zip.json").write_text(json.dumps({"blocks": {**self.value("zip.json")["blocks"], "game": game_place.fingerprint(self.game)}}))
        (self.dest / "shaders.json").write_text(json.dumps([game_place.fingerprint(self.game), "code"]))
        d = self.drive()
        p = subprocess.Popen([*TOOL, "move", str(self.dest), "--to", str(d.at)], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        while "huge.pak" not in (line := p.stdout.readline()) and line:
            pass
        d.pull()
        out = p.communicate(timeout=60)[0]
        self.assertEqual(p.returncode, 1, out)
        self.assertIn("Game Drive was disconnected. The game is where it was", out)
        self.whole(self.game)

    def test_canceled(self):
        d = self.drive()
        code, out = self.move(d.at, TRANSPLANT_TEST_CANCEL="copying")
        self.assertEqual((code, "Stopped" in out), (1, True), out)
        self.whole(self.game)
        self.assertEqual(self.leftover(d.at), [])
        self.assertEqual([p for p in d.at.iterdir() if not p.name.startswith(".")], [])
        self.assertFalse((self.dest / "moving.json").exists())

    def test_a_drive_that_is_away_is_not_a_missing_game(self):
        d = self.drive()
        self.assertEqual(self.move(d.at)[0], 0)
        d.pull()
        self.assertEqual(game_place.state(self.dest, str(self.folder)), ("away", "Game Drive"))
        for command in (["build", self.dest, "--for", "library"], ["move", self.dest, "--back"], ["scan", self.folder, "--port", self.dest]):
            code, out = self.run_tool(*command)
            self.assertEqual(code, 1)
            self.assertIn("Game Drive is not connected. Connect it again", out)
        port = {**self.value("port.json"), "launch": "-fast"}           # settings can still be changed
        r = subprocess.run([*TOOL, "save", str(self.dest)], input=json.dumps(port), capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.value("port.json")["launch"], "-fast")
        d.plug()
        self.whole(d.at / "Paddle- The Game" / "Paddle Game")
        shutil.rmtree(self.folder)
        self.assertEqual(game_place.state(self.dest, str(self.folder)), ("missing", ""))

    def test_another_drive_with_the_same_name(self):
        d = self.drive()
        self.assertEqual(self.move(d.at)[0], 0)
        d.pull()
        (self.tmp / "other").mkdir()
        other = Drive(self.tmp / "other", "Game Drive")
        other.pull()
        subprocess.run(["hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", d.at, other.image], check=True)
        self.assertEqual(game_place.state(self.dest, str(self.folder)), ("away", "Game Drive"))

    def test_not_enough_space(self):
        d = self.drive(size="203m", fs="ExFAT")
        code, out = self.move(d.at)
        self.assertEqual(code, 1)
        self.assertIn("not enough space on Game Drive", out)
        self.whole(self.game)
        self.assertFalse((self.dest / "moving.json").exists())

    def test_a_copy_that_is_not_the_same_is_not_used(self):
        real = game_place.hash_of
        to = self.tmp / "a"
        to.mkdir()
        try:
            game_place.hash_of = lambda path, more=lambda n: None: "0" if ".transplant-moving-" in str(path) and str(path).endswith("level.pak") else real(path, more)
            with self.assertRaises(SystemExit) as e:
                game_place.move(self.dest, str(to))
        finally:
            game_place.hash_of = real
        self.assertIn("level.pak is not the same", str(e.exception))
        self.whole(self.game)
        self.assertEqual(list(to.iterdir()), [])

    def test_what_was_written_since_stays(self):
        d = self.drive()
        self.assertEqual(self.move(d.at, TRANSPLANT_TEST_DIE="switched")[0], 9)
        (self.game / "settings.ini").write_bytes(b"q=2, changed by someone")
        (self.game / "new.sav").write_bytes(b"new")
        self.assertEqual(self.run_tool("settle", self.dest)[0], 0)
        self.whole(d.at / "Paddle- The Game" / "Paddle Game")
        self.assertEqual(tree(self.game).keys(), {"settings.ini", "new.sav"})

    def test_refuses(self):
        port = self.value("port.json")
        self.assertIn("not inside the game's own", self.move(self.game / "Data")[1])
        self.assertIn("not inside the game's builds", self.move(self.dest)[1])
        self.assertIn("is not a folder", self.move(self.tmp / "nowhere")[1])
        self.assertIn("have not been moved", self.move()[1])
        inside = self.dest / "mac" / "data"                             # a build folder with saves in it is never moved
        (self.dest / "port.json").write_text(json.dumps({**port, "folder": str(inside)}))
        (self.tmp / "a").mkdir()
        self.assertIn("inside a build", self.move(self.tmp / "a")[1])
        (self.dest / "port.json").write_text(json.dumps(port))
        two = self.games / "other" / "work" / "app"
        two.mkdir(parents=True)
        (two / "port.json").write_text(json.dumps({**port, "title": "Second"}))
        self.assertIn("Second uses the same folder", self.move(self.tmp / "a")[1])
        shutil.rmtree(two)
        with game_place.held(self.dest):
            self.assertIn("already being built", self.move(self.tmp / "a")[1])
        self.whole(self.game)

    def test_settings_from_before_a_move_keep_the_new_place(self):
        """The app can have settings open that a terminal's move does not know of."""
        old = self.value("port.json")
        (self.tmp / "a").mkdir()
        self.assertEqual(self.move(self.tmp / "a")[0], 0)
        r = subprocess.run([*TOOL, "save", str(self.dest)], input=json.dumps(old), capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.whole(self.tmp / "a" / "Paddle- The Game" / "Paddle Game")

    def test_translated_code_stays(self):
        """A 32-bit module knows its file by the contents, also in a build from before that."""
        import build_ios
        out = self.dest / "iphone"
        out.mkdir()
        dll = self.game / "bin/engine.dll"
        (out / "m_engine.ios.o").write_bytes(b"translated")
        note = out / "m_engine.a64.ios.base"
        sdk = ("iphoneos", "/sdk")
        note.write_text(f"0x1000000:15.0:{sdk}:{dll}")
        d = self.drive(fs="ExFAT")
        self.assertEqual(self.move(d.at)[0], 0)
        job = (str(self.folder / "bin/engine.dll"), "m_engine", 0x1000000, str(out / "m_engine"), sdk, "15.0", "")
        os.utime(out / "m_engine.ios.o")
        self.assertIn("up to date", build_ios._lift32(job)[2])
        (self.folder / "bin/engine.dll").write_bytes(b"MZ another")
        with contextlib.suppress(Exception):
            self.assertNotIn("up to date", build_ios._lift32(job)[2])


if __name__ == "__main__":
    unittest.main()
