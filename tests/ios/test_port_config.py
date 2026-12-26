"""Configuration transactions use only tiny synthetic ports."""
import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest import mock
import zipfile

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

    def legacy(self, wide=False):
        if wide:
            self.port.update(bits=64, files=[], exe="probe64.exe")
            shutil.copy(ROOT / "tests/ipados64/data/probe64.exe", self.game)
        old = dict(self.port)
        del old["game_files"]
        old["external_data"] = True
        game_place.write(self.dest / config.PORT, old)
        (self.dest / "modules.args").write_text("probe64.exe\n--auto\n" if wide else "Test.exe\na.dll\nb.dll\n")
        (self.dest / "options.args").write_text("\n".join(ps.options(self.port)) + "\n")

    def contents(self, dest=None):
        dest = dest or self.dest
        return {f: (dest / f).read_bytes() for f in config.FILES if (dest / f).exists()}

    def test_migrate_restore_and_legacy(self):
        self.legacy()
        before = self.contents()
        report = ps.configuration(self.dest)
        self.assertEqual(report["schemaVersion"], 3)
        self.assertEqual(self.contents(self.dest / "history" / report["history"][0]), before)
        self.assertEqual(ps.configuration(self.dest), report)
        p = config.read(self.dest / config.PORT)
        self.assertEqual((p["architecture"], p["steam"]["mode"], p["activeFileSet"]), ("x86", "account", "Original"))
        self.assertEqual(p["moduleOrder"], ["a.dll", "b.dll"])
        for f in ("modules.args", "options.args"):
            self.assertEqual(self.contents()[f], before[f])
        ps.save(self.dest, dict(self.port, launch="-windowed", files=["new.dll"]))
        history = config.snapshots(self.dest)
        self.assertEqual(len(history), 2)
        ps.configuration(self.dest, restore=history[0])
        self.assertEqual(config.read(self.dest / config.PORT), p)
        self.assertEqual(self.contents()["modules.args"], before["modules.args"])
        out = self.root / "legacy.zip"
        after = self.contents()
        ps.configuration(self.dest, legacy=out)
        with zipfile.ZipFile(out) as z:
            self.assertEqual(json.loads(z.read(config.PORT)), self.port)
            self.assertEqual(set(z.namelist()), set(before))
        self.assertEqual(after, self.contents())
        with self.assertRaises(game_place.Problem):
            ps.configuration(self.dest, restore="../port")

    def test_existing_active_set_and_extensions(self):
        self.legacy(True)
        v = dict(exe="probe64.exe", steam="off", files={}, choices={}, extra="preserve")
        game_place.write(self.dest / config.SETS, dict(version=1, active="Test", variants={"Test": v}, future=42))
        ps.configuration(self.dest)
        self.assertEqual(variants64.active(self.dest), ("Test", v))
        p = config.read(self.dest / config.PORT)
        self.assertEqual(p["activeFileSet"], "Test")
        p["personal"] = {"old": [1, 2]}
        p["steam"]["future"] = True
        game_place.write(self.dest / config.PORT, p)
        ps.save(self.dest, dict(self.port, launch="-fast"))
        ps.variant(self.dest, dict(op="use", value=""))
        p, s = config.load(self.dest)
        self.assertEqual(p["personal"], {"old": [1, 2]})
        self.assertEqual(p["steam"]["future"], True)
        self.assertEqual(s["schemaVersion"], 3)
        self.assertEqual(s["future"], 42)
        self.assertEqual(s["variants"]["Test"], v)
        self.assertNotIn("active", s)
        with self.assertRaises(game_place.Problem):
            ps.configuration(self.dest, legacy=self.root / "old.zip")
        self.assertFalse((self.root / "old.zip").exists())

    def test_newer_files_are_read_only(self):
        self.legacy(True)
        for file in [config.SETS, config.PORT]:
            game_place.write(self.dest / file, {"schemaVersion": 99})
            before = self.contents()
            for action in (lambda: ps.configuration(self.dest), lambda: ps.save(self.dest, self.port),
                           lambda: ps.variant(self.dest, {"op": "new", "value": "Test"}), lambda: ps.build(self.dest, "mac")):
                with self.assertRaisesRegex(game_place.Problem, "newer"):
                    action()
                self.assertEqual(self.contents(), before)
            self.assertEqual(config.snapshots(self.dest), [])
            (self.dest / file).unlink()

    def test_rollback_and_recovery(self):
        self.legacy(True)
        game_place.write(self.dest / config.SETS, dict(version=1, active="", variants={}))
        before = self.contents()
        def fail(path, body):
            if path == self.dest / config.PORT:
                raise OSError("disk full")
            replace(path, body)
        replace = config.replace
        with mock.patch.object(config, "replace", fail), self.assertRaisesRegex(OSError, "disk full"):
            ps.configuration(self.dest)
        self.assertEqual(before, self.contents())
        self.assertFalse((self.dest / config.PENDING).exists())
        ps.configuration(self.dest)
        after = self.contents()
        game_place.write(self.dest / config.PENDING, config.snapshot(self.dest))
        (self.dest / config.PORT).write_text("interrupted")
        (self.dest / "options.args").unlink()
        ps.configuration(self.dest)
        self.assertEqual(self.contents(), after)

    def test_malformed_or_manual_settings_stay_intact(self):
        self.legacy()
        (self.dest / "options.args").write_text("--unknown-flag\n")
        before = self.contents()
        with self.assertRaisesRegex(game_place.Problem, "manual"):
            ps.configuration(self.dest)
        self.assertEqual(self.contents(), before)
        game_place.write(self.dest / config.PORT, {**self.port, "steam_app_id": 0})
        before = self.contents()
        with self.assertRaisesRegex(game_place.Problem, "App ID"):
            ps.configuration(self.dest)
        self.assertEqual(self.contents(), before)

    def test_direct_steam_and_first_import(self):
        self.legacy(True)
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
        with self.assertRaisesRegex(game_place.Problem, "Imported files"):
            ps.configuration(self.dest, legacy=self.root / "old.zip")
