"""Configuration transactions use only tiny synthetic ports."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import game_place
import port_config as config
import port_setup as ps
import variants64


class Configuration(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.dest, self.game = self.root / "port", self.root / "game"
        self.dest.mkdir()
        self.game.mkdir()
        self.port = dict(title="Test", bits=32, folder=str(self.game), exe="Test.exe", files=["B.dll", "A.dll"],
                         touch="xinput", menu_escape=False, game_files="blocks", steam="account", steam_app_id=550, launch="")

    def made(self, wide=False):
        if wide:
            self.port.update(bits=64, files=[], exe="probe64.exe")
            shutil.copy(ROOT / "tests/ipados64/data/probe64.exe", self.game)
        ps.save(self.dest, self.port)

    def change(self, file, **values):
        """What another version, or a person, writes into one of the files."""
        game_place.write(self.dest / file, {**config.read(self.dest / file), **values})

    def contents(self, dest=None):
        dest = dest or self.dest
        return {f: (dest / f).read_bytes() for f in config.FILES if (dest / f).exists()}

    def test_history_and_restore(self):
        self.made()
        first, before = config.read(self.dest / config.PORT), self.contents()
        self.assertEqual((first["schemaVersion"], first["architecture"], first["steam"]["mode"], first["activeFileSet"]),
                         (config.SCHEMA, "x86", "account", "Original"))
        report = ps.configuration(self.dest)
        self.assertEqual((report, self.contents()), (ps.configuration(self.dest), before))        # looking changes nothing
        ps.save(self.dest, dict(self.port, launch="-windowed", files=["new.dll"]))
        ps.configuration(self.dest, restore=config.snapshots(self.dest)[0])
        self.assertEqual(self.contents(), before)
        with self.assertRaises(game_place.Problem):
            ps.configuration(self.dest, restore="../port")

    def test_what_is_not_known_stays(self):
        self.made(True)
        ps.variant(self.dest, dict(op="new", value="Test"))
        ps.variant(self.dest, dict(op="use", value="Test"))
        self.change(config.SETS, future=42)
        self.change(config.PORT, personal={"old": [1, 2]})
        kept = config.read(self.dest / config.SETS)["variants"]["Test"]
        ps.save(self.dest, dict(self.port, launch="-fast"))
        self.assertEqual(variants64.active(self.dest), ("Test", kept))
        ps.variant(self.dest, dict(op="use", value=""))
        p, s = config.load(self.dest)
        self.assertEqual((p["personal"], p["activeFileSet"], s["future"], s["variants"]["Test"]), ({"old": [1, 2]}, "Original", 42, kept))

    def test_settings_of_another_version_are_refused(self):
        self.made()
        for older in ({"title": "Test"}, {"schemaVersion": 2, "title": "Test"}):
            game_place.write(self.dest / config.PORT, older)
            with self.assertRaisesRegex(game_place.Problem, "Add the game again"):
                ps.configuration(self.dest)
            self.assertEqual(config.read(self.dest / config.PORT), older)

    def test_newer_files_are_read_only(self):
        self.made(True)
        for file in [config.SETS, config.PORT]:
            game_place.write(self.dest / file, {"schemaVersion": 99})
            before, snapshots = self.contents(), config.snapshots(self.dest)
            for action in (lambda: ps.configuration(self.dest), lambda: ps.save(self.dest, self.port),
                           lambda: ps.variant(self.dest, {"op": "new", "value": "Test"}), lambda: ps.build(self.dest, "mac")):
                with self.assertRaisesRegex(game_place.Problem, "newer"):
                    action()
                self.assertEqual(self.contents(), before)
            self.assertEqual(config.snapshots(self.dest), snapshots)
            if file == config.SETS:
                (self.dest / file).unlink()

    def test_rollback_and_recovery(self):
        self.made(True)
        before = self.contents()
        def fail(path, body):
            if path == self.dest / config.PORT:
                raise OSError("disk full")
            replace(path, body)
        replace = config.replace
        with mock.patch.object(config, "replace", fail), self.assertRaisesRegex(OSError, "disk full"):
            ps.save(self.dest, dict(self.port, launch="-fast"))
        self.assertEqual(before, self.contents())
        self.assertFalse((self.dest / config.PENDING).exists())
        after = self.contents()
        game_place.write(self.dest / config.PENDING, config.snapshot(self.dest))
        (self.dest / config.PORT).write_text("interrupted")
        (self.dest / "options.args").unlink()
        ps.configuration(self.dest)
        self.assertEqual(self.contents(), after)

    def test_malformed_settings_stay_intact(self):
        self.made()
        self.change(config.PORT, steam_app_id=0)
        before = self.contents()
        with self.assertRaisesRegex(game_place.Problem, "App ID"):
            ps.configuration(self.dest)
        self.assertEqual(self.contents(), before)

    def test_direct_steam_and_first_import(self):
        self.made(True)
        original = ps.variant(self.dest, dict(op="show"))
        self.assertIn("probe64.exe", original["candidates"])
        self.assertEqual(original["active"], "")
        with self.assertRaises(game_place.Problem):
            ps.variant(self.dest, dict(op="import", value=str(self.root / "missing")))
        self.assertEqual(variants64.active(self.dest), ("", None))
        first = ps.variant(self.dest, dict(op="steam", value="game", expected=""))
        self.assertIn("steam_api64.dll", first["problem"])
        self.assertEqual(first["active"], "Custom")
        with self.assertRaisesRegex(game_place.Problem, "file set changed"):
            ps.variant(self.dest, dict(op="steam", value="none", expected=""))
        ps.variant(self.dest, dict(op="use", value=""))
        (self.root / "test.ini").write_text("1")
        second = ps.variant(self.dest, dict(op="import", value=str(self.root / "test.ini")))
        self.assertEqual((second["active"], second["steam"], second["appID"]), ("Custom 2", "account", 550))
        self.assertEqual(config.read(self.dest / config.PORT)["steam"]["mode"], "account")
