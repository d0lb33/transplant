"""Build plans and private copies, without a game, an account, or Xcode."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import json
import os
from pathlib import Path
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
import zipfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import game_data
import game_place
import port_setup
import variants64

try:
    import capstone
except ImportError:
    capstone = None


class Variants(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name).resolve()
        self.port = self.base / "port"
        self.game = self.base / "game"
        self.game.mkdir()
        self.program = self.game / "probe64.exe"
        shutil.copyfile(ROOT / "tests/ipados64/data/probe64.exe", self.program)
        self.settings = dict(folder=str(self.game), exe=self.program.name, bits=64, title="Fixture", files=[],
                             steam="none", steam_app_id=0, launch="", touch="xinput", menu_escape=False, game_files="blocks")
        port_setup.save(self.port, self.settings)

    def edit(self, op, value="", path=""):
        return port_setup.variant(self.port, dict(op=op, value=str(value), path=path))

    def dll(self, name, needs=None, wide=True):
        subprocess.run([sys.executable, "-B", str(ROOT / "tests/ios/tiny_dll.py"),
                        *([] if wide else ["--32"]), str(self.game / name), *([needs] if needs else [])], check=True)

    def test_paths(self):
        self.assertEqual(variants64.logical(r"Core\A.dll"), "Core/A.dll")
        for bad in ("", ".", "C:/outside", "/root", "file:stream", "..", "a/../../b", "d//p", "d/.", "b. ", "@a"):
            with self.subTest(bad), self.assertRaises(game_place.Problem):
                variants64.logical(bad)

    def small(self, **more):
        """A 32-bit game with two libraries, one of them switched off."""
        self.dll("game.exe", wide=False)
        for name in ("first.dll", "second.dll", "spare.dll", "steam_api.dll"):
            self.dll(name, wide=False)
        self.settings.update({"bits": 32, "exe": "game.exe", "files": ["second.dll", "first.dll"], **more})
        port_setup.save(self.port, self.settings)
        return self.port / "modules.args", self.port / "options.args"

    def test_32_bit_original_stays_the_same(self):
        for steam, launcher in [("game", ""), ("game", "Launcher.exe"), ("account", "")]:
            with self.subTest(steam=steam, launcher=launcher):
                args = self.small(steam=steam, steam_app_id=550, launcher=launcher)
                before = [p.read_bytes() for p in args]
                self.assertEqual(b"steam_api.dll" in before[0], steam == "game")
                source = self.base / "new.dll"
                shutil.copyfile(self.game / "first.dll", source)
                self.assertEqual(self.edit("import", source)["problem"], "")
                self.assertEqual([p.read_bytes() for p in args], before)
                self.edit("use")
                port_setup.save(self.port, self.settings)
                self.assertEqual([p.read_bytes() for p in args], before)

    def test_32_bit_added_files(self):
        self.small()
        mod = self.base / "mod"
        (mod / "a/b/c").mkdir(parents=True)
        for name in ("first.dll", "extra.dll", "a/b/c/deep.dll"):
            shutil.copyfile(self.game / "first.dll", mod / name)
        shutil.copyfile(ROOT / "tests/ipados64/data/probe64.exe", mod / "wide.dll")
        (mod / "mod.ini").write_text("on")
        plan = self.edit("import", mod)["plan"]
        self.assertEqual(plan["names"], ["second.dll", "first.dll", "extra.dll"])
        self.assertEqual([m["path"] for m in plan["modules"] if m["supplied"]], ["first.dll", "extra.dll"])
        self.assertEqual(len(plan["limits"]), 2)             # deep.dll and wide.dll are said to be data only
        self.assertIn("two folders deep", self.edit("provider", "guest", "a/b/c/deep.dll")["problem"])
        self.edit("provider", "auto", "a/b/c/deep.dll")
        self.assertIn("not a 32-bit", self.edit("provider", "guest", "wide.dll")["problem"])
        self.edit("provider", "auto", "wide.dll")
        self.assertEqual(self.edit("provider", "data", "second.dll")["plan"]["names"], ["first.dll", "extra.dll"])
        self.assertEqual(self.edit("provider", "guest", "spare.dll")["plan"]["names"], ["first.dll", "extra.dll", "spare.dll"])
        self.assertEqual(self.edit("steam", "game")["plan"]["modules"][-1]["path"], "steam_api.dll")
        for op, value, path in (("steam", "off", ""), ("provider", "absent", "first.dll"), ("provider", "guest", "steam_api.dll"), ("exe", "other.exe", "")):
            with self.subTest(op=op, value=value), self.assertRaises(game_place.Problem):
                self.edit(op, value, path)

    def test_adding_the_same_file_again_does_not_change_the_game(self):
        """A build adds the libraries that a game lacks each time. With a new date the game was searched and zipped again."""
        source = self.base / "runtime.dll"
        source.write_bytes(b"library")
        choice = {"files": {}, "choices": {}}
        variants64.add(self.port, choice, source, "runtime.dll")
        kept = variants64.given(self.port, choice["files"]["runtime.dll"])
        os.utime(kept, (1_000_000_000, 1_000_000_000))

        def mark():
            view = variants64.inputs(self.port, self.game, choice)
            with variants64.materialize(self.port, self.game, choice, snapshot=view) as copy:
                return game_place.fingerprint(copy)
        before = mark()
        variants64.add(self.port, choice, source, "runtime.dll")
        self.assertEqual(kept.stat().st_mtime, 1_000_000_000)
        self.assertEqual(mark(), before)
        kept.write_bytes(b"damaged")                    # and one that is not what it was is put right
        variants64.add(self.port, choice, source, "runtime.dll")
        self.assertEqual(kept.read_bytes(), b"library")
        self.assertEqual(sorted(p.name for p in kept.parent.iterdir()), [kept.name])

    def test_32_bit_same_name_twice_is_said(self):
        self.small()
        (self.game / "bin").mkdir()
        source = self.base / "first.dll"
        shutil.copyfile(self.game / "second.dll", source)
        self.assertIn("finds first.dll first", self.edit("import", source, "bin/first.dll")["problem"])

    def test_32_bit_build(self):
        """The builder gets a copy of the game with the added files, and the game's own files keep their order."""
        args = self.small(steam="account", steam_app_id=550, prepared_shaders=False, game_files="inside")
        (self.port / "scan.json").write_text("{}")
        source, commands, popen = self.base / "extra.dll", [], subprocess.Popen
        shutil.copyfile(self.game / "first.dll", source)
        self.edit("import", source)
        self.edit("steam", "game")

        def builder(command, **kwargs):
            if any(str(c).endswith("build_ios.py") for c in command):
                commands.append(command)
                self.assertEqual((Path(command[5]) / "extra.dll").is_file(), active == "Custom")
                command = [sys.executable, "-c", "pass"]
            return popen(command, **kwargs)
        for active in ("Custom", ""):
            self.edit("use", active)
            with mock.patch.object(subprocess, "Popen", builder), \
                    mock.patch.object(port_setup, "intake", return_value=(0, "", "")), \
                    mock.patch.object(port_setup, "runtime_files", return_value=([], [])), \
                    mock.patch.object(port_setup, "videos_for", return_value=([], 0)), \
                    self.assertRaisesRegex(game_place.Problem, "without making the app"):
                port_setup.build(self.port, "iphone")
        added, original = commands
        self.assertEqual(added[7:12], ["game.exe", "second.dll", "first.dll", "extra.dll", "steam_api.dll"])
        self.assertEqual(added[added.index("--steam") + 1], "game")
        self.assertNotIn("--providers64", added)
        self.assertIn("/Builds/iOS/Sets/", added[6])
        self.assertEqual(original[5:11], [str(self.game), str(self.port / "Builds/iOS/App"), "game.exe", "second.dll", "first.dll", f"@{args[1]}"])

    def test_steam_choice_makes_one_set(self):
        """From Original, the same Steam choice is the same set each time, and the one with builds if there are more."""
        first = self.edit("steam", "game")["active"]
        self.edit("use")
        self.assertEqual(self.edit("steam", "game")["active"], first)
        self.edit("use")
        off = self.edit("steam", "off")["active"]
        self.assertNotEqual(off, first)
        self.assertEqual(self.edit("steam", "game")["active"], first)
        self.assertEqual(set(self.edit("show")["sets"]), {first, off})
        # Three that are the same, and the last one was built
        p, sets = port_setup.config.load(self.port)
        sets["variants"] = {n: dict(sets["variants"][first]) for n in ("Custom", "Custom 2", "Custom 3")}
        p["activeFileSet"] = "Original"
        port_setup.config.commit(self.port, port_setup.rendered(self.port, p, sets))
        (self.port / "Builds/iOS/Sets" / variants64.variant_id("Custom 3")).mkdir(parents=True)
        self.assertEqual(self.edit("steam", "game")["active"], "Custom 3")
        # One with a file of the person's own is not taken over
        note = self.base / "note.ini"
        note.write_text("1")
        self.edit("import", note)
        self.edit("use")
        self.assertNotEqual(self.edit("steam", "game")["active"], "Custom 3")
        self.edit("use", "Custom 3")
        self.assertEqual(self.edit("steam", "off")["active"], "Custom 3")

    def test_rename_duplicate_and_delete(self):
        note = self.base / "note.ini"
        note.write_text("1")
        for op in ("rename", "duplicate", "delete"):
            with self.assertRaises(game_place.Problem):
                self.edit(op, "X")
        self.edit("new", "A")
        files = self.edit("import", note)["files"]
        renamed = self.edit("rename", "With mods")
        self.assertEqual((renamed["active"], renamed["sets"]["A"]["label"]), ("A", "With mods"))     # builds are kept under A
        for taken in ("with MODS", "Original", " "):
            with self.subTest(taken), self.assertRaises(game_place.Problem):
                self.edit("new", taken)
        copy = self.edit("duplicate", "B")
        self.assertEqual((copy["active"], copy["files"], "label" in copy["sets"]["B"]), ("B", files, False))
        self.edit("remove", "note.ini")
        self.assertEqual(self.edit("use", "A")["files"], files)
        with self.assertRaises(game_place.Problem):
            self.edit("rename", "b")
        self.assertNotIn("label", self.edit("rename", "A")["sets"]["A"])
        stamp = port_setup.config.snapshots(self.port)
        gone = self.edit("delete")
        self.assertEqual((gone["active"], gone["names"]), ("", ["B"]))
        self.assertTrue(variants64.given(self.port, files["note.ini"]).is_file())
        latest = next(x for x in port_setup.config.snapshots(self.port) if x not in stamp)
        port_setup.configuration(self.port, restore=latest)
        self.assertEqual(self.edit("show")["files"], files)

    def test_away_and_untrusted_inputs(self):
        self.game.rename(self.base / "unplugged")
        self.edit("new", "Test")
        source = self.base / "user.ini"
        source.write_text("test")
        self.assertIn("Reconnect", self.edit("import", source)["problem"])
        with self.assertRaises(game_place.Problem):
            self.edit("import", source, "../outside")
        link = self.base / "link"
        link.symlink_to(source)
        with self.assertRaises(game_place.Problem):
            self.edit("import", link)

    @unittest.skipUnless(capstone, "needs capstone")
    def test_delay_import_and_packed_image(self):
        self.dll("entry.dll", "later.dll")
        entry = self.game / "entry.dll"
        image = bytearray(entry.read_bytes())
        # Move tiny_dll.py's import to the PE32+ delay directory using the same thunks.
        dirs = 0x40 + 24 + 112
        struct.pack_into("<II", image, dirs + 8, 0, 0)
        struct.pack_into("<II", image, dirs + 13 * 8, 0x12a0, 64)
        struct.pack_into("<8I", image, 0x4a0, 1, 0x1200, 0, 0x1280, 0x1260, 0, 0, 0)
        entry.write_bytes(image)
        self.edit("new", "Delay")
        self.assertIn("later.dll!answer", self.edit("provider", "guest", "entry.dll")["problem"])
        self.dll("later.dll")
        plan = self.edit("check")["plan"]
        self.assertEqual(plan["modules"][0]["reason"], "delay")
        image[2:6] = b"UPX!"
        entry.write_bytes(image)
        self.assertIn("UPX", self.edit("check")["problem"])

    @unittest.skipUnless(capstone, "needs capstone")
    def test_cancel_in_builder_cleans_view(self):
        self.edit("new", "Cancel")
        (self.port / "scan.json").write_text("{}")

        def cancel(*args):
            self.assertTrue(list((self.port / "Builds").glob("view64-*")))
            signal.getsignal(signal.SIGTERM)(signal.SIGTERM, None)

        with mock.patch.object(port_setup, "intake", return_value=(0, "", "")), \
                mock.patch.object(port_setup, "runtime_files", cancel), \
                mock.patch.object(os, "_exit", side_effect=AssertionError("skipped cleanup")), \
                self.assertRaises(SystemExit) as result:
            port_setup.build(self.port, "mac")
        self.assertEqual(result.exception.code, 130)
        self.assertFalse(list((self.port / "Builds").glob("view64-*")))

    @unittest.skipUnless(capstone, "needs capstone")
    def test_no_part_of_an_earlier_translation_is_built(self):
        """a module that takes the place of a bigger one, in a folder built before, with and without a file set"""
        import build_ios
        self.dll("one.dll")
        out = self.base / "out"
        env = mock.patch.dict(os.environ, DAISY_BUILD_CACHE=str(self.base / "cache"))
        env.start()
        self.addCleanup(env.stop)
        for more in ((), (True,)):
            old = out / "m7_a64" / "m7a_099.c"
            old.parent.mkdir(parents=True, exist_ok=True)
            old.write_text("int left_over;")
            parts = build_ios._lift64((str(self.game / "one.dll"), "m7", 0x10000000000, str(out), *more))[2]
            self.assertTrue(parts)
            self.assertNotIn(str(old), parts)
        old = self.base / "one.a64" / "one_099.c"
        old.parent.mkdir()
        old.write_text("int left_over;")
        with mock.patch.object(build_ios.subprocess, "run", return_value=mock.Mock(returncode=0, stdout="")):
            job = (str(self.game / "one.dll"), "one", 0x10000000, str(self.base / "one"), ("iphoneos", ""), "18.0", "")
            self.assertEqual(build_ios._lift32(job)[1], [])

    @unittest.skipUnless(capstone, "needs capstone")
    def test_translation_tracks_image_and_address(self):
        import build_ios
        self.dll("one.dll")
        self.dll("two.dll")
        out = self.base / "out"

        def lift(index, address=0x10000000000):
            path = self.game / ("one.dll" if index == 0 else "two.dll")
            return "reused translation" in build_ios._lift64((str(path), f"m{index}", address, str(out), True))[1]

        with mock.patch.dict(os.environ, DAISY_BUILD_CACHE=str(self.base / "cache")):
            self.assertFalse(lift(0))
            self.assertFalse(lift(1))
            self.game = self.game.rename(self.base / "elsewhere")
            (self.game / "near.txt").write_text("different data")
            self.assertTrue(lift(0))
            self.assertTrue(lift(1))
            changed = self.game / "two.dll"
            changed.write_bytes(changed.read_bytes().replace(b"\xb8\x2a\0\0\0", b"\xb8\x2b\0\0\0"))
            self.assertFalse(lift(1))
            self.assertTrue(lift(0))
            self.assertFalse(lift(0, 0x10010000000))

    @unittest.skipUnless(capstone, "needs capstone")
    def test_original_and_file_set_share_unchanged_modules(self):
        import build_ios
        self.dll("one.dll")
        self.dll("two.dll")
        base = 0x10000000000
        def build(names, custom=False):
            result = []
            for i, name in enumerate(names):
                job = (str(self.game / name), f"m{i}", base + i * 0x1000000, str(self.base / str(custom)))
                result.append("reused translation" in build_ios._lift64(job + ((True,) if custom else ()))[1])
            return result
        with mock.patch.dict(os.environ, DAISY_BUILD_CACHE=str(self.base / "cache")):
            original = ["one.dll", self.program.name]
            self.assertEqual(build(original), [False, False])
            self.assertEqual(build(original), [True, True])
            self.assertEqual(build(["one.dll", "two.dll", self.program.name], True), [True, False, False])
            self.assertEqual(build(original), [True, True])

    @unittest.skipUnless(capstone, "needs capstone")
    def test_immutable_and_movable(self):
        original = (self.port / "modules.args").read_bytes()
        overlay = self.base / "replacement"
        (overlay / "Bin").mkdir(parents=True)
        shutil.copyfile(self.program, overlay / "Bin/other.exe")
        (overlay / "Bin/test.ini").write_bytes(b"hello")
        self.edit("new", "A")
        self.edit("import", overlay)
        plan = self.edit("exe", "bin/OTHER.exe")["plan"]
        self.assertEqual(plan["exe"], "Bin/other.exe")
        self.assertNotIn(str(self.base), json.dumps(plan))
        shutil.rmtree(overlay)
        moved = self.game.rename(self.base / "moved")
        port_setup.save(self.port, {**self.settings, "folder": str(moved)})
        self.assertEqual(self.edit("check")["plan"], plan)
        self.assertEqual(self.edit("new", "B")["files"], {})
        self.assertEqual(self.edit("use", "A")["plan"], plan)
        with self.assertRaises(game_place.Stopped):
            with variants64.materialize(self.port, moved, variants64.active(self.port)[1]) as temp:
                self.assertEqual((Path(temp) / "Bin/test.ini").read_bytes(), b"hello")
                (Path(temp) / self.program.name).write_bytes(b"changed")
                raise game_place.Stopped
        self.assertFalse(Path(temp).exists())
        self.assertEqual(self.edit("check")["plan"], plan)
        self.assertEqual(self.edit("use")["active"], "")
        self.assertEqual(original, (self.port / "modules.args").read_bytes())
        self.assertEqual([p.name for p in moved.iterdir()], [self.program.name])

    @unittest.skipUnless(capstone, "needs capstone")
    def test_required_missing_wrong_and_protected_names(self):
        self.dll("entry.dll", "inner.dll")
        self.edit("new", "Test")
        self.assertIn("inner.dll", self.edit("provider", "guest", "entry.dll")["problem"])
        self.dll("inner.dll", wide=False)
        self.assertIn("x86-64", self.edit("check")["problem"])
        self.dll("inner.dll")
        self.assertEqual([m["path"] for m in self.edit("check")["plan"]["modules"]],
                         ["inner.dll", "entry.dll", self.program.name])
        self.dll("entry.dll", "inner.dll:missing")
        self.assertIn("missing export", self.edit("check")["problem"])
        self.assertIn("absent", self.edit("provider", "absent", "inner.dll")["problem"])
        self.dll("kernel32.dll")
        self.assertIn("route", self.edit("provider", "guest", "kernel32.dll")["problem"])

    @unittest.skipUnless(capstone, "needs capstone")
    def test_wintrust_limit_only_for_host(self):
        self.dll("entry.dll", "wintrust.dll:WinVerifyTrust")
        self.edit("new", "Trust")
        self.assertNotIn("Authenticode", str(self.edit("check")["plan"]["limits"]))
        plan = self.edit("provider", "guest", "entry.dll")["plan"]
        self.assertIn("wintrust.dll", plan["host"])
        self.assertIn("Authenticode", str(plan["limits"]))

    @unittest.skipUnless(capstone, "needs capstone")
    def test_supplied_copy_never_falls_back(self):
        self.dll("steam_api64.dll")
        replacement = self.base / "Steam_API64.dll"
        shutil.copyfile(self.game / "steam_api64.dll", replacement)
        self.edit("new", "Test")
        self.edit("import", replacement)
        plan = self.edit("steam", "game")["plan"]
        self.assertNotIn("steam_api64.dll", plan["host"] + plan["absent"])
        self.assertTrue(plan["modules"][0]["supplied"])
        self.assertIn("steamclient64.dll", self.edit("steam", "bridge")["plan"]["host"])
        self.assertIn("steam_api64.dll", self.edit("steam", "account")["plan"]["host"])
        self.assertEqual(self.edit("appid", "550")["appID"], 550)
        self.assertEqual(json.loads((self.port / "port.json").read_text())["steam_app_id"], 0)
        stored = variants64.given(self.port, plan["files"][replacement.name])
        stored.write_bytes(b"changed")
        self.assertIn("changed", self.edit("check")["problem"])
        stored.unlink()
        self.assertIn("missing", self.edit("check")["problem"])
        self.assertEqual(self.edit("check")["files"], plan["files"])

    @unittest.skipUnless(capstone, "needs capstone")
    def test_only_zip(self):
        path = self.base / "original.zip"
        with zipfile.ZipFile(path, "w") as z:
            z.write(self.program, self.program.name)
        digest = game_data.sha256(path)
        st = self.program.stat()
        game_place.write(self.port / "kept.json", {"files": {self.program.name: [
            st.st_size, st.st_mtime_ns, 0o644, game_data.sha256(self.program)]}, "dirs": []})
        game_place.write(self.port / "zip.json", {"blocks": {"zip": str(path), "game": game_place.fingerprint(self.game)}})
        self.game.rename(self.base / "elsewhere")
        self.edit("new", "Test")
        data = self.base / "extra.ini"
        data.write_text("only in the variant")
        self.edit("import", data)
        self.assertIn("plan", self.edit("check"))

        def check(dest, target, real, plan, no_zip=False):
            self.assertFalse(no_zip)
            self.assertEqual((Path(real) / "extra.ini").read_text(), data.read_text())
            new, make = port_setup.game_zip(dest, self.settings, real, "variant")
            self.assertTrue(make)
            self.assertNotEqual(path, new)
            raise game_place.Problem("fixture stopped")

        with self.assertRaisesRegex(port_setup.Problem, "Choose a zip"):
            port_setup.build(self.port, "library", no_zip=True)
        with mock.patch.object(port_setup, "build_port", check), self.assertRaisesRegex(game_place.Problem, "fixture stopped"):
            port_setup.build(self.port, "library")
        self.assertFalse((self.port / "unzipped").exists())
        self.assertFalse(list((self.port / "Builds").glob("view64-*")))
        self.assertEqual(game_data.sha256(path), digest)
        self.assertFalse(self.game.exists())

    @unittest.skipUnless(capstone, "needs capstone")
    def test_zip_is_kept_until_the_files_change(self):
        """Through build_port, with a builder that only writes the zip and the package it was asked for."""
        (self.port / "scan.json").write_text("{}")
        self.settings.update(prepared_shaders=False, device_shaders=True)
        port_setup.save(self.port, self.settings)
        wrote, popen = [], subprocess.Popen

        def builder(command, **kwargs):
            if any(str(c).endswith("build_ios.py") for c in command):
                self.assertIn("--device-shaders", command)
            if "--game-zip" in command:
                path = Path(command[command.index("--game-zip") + 1])
                self.assertFalse(path.exists())
                last = command[command.index("--last-game-zip") + 1] if "--last-game-zip" in command else None
                self.assertEqual(last is None, not wrote)            # the first one has nothing to start from
                game_data.write_zip(command[5], path, last=last)
                wrote.append(path)
            if any(str(c).endswith("build_ios.py") for c in command):
                command = [sys.executable, "-c", "pass"]
            return popen(command, **kwargs)

        def build():
            before = len(wrote)
            with mock.patch.object(subprocess, "Popen", builder), \
                    mock.patch.object(port_setup, "intake", return_value=(0, "", "")), \
                    self.assertRaisesRegex(game_place.Problem, "without making the app"):
                port_setup.build(self.port, "iphone")
            return wrote[before:]

        data = self.base / "extra.ini"
        data.write_text("one")
        self.edit("new", "A")
        self.edit("import", data)
        self.assertEqual(len(build()), 1)
        self.assertEqual(build(), [])
        # Same length and an older date: only the contents tell these apart.
        old = variants64.given(self.port, self.edit("show")["files"]["extra.ini"])
        data.write_text("two")
        self.edit("import", data)
        os.utime(variants64.given(self.port, self.edit("show")["files"]["extra.ini"]), ns=(old.stat().st_mtime_ns,) * 2)
        changed, = build()
        with zipfile.ZipFile(changed) as z:
            self.assertEqual(z.read("extra.ini"), b"two")
        self.assertEqual(build(), [])
        self.edit("new", "B")
        self.assertEqual(len(build()), 1)
        self.edit("use", "A")
        self.assertEqual(build(), [])
        (self.game / "more.txt").write_text("new in the game")
        self.assertEqual(len(build()), 1)
        self.edit("use")
        self.assertEqual(len(build()), 1)
        self.assertEqual(build(), [])


if __name__ == "__main__":
    unittest.main()
