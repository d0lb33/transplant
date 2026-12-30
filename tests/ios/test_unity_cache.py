"""Automatic Unity Mono builds with synthetic players and a stand-in compiler."""
import sandbox  # noqa: F401  first: keep caches and projects in the test folder
import hashlib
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

import build_ios
import port_setup
import rebuild_ios
import unity_cache
import variants64


class AutomaticUnity(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.exe = self.root / "Player Two.exe"
        self.project = self.root / "Mac App"
        self.managed = self.root / "Player Two_Data/Managed"
        self.managed.mkdir(parents=True)
        self.dll = self.managed / "A plugin.dll"
        self.dll.write_bytes(b"first")
        (self.managed / "mscorlib.dll").write_bytes(b"corlib")
        (self.managed.parent / "globalgamemanagers").write_bytes(b"\0" + b"2022.3.2f1\0")
        (self.root / "Another.exe").touch()
        (self.root / "Another_Data").mkdir()
        runtime = self.root / "MonoBleedingEdge/EmbedRuntime/mono-2.0-bdwgc.dll"
        runtime.parent.mkdir(parents=True)
        runtime.touch()
        self.player(0x8664)
        self.env = {"UNITY_MONO_PATCHES": str(self.root / "patches")}
        self.cache = self.root / "cache"
        self.compiler = mock.Mock(side_effect=self.compile)
        self.xcode = mock.Mock(return_value="SDK 1")
        for patch in (mock.patch.dict(os.environ, DAISY_BUILD_CACHE=str(self.cache)),
                      mock.patch.object(unity_cache.places, "cache", return_value=self.root / "tools"),
                      mock.patch.object(unity_cache.subprocess, "check_output", self.xcode),
                      mock.patch.object(unity_cache, "compile_images", self.compiler)):
            patch.start()
            self.addCleanup(patch.stop)

    def player(self, machine):
        data = bytearray(512)
        data[:2] = b"MZ"
        struct.pack_into("<I", data, 60, 128)
        struct.pack_into("<4sH", data, 128, b"PE\0\0", machine)
        self.exe.write_bytes(data)

    def compile(self, exe, cache, folder, branch, env, step, count):
        self.assertEqual(Path(exe), self.exe)
        self.assertEqual(branch, "unity-2022.3-mbe")
        self.assertEqual(count, 2)
        shutil.copytree(self.managed, folder / "managed")
        runtime = folder / "runtime/libmono-2.0.dylib"
        runtime.parent.mkdir()
        runtime.write_bytes(b"runtime")
        files = [runtime]
        for dll in self.managed.glob("*.dll"):
            image = folder / "managed" / (dll.name + ".dylib")
            image.write_bytes(b"image " + dll.read_bytes())
            files.append(image)
        (folder / "skipped.txt").touch()
        lines = ["unity 2022.3.2f1", "arches arm64", "noexec --enable-minimal=jit,interpreter"]
        lines.extend(f"{hashlib.sha256(f.read_bytes()).hexdigest()}  {f.relative_to(folder)}" for f in files)
        (folder / "manifest.txt").write_text("\n".join(lines))

    def build(self, out=None, sdk="maccatalyst", providers=False):
        return build_ios.unity_for_mac(str(self.exe), out or self.project, sdk, providers, self.env)

    def test_selected_player_and_reuse(self):
        images = self.build()
        self.assertEqual(len(images), 3)
        self.assertEqual(images, self.build())
        self.assertEqual(Path(self.build(self.root / "other")[1]).read_bytes(), b"image first")
        Path(images[1]).write_bytes(b"damaged")
        self.assertEqual(Path(self.build()[1]).read_bytes(), b"image first")
        self.compiler.assert_called_once()
        entry = next((self.cache / unity_cache.KIND).iterdir())
        (entry / "0.gz").unlink()
        self.build(self.root / "third")
        self.assertEqual(self.compiler.call_count, 2)

    def test_rebuild_when_inputs_change(self):
        self.build()
        self.dll.write_bytes(b"second")
        self.assertEqual(Path(self.build()[1]).read_bytes(), b"image second")
        patches = Path(self.env["UNITY_MONO_PATCHES"]) / "unity-2022.3-mbe"
        patches.mkdir(parents=True)
        (patches / "change.patch").write_text("changed")
        self.build()
        self.xcode.return_value = "SDK 2"
        self.build()
        self.assertEqual(self.compiler.call_count, 4)

    def test_failure_preserves_project(self):
        old = Path(self.build()[1])
        self.dll.write_bytes(b"new")
        self.compiler.side_effect = SystemExit("compiler failed")
        with self.assertRaisesRegex(SystemExit, "compiler failed"):
            self.build()
        self.assertEqual(old.read_bytes(), b"image first")
        self.assertFalse(list(old.parents[2].glob(".aot-*")))

    def test_mid_build_change_is_never_reused(self):
        def changed(*args):
            self.compile(*args)
            self.dll.write_bytes(b"changed while compiling")
            (args[2] / "managed" / self.dll.name).write_bytes(self.dll.read_bytes())

        self.compiler.side_effect = changed
        with self.assertRaisesRegex(SystemExit, "inputs changed"):
            self.build()
        self.assertFalse((self.project / "unity64/images").exists())
        self.assertFalse((self.cache / unity_cache.KIND).exists())

    def test_manual_project_does_not_adopt_leftover_cache(self):
        self.build()
        (self.project / "unity64/unity_gen.json").write_text("{}")
        project = self.project / "Game.xcodeproj"
        project.mkdir()
        (project / "project.pbxproj").write_text("path = manual/runtime/libmono-2.0.dylib;")
        with mock.patch.dict(os.environ, DAISY_UNITY_AOT=""), mock.patch.object(build_ios, "unity_for_mac") as prepare:
            rebuild_ios.unity_thunks(self.project, {}, None, None)
            prepare.assert_not_called()

    def test_other_routes(self):
        self.assertEqual(self.build(sdk="iphoneos"), [])
        self.player(0x14c)
        self.assertEqual(self.build(), [])
        self.player(0x8664)
        il2cpp = self.root / "GameAssembly.dll"
        il2cpp.touch()
        self.assertEqual(self.build(), [])
        il2cpp.unlink()
        self.exe = self.root / "Launcher.exe"
        self.assertEqual(self.build(), [])
        self.compiler.assert_not_called()

    def test_switch_providers(self):
        mono = "MonoBleedingEdge/EmbedRuntime/mono-2.0-bdwgc.dll"
        plugin = "Player Two_Data/Plugins/render.dll"
        extra = "Player Two_Data/Plugins/sound.dll"

        def dll(path, *needs):
            path.parent.mkdir(parents=True, exist_ok=True)
            subprocess.run([sys.executable, "-B", str(Path(__file__).with_name("tiny_dll.py")), path, *needs], check=True)
        dll(self.root / "UnityPlayer.dll")
        dll(self.root / "steam_api64.dll")
        dll(self.root / mono)
        dll(self.root / plugin, "missing-backend.dll")
        dll(self.root / extra)
        dll(self.exe, "UnityPlayer.dll")
        pe = bytearray(self.exe.read_bytes())
        pe[64 + 23] &= ~0x20  # clear IMAGE_FILE_DLL
        self.exe.write_bytes(pe)
        rows = [dict(name=Path(p).name, path=p, product="", auto=False, late=p != mono)
                for p in (mono, plugin, extra)]
        def selection(mode, **kwargs):
            choice = dict(exe=self.exe.name, steam=mode, files={}, choices={})
            choice.update(kwargs)
            with mock.patch.object(port_setup, "libraries_of", return_value=({}, rows)):
                return port_setup.with_libraries(self.project, self.root, choice, {})[0]

        paths = [self.exe.name, "UnityPlayer.dll", "steam_api64.dll", mono, plugin, extra]
        view = {p.lower(): (p, self.root / p) for p in paths}
        for i, mode in enumerate(("account", "none", "game", "none", "account")):
            directory = self.root / str(i)
            choice = selection(mode)
            plan = variants64.resolve(view, "Test", choice)
            expected = [mono, "UnityPlayer.dll", plugin, extra] + (["steam_api64.dll"] if mode == "game" else [])
            self.assertEqual([m["path"] for m in plan["modules"]], expected + [self.exe.name])
            self.assertEqual("steam_api64.dll" in plan["host"], mode != "game")
            self.assertIn("missing-backend.dll", " ".join(plan["limits"]))
            self.assertEqual(variants64.resolve(view, "Test", plan), plan)
            explicit = selection(mode, choices={plugin.lower(): "guest"})
            with self.assertRaisesRegex(variants64.Problem, "Missing dependency missing-backend"):
                variants64.resolve(view, "Test", explicit)
            preview = self.root / "selection.json"
            preview.write_text(json.dumps(plan))
            self.assertEqual(len(self.build(directory, providers=preview)), 3)
            self.assertEqual(len(self.build(directory, providers=plan)), 3)
        dll(self.root / "replacement.dll")
        swapped = selection("account", files={plugin: hashlib.sha256((self.root / "replacement.dll").read_bytes()).hexdigest()})
        other = {**view, plugin.lower(): (plugin, self.root / "replacement.dll")}
        changed = variants64.resolve(other, "Test", swapped)
        self.assertEqual([m["path"] for m in changed["modules"]], expected + [self.exe.name])
        self.assertTrue(changed["modules"][2]["supplied"])
        self.assertNotEqual(changed["modules"][2]["sha256"], plan["modules"][2]["sha256"])
        self.build(directory, providers=changed)
        self.compiler.assert_called_once()
        self.dll.write_bytes(b"replacement")
        self.build(directory, providers=plan)
        self.assertEqual(self.compiler.call_count, 2)

    def test_reject_interpreter(self):
        self.build()
        images = self.project / "unity64/images"
        manifest = images / "manifest.txt"
        manifest.write_text(manifest.read_text().replace("jit,interpreter", "jit"))
        self.env["DAISY_UNITY_AOT"] = str(images)
        with self.assertRaisesRegex(SystemExit, "without JIT or interpreter"):
            self.build(providers={"files": {"audio.dll": "hash"}})

    def test_conflict_and_override(self):
        for plan in ({"choices": {"Bin/Mono.dll": "guest"}}, {"absent": ["MONO-2.0-SGEN.DLL"]},
                     {"files": {"Sub/mono-2.0-bdwgc.dll": "digest"}}, {"host": ["mono_bridge.dll"]}):
            with self.assertRaisesRegex(SystemExit, "native Mono bridge"):
                self.build(providers=plan)
        self.compiler.assert_not_called()
        images = self.build()
        self.env["DAISY_UNITY_AOT"] = str(self.project / "unity64/images")
        self.assertEqual(self.build(self.root / "manual", providers={"files": {"audio.dll": "hash"}}), images)
        with self.assertRaisesRegex(SystemExit, "native Mono bridge"):
            self.build(providers={"choices": {"mono.dll": "guest"}})
        with self.assertRaisesRegex(SystemExit, "Mac build"):
            self.build(sdk="iphoneos")
        self.dll.write_bytes(b"changed")
        with self.assertRaisesRegex(SystemExit, "assembly changed"):
            self.build()

    def test_progress(self):
        progress = port_setup.Progress(self.project, 1, False)
        with mock.patch.object(port_setup, "say") as say, mock.patch.object(port_setup, "bar") as bar:
            progress.step("@S mono 0 1")
            progress.step("@S unity 1 2")
            self.assertIn("Mono", say.call_args.args[2])
            self.assertEqual(bar.call_args.args[2:], (1, 2, "assemblies"))
