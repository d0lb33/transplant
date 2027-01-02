"""What a build will find in the cache (tools/pieces.py), and that nothing leaves the cache unless the person says so."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import contextlib
import io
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
sys.path.insert(0, str(ROOT / "tools"))
import buildcache  # noqa: E402
import pieces  # noqa: E402
import places  # noqa: E402

NOW = {"translator": "t1", "compiler": "c1"}
SETTINGS = {"bits": 64, "exe": "game.exe"}


class Pieces(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="pieces-")).resolve()
        self.addCleanup(shutil.rmtree, self.tmp, True)
        env = mock.patch.dict(os.environ, TRANSPLANT_HOME=str(self.tmp / "home"), DAISY_BUILD_CACHE=str(self.tmp / "cache"))
        env.start()
        self.addCleanup(env.stop)
        for name in (buildcache.PIECES, buildcache._SESSION):
            os.environ.pop(name, None)
        made = mock.patch.object(pieces, "made_with", lambda bits: dict(NOW))
        made.start()
        self.addCleanup(made.stop)

    def game(self, name):
        dest = places.games() / name / places.SETTINGS
        dest.mkdir(parents=True, exist_ok=True)
        (dest / "port.json").write_text(json.dumps({"title": name}))
        return dest

    def build(self, dest, objects, target="mac", finished=True, stop=False, compiled=None, functions=True):
        """A build that makes or finds these entries."""
        env = {}
        path = pieces.begin(dest, target, "", SETTINGS, [1, 2, 3], env)
        out = self.tmp / "out"
        with mock.patch.dict(os.environ, env):
            with contextlib.suppress(KeyboardInterrupt), buildcache.session():
                for k in objects:
                    for kind, member in (("guest-obj", "o"), ("lift64", "parts.json")) + ((("guest-parts", "p"),) if functions else ()):
                        if not buildcache.get(kind, k, {member: out}):
                            out.write_text(k * 1000)
                            buildcache.put(kind, k, {member: out})
                if stop:
                    raise KeyboardInterrupt
        n = len(objects) if compiled is None else compiled
        record = {"cache": {"c_reused": len(objects) - n, "c_compiled": n, "modules_checked": 4, "modules_translated": 4,
                            "seconds": {"translate": 40, "compile": 10.0 * n, "total": 10.0 * n + 100}}} if finished else {}
        pieces.end(path, record, finished)
        if record:
            (dest / f"built-{target}.json").write_text(json.dumps(record))
        return path

    def forecast(self, dest, target="mac", **now):
        return pieces.forecast(dest, target, SETTINGS, mark=[1, 2, 3], now={**NOW, **now})

    def kept(self, kind="guest-obj"):
        return sorted(os.listdir(self.tmp / "cache" / kind))

    # ---- the estimate ----

    def test_each_thing_it_can_say(self):
        dest = self.game("One")
        self.assertEqual(self.forecast(dest)["state"], "first")
        objects = [f"o{i}" for i in range(40)]
        self.build(dest, objects)
        ready = self.forecast(dest)
        self.assertEqual((ready["state"], ready["kept"], ready["parts"], ready["seconds"], ready["adds"]), ("ready", 40, 40, 60, 0))
        self.assertEqual(self.forecast(dest, "library")["state"], "ready", "the other system shares the pieces")
        code = self.forecast(dest, translator="t2")
        self.assertEqual((code["state"], code["why"], code["seconds"]), ("functions", "translator", 60 + 40 + 60))
        whole = self.forecast(dest, compiler="c2")
        self.assertEqual((whole["state"], whole["why"], whole["seconds"]), ("all", "compiler", 460))
        self.assertGreater(whole["adds"], 0)
        for k in objects[:10]:
            shutil.rmtree(self.tmp / "cache/guest-obj" / k)
        some = self.forecast(dest)
        self.assertEqual((some["state"], some["kept"], some["why"], some["seconds"]), ("some", 30, "cache", 160))
        shutil.rmtree(self.tmp / "cache")
        self.assertEqual((self.forecast(dest)["state"], self.forecast(dest)["why"]), ("all", "cache"))

    def test_a_translator_that_changed_without_functions_kept(self):
        dest = self.game("One")
        self.build(dest, ["a", "b"], functions=False)
        self.assertEqual(self.forecast(dest, translator="t2")["state"], "all")

    def test_changed_settings_or_files_are_said(self):
        dest = self.game("One")
        self.build(dest, ["a"])
        self.assertFalse(self.forecast(dest)["changed"])
        self.assertTrue(pieces.forecast(dest, "mac", {**SETTINGS, "exe": "other.exe"}, mark=[1, 2, 3], now=NOW)["changed"])
        self.assertTrue(pieces.forecast(dest, "mac", SETTINGS, mark=[9, 2, 3], now=NOW)["changed"])

    def test_a_game_built_before_lists(self):
        dest = self.game("One")
        (dest / "built-mac.json").write_text(json.dumps({"cache": {"c_reused": 0, "c_compiled": 100, "modules_checked": 5, "modules_translated": 5,
                                                                   "seconds": {"translate": 50, "compile": 1000, "total": 1100}}}))
        found = self.forecast(dest)
        self.assertEqual((found["state"], found["parts"], found["seconds"]), ("all", 100, 1100))
        self.assertEqual(pieces.usage()["unlisted"], ["One"])

    def test_a_stopped_build_goes_on(self):
        dest = self.game("One")
        self.build(dest, ["a", "b", "c", "d"])
        shutil.rmtree(self.tmp / "cache")
        self.build(dest, ["a", "b"], finished=False, stop=True)
        found = self.forecast(dest)
        self.assertEqual((found["state"], found["kept"], found["parts"], found["why"]), ("some", 2, 4, "stopped"))
        buildcache.delete()
        self.assertEqual(self.kept(), ["a", "b"], "what a stopped build made is not old")
        self.build(dest, ["a", "b", "c", "d"], compiled=2)
        self.assertEqual(self.forecast(dest)["state"], "ready")

    def test_a_new_translator_and_a_build_that_was_stopped_before_it_compiled(self):
        """Its list has nothing yet. What the one before kept is still there, so this is no game without pieces."""
        for what, state, why in (("translator", "functions", "translator"), ("compiler", "all", "cache")):
            with self.subTest(what):
                dest = self.game(what)
                self.build(dest, ["a", "b", "c", "d"])
                with mock.patch.object(pieces, "made_with", lambda bits: {**NOW, what: "new"}):
                    for _ in range(2):                                  # also when it is stopped again
                        self.build(dest, [], finished=False, stop=True)
                        got = self.forecast(dest, **{what: "new"})
                        self.assertEqual((got["state"], got["why"], got["kept"]), (state, why, 4 if state == "functions" else 0))

    def test_a_list_with_nothing_looks_at_that_of_the_other_system(self):
        dest = self.game("One")
        self.build(dest, ["a", "b", "c", "d"], target="library")
        path = pieces.begin(dest, "mac", "", SETTINGS, [1, 2, 3], {})
        pieces.end(path, {"workers": [{"phase": "compile", "tasks": 4}]}, False)
        self.assertEqual(self.forecast(dest)["state"], "ready")

    def test_a_later_build_for_the_other_system_has_it_all(self):
        """An update changes the translator, and only the build for a Mac is made again: the next one for an iPhone finds that."""
        for what in NOW:
            dest = self.game(what)
            self.build(dest, ["a", "b"], target="library")
            with mock.patch.object(pieces, "made_with", lambda bits: {**NOW, what: "new"}):
                self.build(dest, ["n1"], finished=False, stop=True)
                self.assertNotEqual(self.forecast(dest, "library", **{what: "new"})["state"], "ready")
                self.build(dest, ["n1", "n2"])
                self.assertEqual(self.forecast(dest, "library", **{what: "new"})["state"], "ready")

    # ---- what stays ----

    def test_a_build_with_a_new_translator_that_was_stopped(self):
        """What the translator before it made does not count as done, and stays until a build is finished."""
        dest = self.game("One")
        self.build(dest, ["a", "b", "c", "d"])
        with mock.patch.object(pieces, "made_with", lambda bits: {**NOW, "translator": "t2"}):
            self.build(dest, ["n1"], finished=False, stop=True)
            got = self.forecast(dest, translator="t2")
            self.assertEqual((got["state"], got["kept"], got["parts"], got["why"]), ("some", 1, 4, "stopped"))
            buildcache.delete()
            self.assertEqual(self.kept(), ["a", "b", "c", "d", "n1"])
            self.build(dest, ["n1", "n2", "n3", "n4"])
            self.assertEqual(self.forecast(dest, translator="t2")["state"], "ready")
            buildcache.delete()
        self.assertEqual(self.kept(), ["n1", "n2", "n3", "n4"])

    def test_nothing_goes_by_itself(self):
        dest = self.game("One")
        said = io.StringIO()
        with mock.patch.dict(os.environ, DAISY_BUILD_CACHE_GB="0.000001"), contextlib.redirect_stderr(said):
            self.build(dest, ["a", "b"])
            self.build(dest, ["b", "c"])
        self.assertEqual(self.kept(), ["a", "b", "c"])
        self.assertIn("Nothing was deleted", said.getvalue())

    def test_old_is_what_the_last_build_of_no_game_used(self):
        one, two = self.game("One"), self.game("Two")
        self.build(one, ["a", "b"])
        self.build(one, ["b", "c"])
        self.build(two, ["c", "d"])
        use = pieces.usage()
        self.assertEqual(([g["title"] for g in use["games"]], use["unlisted"]), (["One", "Two"], []))
        self.assertEqual(use["bytes"], use["other"] + sum(g["bytes"] for g in use["games"]))
        self.assertGreater(use["other"], 0)
        self.assertEqual(buildcache.delete(), use["other"])
        self.assertEqual(self.kept(), ["b", "c", "d"])
        buildcache.delete(places.shared(one) / pieces.FOLDER)
        self.assertEqual(self.kept(), ["c", "d"], "the other game still uses c")
        shutil.rmtree(places.game(one))
        shutil.rmtree(places.game(two))
        buildcache.delete()
        self.assertEqual(self.kept(), [])

    def test_a_build_in_progress_keeps_what_it_uses(self):
        out = self.tmp / "x"
        out.write_text("x")
        with buildcache.session():
            buildcache.put("guest-obj", "now", {"o": out})
            buildcache.delete()
            self.assertEqual(self.kept(), ["now"])
        buildcache.delete()
        self.assertEqual(self.kept(), [])

    def test_a_full_disk_stops_keeping_and_deletes_nothing(self):
        dest = self.game("One")
        self.build(dest, ["a"])
        with mock.patch.object(buildcache.shutil, "disk_usage", lambda p: mock.Mock(free=1 << 30)), mock.patch.object(buildcache, "_full", False), \
                contextlib.redirect_stderr(io.StringIO()) as said:
            self.build(dest, ["a", "b"])
        self.assertEqual(self.kept(), ["a"])
        self.assertIn("almost full", said.getvalue())

    def test_a_result_found_in_the_project_keeps_the_list(self):
        dest = self.game("One")
        path = self.build(dest, ["a", "b"])
        env = {}
        pieces.begin(dest, "mac", "", SETTINGS, None, env)
        with mock.patch.dict(os.environ, env), buildcache.session():
            buildcache.still_used("guest-obj")
        self.assertEqual(path.read_text().split(), ["guest-obj/a", "guest-obj/b"])

    # ---- room ----

    def test_objects_are_compressed_and_come_back_the_same(self):
        data = b"\0some object code" * 5000
        (self.tmp / "o").write_bytes(data)
        buildcache.put("guest-obj", "k", {"o": self.tmp / "o"})
        d = self.tmp / "cache/guest-obj/k"
        self.assertEqual(sorted(os.listdir(d)), [".sums", "o.gz"])
        self.assertLess((d / "o.gz").stat().st_size, len(data) / 10)
        self.assertTrue(buildcache.get("guest-obj", "k", {"o": self.tmp / "back"}))
        self.assertEqual((self.tmp / "back").read_bytes(), data)
        body = bytearray((d / "o.gz").read_bytes())
        body[len(body) // 2] ^= 1
        (d / "o.gz").write_bytes(body)
        self.assertFalse(buildcache.get("guest-obj", "k", {"o": self.tmp / "bad"}))


class Real(unittest.TestCase):
    def test_what_a_build_is_made_with(self):
        one, two = pieces.made_with(64), pieces.made_with(32)
        self.assertEqual(one, pieces.made_with(64))
        self.assertEqual(one["translator"], two["translator"])
        self.assertNotEqual(one["compiler"], "")

    def test_folders_that_the_environment_adds_for_a_compiler_do_not_count(self):
        """macOS' python3 sets them for what it starts, such as the app that Transplant Dev opens. All was compiled again there."""
        places_ = {"CPATH": "/usr/local/include", "LIBRARY_PATH": "/usr/local/lib", "C_INCLUDE_PATH": "/usr/local/include"}
        ask = ("import json, os, sys; sys.path.insert(0, sys.argv[1]); import pieces; "
               "print(json.dumps([pieces.made_with(64), pieces.made_with(32), sorted(set(os.environ) & set(sys.argv[2:]))]))")
        clean = {k: v for k, v in os.environ.items() if k not in places_}

        def made(env):
            return json.loads(subprocess.run([sys.executable, "-B", "-c", ask, str(ROOT / "tools"), *places_], env=env, check=True, capture_output=True, text=True).stdout)
        self.assertEqual(made({**clean, **places_}), made(clean))
        self.assertEqual(made({**clean, **places_})[2], [])


if __name__ == "__main__":
    unittest.main()
