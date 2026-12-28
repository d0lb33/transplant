"""One shared folder (tools/places.py) and games that are dropped into it (tools/bring.py)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
import bring  # noqa: E402
import game_place  # noqa: E402
import places  # noqa: E402


class Own(unittest.TestCase):
    """Folders of one test."""

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="places-")).resolve()
        self.addCleanup(shutil.rmtree, self.tmp, True)
        (self.tmp / "Trash").mkdir()
        env = mock.patch.dict(os.environ, TRANSPLANT_SUPPORT=str(self.tmp / "support"), TRANSPLANT_TEST_TRASH=str(self.tmp / "Trash"),
                              TRANSPLANT_HOME=str(self.tmp / "My Home"))
        env.start()
        self.addCleanup(env.stop)


class Places(Own):
    def test_a_test_cannot_reach_a_persons_folders(self):
        clean = {k: v for k, v in os.environ.items() if not k.startswith("TRANSPLANT_")}
        for env in ({**clean, "TRANSPLANT_TEST": "1"}, {**clean, "TRANSPLANT_TEST": "1", "TRANSPLANT_HOME": str(Path.home() / "Transplant")}):
            r = subprocess.run([sys.executable, "-I", ROOT / "tools/places.py"], env=env, capture_output=True, text=True)
            self.assertEqual((r.returncode, "A test may not use" in r.stderr), (1, True))
        with mock.patch.dict(os.environ, clean, clear=True), self.assertRaises(places.Problem):       # and without the variable
            places.home()

    def test_every_test_starts_in_the_sandbox(self):
        here = Path(__file__).parent
        for f in here.glob("test_*.py"):
            first = next(line for line in f.read_text().splitlines() if line.startswith(("import ", "from ")))
            self.assertTrue(first.startswith("import sandbox"), f.name)
        for f in here.glob("*.sh"):
            self.assertTrue(f.name == "sandbox.sh" or "sandbox.sh" in f.read_text(), f.name)

    def test_a_drive_that_is_away_is_said(self):
        with mock.patch.dict(os.environ, TRANSPLANT_HOME="/Volumes/No Such Drive/Transplant", TRANSPLANT_TEST=""), mock.patch.object(places, "testing", lambda: False):
            self.assertIn("No Such Drive", places.describe()["problem"])
            self.assertRaises(places.Problem, places.home)

    def test_the_limit_of_the_cache(self):
        for free, gb in ((10, 20), (200, 50), (4000, 100)):
            with mock.patch.object(shutil, "disk_usage", lambda p, free=free: mock.Mock(free=free * places.GB)):
                self.assertEqual(places.cache_limit(self.tmp), gb * places.GB)
        with mock.patch.dict(os.environ, DAISY_BUILD_CACHE_GB="7"):
            self.assertEqual(places.cache_limit(), 7 * places.GB)

    def test_names(self):
        self.assertEqual([places.name_for(t) for t in ("Half: Life/2?", "..", " A  B. ")], ["Half Life 2", "Game", "A B"])

    def home(self):
        """A library with one game that is built, chosen as the app does it."""
        os.environ.pop("TRANSPLANT_HOME")
        self.old = self.tmp / "Transplant"
        s = self.old / "Games/A Game/Settings"
        for d in (s, s.parent / "Original/A Game", s.parent / "Builds/macOS/App", self.old / "Cache/build"):
            d.mkdir(parents=True)
        (s.parent / "Original/A Game/a.json").write_text(f'{{"at": "{self.old}/x"}}')       # the game's own
        (s / "port.json").write_text(json.dumps({"folder": f"{self.old}/Games/A Game/Original/A Game", "other": f"{self.old} 2/x"}))
        (s / "options.args").write_text(f"--zip={self.old}/z.zip\n")
        (s.parent / "Builds/macOS/App/data").symlink_to(f"{self.old}/Games/A Game/Original/A Game")
        places.support().mkdir()
        (places.support() / "folder.json").write_text(json.dumps({"folder": str(self.old)}))

    def moved(self, new):
        s = new / "Games/A Game/Settings"
        self.assertEqual(places.home(), new)
        self.assertFalse(self.old.exists())
        self.assertEqual(json.loads((s / "port.json").read_text()), {"folder": f"{new}/Games/A Game/Original/A Game", "other": f"{self.old} 2/x"})
        self.assertEqual((s / "options.args").read_text(), f"--zip={new}/z.zip\n")
        self.assertTrue((s.parent / "Builds/macOS/App/data/a.json").is_file())
        self.assertIn(str(self.old), (s.parent / "Original/A Game/a.json").read_text())

    def test_move(self):
        self.home()
        (self.tmp / "Drive").mkdir()
        self.assertRaises(places.Problem, places.move_home, self.old / "Games")
        self.moved(places.move_home(self.tmp / "Drive"))

    def test_move_to_another_disk(self):
        self.home()
        (self.tmp / "Drive").mkdir()
        real = os.stat
        with mock.patch.object(places.os, "stat", lambda p, **k: mock.Mock(wraps=real(p, **k), st_dev=2, st_mode=real(p).st_mode, st_atime_ns=1, st_mtime_ns=2) if str(p) == str(self.tmp / "Drive") else real(p, **k)):
            new = places.move_home(self.tmp / "Drive")
        self.moved(new)
        self.assertTrue((self.tmp / "Trash/Transplant/Games").is_dir())       # the old one can still be taken back

    def test_a_move_that_was_cut_off(self):
        self.home()
        new = self.tmp / "Drive/Transplant"
        new.parent.mkdir()
        (places.support() / "folder.json").write_text(json.dumps({"folder": str(self.old), "moving": str(new)}))
        self.assertEqual(places.home(), self.old)                              # not renamed yet
        os.rename(self.old, new)
        self.assertEqual(places.home(), new)
        places.settle()
        self.moved(new)

    def test_nothing_moves_while_a_game_is_built(self):
        self.home()
        (self.tmp / "Drive").mkdir()
        with game_place.held(self.old / "Games/A Game/Settings"), self.assertRaises(places.Problem):
            places.move_home(self.tmp / "Drive")
        self.assertTrue(self.old.is_dir())


class Bring(Own):
    def setUp(self):
        super().setUp()
        self.game = self.tmp / "steamapps/common/Probe"
        self.game.mkdir(parents=True)
        (self.game / "probe.exe").write_bytes(b"MZ one")
        (self.tmp / "steamapps/appmanifest_42.acf").write_text('"appid" "42"\n"installdir" "Probe"')
        (self.tmp / "steamapps/appmanifest_7.acf").write_text('"appid" "7"\n"installdir" "Other"')

    def scan(self, path):
        return {"folder": str(path), "title": "Probe", "exe": "probe.exe", "files": [f"{path}/probe.exe"]}

    def place(self, folder, title, mac):
        n, at = 1, places.games() / title / places.SETTINGS
        while at.exists():
            n += 1
            at = places.games() / f"{title} {n}" / places.SETTINGS
        return at

    def bring(self, **more):
        found = bring.bring(self.game, self.scan, self.place, **more)
        dest = Path(found["port"])
        dest.mkdir(parents=True, exist_ok=True)
        for name in ("scan.json", "port.json"):
            (dest / name).write_text(json.dumps(found))
        return found

    def test_a_game_gets_a_copy(self):
        found = self.bring()
        copy = places.games() / "Probe/Original/Probe"
        self.assertEqual((found["brought"], found["folder"], found["files"]), ("copied", str(copy), [f"{copy}/probe.exe"]))
        self.assertEqual((copy / "probe.exe").read_bytes(), b"MZ one")
        self.assertEqual([p.name for p in copy.parent.glob("*.acf")], ["appmanifest_42.acf"])
        out = subprocess.run([sys.executable, ROOT / "tools/steam_appid.py", copy], capture_output=True, text=True).stdout
        self.assertEqual(out.strip(), "42")
        self.assertEqual(self.bring()["brought"], "known")
        self.assertTrue(self.game.is_dir())

    def test_a_newer_version(self):
        port = self.bring()["port"]
        (self.game / "probe.exe").write_bytes(b"MZ two!")
        self.assertEqual(self.bring()["brought"], "newer")
        copy = places.games() / "Probe/Original/Probe"
        self.assertEqual((copy / "probe.exe").read_bytes(), b"MZ one")
        found = self.bring(update=True)
        self.assertEqual((found["brought"], found["port"], (copy / "probe.exe").read_bytes()), ("copied", port, b"MZ two!"))
        self.assertEqual((self.tmp / "Trash/Probe/probe.exe").read_bytes(), b"MZ one")

    def test_from_a_disk_that_cannot_share(self):
        with mock.patch.object(game_place, "clone", lambda a, b: False):
            found = self.bring()
            self.assertEqual((found["brought"], (places.games() / "Probe/Original/Probe/probe.exe").read_bytes()), ("copied", b"MZ one"))

    def test_a_large_game_stays_on_its_disk(self):
        with mock.patch.object(game_place, "clone", lambda a, b: False), mock.patch.object(bring, "SMALL", 1):
            found = self.bring()
        self.assertEqual((found["brought"], found["folder"]), ("apart", str(self.game)))

    def test_what_is_not_one_game(self):
        (self.tmp / "Downloads").mkdir()
        (self.tmp / "Downloads/setup.exe").write_bytes(b"MZ")
        with mock.patch.object(Path, "home", lambda: self.tmp):
            for name in ("Downloads", "Downloads/setup.exe"):
                self.assertRaises(places.Problem, bring.look_for_shared, self.tmp / name)
        (self.tmp / "game.iso").touch()
        self.assertRaises(places.Problem, bring.look_for_shared, self.tmp / "game.iso")


class EveryTest(unittest.TestCase):
    def test_each_script_loads_the_sandbox(self):
        """One that forgets it writes to a person's own Transplant folder."""
        here = Path(__file__).resolve().parent
        for p in [*here.glob("*.py"), *here.glob("*.sh")]:
            text = p.read_text()
            if p.stem != "sandbox" and (p.suffix == ".sh" or "tools" in text):
                self.assertRegex(text, r"(?m)^(import sandbox|\. .*sandbox\.sh)", p.name)


if __name__ == "__main__":
    unittest.main()
