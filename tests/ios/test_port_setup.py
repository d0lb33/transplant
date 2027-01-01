"""tools/port_setup.py, behind the Transplant Mac app: what it finds in a game folder, the .args files it writes, and that
the game folder stays as it is. Needs capstone, no Xcode."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import io
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock
import zipfile

ROOT = Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import build as daisy_build  # noqa: E402
import build_ios  # noqa: E402
import game_data  # noqa: E402
import ms_runtime  # noqa: E402
import places  # noqa: E402
import port_setup  # noqa: E402

try:
    import capstone  # noqa: F401
except ImportError:
    capstone = None
LOADER32 = ROOT / "tests" / "ipados" / "data" / "loader-test.exe"
PROBE64 = ROOT / "tests" / "ipados64" / "data" / "probe64.exe"


def tiny(path, *needs):
    subprocess.run([sys.executable, "-B", str(ROOT / "tests" / "ios" / "tiny_dll.py"), "--32", str(path), *needs], check=True)


def settings(folder, **changes):
    return {"folder": str(folder), "exe": "loader-test.exe", "title": "Probe: One", "bits": 32, "files": ["b.dll", "a.dll"],
            "steam": "none", "steam_app_id": 0, "launch": "", "touch": "xinput", "menu_escape": False,
            "game_files": "blocks", **changes}


class Case(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name).resolve()
        self.game = self.tmp / "Game"
        self.game.mkdir()
        shutil.copy(LOADER32, self.game)
        daisy_build.lib_index.cache_clear()

    def snapshot(self):
        return {p.relative_to(self.game).as_posix(): (p.stat().st_mtime_ns, p.read_bytes() if p.is_file() else None)
                for p in self.game.rglob("*")}


@unittest.skipUnless(capstone, "needs capstone")
class ScanTest(Case):
    def groups(self, found):
        return {g["id"]: {f["name"]: f["on"] for f in g["files"]} for g in found["groups"]}

    def test_groups_and_steam(self):
        for name in ("engine.dll", "libcef.dll", "crashhandler.dll", "steam_api.dll", "steamclient.dll", "d3d9.dll", "mssmp3.asi"):
            tiny(self.game / name)
        with open(self.game / "engine.dll", "ab") as f:
            f.write(b"\0*.asi\0")
        before = self.snapshot()
        found = port_setup.scan(self.game)
        self.assertEqual(self.snapshot(), before)
        self.assertEqual(self.groups(found), {
            "game": {"engine.dll": True, "d3d9.dll": True}, "sound": {"mssmp3.asi": True},
            "browser": {"libcef.dll": True}, "tools": {"crashhandler.dll": True}})
        own = {f["name"]: f["own"] for g in found["groups"] for f in g["files"]}
        self.assertTrue(own["d3d9.dll"])        # runtime/ answers for it before a translated one
        self.assertFalse(own["engine.dll"])
        self.assertEqual({f["name"]: f["on"] for f in found["steam"]["files"]}, {"steam_api.dll": True, "steamclient.dll": False})
        self.assertEqual(set(found["steam"]["choices"].values()), {""})

    def test_bring(self):
        """What the app starts for a folder that is dropped on it. Two games with one name are two games."""
        def run(folder, *more):
            r = subprocess.run([sys.executable, "-B", ROOT / "tools/port_setup.py", "bring", folder, *more], capture_output=True, text=True,
                               env={**os.environ, "TRANSPLANT_HOME": str(self.tmp / "My Games, all")})
            self.assertEqual(r.returncode, 0, r.stderr)
            found = json.loads(r.stdout)
            port_setup.save(found["port"], settings(found["folder"], title=found["title"], exe=found["exe"], files=[]), found)
            return found
        games = self.tmp / "My Games, all/Games"
        dropped = self.tmp / "in/Probe One"
        shutil.copytree(self.game, dropped)
        first = run(dropped)
        self.assertEqual((first["brought"], Path(first["port"]).parent.parent), ("copied", games))
        self.assertTrue(Path(first["folder"], first["exe"]).is_file())
        self.assertEqual({k: run(dropped)[k] for k in ("brought", "port", "folder")}, {**{k: first[k] for k in ("port", "folder")}, "brought": "known"})
        (dropped / "more.txt").write_text("1")
        self.assertEqual([run(dropped, *a)["brought"] for a in ((), ("--update",))], ["newer", "copied"])
        other = self.tmp / "in 2/Probe One"
        shutil.copytree(dropped, other)
        (other / "bin").mkdir()
        (other / first["exe"]).rename(other / "bin" / first["exe"])
        second = run(other)
        self.assertEqual((second["title"], second["brought"]), (first["title"], "copied"))
        self.assertEqual(Path(second["port"]).parent, Path(first["port"]).parent.with_name(first["title"] + " 2"))

    def test_no_steam_file_no_choice(self):
        found = port_setup.scan(self.game)
        self.assertIn("no steam_api.dll", found["steam"]["choices"]["game"])
        self.assertEqual(found["suggested"]["steam"], "none")

    def test_asi_only_beside_a_program_that_loads_them(self):
        tiny(self.game / "mod.asi")
        self.assertEqual(self.groups(port_setup.scan(self.game)), {})

    def test_64_bit(self):
        shutil.copy(PROBE64, self.game)
        found = port_setup.scan(self.game, PROBE64.name)
        self.assertEqual((found["bits"], found["groups"]), (64, []))
        self.assertEqual(found["steam"]["choices"]["game"], "")
        self.assertEqual([found["steam"]["choices"][c] for c in ("none", "account")], ["", ""])
        own = {"exe": PROBE64.name, "bits": 64, "files": []}
        self.assertNotIn("--steam", port_setup.options(settings(self.game, **own)))
        options = port_setup.options(settings(self.game, steam="account", steam_app_id=480, **own))
        self.assertEqual(options[options.index("--steam"):][:4], ["--steam", "account", "--steam-appid", "480"])

    def test_app_id_is_the_games(self):
        steam = self.game / "steamapps"
        steam.mkdir()
        for app, name in ((228980, "Steamworks Shared"), (787860, "Some Game")):
            (steam / f"appmanifest_{app}.acf").write_text(f'"AppState"\n{{\n"appid" "{app}"\n"installdir" "{name}"\n}}\n')
            self.assertEqual(build_ios.detect_steam_appid(str(self.game)), 0 if app == 228980 else 787860)

    def test_says_to_open_steam_when_it_is_closed(self):
        said = port_setup.explain(["Steam helper stopped: Steam initialization failed (1): Could not determine Steam client install directory.",
                                   "Steam did not confirm that this account owns the game"])
        self.assertIn("Open Steam on this Mac", said)
        self.assertIn("own this game: no licence", port_setup.explain(["Steam helper stopped: no licence "]))

    def test_steamstub_requires_account_and_unpacks_at_build(self):
        shutil.copy(PROBE64, self.game)
        stub = {"protected": True, "supported": True, "version": "3.1.2", "app_id": 787860}
        real = port_setup.intake

        def fake(*args):
            if args and args[0] == "--packer-stop":
                return 0, f"{PROBE64.name} is protected with SteamStub (copy protection). DAISY never removes or works around copy protection, so this program cannot be converted.", ""
            return real(*args)

        before = self.snapshot()
        with mock.patch.object(port_setup.steamstub, "inspect", return_value=stub), \
                mock.patch.object(port_setup, "intake", side_effect=fake):
            found = port_setup.scan(self.game, PROBE64.name)
        self.assertEqual(self.snapshot(), before)
        self.assertEqual(found["stop"], "")
        self.assertEqual(found["steam"]["app_id"], 787860)
        self.assertEqual(found["suggested"]["steam"], "account")
        self.assertEqual(found["steam"]["choices"]["account"], "")
        self.assertIn("SteamStub", found["steam"]["choices"]["none"])
        self.assertIn("SteamStub v3.1.2", " ".join(found["notes"]))

        dest = port_setup.save(self.tmp / "port" / "Settings", settings(
            self.game, exe=PROBE64.name, bits=64, files=[], steam="none"))
        with mock.patch.object(port_setup.steamstub, "inspect", return_value=stub):
            with self.assertRaisesRegex(port_setup.Problem, "Choose Transplant's Steam"):
                port_setup.build_port(dest, "iphone")
        port_setup.save(dest, settings(self.game, exe=PROBE64.name, bits=64, files=[], steam="account", steam_app_id=228980))
        with mock.patch.object(port_setup.steamstub, "inspect", return_value=stub):
            with self.assertRaisesRegex(port_setup.Problem, "Rescan the game"):
                port_setup.build_port(dest, "iphone")

    def test_steamstub_protected_dll_is_handled(self):
        shutil.copy(PROBE64, self.game)
        shutil.copy(PROBE64, self.game / "Game.dll")
        stub = {"protected": True, "supported": True, "version": "3.1.2", "app_id": 787860}
        real = port_setup.intake

        def fake(*args):
            if args and args[0] == "--packer-stop":
                return 0, "Game.dll is protected with SteamStub (copy protection). DAISY never removes or works around copy protection, so this program cannot be converted.", ""
            return real(*args)

        with mock.patch.object(port_setup.steamstub, "inspect", return_value=stub), \
                mock.patch.object(port_setup, "intake", side_effect=fake):
            found = port_setup.scan(self.game, PROBE64.name)
        self.assertEqual(found["stop"], "")
        self.assertEqual(found["steam"]["app_id"], 787860)
        self.assertIn("Game.dll", " ".join(found["notes"]))

    def test_no_program(self):
        (self.game / "loader-test.exe").unlink()
        with self.assertRaisesRegex(SystemExit, "No Windows program"):
            port_setup.scan(self.game)

    def test_launcher_goes_after_the_game(self):
        rows = [{"exe": "Fun Launcher.exe", "why": "windowed, 1 MB"}, {"exe": "fun.exe", "why": "windowed, 2 MB"}]
        real, port_setup.intake = port_setup.intake, lambda *a: (0, json.dumps({"candidates": rows}), "")
        self.addCleanup(setattr, port_setup, "intake", real)
        self.assertEqual([r["exe"] for r in port_setup.programs(self.game)], ["fun.exe", "Fun Launcher.exe"])
        rows[1]["why"] = "looks like a helper"
        self.assertEqual(port_setup.programs(self.game)[0]["exe"], "Fun Launcher.exe")

    def launcher_game(self):
        """launcher.exe names bin/game.exe and need.dll, and own.dll lies beside it. The game has its files in bin."""
        (self.game / "loader-test.exe").unlink()
        (self.game / "bin").mkdir()
        shutil.copy(LOADER32, self.game / "bin" / "game.exe")
        for name in ("bin/engine.dll", "need.dll", "own.dll"):
            tiny(self.game / name)
        (self.game / "launcher.exe").write_bytes(LOADER32.read_bytes() + b"\0need.dll\0" + "bin\\Game.exe".encode("utf-16-le") + b"\0\0")
        shutil.copy(LOADER32, self.game / "me.exe")      # its name is the end of game.exe's, which is not a mention

    def test_launcher(self):
        self.launcher_game()
        before = self.snapshot()
        found = port_setup.scan(self.game, "bin/game.exe")
        rows = {r["exe"]: r for r in found["programs"]}
        self.assertEqual((rows["launcher.exe"]["opens"], rows["launcher.exe"]["launcher"], rows["launcher.exe"]["problem"]), (["bin/game.exe"], True, ""))
        self.assertEqual((rows["bin/game.exe"]["opens"], rows["bin/game.exe"]["launcher"]), ([], False))
        self.assertEqual((found["suggested"]["launcher"], found["launcher"], found["launcher_files"]), ("launcher.exe", "", []))
        found = port_setup.scan(self.game, "bin/game.exe", "launcher.exe")
        self.assertEqual(self.groups(found), {"game": {"engine.dll": True}})
        self.assertEqual({f["name"]: f["on"] for f in found["launcher_files"]}, {"need.dll": True, "own.dll": True})
        self.assertEqual(self.snapshot(), before)
        found = port_setup.scan(self.game, "me.exe", "launcher.exe")     # in one folder: what is the game's too starts off
        self.assertEqual({f["name"]: f["on"] for f in found["launcher_files"]}, {"need.dll": True, "own.dll": False})
        with self.assertRaisesRegex(SystemExit, "same program"):
            port_setup.scan(self.game, "bin/game.exe", "bin/game.exe")

    def test_launcher_that_cannot_run(self):
        shutil.copy(PROBE64, self.game / "Fun Launcher.exe")
        found = port_setup.scan(self.game, "loader-test.exe")
        self.assertEqual(found["suggested"]["launcher"], "")
        self.assertIn("64-bit", " ".join(found["notes"]))
        shutil.copy(LOADER32, self.game / "launcher.exe")
        found = port_setup.scan(self.game, "Fun Launcher.exe")
        self.assertEqual(found["suggested"]["launcher"], "")
        self.assertIn("32-bit games only", " ".join(found["notes"]))

    def test_each_program_has_the_copy_beside_it(self):
        self.launcher_game()
        tiny(self.game / "bin" / "need.dll", "x.dll")
        with open(self.game / "bin" / "game.exe", "ab") as f:
            f.write(b"\0need.dll\0")
        found = port_setup.scan(self.game, "bin/game.exe", "launcher.exe")
        self.assertIn("bin/need.dll", [f["path"] for g in found["groups"] for f in g["files"]])
        self.assertIn("need.dll", [f["path"] for f in found["launcher_files"]])

    def test_presets_are_understood(self):
        for path in sorted((ROOT / "games").glob("*.args")):
            with self.subTest(path.name):
                lines = path.read_text().splitlines()
                self.assertEqual(port_setup.preset(lines[0]), (path.stem, lines))
                got = port_setup.preset_values(lines)
                self.assertTrue(got.display_name)
                self.assertEqual("--auto" in lines, got.auto)


def cabinet(name, data):
    """A cabinet with one file, not compressed."""
    entry = struct.pack("<IIHHHH", len(data), 0, 0, 0, 0, 0x20) + name.encode() + b"\0"
    blocks = [data[i:i + 32768] for i in range(0, len(data), 32768)]
    files, first = 36 + 8, 36 + 8 + len(entry)
    body = b"".join(struct.pack("<IHH", 0, len(b), len(b)) + b for b in blocks)
    return (b"MSCF" + struct.pack("<IIIIIBBHHHHH", 0, first + len(body), 0, files, 0, 3, 1, 1, 1, 0, 1, 0)
            + struct.pack("<IHH", first, len(blocks), 0) + entry + body)


@unittest.skipUnless(capstone, "needs capstone")
class RuntimeTest(Case):
    """Microsoft's libraries that a game expects its installer to have put in Windows."""

    def setUp(self):
        super().setUp()
        kit = self.tmp / "kit"
        kit.mkdir()
        tiny(kit / "vcruntime140.dll")
        old = os.environ.get("DAISY_SYS32")
        os.environ["DAISY_SYS32"] = str(kit)
        self.addCleanup(lambda: os.environ.pop("DAISY_SYS32") if old is None else os.environ.update(DAISY_SYS32=old))
        self.lib = self.tmp / "lib"
        self.lib.mkdir()
        tiny(self.lib / "msvcp90.dll", "msvcr90.dll")
        tiny(self.lib / "msvcp100.dll")
        self.port = settings(self.game, files=["a.dll"])
        self.dest = self.tmp / "port"

    def installer(self, name="Redist/vcredist_x86.exe", library="msvcp90.dll"):
        """As from 2012 on: the cabinet stands behind a program, and its file has a longer name."""
        path = self.game / name
        path.parent.mkdir(exist_ok=True)
        path.write_bytes(LOADER32.read_bytes() + b"padding" + cabinet(f"nosxs_{library}", (self.lib / library).read_bytes()))
        return path

    def needs(self, found):
        return {n["name"]: n["source"] for n in found["runtime"]["needs"]}

    def test_c_runtime_comes_with_daisy(self):
        tiny(self.game / "a.dll", "msvcr90.dll")
        self.assertEqual(self.needs(port_setup.scan(self.game)), {"vcruntime140.dll": "DAISY"})

    def test_a_game_with_its_own_needs_nothing(self):
        tiny(self.game / "a.dll", "msvcr90.dll")
        tiny(self.game / "msvcr90.dll")
        self.assertEqual(self.needs(port_setup.scan(self.game)), {})
        tiny(self.game / "a.dll", "kernel32.dll")
        self.assertEqual(self.needs(port_setup.scan(self.game)), {})

    def test_missing_and_absent(self):
        for name, need in (("a.dll", "msvcp100.dll"), ("b.dll", "other.dll"), ("c.dll", "wldap32.dll")):
            tiny(self.game / name, need)
        found = port_setup.scan(self.game)["runtime"]
        self.assertEqual([(n["name"], n["source"], n["asked_by"]) for n in found["needs"]], [("msvcp100.dll", "Microsoft", ["a.dll"])])
        self.assertIn("2010", found["needs"][0]["product"])
        self.assertEqual([n["name"] for n in found["missing"]], ["other.dll"])
        self.assertEqual(found["absent"], ["wldap32.dll"])

    @unittest.skipUnless(ms_runtime.unpacker(), "needs 7zz")
    def test_taken_out_of_the_games_own_installer(self):
        tiny(self.game / "a.dll", "msvcp90.dll")
        self.installer()
        self.installer("Redist/vcredist_x64.exe", "msvcp100.dll")
        before = self.snapshot()
        found = self.needs(port_setup.scan(self.game))      # and what msvcp90.dll asks for in turn
        self.assertEqual(found, {"msvcp90.dll": "Redist/vcredist_x86.exe", "vcruntime140.dll": "DAISY"})
        dest = port_setup.save(self.dest, self.port)
        paths, without = port_setup.runtime_files(dest, self.port)
        self.assertEqual(([Path(p).name for p in paths], without), (["msvcp90.dll", "vcruntime140.dll"], []))
        self.assertEqual(Path(paths[0]).read_bytes(), (self.lib / "msvcp90.dll").read_bytes())
        self.assertEqual(self.snapshot(), before)

    @unittest.skipUnless(ms_runtime.unpacker(), "needs 7zz")
    def test_a_file_from_the_person(self):
        tiny(self.game / "a.dll", "msvcp100.dll")
        dest = port_setup.save(self.dest, self.port)
        self.assertEqual(port_setup.runtime_files(dest, self.port), ([], ["msvcp100.dll"]))
        wrong = self.installer("wrong.exe").rename(self.tmp / "wrong.exe")
        with self.assertRaisesRegex(port_setup.Problem, "Visual C.. 2010"):
            port_setup.provide(dest, wrong)
        fake = self.tmp / "msvcp100.dll"        # the name alone does not make it one
        shutil.copy(self.lib / "msvcp90.dll", fake)
        with self.assertRaises(port_setup.Problem):
            port_setup.provide(dest, fake)
        self.assertEqual(port_setup.provide(dest, self.lib / "msvcp100.dll"), ["msvcp100.dll"])
        self.assertEqual(self.needs(port_setup.scan(self.game, dest=dest)), {"msvcp100.dll": "msvcp100.dll"})
        self.assertEqual(port_setup.runtime_files(dest, self.port)[1], [])
        with self.assertRaisesRegex(port_setup.Problem, "Nothing is missing"):
            port_setup.provide(dest, self.lib / "msvcp100.dll")

    def test_direct3d_helpers_that_transplant_has_only_a_part_of(self):
        def ask(function):
            tiny(self.game / "a.dll", "d3dx9_43.dll:" + function)
            return self.needs(port_setup.scan(self.game, dest=self.dest if self.dest.exists() else None))
        self.assertEqual(ask("D3DXCreateFontA"), {})                # runtime/d3dx9.m has it
        self.assertEqual(ask("D3DXCompileShader"), {"d3dx9_43.dll": "Microsoft"})
        dest = port_setup.save(self.dest, self.port)
        self.assertEqual(port_setup.runtime_files(dest, self.port), ([], ["d3dx9_43.dll"]))
        for name in ("d3dx9_43.dll", "d3dcompiler_43.dll"):
            tiny(self.lib / name)
        with open(self.lib / "d3dx9_43.dll", "ab") as f:            # it loads the other one while it runs
            f.write(b"D3DCompiler_43.dll\0")
        with self.assertRaisesRegex(port_setup.Problem, "June 2010"):
            port_setup.provide(dest, self.lib / "msvcp90.dll")
        self.assertEqual(port_setup.provide(dest, self.lib / "d3dx9_43.dll"), ["d3dx9_43.dll"])
        self.assertEqual(ask("D3DXCompileShader"), {"d3dx9_43.dll": "d3dx9_43.dll", "d3dcompiler_43.dll": "Microsoft"})
        port_setup.provide(dest, self.lib / "d3dcompiler_43.dll")
        paths, without = port_setup.runtime_files(dest, self.port)
        self.assertEqual(([Path(p).name for p in paths], without), (["d3dx9_43.dll", "d3dcompiler_43.dll"], []))
        shutil.copy(self.lib / "d3dx9_43.dll", self.game)           # the game's own copy wins
        port_setup.daisy_build.lib_index.cache_clear()
        self.assertNotIn("d3dx9_43.dll", ask("D3DXCompileShader"))

    @unittest.skipUnless(ms_runtime.unpacker(), "needs 7zz")
    def test_direct3d_helper_from_the_games_own_cabinet(self):
        tiny(self.game / "a.dll", "d3dx9_43.dll:D3DXCompileShader")
        tiny(self.lib / "d3dx9_43.dll")
        (self.game / "DirectX").mkdir()
        (self.game / "DirectX" / "Jun2010_d3dx9_43_x86.cab").write_bytes(cabinet("d3dx9_43.dll", (self.lib / "d3dx9_43.dll").read_bytes()))
        self.assertEqual(self.needs(port_setup.scan(self.game)), {"d3dx9_43.dll": "DirectX/Jun2010_d3dx9_43_x86.cab"})

    def test_added_modules_are_not_the_games(self):
        tiny(self.game / "a.dll")
        jobs, regs = build_ios.guest_modules(str(self.game), "/out", str(self.game / "loader-test.exe"), ["a.dll"], ("maccatalyst", ""), "18.0", "",
                                             added=[str(self.lib / "msvcp90.dll"), str(self.game / "a.dll")])
        self.assertEqual([r[3] for r in regs], ["loader-test.exe", "a.dll", "/msvcp90.dll"])
        self.assertEqual(jobs[2][0], str(self.lib / "msvcp90.dll"))
        out = self.tmp / "out"
        out.mkdir()
        self.assertEqual(build_ios.runtime_folder(str(out), [str(self.lib / "msvcp90.dll")], regs), [(str(out / "Runtime"), True)])
        self.assertTrue((out / "Runtime" / "msvcp90.dll").is_file())
        self.assertEqual(build_ios.runtime_folder(str(out), [], regs), [])
        self.assertFalse((out / "Runtime").exists())


class EndingTest(unittest.TestCase):
    def ending(self, *lines, files=(), build=None, words=""):
        return port_setup.reason(list(lines), settings("/x", files=list(files)), build or {}, words)

    def test_reasons(self):
        cast = "pe2: MSVCR90.dll!__RTDynamicCast is not implemented yet (returned 0, the program goes on)"
        failed, fine = "x [DAISY iOS] Game exited (code 4294967295 at 0x2f21784).", "x [DAISY iOS] Game exited (code 0 at 0x1)."
        got = self.ending(cast, failed, words="can't cast")
        self.assertIn("C++ files", got["title"])
        self.assertIn("Build it again", got["advice"])
        self.assertEqual(got["said"], "can't cast")
        self.assertNotIn("Build it again", self.ending(cast, failed, build={"added": ["vcruntime140.dll"]})["advice"])
        self.assertIn("Foo from USER32.dll", self.ending("pe2: game called unimplemented USER32.dll!Foo")["detail"])
        self.assertEqual(self.ending(cast, fine)["title"], "The game closed normally")
        self.assertIn("crashed", self.ending("pe2: signal 11 pc=0x1 addr=0x0")["title"])
        inside = self.ending("pe2: signal 10 pc=0x1 addr=0x7000000000 (guest address 0)", "pe2: in n_kernel32_GetDiskFreeSpaceA")
        self.assertIn("inside Transplant", inside["title"])
        self.assertIn("GetDiskFreeSpaceA of kernel32", inside["detail"])
        self.assertIn("missing", self.ending("pe2: cannot read /a/b/bink.dll")["title"])
        self.assertIn("bink.dll", self.ending("pe2: cannot read /a/b/bink.dll")["detail"])
        self.assertIn("does not say", self.ending("DAISY +10.0s running")["title"])
        older = "d3d12: this build has no Direct3D 12 shaders of the game. Build it again"
        self.assertEqual(self.ending(older, fine)["title"], "This build is not ready for Direct3D 12")
        self.assertIn("Build it again", self.ending(older, fine)["advice"])
        self.assertIn("crashed", self.ending(older, "pe2: signal 11 pc=0x1 addr=0x0")["title"])

    def test_64_bit_exit_process(self):
        called = "w64: MISSING engine.dll!?Init@@ called (answered 0, the program goes on)"
        unused = "w64: missing engine.dll!Other in renderer.dll"
        failed = "w64: ExitProcess(42) from 0x10432c458"
        got = self.ending(called, unused, failed)
        self.assertIn("code 42", got["detail"])
        self.assertIn("?Init@@ from engine.dll", got["detail"])
        self.assertEqual(self.ending(unused, failed)["title"], "The game closed itself")
        self.assertEqual(self.ending(called, "w64: ExitProcess(0) from 0x1")["title"], "The game closed normally")

    def test_a_crash_without_microsofts_direct3d_helper(self):
        log = ("pe2: d3dx9_43.dll!D3DXCompileShader is not implemented yet (returned 0x80004001, the program goes on)", "pe2: signal 10 pc=0x1 addr=0x2")
        self.assertIn("DirectX", self.ending(*log)["title"])
        self.assertIn("d3dx9_43.dll", self.ending(*log)["advice"])
        self.assertEqual(self.ending(*log, build={"added": ["d3dx9_43.dll"]})["title"], "The game crashed")

    def test_code_that_was_not_translated(self):
        for line in ("pe2: callback to 0x407a30 has no rewritten code",
                     "pe2: indirect branch to 0x407a30, which has no lifted code (stack 1 2 3 4, eax 0 ecx 0)"):
            self.assertIn("0x407a30", self.ending(line)["detail"])
            self.assertNotIn("browser", self.ending(line)["advice"])
            self.assertIn("web browser", self.ending(line, files=["libcef.dll"])["advice"])

    def test_the_last_message_box(self):
        got = self.ending("pe2: the game says: Engine | first", "pe2: the game says: Engine Error | No disc | drive", "x [DAISY iOS] G exited (code 1 at 0x1).")
        self.assertEqual(got["said"], "No disc | drive")


class SaveTest(Case):
    def files(self, port):
        dest = port_setup.save(self.tmp / "port", port)
        return (dest / "modules.args").read_text().splitlines(), (dest / "options.args").read_text().splitlines()

    def test_steam_choices(self):
        modules, options = self.files(settings(self.game))
        self.assertEqual(modules, ["loader-test.exe", "b.dll", "a.dll"])
        self.assertIn("none", options)
        modules, options = self.files(settings(self.game, steam="game"))
        self.assertEqual(modules[-1], "steam_api.dll")
        self.assertEqual(options[options.index("--steam") + 1], "game")
        modules, options = self.files(settings(self.game, steam="account", steam_app_id=480))
        self.assertNotIn("steam_api.dll", modules)
        self.assertEqual(options[options.index("--steam-appid") + 1], "480")
        with self.assertRaisesRegex(SystemExit, "App ID"):
            self.files(settings(self.game, steam="account"))

    def test_launcher(self):
        plain = self.files(settings(self.game, launch="-w 1"))
        self.assertEqual((self.tmp / "port" / "port.json").read_text().count("launcher"), 0)
        with_one = dict(exe="bin/Game.exe", launch="-w 1", launcher="Fun Launcher.exe", launcher_files=["need.dll", "steam_api.dll"])
        modules, options = self.files(settings(self.game, **with_one))
        self.assertEqual(modules, ["bin/Game.exe", *plain[0][1:]])      # its folder too: the launcher can have its name
        self.assertEqual(options[options.index("--launcher") + 1], "Fun Launcher.exe")
        self.assertEqual([o for i, o in enumerate(options) if options[i - 1] == "--launcher-dll"], ["need.dll"])
        self.assertEqual(options[-1], "--args=-w,1")      # after the launcher's own
        self.assertIn("steam_api.dll", self.files(settings(self.game, steam="game", **with_one))[1])
        modules, options = self.files(settings(self.game, skip_launcher=True, **with_one))
        self.assertEqual(modules[0], "Game.exe")
        self.assertEqual(options[options.index("--steam"):], plain[1][plain[1].index("--steam"):])      # but for the program's name
        self.assertEqual(json.loads((self.tmp / "port" / "port.json").read_text())["launcher"], "Fun Launcher.exe")
        for bad in (dict(launcher="loader-test.exe"), dict(launcher="../x.exe"), dict(launcher="-x.exe"), dict(launcher=1),
                    dict(launcher="x.exe", launcher_files=["../a.dll"]), dict(launcher="x.exe", bits=64), dict(launcher="x.exe", skip_launcher="no")):
            with self.subTest(bad), self.assertRaises(SystemExit):
                self.files(settings(self.game, **bad))

    def test_files_keep_their_places(self):
        self.files(settings(self.game, files=["c.dll", "a.dll"]))
        modules, _ = self.files(settings(self.game, files=["a.dll", "b.dll", "c.dll"]))
        self.assertEqual(modules[1:], ["c.dll", "a.dll", "b.dll"])

    def test_launch_options(self):
        _, options = self.files(settings(self.game, launch='-w 1280 +name "Two Words"'))
        self.assertEqual(options[-1], "--args=-w,1280,+name,Two Words")
        for bad in ("-a b,c", 'open "quote'):
            with self.assertRaisesRegex(SystemExit, "Launch options"):
                self.files(settings(self.game, launch=bad))

    def test_refuses(self):
        for change in ({"files": ["--ipa"]}, {"files": ["../x.dll"]}, {"files": ["@x"]}, {"title": " "}, {"title": "a\nb"},
                       {"steam": "other"}, {"bits": "32"}):
            with self.subTest(change), self.assertRaises(SystemExit):
                self.files(settings(self.game, **change))
        with self.assertRaisesRegex(SystemExit, "outside the game folder"):
            port_setup.save(self.game / "port", settings(self.game))


class BuildTest(Case):
    def test_games_with_the_same_title_are_apart(self):
        def name(title, exe):
            return port_setup.name_of({"title": title, "exe": exe})
        self.assertEqual(name("GIANTS Engine", "x64/FarmingSimulator2019Game.exe"), "GIANTSEngineFarmingSimulator2019Game")
        self.assertEqual(name("GIANTS Engine", "x64\\FarmingSimulator2022Game.exe"), "GIANTSEngineFarmingSimulator2022Game")
        self.assertEqual(name("L.A. Noire", "LANoire.exe"), "LANoire")              # as it was
        self.assertEqual(name("Left 4 Dead 2", "left4dead2.exe"), "Left4Dead2")
        long = [name("A Very Long Name of a Game Engine From the Year 2024", f"Game{n}.exe") for n in (1, 2)]
        self.assertEqual([len(n) for n in long], [40, 40])
        self.assertNotEqual(*long)
        self.assertTrue(name("\u6e38\u620f", "a.exe").isalnum())
        self.assertEqual(port_setup.name_of({"title": "A", "exe": "other.exe", "app_name": "AB"}), "AB")

    def test_a_build_folder_from_before_a_new_name(self):
        for made in ("Old.xcodeproj", "New.xcodeproj"):
            (self.tmp / "out" / made).mkdir(parents=True)
        for made in ("libOldGuest64.a", "libOldGuest.a", "libNewGuest64.a", "libNewGuest64-iphoneos.a", "libother.a"):
            (self.tmp / "out" / made).touch()
        port_setup.renamed(self.tmp / "out", "New")
        self.assertEqual(sorted(p.name for p in (self.tmp / "out").iterdir()),
                         ["New.xcodeproj", "libNewGuest64-iphoneos.a", "libNewGuest64.a", "libother.a"])
        port = {"title": "New", "exe": "new.exe"}
        self.assertEqual(port_setup.ran_as(self.tmp, port), "New")
        (self.tmp / "done-mac.json").write_text(json.dumps({"app": "/x/Old.app"}))
        self.assertEqual(port_setup.ran_as(self.tmp, port), "Old")                 # until it is built again
        (self.tmp / "done-mac.json").write_text(json.dumps({"app": "/x/The Game.app", "name": "TheGame123"}))
        self.assertEqual(port_setup.ran_as(self.tmp, port), "TheGame123")          # the file has the game's title
        self.assertEqual(port_setup.title_of(self.tmp, port), "New")
        (self.tmp / "name.json").write_text(json.dumps({"name": "What I Call It", "at": 1}))
        self.assertEqual(port_setup.title_of(self.tmp, port), "What I Call It")

    def test_zip_is_kept_until_the_game_changes(self):
        dest = port_setup.save(self.tmp / "title" / "Settings", settings(self.game))
        port = settings(self.game)
        path, make = port_setup.game_zip(dest, port, self.game)
        self.assertEqual((path, make), (self.tmp / "title" / "Original" / "Zips" / "ProbeOneloadertest-files.zip", True))
        path.write_bytes(b"zip")
        (dest / "zip.json").write_text(json.dumps({"blocks": {"zip": str(path), "game": port_setup.fingerprint(self.game)}}))
        self.assertEqual(port_setup.game_zip(dest, port, self.game), (path, False))
        (self.game / "new.txt").write_text("x")
        path, make = port_setup.game_zip(dest, port, self.game)
        self.assertEqual((path.name, make), ("ProbeOneloadertest-files-2.zip", True))

    def test_each_kind_of_zip_is_kept(self):
        dest = port_setup.save(self.tmp / "title" / "Settings", settings(self.game))
        mark, zips = port_setup.fingerprint(self.game), self.tmp / "title" / "Original" / "Zips"
        zips.mkdir(parents=True)
        (zips / "a.zip").touch()
        (dest / "zip.json").write_text(json.dumps({"blocks": {"zip": str(zips / "a.zip"), "game": mark}}))
        self.assertEqual(port_setup.game_zip(dest, settings(self.game), self.game), (zips / "a.zip", False))
        self.assertEqual(port_setup.game_zip(dest, settings(self.game, game_files="plain"), self.game), (zips / "ProbeOneloadertest-plain-files.zip", True))

    def test_the_zip_to_take_unchanged_files_from(self):
        made = {}
        for key in ("plain", "blocks-two", "blocks", "blocks-one"):
            self.assertIsNone(port_setup.last_zip(self.tmp, "blocks", "one")) if key == "blocks-two" else None
            made[key] = {"zip": str(self.tmp / f"{key}.zip"), "game": [1, 2, 3]}
            Path(made[key]["zip"]).touch()
            (self.tmp / "zip.json").write_text(json.dumps(made))
        for gone, want in ((None, "blocks-one"), ("blocks-one", "blocks"), ("blocks", "blocks-two"), ("blocks-two", None)):
            if gone:
                Path(made[gone]["zip"]).unlink()
            self.assertEqual(port_setup.last_zip(self.tmp, "blocks", "one"), want and made[want]["zip"])
        self.assertEqual(port_setup.last_zip(self.tmp, "plain"), made["plain"]["zip"])

    def test_what_the_game_files_choice_makes(self):
        for kind, apart in (("blocks", True), ("inside", False)):
            dest = port_setup.save(self.tmp / "port", settings(self.game, game_files=kind))
            self.assertEqual("--external-data" in (dest / "options.args").read_text().split(), apart)
        with self.assertRaises(port_setup.Problem):
            port_setup.save(self.tmp / "port", settings(self.game, game_files="rar"))

    def test_skip_zip_for_one_build(self):
        dest = port_setup.save(self.tmp / "port", settings(self.game))
        for target in ("mac", "iphone", "library"):
            for once in (True, False):
                with mock.patch.object(port_setup, "intake", return_value=(0, "", "")), \
                        mock.patch.object(port_setup.signal, "signal"), \
                        mock.patch.object(port_setup, "runtime_files", side_effect=RuntimeError("checked")) as run, \
                        self.assertRaisesRegex(RuntimeError, "checked"):
                    port_setup.build(dest, target, no_zip=once)
                self.assertEqual(run.call_args.args[1]["game_files"], "none" if once else "blocks")
                self.assertEqual(port_setup.saved(dest)["game_files"], "blocks")
        port_setup.save(dest, settings(self.game, game_files="inside"))
        with self.assertRaisesRegex(port_setup.Problem, "external files"):
            port_setup.build(dest, "mac", no_zip=True)

    def test_plain_zip_opens_anywhere(self):
        (self.game / "big.pak").write_bytes(b"0123456789abcdef" * 100_000)
        plain, small = self.tmp / "plain.zip", self.tmp / "small.zip"
        game_data.write_zip(self.game, plain, blocks=False)
        game_data.write_zip(self.game, small)
        with zipfile.ZipFile(plain) as z:
            self.assertEqual(z.getinfo("big.pak").compress_type, zipfile.ZIP_STORED)   # so the app can play from it
            self.assertEqual({n: z.read(n) for n in z.namelist()}, {p.name: p.read_bytes() for p in self.game.iterdir()})
        with zipfile.ZipFile(small) as z:
            self.assertIn("big.pak" + game_data.BLOCKS, z.namelist())
        self.assertLess(small.stat().st_size, plain.stat().st_size)

    def test_shaders_met_on_the_mac_are_kept(self):
        port = {"title": "My Game", "exe": "mygame.exe", "bits": 32}
        met = self.tmp / "data/Library/Application Support/MyGame/learn/d3d9"
        with mock.patch.object(port_setup, "container", lambda name: self.tmp / "data"):
            self.assertEqual(port_setup.kept_shaders(self.tmp, port), 0)
            self.assertFalse((places.shared(self.tmp) / "shaders").exists())
            met.mkdir(parents=True)
            (met / "vs_1.recipe").write_bytes(b"a")
            (met / "vs_1.metal").write_bytes(b"b")
            self.assertEqual(port_setup.kept_shaders(self.tmp, port), 1)
            (met / "vs_1.recipe").rename(met / "ps_2.recipe")       # the app's data was removed and it met another one
            self.assertEqual(port_setup.kept_shaders(self.tmp, port), 2)
            self.assertEqual(sorted(f.name for f in (places.shared(self.tmp) / "shaders").iterdir()), ["ps_2.recipe", "vs_1.recipe"])
            self.assertEqual(port_setup.kept_shaders(self.tmp, {**port, "bits": 64}), 0)

    def test_the_game_is_searched_for_shaders_once(self):
        port = {"title": "My Game", "exe": "mygame.exe", "bits": 32, "folder": str(self.game)}
        with mock.patch.object(port_setup.subprocess, "Popen") as run, mock.patch.object(port_setup, "say"):
            run.return_value.wait.return_value = 1
            port_setup.game_shaders(self.tmp, port)             # a failure does not end the build, and is tried again
            run.return_value.wait.return_value = 0
            for _ in range(2):
                port_setup.game_shaders(self.tmp, port)
            self.assertEqual(run.call_count, 2)
            (self.game / "b.pak").write_bytes(b"2")
            port_setup.game_shaders(self.tmp, port)
            self.assertEqual(run.call_count, 3)

    def test_a_64_bit_game_gets_a_direct3d_11_library(self):
        port, ran, found, fails = {"title": "My Game", "exe": "mygame.exe", "bits": 64, "folder": str(self.game)}, [], ["ps_1"], []

        def tool(command, **_):
            name, args = Path(command[3]).name, command[4:]
            ran.append(name)
            if name == "find_d3d11_shaders.py":
                Path(args[1]).mkdir(parents=True)
                for n in found:
                    (Path(args[1]) / f"{n}.dxbc").touch()
            else:
                self.assertEqual(args[2:4], ["--sdk", "iphoneos"])
                (Path(args[1]) / "shaders.metallib").write_text(" ".join(found))
                (Path(args[1]) / "shaders.json").write_text("{}")
            return mock.Mock(wait=lambda: int(name in fails), stdout=io.StringIO("500/900 compiled\n"))
        library = self.tmp / "shaders11"
        with mock.patch.object(port_setup.subprocess, "Popen", tool), mock.patch.object(port_setup, "say"), mock.patch.object(port_setup, "draw") as draw:
            fails.append("build_dx11lib.py")
            port_setup.game_shaders(self.tmp, port)             # a failure does not end the build, and is tried again
            self.assertFalse(library.exists())
            self.assertEqual(draw.call_args.args[1:4], ("Preparing the shaders", 500, 900))
            fails.clear()
            for _ in range(2):
                port_setup.game_shaders(self.tmp, port)
            self.assertEqual(ran, ["find_d3d11_shaders.py", "build_dx11lib.py"] * 2)
            self.assertEqual({f.name for f in library.iterdir()}, {"shaders.metallib", "shaders.json"})
            found.append("ps_2")
            (self.game / "b.pak").write_bytes(b"2")
            port_setup.game_shaders(self.tmp, port)
            self.assertEqual((library / "shaders.metallib").read_text(), "ps_1 ps_2")
            count = len(ran)
            port_setup.game_shaders(self.tmp, port)
            self.assertEqual(len(ran), count)
            found.clear()
            (self.game / "b.pak").write_bytes(b"33")
            port_setup.game_shaders(self.tmp, port)
            self.assertFalse(library.exists())
            count = len(ran)
            (self.game / "b.pak").write_bytes(b"444")
            port_setup.game_shaders(self.tmp, port, own=True)       # made by hand
            self.assertEqual(len(ran), count)

    def test_who_gives_direct3d_12_its_older_shaders(self):
        (self.game / "Unity.exe").write_bytes(b"MZ")
        data = self.game / "Unity_Data"
        data.mkdir()

        def settings(*order):
            """a serialized file with Unity's build settings alone, which end in the order of the graphics interfaces"""
            body = b"some fields\0" + struct.pack(f"<I{len(order)}I", len(order), *order)
            kinds = struct.pack("<iB", 19, 0) + struct.pack("<i", 1) + struct.pack("<iBh", 141, 0, -1) + bytes(16)
            head = b"2022.3.1f1\0" + kinds + struct.pack("<i", 1)
            head += bytes(-(48 + len(head)) % 4) + struct.pack("<qqIi", 1, 0, len(body), 0)
            at = 48 + len(head)
            (data / "globalgamemanagers").write_bytes(struct.pack(">IIIIB3x", 0, 0, 22, 0, 0) + struct.pack(">Iqqq", len(head), at + len(body), at, 0) + head + body)

        def older(exe="Unity.exe", launch=""):
            return port_setup.older_for_12({"folder": str(self.game), "exe": exe, "launch": launch})
        self.assertEqual(older(), "")
        for order, want in (((2,), ""), ((2, 18), "--older"), ((18, 2), "--older"), ((18,), "--older")):
            settings(*order)
            self.assertEqual((order, older()), (order, want))
        self.assertEqual(older(launch="-force-d3d11"), "--older")       # the person can take the option out without a new build
        settings(2)
        self.assertEqual(older(launch="-force-d3d12"), "--older")
        for name, text, want in (("a.exe", b"D3D12.dll", "--older"), ("b.exe", b"d3d12.dll d3d11.dll", "--older-alone"), ("c.exe", b"d3d11.dll", "")):
            (self.game / name).write_bytes(b"MZ\0" + text)
            self.assertEqual((name, older(name)), (name, want))
        self.assertEqual(older("b.exe", "-dx12"), "--older")

    def test_direct3d_12_shaders_of_the_archives_are_prepared_once_for_each_system(self):
        port, ran, fails = {"title": "My Game", "exe": "mygame.exe", "bits": 64, "folder": str(self.game)}, [], []

        def tool(command, **_):
            args = command[4:]
            self.assertEqual((Path(command[3]).name, args[0], args[2]), ("dx12_library.py", str(self.game), "--sdk"))
            ran.append(args[3])
            if not fails:
                Path(args[1]).parent.mkdir(parents=True, exist_ok=True)
                Path(args[1]).write_text(args[3])
            return mock.Mock(wait=lambda: len(fails), stdout=io.StringIO("2000 of 9000 Direct3D 12 shaders converted\n"))
        mac, phone = self.tmp / "shaders11-mac", self.tmp / "shaders11"
        with mock.patch.object(port_setup.subprocess, "Popen", tool), mock.patch.object(port_setup, "say"), mock.patch.object(port_setup, "draw") as draw, \
                mock.patch.object(port_setup.unreal_archives, "unpacker", lambda: None):
            port_setup.library_12(self.tmp, port, phone, "iphoneos")            # no archives: nothing to do
            self.assertEqual(ran, [])
            (self.game / "a.utoc").write_bytes(b"1")
            fails.append(1)
            port_setup.library_12(self.tmp, port, phone, "iphoneos")            # a failure is tried again
            fails.clear()
            for _ in range(2):
                port_setup.library_12(self.tmp, port, phone, "iphoneos")
                port_setup.library_12(self.tmp, port, mac, "maccatalyst")
            self.assertEqual(ran, ["iphoneos", "iphoneos", "maccatalyst"])
            self.assertEqual(draw.call_args.args[1:4], ("Preparing the Direct3D 12 shaders", 2000, 9000))
            port_setup.library_12(self.tmp, port, phone, "iphonesimulator")     # never one of another system
            self.assertEqual((phone / "sc/dx12.own").read_text(), "iphonesimulator")
            (self.game / "a.utoc").write_bytes(b"22")
            port_setup.library_12(self.tmp, port, mac, "maccatalyst")
            self.assertEqual(ran[3:], ["iphonesimulator", "maccatalyst"])
            (self.game / "a.utoc").unlink()
            port_setup.library_12(self.tmp, port, mac, "maccatalyst")
            self.assertFalse((mac / "sc/dx12.own").exists())

    def test_file_sets_share_the_direct3d_12_shaders_of_the_same_archives(self):
        port, ran = {"title": "My Game", "exe": "mygame.exe", "bits": 64, "folder": str(self.game)}, []

        def tool(command, **_):
            ran.append(command[5])
            Path(command[5]).parent.mkdir(parents=True, exist_ok=True)
            Path(command[5]).write_text(f"library {len(ran)}")
            return mock.Mock(wait=lambda: 0, stdout=io.StringIO(""))
        shared = places.shared(self.tmp)
        plain, one, two = (port_setup.library_place(d) for d in (shared, shared / "Sets/1", shared / "Sets/2"))
        with mock.patch.object(port_setup.subprocess, "Popen", tool), mock.patch.object(port_setup, "say"), \
                mock.patch.object(port_setup.unreal_archives, "unpacker", lambda: None):
            (self.game / "a.utoc").write_bytes(b"1")
            (self.game / "a.ucas").write_bytes(b"1")
            port_setup.library_12(self.tmp, port, plain, "iphoneos")
            (self.game / "added.dll").write_bytes(b"new")           # a set changes other files, and those have today's date
            port_setup.library_12(self.tmp, port, one, "iphoneos")
            port_setup.library_12(self.tmp, port, plain, "iphoneos")
            self.assertEqual(len(ran), 1)
            self.assertEqual((one / "sc/dx12.own").read_text(), "library 1")
            port_setup.library_12(self.tmp, port, two, "iphonesimulator")       # never one of another system
            self.assertEqual(len(ran), 2)
            (self.game / "a.ucas").write_bytes(b"22")               # an update of the game
            port_setup.library_12(self.tmp, port, one, "iphoneos")
            self.assertEqual((one / "sc/dx12.own").read_text(), "library 3")
            self.assertEqual((plain / "sc/dx12.own").read_text(), "library 1")
            port_setup.library_12(self.tmp, port, plain, "iphoneos")
            self.assertEqual((len(ran), (plain / "sc/dx12.own").read_text()), (3, "library 3"))
            before = port_setup.archives_of(self.game)
            for f in self.game.glob("a.u*"):                        # a drive that keeps dates less exactly
                os.utime(f, ns=(0, f.stat().st_mtime_ns // 2_000_000_000 * 2_000_000_000))
            self.assertEqual(port_setup.archives_of(self.game), before)

    def test_direct3d_9_shaders_of_the_other_build_are_taken(self):
        phone, mac = self.tmp / "iphone", self.tmp / "mac"
        port_setup.other_airs(phone, mac)                       # there was none
        self.assertFalse(mac.exists())
        (phone / "shaders-air").mkdir(parents=True)
        for n in ("a-1.air", "b-2.air", "note.txt"):
            (phone / "shaders-air" / n).write_text("phone")
        (mac / "shaders-air").mkdir(parents=True)
        (mac / "shaders-air/a-1.air").write_text("mac")
        port_setup.other_airs(phone, mac)
        self.assertEqual({f.name: f.read_text() for f in (mac / "shaders-air").iterdir()}, {"a-1.air": "mac", "b-2.air": "phone"})

    def test_ipa_numbers_go_up(self):
        dest = self.tmp / "title" / "Settings"
        places.builds(dest, places.IOS).mkdir(parents=True)
        (places.builds(dest, places.IOS) / "ProbeOneloadertest-7.ipa").touch()
        self.assertEqual(port_setup.next_ipa(dest, settings(self.game))[1], 8)

    def test_explains_a_failure(self):
        said = port_setup.explain(["LIFT FAILED x", "Needed module failed to lift/compile: libcef.dll", "warning: later"])
        self.assertTrue(said.startswith("Could not translate libcef.dll. Switch it off"))


BUILDER = """import os, sys, time
wait = float(os.environ.get("FAKE_WAIT", 0))
for line in ("loader-test.exe: 32-bit", "Compiling 1 lifted C files", "Archived guest code", "Generated Xcode project"):
    print(line, flush=True); time.sleep(wait)
if os.environ.get("FAKE_FAILS"): sys.exit("error: The disk is full")
if "--launcher-art" in sys.argv: print("Cover: " + sys.argv[sys.argv.index("--launcher-art") + 1], flush=True)
if "--ipa" in sys.argv: open(sys.argv[sys.argv.index("--ipa") + 1], "w").close()
print("Built it")
"""
PACKER = """import os, plistlib, sys, zipfile
with zipfile.ZipFile(sys.argv[3], "w") as z: z.writestr("Info.plist", plistlib.dumps({"CFBundleIdentifier": "local.daisy.Test", "TransplantABI": "abc"}))
if os.environ.get("FAKE_PACK_FAILS"): sys.exit("error: The disk is full")
"""
FINDER = """import os, sys, time
if os.environ.get("FAKE_SEARCH"): open(os.path.join(sys.argv[2] + ".pid"), "w").write(str(os.getpid())); time.sleep(60)
"""
BUILD = "import sys, pathlib; sys.path[:0] = [sys.argv[1]]; import port_setup; port_setup.HERE = pathlib.Path(sys.argv[2]); port_setup.build(sys.argv[3], sys.argv[4])"


@unittest.skipUnless(capstone, "needs capstone")
class ProgressTest(Case):
    """progress.json, from which the Transplant app shows a build that something else started. The builder here only prints."""

    def start(self, target="iphone", **env):
        fake = self.tmp / "fake" / "tools"
        if not fake.exists():
            fake.mkdir(parents=True)
            (fake / "build_ios.py").write_text(BUILDER)
            (fake / "build_library.py").write_text(PACKER)
            (fake / "find_d3d9_shaders.py").write_text(FINDER)
            (fake / "intake.py").write_text(f"import runpy, sys\nsys.path.insert(0, {str(ROOT / 'tools')!r})\n"
                                            f"runpy.run_path({str(ROOT / 'tools' / 'intake.py')!r}, run_name='__main__')\n")
            port_setup.save(self.tmp / "A Title, 40,000" / "Settings", settings(self.game, files=[], game_files="none"))
        self.dest = self.tmp / "A Title, 40,000" / "Settings"
        p = subprocess.Popen([sys.executable, "-B", "-c", BUILD, str(ROOT / "tools"), str(fake.parent), str(self.dest), target],
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env={**os.environ, **env})
        self.addCleanup(p.stdout.close)
        self.addCleanup(lambda: p.poll() is None and (p.kill(), p.wait()))
        return p

    def read(self):
        return json.loads((self.dest / "progress.json").read_text())

    def test_follows_a_64_bit_build(self):
        """Its builder names every stage in other words, and keeps its objects in another folder."""
        said, out = [], self.tmp / "out"
        (out / "obj64_iphoneos").mkdir(parents=True)
        with mock.patch.object(port_setup, "say", lambda *a: said.append(a)), \
             mock.patch.object(port_setup, "draw", lambda f, words, done, total, left, unit: said.append((f"{done} of {total}", f, words))):
            p = port_setup.Progress(out, 2, "blocks")
            self.addCleanup(p.stop.set)
            for text in ("Detected 64-bit Windows executable (PE32+ / w64).", "64-bit modules: engine.dll game.exe other.dll",
                         "engine.dll: base 0x7178000000, lifted 248421 insns in 57782 blocks, 221 unlifted",
                         "Game.exe: base 0x717b000000, lifted 2039342 insns in 445817 blocks", "Generated iOS Arm64 thunks for 51 w64 runtime files."):
                p.line(text)
            self.assertEqual([words for _, _, words in said], ["Translating the game", "Translated engine.dll", "Translated Game.exe"])
            self.assertAlmostEqual(said[-1][1], 0.02 + 0.28 * 2 / 3)
            p.line("other.dll: reused translation")
            self.assertAlmostEqual(said[-1][1], 0.30)
            self.assertEqual(said[-1][::2], ("3 of 3", "Reusing the translations"))
            for n in range(3):
                (out / "obj64_iphoneos" / f"lift_{n}.o").touch()
            os.utime(out / "obj64_iphoneos" / "lift_2.o", (1, 1))          # of an earlier build
            p.line("Compiling 4 parts of the 64-bit guest code (iphoneos)...")
            for _ in range(100):
                if said[-1][0] != "compile":
                    break
                time.sleep(0.1)
            self.assertEqual(said[-1], ("2 of 4", 0.55, "Compiling and reusing game code"))
            p.line("Archived 64-bit guest code (iphoneos): /x/libGame.a")
            self.assertTrue(p.stop.is_set())
            self.assertEqual(said[-1][2], "Compressing the game files")
            p.line("Generated 64-bit Xcode project: /x/Game.xcodeproj")
            self.assertEqual(said[-1][2], "Building the app")

    def test_time_left(self):
        pace = port_setup.Pace()
        self.assertEqual([pace.left("a", *a) for a in ((0, 1000, None, 0), (50, 1000, None, 5), (100, 1000, None, 10), (1000, 1000, None, 20))], [None, None, 90, None])
        self.assertIsNone(pace.left("a", 0, 500, None, 30))                          # again, for something else
        self.assertEqual(pace.left("a", 100, 500, None, 40), 40)
        pace = port_setup.Pace()                                                    # kept parts first, and then ones to make
        for t in range(0, 11):
            pace.left("b", 100 * t, 2000, None, t)
        for t in range(20, 80, 10):
            left = pace.left("b", 1000 + t, 2000, None, t)
        self.assertGreater(left, 700)
        self.assertGreater(pace.left("b", 1080, 2000, None, 500), 900)              # it stood still for longer than it looks back
        self.assertEqual(pace.left("c", 0, 100, 300, 0), None)
        self.assertEqual(pace.left("c", 50, 100, 300, 10), 60)                      # a large one is still to come

    def test_saved_parts_and_programs_have_a_bar(self):
        said = []
        with mock.patch.object(port_setup, "say", lambda *a: said.append(a[2])), mock.patch.object(port_setup, "draw", lambda *a: said.append(a[1:])), \
             mock.patch.object(port_setup, "PACE", port_setup.Pace()) as pace:
            pace.ticking = True
            p = port_setup.Progress(self.tmp, 2, "blocks")
            p.line("64-bit modules: a.dll b.dll game.exe")
            p.line("Checking 4990 compiled parts of earlier builds, once, for all builds to use…")
            for now, text in ((0, "saved 0 4990"), (30, "saved 300 4990"), (60, "saved 4990 4990")):
                p.step("@S " + text, now)
            for now, text, line in ((100, "modules 0 9000 9000", ""), (130, "modules 1000 9000 32000", "a.dll: base 0x7178000000, lifted 24 insns in 5 blocks"),
                                    (140, "modules 9000 9000 0", "game.exe: reused translation")):
                p.step("@S " + text, now)
                p.line(line)
        saved = "Checking the saved parts"
        self.assertEqual(said, ["Translating the game", (saved, 0, 4990, None, "count"), (saved, 300, 4990, 469, "count"), (saved, 4990, 4990, None, "count"),
                                ("Translated a.dll", 1, 3, 960, "count"), ("Reusing the translations", 2, 3, None, "count")])

    def test_the_time_left_counts_down_by_itself(self):
        said, clock = [], [1000.0]

        class Over(Exception):
            pass

        def sleep(seconds):
            clock[0] += seconds
            if clock[0] > 1200:
                raise Over
        with mock.patch.object(port_setup, "draw", lambda *a: said.append(a)), mock.patch.object(port_setup, "PACE", port_setup.Pace()) as pace, \
             mock.patch.object(port_setup.time, "monotonic", lambda: clock[0]), mock.patch.object(port_setup.time, "sleep", sleep), mock.patch("sys.stdout", io.StringIO()):
            pace.ticking = True
            port_setup.bar(0.1, "Translated a.dll", 1, 3, "programs", left=150)
            with self.assertRaises(Over):
                pace.tick()
            self.assertEqual(said, [(0.1, "Translated a.dll", 1, 3, left, "count") for left in (150, 145, 85, 55, 25, None)])
            port_setup.bar(0.1, "Translated b.dll", 2, 3, "programs", left=150)
            port_setup.say("app", 0.9, "Packing the game")                          # the next step ends it
            self.assertIsNone(pace.shown)

    def test_a_share_is_told_in_percent(self):
        status = port_setup.Status(self.tmp / "progress.json", "library")
        with mock.patch.object(port_setup.Status, "now", status), mock.patch("sys.stdout", io.StringIO()) as out:
            port_setup.bar(0.02, "Copying the game files", 0.435, 1, "data", "percent")
        step = {"done": 43, "total": 100, "left": None, "unit": "percent"}
        self.assertEqual(json.loads(status.path.read_text())["step"], step)
        self.assertEqual(json.loads(out.getvalue()[3:]), {"fraction": 0.02, "words": "Copying the game files", **step})

    def test_checking_a_file_set_reports_counts_to_the_app(self):
        for target in ("mac", "library", "iphone"):
            status = port_setup.Status(self.tmp / "progress.json", target)
            check = port_setup.checking("Test")
            with mock.patch.object(port_setup.Status, "now", status), mock.patch("sys.stdout", io.StringIO()) as out, \
                    mock.patch.object(port_setup.time, "monotonic", return_value=1):
                check("Finding libraries", 1, None)
                check("Finding libraries", 2, None)
                check("Checking optional libraries", 0, 3)
                check("Checking optional libraries", 1, 3)
                check("Checking optional libraries", 3, 3)
            lines = out.getvalue().splitlines()
            self.assertEqual(len(lines), 3)
            self.assertIn("Finding libraries for Test", lines[0])
            self.assertEqual(json.loads(lines[1][3:])["done"], 0)
            last = json.loads(status.path.read_text())
            self.assertEqual(last["words"], "Checking optional libraries for Test")
            self.assertEqual(last["step"]["done"], 3)
            self.assertEqual(last["step"]["total"], 3)

    def test_a_long_step_has_its_own_progress(self):
        said = []
        with mock.patch.object(port_setup, "tell_step", lambda *a: said.append(a)):
            p = port_setup.Progress(self.tmp, 1, "blocks")
            for now, text in ((0, "reuse 500 10000"), (0, "small 0 10000"), (60, "small 1000 10000"), (60, "large 1000 10000"), (62, "large 2000 10000"),
                              (70, "large 6000 10000"), (120, "large 7000 10000"), (125, "check 0 8000"), (135, "check 4000 8000")):
                p.step("@S " + text, now)
        self.assertEqual([a[4] for a in said], [None, None, None, None, None, 8, None, None, 10])     # small files say nothing about large ones
        self.assertEqual([a[0] for a in said], sorted(a[0] for a in said))
        self.assertAlmostEqual(said[5][0], 0.85)
        self.assertEqual({a[1] for a in said}, {"Reusing the last game zip", "Compressing the game files", "Checking the game zip"})
        self.assertEqual(said[5][2:4], (6000, 10000))
        status = port_setup.Status(self.tmp / "progress.json", "library")
        with mock.patch.object(port_setup.Status, "now", status):
            port_setup.tell_step(0.85, "Compressing the game files", 6, 10, 8)
            self.assertEqual(json.loads(status.path.read_text())["step"], {"done": 6, "total": 10, "left": 8})
            port_setup.say("app", 0.9, "Packing the game")
            now = json.loads(status.path.read_text())
        self.assertEqual((now["step"], now["fraction"], now["words"]), (None, 0.9, "Packing the game"))

    def test_finishes(self):
        p = self.start()
        out = p.communicate(timeout=60)[0]
        self.assertEqual(p.returncode, 0, out)
        now = self.read()
        self.assertEqual((now["pid"], now["for"], now["fraction"], now["log"]), (p.pid, "iphone", 1.0, True))
        self.assertTrue(Path(now["done"]["ipa"]).is_file())
        self.assertEqual(json.loads((self.dest / "scan.json").read_text())["port"], str(self.dest))    # so the app lists it

    def test_prepared_shaders_can_be_left_out_and_come_back(self):
        self.start().communicate(timeout=60)
        kept, settings_file = places.shared(self.dest) / "shaders" / "vs_1.recipe", self.dest / "port.json"
        kept.parent.mkdir(parents=True, exist_ok=True)
        kept.write_bytes(b"1")
        for on in (True, False, True):
            settings_file.write_text(json.dumps({**json.loads(settings_file.read_text()), "prepared_shaders": on, "device_shaders": True}))
            p = self.start()
            command = next(line for line in p.communicate(timeout=60)[0].splitlines() if line.startswith("$ "))
            self.assertEqual(p.returncode, 0)
            self.assertEqual(("--shader-recipes" in command, "--no-prepared-shaders" in command), (on, not on))
            self.assertNotIn("--device-shaders", command)        # for 64-bit games
            self.assertTrue(kept.is_file())

    def test_package_for_the_library(self):
        for x in range(2):
            out = (p := self.start("library")).communicate(timeout=60)[0]
            self.assertEqual(p.returncode, 0, out)
        done = json.loads((self.dest / "done-library.json").read_text())
        package = Path(done["package"])
        self.assertEqual(self.read()["done"], done)
        self.assertEqual((done["for"], done["ipa"], done["package_id"], done["package_version"]), ("library", "", "local.daisy.Test", "abc"))
        self.assertEqual((package.parent, list(package.parent.glob("*.transplant"))), (places.builds(self.dest, places.IOS), [package]))      # one, and always the newest
        before = package.read_bytes()
        p = self.start("library", FAKE_PACK_FAILS="1")
        self.assertIn("disk is full", p.communicate(timeout=60)[0])
        self.assertNotEqual(p.returncode, 0)
        self.assertEqual(package.read_bytes(), before)

    def test_the_app_for_iphone_and_ipad(self):
        home, code = self.tmp / "phone-app", self.tmp / "Checkout"
        for d in ("ios", "runtime", "w64", "tools"):
            (code / d).mkdir(parents=True)
        for n in ("build_ios.py", "package_ios.py", "dxil_kit.py", "steam_sdk.py", "gen_steam.py", "places.py"):
            (code / "tools" / n).touch()
        (code / "ios/a.m").write_text("one")
        (code / "tools/build_library.py").write_text(
            "import os, pathlib, sys\nif os.environ.get('FAKE_FAILS'): sys.exit('error: The disk is full')\n"
            "assert ('--device-shaders' in sys.argv) == ('FAKE_MAKES' in os.environ), sys.argv\n"
            "print('64-bit runtime: 3 files')\nafter = lambda n: pathlib.Path(sys.argv[sys.argv.index(n) + 1])\nafter('--ipa').write_bytes(b'ipa')\n"
            "import plistlib, zipfile\nwith zipfile.ZipFile(after('--engine'), 'w') as z:\n"
            "    z.writestr('Info.plist', plistlib.dumps({'TransplantMade': 7, 'TransplantStarter': 1, 'TransplantShell': 'abc', 'TransplantFits': ['x']}))\n")

        def make():
            with mock.patch("sys.stdout", io.StringIO()) as said, mock.patch.object(port_setup.signal, "signal"):
                port_setup.phone_app(home)
            return json.loads(said.getvalue().split("@DONE ")[1])
        with mock.patch.object(port_setup, "HERE", code), mock.patch.object(port_setup, "transplant_version", return_value="x"):
            none = {"ipa": "", "bytes": 0, "number": 0, "current": False, "engine": "", "engineBytes": 0, "made": 0, "starter": 0, "shell": "", "fits": []}
            self.assertEqual(port_setup.phone_state(home), none)
            first = make()
            engine = home / "Transplant-1.transplantengine"
            self.assertEqual(first, {"ipa": str(home / "Transplant-1.ipa"), "bytes": 3, "number": 1, "current": True, "engine": str(engine), "engineBytes": engine.stat().st_size,
                                     "made": 7, "starter": 1, "shell": "abc", "fits": ["x"]})
            (code / "ios/a.m").write_text("two")
            self.assertFalse(port_setup.phone_state(home)["current"])
            with mock.patch.dict(os.environ, FAKE_FAILS="1"), self.assertRaisesRegex(SystemExit, "The disk is full"):
                make()
            self.assertEqual(port_setup.phone_state(home), {**first, "current": False})       # the older one is still there
            self.assertEqual(make()["number"], 2)
            self.assertTrue((home / "Transplant-1.ipa").is_file())
            with mock.patch.dict(os.environ, FAKE_MAKES="1"), mock.patch("sys.stdout", io.StringIO()), mock.patch.object(port_setup.signal, "signal"):
                port_setup.phone_app(home, device_shaders=True)
            # a game of the library that has its missing shaders made needs the translator in the app
            game = places.games() / "Needs It" / places.SETTINGS / "port.json"
            game.parent.mkdir(parents=True)
            self.addCleanup(shutil.rmtree, game.parents[1])
            self.assertEqual(make()["number"], 4)
            for text, wanted in (("{", False), ("[]", False), ('{"bits": 32, "device_shaders": true}', False), ('{"bits": 64, "device_shaders": false}', False), ('{"bits": 64, "device_shaders": true}', True)):
                game.write_text(text)
                self.assertEqual(port_setup.phone_state(home)["current"], not wanted, text)
            with mock.patch.dict(os.environ, FAKE_MAKES="1"):
                self.assertTrue(make()["current"])
            self.assertTrue(port_setup.translator_made(home))
            game.write_text('{"bits": 64}')
            self.assertTrue(port_setup.phone_state(home)["current"])
            os.unlink(home / "Transplant-5.ipa")
            os.unlink(home / "Transplant-4.ipa")
            os.unlink(home / "Transplant-3.ipa")
            os.unlink(home / "Transplant-2.ipa")
            self.assertEqual(port_setup.phone_state(home)["ipa"], "")

    def test_package_name(self):
        self.assertEqual(port_setup.package_of(self.tmp / "t" / "Settings", {"title": "../A: B/C\\D"}), self.tmp / "t" / "Builds" / "iOS" / "-A- B-C-D.transplant")

    def test_cover_goes_to_the_launcher(self):
        p = self.start()
        self.assertNotIn("--launcher-art", p.communicate(timeout=60)[0])
        cover = self.dest / "cover.jpg"
        cover.write_bytes(b"\xff\xd8\xff")
        p = self.start()
        self.assertIn(f"Cover: {cover}\n", p.communicate(timeout=60)[0])
        port_setup.export(self.dest, self.tmp / "report.zip")       # the picture may be someone's work, so it is not shared
        with zipfile.ZipFile(self.tmp / "report.zip") as z:
            self.assertFalse([n for n in z.namelist() if "cover" in n])

    def test_fails(self):
        p = self.start(FAKE_FAILS="1")
        p.communicate(timeout=60)
        self.assertEqual((p.returncode, self.read()["error"]), (1, "The disk is full"))
        self.assertNotIn("done", self.read())

    def test_stops_and_is_not_built_twice(self):
        p = self.start(FAKE_WAIT="20")
        for text in p.stdout:
            if "Translated " in text and text.startswith("@S "):
                break
        now = self.read()
        self.assertEqual((now["pid"], now["words"]), (p.pid, "Translated loader-test.exe"))
        self.assertFalse({"done", "error", "stopped"} & set(now))
        second = self.start()
        self.assertIn("already being built", second.communicate(timeout=60)[0])
        self.assertEqual(self.read(), now)              # the second one leaves the first one's alone
        p.terminate()
        self.assertEqual(p.wait(timeout=20), 130)
        self.assertTrue(self.read()["stopped"])


    def test_stop_ends_the_search_for_shaders(self):
        p = self.start(FAKE_SEARCH="1")
        note = places.shared(self.dest) / "shaders.pid"
        for _ in range(300):
            if note.exists() and note.read_text():
                break
            time.sleep(0.1)
        p.terminate()
        self.assertEqual(p.wait(timeout=20), 130)
        for _ in range(50):
            try:
                os.kill(int(note.read_text()), 0)
            except ProcessLookupError:
                return
            time.sleep(0.1)
        self.fail("the search is still running")


@unittest.skipUnless(capstone, "needs capstone")
class ExportTest(Case):
    def setUp(self):
        super().setUp()
        self.dest = port_setup.save(self.tmp / "title" / "Settings", settings(self.game, files=[]))
        self.out = self.tmp / "report.zip"

    def read(self):
        with zipfile.ZipFile(self.out) as z:
            return {n.split("/", 1)[1]: z.read(n).decode() for n in z.namelist()}

    def test_has_settings_and_logs_but_no_game_and_no_names(self):
        home = str(Path.home())
        log = f"$ build {home}/Games/x\n/Users/somebody/y\nme.too+1@example.com 76561198000000001 [U:1:22]\nerror: no room\n"
        (self.dest / "mac.log").write_text(log)
        (self.dest / "mac" / "helper").mkdir(parents=True)
        (self.dest / "mac" / "helper" / "SteamProfile.plist").write_text("sign-in")
        before, stored = self.snapshot(), {p: p.read_bytes() for p in self.dest.rglob("*") if p.is_file()}
        port_setup.export(self.dest, self.out)
        self.assertEqual((self.snapshot(), {p: p.read_bytes() for p in self.dest.rglob("*") if p.is_file()}), (before, stored))
        got = self.read()
        self.assertEqual(set(got), {"SUMMARY.txt", "builds/mac.log", "settings/modules.args", "settings/options.args",
                                    "settings/port.json", "settings/translated-files.txt"})
        self.assertEqual(got["builds/mac.log"], "$ build ~/Games/x\n/Users/USER/y\nEMAIL STEAM-ID [STEAM-ID]\nerror: no room\n")
        self.assertIn("did not finish: no room", got["SUMMARY.txt"])
        self.assertIn("  loader-test.exe\n".strip(), got["settings/translated-files.txt"])
        for text in got.values():
            self.assertNotIn(home, text)

    def test_launcher(self):
        shutil.copy(LOADER32, self.game / "launcher.exe")
        tiny(self.game / "need.dll")
        port = settings(self.game, launcher="launcher.exe", launcher_files=["need.dll"], launch="-w 1")
        port_setup.save(self.dest, port)
        port_setup.export(self.dest, self.out)
        text = {Path(n).name: t for n, t in self.read().items()}
        for line in ("Starts with:        launcher.exe\n", "Then runs:          loader-test.exe\n", "Launch options:     the launcher's, then -w 1\n"):
            self.assertIn(line, text["SUMMARY.txt"])
        self.assertIn("need.dll", text["translated-files.txt"].split("For the launcher")[1])
        self.assertIn('"launcher": "launcher.exe"', text["port.json"])
        self.assertIn("launcher.exe, skipped", "\n".join(port_setup.describe({**port, "skip_launcher": True})))

    def test_says_when_settings_changed_after_the_build(self):
        (self.dest / "iphone.log").write_text("Steam: x\nBuilt a.app\n")
        used = settings(self.game, files=[], launch="-old")
        (self.dest / "built-iphone.json").write_text(json.dumps({"started": "then", "result": "finished", "transplant": "abc", "settings": used}))
        port_setup.export(self.dest, self.out)
        said = self.read()["SUMMARY.txt"]
        self.assertIn("iPhone and iPad build, then: finished", said)
        self.assertIn("-old", said)
        self.assertIn("changed after this build", said)

    def test_where_it_may_go(self):
        for place in (self.game / "report.zip", self.tmp / "report.txt"):
            with self.assertRaises(port_setup.Problem):
                port_setup.export(self.dest, place)
        self.out.write_text("mine")
        with self.assertRaisesRegex(port_setup.Problem, "already exists"):
            port_setup.export(self.dest, self.out)
        port_setup.export(self.dest, self.out, replace=True)
        self.assertIn("SUMMARY.txt", self.read())

    def test_a_long_log_keeps_its_end(self):
        (self.dest / "mac.log").write_text("start\n" + "x" * port_setup.LOG_LIMIT + "\nlast words\n")
        port_setup.export(self.dest, self.out)
        text = self.read()["builds/mac.log"]
        self.assertTrue(text.startswith("(the first ") and text.endswith("last words\n"))


class SteamOptionTest(Case):
    def test_choice(self):
        listed = ["a.dll", "Steam_API.dll", "b.dll"]
        self.assertEqual(build_ios.steam_choice("game", listed, True)[0], ["a.dll", "b.dll", "Steam_API.dll"])
        self.assertEqual(build_ios.steam_choice("game", ["a.dll"], True)[0], ["a.dll", "steam_api.dll"])
        for choice in ("none", "account"):
            modules, said = build_ios.steam_choice(choice, listed, True)
            self.assertEqual(modules, ["a.dll", "b.dll"])
            self.assertIn("own steam_api.dll is not translated", said)
        with self.assertRaisesRegex(SystemExit, "no steam_api.dll"):
            build_ios.steam_choice("game", ["a.dll"], False)

    def test_conflicts(self):
        def run(game, exe, *more):
            r = subprocess.run([sys.executable, "-B", build_ios.__file__, str(game), str(self.tmp / "out"), exe, *more],
                               capture_output=True, text=True)
            self.assertNotEqual(r.returncode, 0)
            return r.stderr
        self.assertIn("does not use a Steam account", run(self.game, "loader-test.exe", "--steam", "none", "--provision-steam"))
        self.assertIn("does not use a Steam account", run(self.game, "loader-test.exe", "--steam", "game", "--steam-appid", "480"))
        self.assertIn("not 0", run(self.game, "loader-test.exe", "--steam", "account", "--steam-appid", "0"))
        self.assertIn("supports PE32 only", run(PROBE64.parent, PROBE64.name, "--steam", "game"))


if __name__ == "__main__":
    unittest.main()
