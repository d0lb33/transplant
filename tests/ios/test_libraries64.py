"""The libraries of a 64-bit game (tools/libraries64.py): which are needed, from where, and that a build takes them. The
libraries and installers are made up here. Needs capstone, no Xcode."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import contextlib
import io
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "tools"), str(ROOT / "tests" / "ios")]
import build_ios  # noqa: E402
import libraries64  # noqa: E402
import ms_runtime  # noqa: E402
import port_config  # noqa: E402
import port_setup  # noqa: E402
import variants64  # noqa: E402
from test_port_setup import cabinet  # noqa: E402

try:
    import capstone  # noqa: F401
except ImportError:
    capstone = None
DIRS = 0x40 + 24 + 112


def library(path, need="", later=False, names=(), wide_names=(), program=False):
    """A library with one import (tiny_dll.py). later: it is a delay import. names: text in the file."""
    path.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run([sys.executable, "-B", str(ROOT / "tests/ios/tiny_dll.py"), str(path), *([need] if need else [])], check=True)
    image = bytearray(path.read_bytes())
    if later:
        struct.pack_into("<II", image, DIRS + 8, 0, 0)
        struct.pack_into("<II", image, DIRS + 13 * 8, 0x12a0, 64)
        struct.pack_into("<8I", image, 0x4a0, 1, 0x1200, 0, 0x1280, 0x1260, 0, 0, 0)
    if program:
        struct.pack_into("<H", image, 0x40 + 22, 0x22)
        struct.pack_into("<I", image, 0x40 + 24 + 16, 0x1000)
    for text in names:
        image += b"\0" + text.encode() + b"\0"
    if len(image) % 2:
        image += b"\0"
    for text in wide_names:
        image += b"\0\0" + text.encode("utf-16-le") + b"\0\0"
    path.write_bytes(image)


def script(path, name):
    """PE with just enough CLI metadata for a ModuleRef and its ImplMap."""
    library(path)
    image = bytearray(path.read_bytes())
    struct.pack_into("<II", image, DIRS + 14 * 8, 0x1000, 72)
    struct.pack_into("<I", image, 0x208, 0x1050)
    root = 0x250
    image[root:0x400] = bytes(0x400 - root)
    struct.pack_into("<4sHHIIIHH", image, root, b"BSJB", 1, 1, 0, 4, 0, 0, 2)
    struct.pack_into("<II4sII12s", image, root + 24, 64, 42, b"#~", 128, 64, b"#Strings")
    struct.pack_into("<Q8xII5H", image, root + 72, (1 << 26) | (1 << 28), 1, 1, 1, 0, 3, 1, 1)
    image[root + 129:root + 129 + len(name)] = name.encode()
    path.write_bytes(image)


@unittest.skipUnless(capstone, "needs capstone")
class Libraries(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name).resolve()
        self.game, self.dest, self.kit = self.tmp / "Game", self.tmp / "port", self.tmp / "kit"
        self.kit.mkdir()
        patch = mock.patch.dict(os.environ, DAISY_SYS=str(self.kit))
        patch.start()
        self.addCleanup(patch.stop)

    def program(self, **more):
        library(self.game / "Bin/play.exe", program=True, **more)

    def find(self, choice=None):
        return libraries64.find(self.game, "Bin/play.exe", self.dest / "added", self.tmp / "out", choice)

    def rows(self, choice=None):
        return {f["path"]: f for f in self.find(choice)["files"]}

    def test_managed_plugin_and_burst(self):
        self.program(need="UnityPlayer.dll")
        library(self.game / "Bin/UnityPlayer.dll")
        scripts = self.game / "Bin/play_Data/Managed"
        plugins = self.game / "Bin/play_Data/Plugins/x86_64"
        script(scripts / "UI.dll", "Draw")
        script(scripts / "Unity.Burst.dll", "steam_api64")
        with (scripts / "Unity.Burst.dll").open("ab") as data:
            data.write("lib_burst_generated".encode("utf-16le"))
        (scripts / "Broken.dll").write_bytes(b"short")
        library(plugins / "Draw.dll", "Render.dll")
        for dll in ("Render", "lib_burst_generated", "steam_api64", "Unrelated"):
            library(plugins / (dll + ".dll"))
        library(plugins.parent / "Draw.dll")
        found = self.find()
        rows = {r["path"]: r for r in found["files"]}
        draw = "Bin/play_Data/Plugins/x86_64/Draw.dll"
        self.assertEqual(rows[draw]["asked_by"], ["UI.dll"])
        self.assertEqual({r["name"] for r in rows.values() if r["on"]},
                         {"UnityPlayer.dll", "Draw.dll", "Render.dll", "lib_burst_generated.dll"})
        self.assertFalse(rows["Bin/play_Data/Plugins/Draw.dll"]["on"])
        self.assertNotIn(rows[draw], libraries64.included(found, {draw: False}))
        self.assertTrue(rows[draw]["late"])

    def test_il2cpp_plugin_and_burst(self):
        self.program(need="UnityPlayer.dll")
        library(self.game / "Bin/UnityPlayer.dll", names=["GameAssembly.dll"])
        library(self.game / "Bin/GameAssembly.dll", wide_names=["Sound", "steam_api64", "UnrelatedButLonger"])
        data = self.game / "Bin/play_Data"
        for dll in ("Sound", "Mixer", "lib_burst_generated", "steam_api64", "Unrelated"):
            library(data / f"Plugins/x86_64/{dll}.dll", *(["Mixer.dll"] if dll == "Sound" else []))
        library(data / "Plugins/Sound.dll")
        library(self.game / "Bin/Tools/Sound.dll")
        texts = data / "il2cpp_data/Metadata/global-metadata.dat"
        texts.parent.mkdir(parents=True)
        texts.write_bytes(b"one textlib_burst_generatedanother")
        rows = self.rows()
        self.assertEqual({p for p, r in rows.items() if r["on"]},
                         {"Bin/UnityPlayer.dll", "Bin/GameAssembly.dll", *(f"Bin/play_Data/Plugins/x86_64/{n}.dll" for n in ("Sound", "Mixer", "lib_burst_generated"))})
        sound = rows["Bin/play_Data/Plugins/x86_64/Sound.dll"]
        self.assertEqual((sound["asked_by"], sound["reason"], sound.get("late")), (["GameAssembly.dll"], "managed", True))
        texts.write_bytes(b"no such text")
        self.assertFalse(self.rows()["Bin/play_Data/Plugins/x86_64/lib_burst_generated.dll"]["on"])

    def settings(self, **more):
        return {"folder": str(self.game), "exe": "Bin/play.exe", "title": "Made Up", "bits": 64, "files": [], "steam": "none",
                "steam_app_id": 0, "launch": "", "touch": "xinput", "menu_escape": False, "game_files": "none",
                "prepared_shaders": False, **more}

    def built(self, **more):
        """(the builder's command, the record of the build) of a build that ends when the builder starts."""
        seen, real = [], subprocess.Popen

        class Builder:
            stdout, pid = [], 0

            def __init__(self, command, **_):
                seen.append(command)

            def wait(self):
                return 1
        def start(command, *args, **more):
            ours = any(str(x).endswith("build_ios.py") for x in command)
            return Builder(command) if ours else real(command, *args, **more)
        dest = port_setup.save(self.dest, self.settings(**more))
        (dest / "scan.json").write_text("{}")
        said = io.StringIO()
        with mock.patch.object(port_setup.subprocess, "Popen", start), mock.patch.object(port_setup, "intake", return_value=(0, "", "")), \
                mock.patch.object(port_setup, "transplant_version", return_value=""), \
                contextlib.redirect_stdout(said), self.assertRaises(port_setup.Problem):
            port_setup.build(dest, "mac")
        self.said = said.getvalue()
        command = seen[-1]
        at = next(i for i, x in enumerate(command) if str(x).endswith("build_ios.py"))
        names = [command[i + 1] for i, x in enumerate(command) if x == "--display-name"]
        self.assertEqual(names[-1:], [self.settings(**{"title": more["title"]} if "title" in more else {})["title"]])       # the name of its app on a Mac
        return [str(x) for x in command[at + 3:]], json.loads((dest / "built-mac.json").read_text())

    def collection(self):
        self.program(names=[r"one\one.dll", "two/two.dll", "three/three.dll", "talk.dll"])
        library(self.game / "one/one.dll", names=["sound.dll"])
        library(self.game / "one/fx/sound.dll")
        library(self.game / "two/two.dll")
        library(self.game / "Bin/talk.dll")

    def test_unreal_runtime_modules_and_their_imports(self):
        self.program(need="core.dll")
        library(self.game / "Bin/core.dll")
        library(self.game / "Bin/Play-Audio.dll", "decode.dll")
        library(self.game / "Bin/decode.dll")
        library(self.game / "Bin/other.dll")
        manifest = self.game / "Bin/play.modules"
        manifest.write_text(json.dumps({"BuildId": "abc", "Modules": {
            "Audio": "PLAY-AUDIO.DLL", "Core": "core.dll", "Alias": "play-audio.dll",
        }}), encoding="utf-8-sig")
        rows = self.rows()
        audio = rows["Bin/Play-Audio.dll"]
        self.assertTrue(audio["on"])
        self.assertFalse(audio["auto"] or audio["fixed"])
        self.assertEqual(audio["reason"], "manifest")
        self.assertIn("play.modules", audio["why"])
        self.assertTrue(rows["Bin/core.dll"]["auto"] and rows["Bin/core.dll"]["fixed"])
        self.assertTrue(rows["Bin/decode.dll"]["on"])
        self.assertFalse(rows["Bin/other.dll"]["on"])
        self.assertEqual([f["path"] for f in libraries64.included(self.find(), None)], ["Bin/core.dll"])
        args, record = self.built(libraries={})
        self.assertEqual(args.count("Bin/Play-Audio.dll"), 1)
        self.assertEqual(args[:2], ["Bin/play.exe", "--auto"])
        self.assertEqual(set(record["late_dlls"]), {"Bin/Play-Audio.dll", "Bin/decode.dll"})
        self.assertIn("Bin/decode.dll", record["libraries"]["included"])
        args, record = self.built(libraries={"bin/play-audio.dll": False})
        self.assertNotIn("Bin/Play-Audio.dll", args)
        self.assertNotIn("Bin/Play-Audio.dll", record["libraries"]["included"])

    def test_unreal_manifest_scope_and_exclusions(self):
        self.program()
        for path in ("Bin/right.dll", "Bin/unrelated.dll", "Bin/escape.dll", "Bin/steam_api64.dll",
                     "Bin/libcef.dll", "Bin/EasyAntiCheat.dll", "Plugins/remote.dll", "Plugins/right.dll"):
            library(self.game / path)
        (self.game / "Bin/link.dll").symlink_to(self.game / "Plugins/remote.dll")

        def write(path, names):
            (self.game / path).write_text(json.dumps({"BuildId": "abc", "Modules": {
                str(i): name for i, name in enumerate(names)}}))
        write("Bin/play.modules", ["right.dll", "remote.dll", "../Bin/escape.dll", r"..\Bin\escape.dll",
                                   "steam_api64.dll", "libcef.dll", "EasyAntiCheat.dll", "link.dll", 42, None])
        write("Bin/other.modules", ["unrelated.dll"])
        write("Plugins/play.modules", ["remote.dll"])
        self.assertEqual([f["path"] for f in libraries64.included(self.find(), {})], ["Bin/right.dll"])

    def test_unreal_engine_project_and_plugin_manifests(self):
        exe = "Package/Engine/Binaries/Win64/play.exe"
        library(self.game / exe, need="base.dll", program=True)
        home = (self.game / exe).parent
        library(home / "base.dll")
        (home / "play.modules").write_text(json.dumps({"BuildId": "42", "Modules": {}}))
        project = "Package/World/Binaries/Win64"
        plugin = "Package/Engine/Plugins/Media/Sound/Binaries/Win64"
        extra = "Package/World/Plugins/Weather/Binaries/Win64"
        for directory, name in ((project, "world"), (plugin, "sound"), (extra, "rain")):
            root = self.game / directory
            library(root / (name + ".dll"), "decoder.dll" if name == "sound" else "")
            (root / "PLAY.modules").write_text(json.dumps({"BuildId": "42", "Modules": {
                name: name.upper() + ".DLL", "Base": "base.dll", "Steam": "steam_api64.dll",
                "Outside": "../escape.dll", "Link": "link.dll", "WrongFolder": "elsewhere.dll"
            }}), encoding="utf-8-sig")
        for name in ("decoder", "spare", "base", "steam_api64"):
            library(self.game / plugin / (name + ".dll"))
        library(self.game / "other/elsewhere.dll")
        (self.game / plugin / "link.dll").symlink_to(home / "base.dll")
        library(self.game / plugin / "../escape.dll")
        found = libraries64.find(self.game, exe)
        rows = {f["path"]: f for f in libraries64.included(found, {})}
        self.assertEqual(set(rows), {"Package/Engine/Binaries/Win64/base.dll", project + "/world.dll",
                                     plugin + "/sound.dll", plugin + "/decoder.dll", extra + "/rain.dll"})
        self.assertIn(plugin + "/PLAY.modules", rows[plugin + "/sound.dll"]["why"])
        self.assertEqual(rows[plugin + "/decoder.dll"]["reason"], "import")
        self.assertEqual([f["name"] for f in libraries64.included(found, None)], ["base.dll"])
        args, record = self.built(exe=exe, libraries={extra.lower() + "/rain.dll": False})
        self.assertNotIn(extra + "/rain.dll", args)
        self.assertEqual(set(record["late_dlls"]), {project + "/world.dll", plugin + "/sound.dll", plugin + "/decoder.dll"})

    def test_unreal_plugins_require_same_game_build_and_platform(self):
        exe = "Package/Game/Binaries/Win64/play.exe"
        library(self.game / exe, program=True)
        main = (self.game / exe).with_suffix(".modules")
        for directory, name, build in (
            ("Package/Game/Plugins/A/Binaries/Win64", "right", "abc"),
            ("Package/Game/Plugins/B/Binaries/Win64", "stale", "old"),
            ("Package/Game/Plugins/C/Binaries/Win64", "other", "abc"),
            ("Package/Game/Plugins/D/Binaries/Win64", "broken", "abc"),
            ("Package/Game/Plugins/E/Binaries/Win64", "link", "abc"),
            ("Package/Game/Plugins/F/Binaries/Win64", "empty", ""),
            ("Package/Game/Plugins/G/Binaries/Win32", "platform", "abc"),
            ("Package/Game/Backup/Binaries/Win64", "backup", "abc"),
            ("Another/Game/Plugins/A/Binaries/Win64", "outside", "abc"),
        ):
            root = self.game / directory
            library(root / (name + ".dll"))
            m = root / ("other.modules" if name == "other" else "play.modules")
            if name == "link":
                m.symlink_to(root / "linked.json")
            m.write_text("{" if name == "broken" else json.dumps({"BuildId": build, "Modules": {name: name + ".dll"}}))
        for build in (None, "", "abc"):
            if build is not None:
                main.write_text(json.dumps({"BuildId": build, "Modules": {}}))
            rows = libraries64.included(libraries64.find(self.game, exe), {})
            self.assertEqual([f["name"] for f in rows], ["right.dll"] if build else [])

    def test_manifest_keeps_the_existing_dll_positions(self):
        self.program(need="base.dll", names=["old.dll"])
        library(self.game / "Bin/base.dll")
        library(self.game / "Audio/old.dll")
        library(self.game / "Audio/side.dll")
        library(self.game / "Bin/decoder.dll", "side.dll")
        library(self.game / "Bin/audio.dll", "decoder.dll")

        def jobs():
            args, _ = self.built(libraries={})
            argv = ["build_ios.py", str(self.game), str(self.tmp / "plan"), *args]
            with mock.patch.object(sys, "argv", argv), mock.patch.dict(os.environ, DAISY_BUILD_CACHE="off"), \
                    mock.patch.object(build_ios, "xcode_env", return_value=({}, "")), \
                    mock.patch.object(build_ios, "ProcessPoolExecutor") as pool, contextlib.redirect_stdout(io.StringIO()), \
                    contextlib.redirect_stderr(io.StringIO()), self.assertRaises(StopIteration):
                lifting = pool.return_value.__enter__.return_value.map
                lifting.side_effect = StopIteration
                build_ios.main()
            return [(Path(path).name, prefix, base) for path, prefix, base, _ in lifting.call_args.args[1]]

        before = jobs()
        (self.game / "Bin/PLAY.MODULES").write_text(json.dumps({"BuildId": "abc", "Modules": {
            "Audio": "audio.dll", "Base": "base.dll"}}))
        after = jobs()
        self.assertEqual([name for name, _, _ in after], ["old.dll", "side.dll", "base.dll", "decoder.dll", "audio.dll", "play.exe"])
        self.assertEqual(before[:-1], after[:3])
        plugin = self.game / "Plugins/Extra/Binaries/Win64"
        library(plugin / "extra.dll", "add.dll")
        library(self.game / "A/add.dll")
        (plugin / "play.modules").write_text(json.dumps({"BuildId": "abc", "Modules": {"Extra": "extra.dll"}}))
        expanded = jobs()
        self.assertEqual(expanded[:-3], after[:-1])
        self.assertEqual([name for name, _, _ in expanded[-3:]], ["add.dll", "extra.dll", "play.exe"])

    def test_invalid_unreal_manifest_leaves_imports_intact(self):
        self.program(need="needed.dll")
        library(self.game / "Bin/needed.dll")
        library(self.game / "Bin/unrelated.dll")
        for text in ('{', '[]', '{"Modules":{"audio":"unrelated.dll"}}', '{"BuildId":"abc","Modules":[]}'):
            (self.game / "Bin/play.modules").write_text(text)
            with self.subTest(text=text):
                self.assertEqual([f["path"] for f in libraries64.included(self.find(), {})], ["Bin/needed.dll"])

    def test_an_ordinary_game_is_built_as_before(self):
        self.program(need="near.dll")
        library(self.game / "Bin/near.dll", "kernel32.dll")
        found = self.find()
        self.assertEqual([(f["path"], f["auto"], f["on"], f["fixed"]) for f in found["files"]], [("Bin/near.dll", True, True, True)])
        self.assertEqual((found["parts"], found["absent_parts"], found["needs"], found["missing"]), ([], [], [], []))
        old, _ = self.built()
        new, record = self.built(libraries={})
        self.assertEqual(old, new)
        self.assertEqual(new[:2], ["Bin/play.exe", "--auto"])
        self.assertEqual(record["libraries"], {"included": ["Bin/near.dll"], "left_out": []})

    def test_a_port_from_before_keeps_its_build(self):
        self.collection()
        command, record = self.built()
        self.assertEqual(command[:2], ["Bin/play.exe", "--auto"])
        self.assertNotIn("libraries", record)

    def test_every_way_to_ask(self):
        self.program(need="near.dll", names=["byname.dll"], wide_names=["bywide.dll"])
        library(self.game / "Bin/near.dll", "later.dll", later=True)
        library(self.game / "Engine/a/later.dll", "deep.dll")
        library(self.game / "Engine/a/deep.dll")
        library(self.game / "Engine/a/mate.dll")               # nothing says its name, but what is kept with it is used
        for name in ("byname", "bywide", "nobody"):
            library(self.game / f"Other/{name}/{name}.dll")
        rows = self.rows()
        self.assertEqual({p: (r["on"], r["reason"]) for p, r in rows.items()}, {
            "Bin/near.dll": (True, "import"), "Engine/a/later.dll": (True, "delay"), "Engine/a/deep.dll": (True, "import"),
            "Engine/a/mate.dll": (True, "set"), "Other/byname/byname.dll": (True, "name"), "Other/bywide/bywide.dll": (True, "name"),
            "Other/nobody/nobody.dll": (False, "")})
        self.assertEqual(rows["Engine/a/later.dll"]["why"], "near.dll asks for it while the game runs")
        self.assertIn("Nothing", rows["Other/nobody/nobody.dll"]["why"])
        command, record = self.built(libraries={})
        modules = command[:next(i for i, x in enumerate(command) if x.startswith(("--", "@")))]
        self.assertNotIn("--auto", modules)
        self.assertEqual(set(modules[1:6]), {p for p, r in rows.items() if r["on"] and not r["auto"]})
        self.assertIn({"path": "Other/nobody/nobody.dll", "why": rows["Other/nobody/nobody.dll"]["why"]}, record["libraries"]["left_out"])
        self.assertIn("Left out: Other/nobody/nobody.dll", self.said)

    def test_added_by_the_person(self):
        self.program()
        library(self.game / "x/nobody.dll", "its.dll")
        library(self.game / "x/its.dll")
        rows = self.rows({"x/nobody.dll": True})
        self.assertTrue(rows["x/nobody.dll"]["on"] and rows["x/its.dll"]["on"])
        self.assertIn("You added it", rows["x/nobody.dll"]["why"])

    def test_what_is_never_translated(self):
        self.program(names=["steam_api64.dll", "easyanticheat_x64.dll", "libcef.dll", "xinput1_3.dll", "gfsdk_aftermath_lib.x64.dll", "both.dll"])
        for path in ("Bin/steam_api64.dll", "Bin/EasyAntiCheat_x64.dll", "web/libcef.dll", "web/libEGL.dll", "lib/xinput1_3.dll",
                     "lib/GFSDK_Aftermath_Lib.x64.dll", "a/both.dll", "b/both.dll"):
            library(self.game / path)
        rows = self.rows()
        self.assertEqual({p for p, r in rows.items() if r["on"]}, {"a/both.dll"})
        for path, words in (("Bin/steam_api64.dll", "Steam choice"), ("Bin/EasyAntiCheat_x64.dll", "Anti-cheat"), ("web/libcef.dll", "web browser"),
                            ("web/libEGL.dll", "web browser"), ("lib/xinput1_3.dll", "its own version"),
                            ("lib/GFSDK_Aftermath_Lib.x64.dll", "graphics cards"), ("b/both.dll", "a/both.dll")):
            self.assertIn(words, rows[path]["why"])
        found = self.find({"Bin/EasyAntiCheat_x64.dll": True, "Bin/steam_api64.dll": True})      # settings cannot bring these back
        self.assertEqual([f["path"] for f in libraries64.included(found, {"bin/easyanticheat_x64.dll": True, "bin/steam_api64.dll": True})], ["a/both.dll"])

    def test_a_games_own_shader_compiler(self):
        # one that a game asks for is included: the app cannot compile HLSL text by itself. One that nothing asks for is not
        self.program(names=["d3dcompiler_47.dll"])
        for path in ("d3dcompiler_47.dll", "web/d3dcompiler_47.dll", "web/d3dcompiler_43.dll", "web/libcef.dll"):
            library(self.game / path)
        self.assertEqual({p for p, r in self.rows().items() if r["on"]}, {"d3dcompiler_47.dll"})

    def test_a_collection_and_a_game_switched_off(self):
        self.collection()
        found = self.find()
        self.assertEqual([p["title"] for p in found["parts"]], ["one", "two"])
        self.assertEqual(found["absent_parts"], ["three"])
        self.assertEqual({f["path"]: f["parts"] for f in found["files"]}, {
            "Bin/talk.dll": [], "one/one.dll": ["one/one.dll"], "one/fx/sound.dll": ["one/one.dll"], "two/two.dll": ["two/two.dll"]})
        self.assertGreater(found["parts"][0]["bytes"], found["parts"][1]["bytes"])
        on = [f["path"] for f in libraries64.included(found, {"one/one.dll": False})]
        self.assertEqual(on, ["Bin/talk.dll", "two/two.dll"])
        command, record = self.built(libraries={"one/one.dll": False})
        self.assertEqual(command[:3], ["Bin/play.exe", "Bin/talk.dll", "two/two.dll"])
        self.assertIn({"path": "one/one.dll", "why": "Switched off"}, record["libraries"]["left_out"])

    def test_known_titles(self):
        self.program(names=["haloreach/haloreach.dll", "halo2/halo2.dll"])
        (self.game / "Bin/play.exe").rename(self.game / "Bin/MCC-Win64-Shipping.exe")
        library(self.game / "haloreach/haloreach.dll")
        found = libraries64.find(self.game, "Bin/MCC-Win64-Shipping.exe", None, self.tmp / "out")
        self.assertEqual(([p["title"] for p in found["parts"]], found["absent_parts"]), (["Halo: Reach"], ["Halo 2"]))

    def test_one_plugin_folder_is_not_a_collection(self):
        self.program(names=["physics/physics.dll"])
        library(self.game / "physics/physics.dll")
        self.assertEqual(self.find()["parts"], [])

    def installer(self, name, content):
        path = self.game / "_CommonRedist" / name
        path.parent.mkdir(exist_ok=True)
        path.write_bytes(b"MZ padding" + cabinet("amd64_" + content.name, content.read_bytes()))

    @unittest.skipUnless(ms_runtime.unpacker(), "needs 7zz")
    def test_microsofts_from_the_games_installer(self):
        self.program(need="concrt140.dll")
        library(self.tmp / "lib/concrt140.dll", "vcruntime140.dll")
        library(self.kit / "vcruntime140.dll")
        self.installer("vc_redist.x64.exe", self.tmp / "lib/concrt140.dll")
        before = {p: p.stat().st_mtime_ns for p in self.game.rglob("*")}
        found = port_setup.scan(self.game, "Bin/play.exe")
        rows = {f["path"]: f["source"] for f in found["libraries"]["files"]}
        self.assertEqual(rows, {"concrt140.dll": "_CommonRedist/vc_redist.x64.exe", "vcruntime140.dll": "DAISY"})
        self.assertEqual(found["runtime"]["needs"], [])
        self.assertEqual({p: p.stat().st_mtime_ns for p in self.game.rglob("*")}, before)
        command, record = self.built(libraries={})
        given = [Path(command[i + 1]) for i, x in enumerate(command) if x == "--runtime-dll"]
        self.assertEqual([p.name for p in given], ["concrt140.dll", "vcruntime140.dll"])
        self.assertEqual(given[0].parent, self.dest / "runtime")
        self.assertEqual(command[:2], ["Bin/play.exe", "--auto"])
        self.assertEqual(record["added"], ["concrt140.dll", "vcruntime140.dll"])
        self.assertNotIn("--runtime-dll", self.built()[0])

    def test_microsofts_that_is_nowhere(self):
        self.program(need="vcruntime140_1.dll")
        found = port_setup.scan(self.game, "Bin/play.exe")
        need = found["runtime"]["needs"][0]
        self.assertEqual((need["name"], need["source"], need["asked_by"]), ("vcruntime140_1.dll", "Microsoft", ["play.exe"]))
        self.assertTrue(need["coming"])
        self.assertIn("x64", need["product"])
        self.assertIn("2019", need["product"])
        dest = port_setup.save(self.dest, self.settings(libraries={}))
        library(self.tmp / "vcruntime140_1.dll")
        self.assertEqual(port_setup.provide(dest, self.tmp / "vcruntime140_1.dll"), ["vcruntime140_1.dll"])
        again = port_setup.scan(self.game, "Bin/play.exe", dest=dest)
        self.assertEqual(again["runtime"]["needs"], [])
        self.assertEqual(again["libraries"]["files"][0]["source"], "vcruntime140_1.dll")

    def test_lacking_and_parts_of_windows(self):
        self.program(need="lost.dll")
        self.assertEqual([n["name"] for n in port_setup.scan(self.game, "Bin/play.exe")["runtime"]["missing"]], ["lost.dll"])
        self.program(need="wldap32.dll")
        self.assertEqual(port_setup.scan(self.game, "Bin/play.exe")["runtime"]["absent"], ["wldap32.dll"])

    def test_the_setting_is_kept_and_checked(self):
        self.program()
        dest = port_setup.save(self.dest, self.settings(libraries={"a/b.dll": False}))
        self.assertEqual(json.loads((dest / "port.json").read_text())["libraries"], {"a/b.dll": False})
        self.assertEqual(port_config.flat(port_config.load(dest)[0])["libraries"], {"a/b.dll": False})
        for bad in ([], {"a": 1}, {"../a.dll": True}, {"--auto": True}, {"/a.dll": True}):
            with self.subTest(bad), self.assertRaises(port_setup.Problem):
                port_setup.checked(self.settings(libraries=bad))

    def test_a_file_set_has_them_too(self):
        """All that a build without a set has: one that asks for something that is not there, and what needs that one."""
        self.program(names=["talk.dll", "broken.dll", "above.dll", "wrong.dll"], need="msvcp140.dll")
        library(self.kit / "msvcp140.dll")
        library(self.game / "x/talk.dll")
        library(self.game / "Bin/broken.dll", "gpu_lib.dll")
        library(self.game / "Bin/above.dll", "broken.dll")
        library(self.game / "Bin/wrong.dll", "talk.dll:missing")    # this can never work
        library(self.game / "Bin/steam_api64.dll")
        dest = port_setup.save(self.dest, self.settings(libraries={}, game_files="blocks"))
        answer = port_setup.variant(dest, {"op": "steam", "value": "game"})
        self.assertEqual(answer["problem"], "")
        plan = answer["plan"]
        self.assertEqual({m["path"] for m in plan["modules"]}, {"Bin/play.exe", "Bin/steam_api64.dll", "Bin/msvcp140.dll", "x/talk.dll", "Bin/broken.dll", "Bin/above.dll"})
        self.assertTrue(any("gpu_lib.dll is not available" in t for t in plan["limits"]))
        self.assertTrue(any("Bin/wrong.dll is left out" in t for t in plan["limits"]))
        self.assertEqual(plan["host"].count("gpu_lib.dll"), 0)
        # the builder checks the plan again, without knowing how it was found
        name, choice = variants64.active(dest)
        view = {variants64.key(p): (p, Path(s)) for p, s in ((m["path"], self.game / m["path"]) for m in plan["modules"]) if s.is_file()}
        view["bin/msvcp140.dll"] = ("Bin/msvcp140.dll", self.kit / "msvcp140.dll")
        again = variants64.resolve(view, name, plan)
        self.assertEqual({**again, "limits": plan["limits"]}, plan)
        # one that the person chose has to be complete
        self.assertIn("Missing dependency gpu_lib.dll", port_setup.variant(dest, {"op": "provider", "value": "guest", "path": "Bin/broken.dll"})["problem"])
        self.assertEqual(answer["files"], {})                                 # the set itself has only the Steam choice
        self.assertFalse((self.game / "Bin/msvcp140.dll").exists())

    def test_optional_checks_share_metadata_and_discard_failed_branches(self):
        self.program()
        files = {"bad.dll": "shared.dll:missing", "lost.dll": "nowhere.dll",
                 "good.dll": "shared.dll", "shared.dll": "", "last.dll": "good.dll"}
        for path, need in files.items():
            library(self.game / path, need)
        choice = dict(exe="Bin/play.exe", steam="none", files={}, choices=dict.fromkeys(files, "guest"))
        view = variants64.inputs(self.dest, self.game, choice)[0]
        reports = []
        with mock.patch.object(variants64, "inspect_pe", wraps=variants64.inspect_pe) as read, \
                mock.patch.object(variants64.game_data, "sha256", wraps=variants64.game_data.sha256) as digest:
            plan = variants64.resolve(view, "Test", choice, added=list(files), progress=lambda *a: reports.append(a))
        self.assertCountEqual([call.args[1] for call in read.call_args_list], [*files, "Bin/play.exe"])
        paths = [m["path"] for m in plan["modules"]]
        self.assertEqual(paths, ["lost.dll", "shared.dll", "good.dll", "last.dll", "Bin/play.exe"])
        self.assertEqual([call.args[0] for call in digest.call_args_list], [self.game / p for p in paths])
        self.assertEqual(set(plan["choices"]), set(paths[:-1]))
        self.assertIn("nowhere.dll is not available", plan["limits"][1])
        self.assertIn("missing export shared.dll!missing", plan["limits"][2])
        self.assertEqual([n for label, n, _ in reports if label == "Checking optional libraries"], list(range(6)))
        self.assertEqual(reports[-1], ("Hashing modules", 5, 5))
        expected = variants64.resolve(view, "Test", dict(choice, automatic=["lost.dll"]), imports_only={"bad.dll"})
        self.assertEqual(plan, dict(expected, choices=plan["choices"], limits=plan["limits"], automatic=plan["automatic"]))

        # A later request sees the changed file even when path and file set have not changed.
        library(self.game / "bad.dll", "shared.dll")
        again = variants64.resolve(view, "Test", choice, added=list(files))
        self.assertIn("bad.dll", again["choices"])
        with self.assertRaisesRegex(port_setup.Problem, "Missing dependency nowhere.dll"):
            variants64.resolve(view, "Test", choice, added=["good.dll"])

    def test_builder_takes_64_bit_libraries_only(self):
        self.program()
        subprocess.run([sys.executable, "-B", str(ROOT / "tests/ios/tiny_dll.py"), "--32", str(self.tmp / "msvcp140.dll")], check=True)
        with mock.patch.object(sys, "argv", ["build_ios.py", str(self.game), str(self.tmp / "o"), "Bin/play.exe", "--auto",
                                             "--runtime-dll", str(self.tmp / "msvcp140.dll")]), \
                contextlib.redirect_stderr(io.StringIO()) as said, self.assertRaises(SystemExit):
            build_ios.main()
        self.assertIn("not a 64-bit DLL", said.getvalue())

    def test_a_port_from_before_is_told_what_to_do(self):
        lines = ["w64: MISSING concrt140.dll!?x@@ called (answered 0, the program goes on)", "pe2: signal 11 at 0x1"]
        port = self.settings()
        self.assertIn("Include the libraries", port_setup.reason(lines, port, {})["advice"])
        self.assertNotIn("Include the libraries", port_setup.reason(lines, port, {"libraries": {"included": []}})["advice"])


if __name__ == "__main__":
    unittest.main()
