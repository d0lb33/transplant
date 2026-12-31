"""Unit tests for tools/build_ios.py helpers. They need no Xcode and no capstone:
    python3 -m unittest discover -s tests/ios -v
"""
import sandbox  # noqa: F401  first: no test uses a person's folders
import json
import os
import plistlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import struct
import types
import zlib
import unittest

HERE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(HERE, "tools"))
import build_ios  # noqa: E402

PROBE64 = os.path.join(HERE, "tests", "ipados64", "data", "probe64.exe")
LOADER32 = os.path.join(HERE, "tests", "ipados", "data", "loader-test.exe")


class TouchInputTest(unittest.TestCase):
    def test_touch_input_is_opt_in(self):
        with tempfile.TemporaryDirectory() as out:
            for mode in ("xinput", "dinput", "keyboard"):
                opts = {} if mode == "xinput" else {"touch_input": mode}
                path = build_ios.write_info_plist(out, "Probe", "local.daisy.Probe", 0, **opts)
                info = plistlib.loads(Path(path).read_bytes())
                self.assertEqual(info.get("DaisyTouchInput"), None if not opts else mode)

    def test_tap_pointer_is_opt_in(self):
        with tempfile.TemporaryDirectory() as out:
            for value in (0, 2):
                path = build_ios.write_info_plist(out, "Probe", "local.daisy.Probe", 0, tap_pointer=value)
                self.assertEqual(plistlib.loads(Path(path).read_bytes()).get("DaisyTapPointer"), value or None)

    def test_pe64_rejects_pe32_input_before_build(self):
        with tempfile.TemporaryDirectory() as out:
            for mode in ("keyboard", "dinput"):
                r = subprocess.run([sys.executable, "-B", build_ios.__file__, os.path.dirname(PROBE64), out,
                                    os.path.basename(PROBE64), "--touch-input", mode], capture_output=True, text=True)
                self.assertNotEqual(r.returncode, 0)
                self.assertIn("require a PE32 executable", r.stderr)


class CStringTest(unittest.TestCase):
    CASES = ['plain', 'quote " and \\ backslash', "new\nline\ttab", "??=trigraph?", "Café ñ 日本", "", "x64/App.exe"]

    def test_literal_is_ascii(self):
        for s in self.CASES:
            lit = build_ios.c_str(s)
            self.assertTrue(lit.startswith('"') and lit.endswith('"'))
            self.assertTrue(all(0x20 <= ord(c) < 0x7f for c in lit), lit)

    @unittest.skipUnless(shutil.which("cc"), "needs a C compiler")
    def test_compiles_back_to_the_same_bytes(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = os.path.join(tmp, "t.c")
            with open(src, "w") as f:
                f.write("#include <stdio.h>\nint main(void) {\n")
                for s in self.CASES:
                    f.write(f"    fputs({build_ios.c_str(s)}, stdout); putchar(0);\n")
                f.write("    return 0;\n}\n")
            exe = os.path.join(tmp, "t")
            subprocess.run(["cc", "-std=c11", "-Wall", "-Werror", src, "-o", exe], check=True, capture_output=True)
            out = subprocess.run([exe], check=True, capture_output=True).stdout
        self.assertEqual(out.split(b"\0")[:-1], [s.encode("utf-8") for s in self.CASES])


class NamesTest(unittest.TestCase):
    def test_app_names(self):
        for ok in ("MyGame", "My Game", "Game-2_x"):
            self.assertEqual(build_ios.check_name(ok), ok)
        for bad in ("", ".", "..", "a/b", "a:b", "a\nb"):
            with self.assertRaises(SystemExit):
                build_ios.check_name(bad)

    def test_bundle_ids(self):
        for ok in ("local.daisy.MyGame", "com.example.my-game"):
            self.assertEqual(build_ios.check_bundle_id(ok), ok)
        for bad in ("nodots", "local.daisy.My Game", "local..x", 'a.b"c', "local.daisy.Game_1"):
            with self.assertRaises(SystemExit):
                build_ios.check_bundle_id(bad)

    def test_file_stem(self):
        self.assertEqual(build_ios.file_stem("My Game: Deluxe!"), "MyGameDeluxe")
        self.assertEqual(build_ios.file_stem("!!!"), "App")


class ExecutableTest(unittest.TestCase):
    def test_is_pe64(self):
        self.assertTrue(build_ios.is_pe64(PROBE64))
        self.assertFalse(build_ios.is_pe64(LOADER32))
        self.assertFalse(build_ios.is_pe64(__file__))

    def test_a_games_own_shader_compiler_is_translated(self):
        # nothing in the app can compile HLSL text, so skipping the game's copy would leave it without one
        self.assertFalse("d3dcompiler_47.dll".startswith(build_ios.NATIVE64))
        self.assertTrue("api-ms-win-core-file-l1-1-0.dll".startswith(build_ios.NATIVE64))

    def test_find_exe(self):
        with tempfile.TemporaryDirectory() as game:
            for rel in ("Game.exe", "x64/Game.exe", "Redist/Other.exe", "a/b/Deep.exe"):
                os.makedirs(os.path.join(game, os.path.dirname(rel)), exist_ok=True)
                open(os.path.join(game, rel), "wb").close()
            self.assertEqual(build_ios.find_exe(game, "game.exe"), os.path.join(game, "Game.exe"))
            self.assertEqual(build_ios.find_exe(game, "X64\\GAME.EXE"), os.path.join(game, "x64", "Game.exe"))
            self.assertEqual(build_ios.find_exe(game, "deep.exe"), os.path.join(game, "a", "b", "Deep.exe"))
            for missing in ("x86/Game.exe", "Other.exe", "None.exe"):
                with self.assertRaises(SystemExit):
                    build_ios.find_exe(game, missing)


class ResourceTest(unittest.TestCase):
    def test_guest_api(self):
        regs = [("app.exe",), ("Steam_API.dll",)]
        self.assertTrue(build_ios.uses_guest_api(0, regs))
        self.assertFalse(build_ios.uses_guest_api(1, regs))
        self.assertFalse(build_ios.uses_guest_api(0, regs[:1]))

    def test_extra_resources(self):
        self.assertEqual(build_ios.extra_resources(None, None), [])
        with tempfile.TemporaryDirectory() as d:
            lib = Path(d) / "shaders.metallib"
            cat = Path(d) / "Assets.xcassets"
            cat.mkdir()
            lib.write_bytes(b"invalid")
            with self.assertRaises(SystemExit):
                build_ios.extra_resources(lib, None)
            with self.assertRaises(SystemExit):
                build_ios.extra_resources(None, cat)
            lib.write_bytes(b"MTLB")
            (cat / "Contents.json").write_text("{}")
            self.assertEqual(build_ios.extra_resources(lib, cat), [(str(lib), False), (str(cat), False)])
            wrong = lib.rename(lib.with_name("other.metallib"))
            with self.assertRaises(SystemExit):
                build_ios.extra_resources(wrong, None)


class MacLooksTest(unittest.TestCase):
    """The name and the icon of a game's Mac app. The app's own name stays, because the saves go by it."""

    def look(self, title, sdk="maccatalyst", art=True):
        with tempfile.TemporaryDirectory() as t:
            out, art_file = Path(t), Path(t) / "cover.png"
            (out / "none.exe").write_bytes(b"MZ" + bytes(200))
            size = 64
            line = b"\0" + b"\x20\x80\xe0" * size
            part = lambda k, d: struct.pack(">I", len(d)) + k + d + struct.pack(">I", zlib.crc32(k + d))
            art_file.write_bytes(b"\x89PNG\r\n\x1a\n" + part(b"IHDR", struct.pack(">IIBBBBB", size, 2 * size, 8, 2, 0, 0, 0))
                                 + part(b"IDAT", zlib.compress(line * 2 * size)) + part(b"IEND", b""))
            args = types.SimpleNamespace(sdk=sdk, display_name=title, asset_catalog=None, launcher=None, launcher_art=str(art_file) if art else None)
            build_ios.write_info_plist(t, "MadeUp1234", "local.daisy.MadeUp1234", 0, title)
            resources, settings = build_ios.mac_looks(args, t, "MadeUp1234", str(out / "none.exe"))
            build_ios.write_xcodeproj(t, "MadeUp1234", "local.daisy.MadeUp1234", "18.0", "ipad", "", [], resources, None, os.path.join(HERE, "runtime"),
                                      os.path.join(HERE, "ios"), supported_platforms=sdk, sdkroot=sdk, build_settings=settings)
            words = out / "en.lproj/InfoPlist.strings"
            return (build_ios.mac_app(t), plistlib.loads((out / "Info.plist").read_bytes()), plistlib.loads(words.read_bytes()) if words.is_file() else None,
                    (out / "AppIcon.icns").read_bytes()[:4] if (out / "AppIcon.icns").is_file() else None)

    def test_name_and_icon(self):
        app, info, words, icon = self.look("Made Up: The \"Game\"")
        self.assertEqual(app, "Made Up- The Game.app")
        self.assertEqual(words["CFBundleName"], "Made Up: The \"Game\"")
        self.assertEqual((info["CFBundleName"], info["CFBundleIconFile"], icon), ("$(PRODUCT_NAME)", "AppIcon.icns", b"icns"))

    def test_nothing_to_take_an_icon_from(self):
        app, info, words, icon = self.look("Plain", art=False)
        self.assertEqual((app, icon), ("Plain.app", None))
        self.assertNotIn("CFBundleIconFile", info)

    def test_only_on_a_mac(self):
        self.assertEqual(self.look("Plain", sdk="iphoneos")[0::2], (None, None))

    def test_names_a_file_cannot_have(self):
        self.assertEqual([build_ios.shown_name(n) for n in ("A/B", "..", "a  b.", "$(X)", "\u6e38\u620f")], ["A-B", "Game", "a b", "(X)", "\u6e38\u620f"])


class ManifestTest(unittest.TestCase):
    def test_an_added_library_is_not_the_games(self):
        with tempfile.TemporaryDirectory() as tmp:
            game, added = Path(tmp) / "game", Path(tmp) / "runtime" / "vcruntime140_1.dll"
            for f in (game / "bin" / "Game.exe", game / "..odd" / "own.dll", added):
                f.parent.mkdir(parents=True, exist_ok=True)
                f.write_bytes(b"MZ")
            code = build_ios.own_modules([str(game / "bin" / "Game.exe"), str(game / "..odd" / "own.dll"), str(added)], str(game))
            self.assertEqual(code, ["bin/Game.exe", "..odd/own.dll"])
            build_ios.game_data.write_manifest(game, Path(tmp) / "m.plist", "Game", code)      # stops at a file that is not there


class LauncherTest(unittest.TestCase):
    """--launcher: a second program, with its own DLLs, in a library of its own"""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.game = Path(tmp.name).resolve() / "game"
        (self.game / "bin").mkdir(parents=True)
        for name in ("Start.exe", "bin/Game.exe"):
            shutil.copyfile(LOADER32, self.game / name)
        for name in ("a.dll", "bin/a.dll", "bin/b.dll"):
            subprocess.run([sys.executable, "-B", os.path.join(HERE, "tests/ios/tiny_dll.py"), "--32", self.game / name], check=True)

    def test_each_program_has_the_dlls_beside_it(self):
        index = build_ios.daisy_build.lib_index
        self.assertEqual(index(str(self.game))["a.dll"], str(self.game / "a.dll"))
        self.assertEqual(index(str(self.game), str(self.game / "bin"))["a.dll"], str(self.game / "bin/a.dll"))
        self.assertEqual(index(str(self.game), str(self.game))["b.dll"], str(self.game / "bin/b.dll"))

    def test_both_keep_their_own_address(self):
        out = [build_ios.guest_modules(str(self.game), "/out", str(self.game / exe), dlls, ("maccatalyst", ""), "18.0", "", str(near))
               for exe, dlls, near in (("Start.exe", ["a.dll"], self.game), ("bin/Game.exe", ["a.dll", "b.dll"], self.game / "bin"))]
        (ljobs, lregs), (jobs, regs) = out
        self.assertEqual(ljobs[0][2], jobs[0][2])
        self.assertEqual([r[3] for r in lregs + regs], ["Start.exe", "a.dll", "bin/Game.exe", "bin/a.dll", "bin/b.dll"])

    def test_which_programs_can_be_a_launcher(self):
        game, exe = str(self.game), str(self.game / "bin/Game.exe")
        self.assertEqual(build_ios.check_launcher(game, exe, "start.exe"), str(self.game / "Start.exe"))
        with self.assertRaisesRegex(SystemExit, "same file"):
            build_ios.check_launcher(game, exe, "bin/Game.exe")
        shutil.copyfile(PROBE64, self.game / "Wide.exe")
        with self.assertRaisesRegex(SystemExit, "64-bit"):
            build_ios.check_launcher(game, exe, "Wide.exe")
        b = bytearray(Path(LOADER32).read_bytes())
        directory = int.from_bytes(b[0x3c:0x40], "little") + 24 + 96 + 8 * 14
        b[directory:directory + 8] = (0x1000).to_bytes(4, "little") + (72).to_bytes(4, "little")
        from pe2mac.rewrite import PE
        at = PE(LOADER32).off(0x1000)       # its .NET header: no native start function
        b[at:at + 72] = bytes(72)
        (self.game / "Net.exe").write_bytes(b)
        with self.assertRaisesRegex(SystemExit, ".NET"):
            build_ios.check_launcher(game, exe, "Net.exe")

    def test_only_a_build_with_a_launcher_embeds_a_library(self):
        with tempfile.TemporaryDirectory() as out:
            write = lambda name, **kw: Path(build_ios.write_xcodeproj(
                out, name, "local.daisy.T", "18.0", "ipad", "", [], [], None, os.path.join(HERE, "runtime"),
                os.path.join(HERE, "ios"), supported_platforms="maccatalyst", **kw), "project.pbxproj").read_text()
            plain, rights = write("Plain"), Path(out, "Mac.entitlements").read_text()
            self.assertNotIn("PBXCopyFilesBuildPhase", plain)
            self.assertNotIn("disable-library-validation", rights)
            self.assertNotIn("network.server", rights)
            both = write("Both", embedded=[os.path.join(out, "launcher", build_ios.LAUNCHER_LIB)])
            self.assertIn("dstSubfolderSpec = 10;", both)
            self.assertIn("CodeSignOnCopy", both)
            self.assertIn("disable-library-validation", Path(out, "Mac.entitlements").read_text())

    def test_a_project_in_a_folder_of_any_name(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = os.path.join(tmp, "Wars 40,000 of Bob's")
            os.makedirs(os.path.join(out, "AppIcon.icon"))
            lib = os.path.join(out, "libGuest.a")
            text = Path(build_ios.write_xcodeproj(out, "Any", "local.daisy.T", "18.0", "ipad", "", [], [(os.path.join(out, "AppIcon.icon"), False)], lib,
                                                  os.path.join(HERE, "runtime"), os.path.join(HERE, "ios")), "project.pbxproj")
            read = json.loads(subprocess.run(["plutil", "-convert", "json", "-o", "-", text], capture_output=True, check=True).stdout)["objects"].values()
        found = [o["buildSettings"] for o in read if o["isa"] == "XCBuildConfiguration" and "OTHER_LDFLAGS" in o["buildSettings"]]
        self.assertTrue(found)
        for s in found:         # Xcode puts the folder in for $(SRCROOT) and then splits at spaces, but not in quotes
            for one in s["HEADER_SEARCH_PATHS"] + s["LIBRARY_SEARCH_PATHS"] + s["OTHER_LDFLAGS"]:
                if "$(SRCROOT)" in one:
                    self.assertRegex(one, r'^"[^"]*"$')
            self.assertFalse([f for f in s["OTHER_LDFLAGS"] if "," in f and "SRCROOT" in f], "a comma ends an option of -Wl")
            self.assertLessEqual(set(build_ios.buildcache.LINK_GUEST), {f.strip('"') for f in s["OTHER_LDFLAGS"]}, "returns of a game must stay near")
        self.assertEqual([o["lastKnownFileType"] for o in read if o.get("name") == "AppIcon.icon"], ["folder.iconcomposer.icon"])

    def test_only_a_mac_app_of_a_networked_game_may_listen(self):
        with tempfile.TemporaryDirectory() as out:
            build_ios.write_xcodeproj(out, "Net", "local.daisy.T", "18.0", "ipad", "", [], [], None, os.path.join(HERE, "runtime"),
                                      os.path.join(HERE, "ios"), supported_platforms="maccatalyst", listens=True)
            self.assertIn("com.apple.security.network.server", Path(out, "Mac.entitlements").read_text())
            net, old, none = (Path(out, n) for n in ("net.dll", "old.dll", "none.dll"))
            net.write_bytes(b"MZ\0WS2_32.dll\0")
            old.write_bytes(b"MZ\0wsock32.dll\0")
            none.write_bytes(b"MZ\0kernel32.dll\0")
            self.assertEqual([build_ios.names_dll([none, f], build_ios.WINSOCK) for f in (net, old, none)], [True, True, False])

    def test_the_launcher_has_the_runtime_and_not_the_app(self):
        names = [os.path.basename(p) for p, _ in build_ios.launcher_sources()]
        self.assertEqual(len(names), len(set(names)))
        for n in ("loader.c", "k32_core.c", "glue.c", "GuestLauncher.m", "GuestRun.m", "user32_uikit.m"):
            self.assertIn(n, names)
        for n in ("AppHost.m", "Diagnostics.m", "PerfMonitor.m", "steam_ios.m"):
            self.assertNotIn(n, names)
        self.assertNotIn("GuestLauncher.m", [os.path.basename(p) for p, _ in build_ios.host32(False)])


if __name__ == "__main__":
    unittest.main()
