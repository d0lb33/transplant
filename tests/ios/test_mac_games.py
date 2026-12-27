"""Mac games: what a person drops, the settings, the package, and the parts of the Mac library that can be checked on a Mac."""
import importlib.util
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).parent / "mac_kit"
sys.path.insert(0, str(ROOT / "tools"))
import mac_image
import mac_port
import port_setup

MAC = sys.platform == "darwin" and platform.machine() == "arm64"


def clang(*args):
    subprocess.run(["xcrun", "clang", "-w", "-mmacosx-version-min=11.0", *map(str, args)], check=True)


@unittest.skipUnless(MAC, "needs Apple silicon and Xcode")
class MacGames(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        cls.made = Path(temp.name).resolve() / "Probe.app"
        run, libraries = cls.made / "Contents/MacOS", cls.made / "Contents/Frameworks"
        run.mkdir(parents=True)
        libraries.mkdir()
        clang("-arch", "arm64", "-arch", "x86_64", "-dynamiclib", HERE / "helper.c", "-install_name", "@rpath/libhelper.1.dylib", "-o", libraries / "libhelper.1.dylib")
        (libraries / "libhelper.dylib").symlink_to("libhelper.1.dylib")
        clang("-arch", "arm64", "-arch", "x86_64", "-fobjc-arc", HERE / "game.m", libraries / "libhelper.1.dylib", "-framework", "Cocoa", "-framework", "Carbon",
              "-Wl,-rpath,@executable_path/../Frameworks", "-o", run / "probe")
        (cls.made / "Contents/PlugIns").mkdir()
        clang("-arch", "arm64", "-bundle", HERE / "helper.c", "-o", cls.made / "Contents/PlugIns/extra.so")
        (cls.made / "Contents/Resources").mkdir()
        (cls.made / "Contents/Resources/level.txt").write_text("level")
        (cls.made / "Contents/Info.plist").write_bytes(plistlib.dumps(dict(
            CFBundleExecutable="probe", CFBundleName="Probe", CFBundleIdentifier="local.transplant.test.probe", CFBundleShortVersionString="1.2")))

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.games = self.root / "games"
        self.app = self.root / "in/Probe.app"
        shutil.copytree(self.made, self.app, symlinks=True)
        swap = patch.dict(os.environ, TRANSPLANT_GAMES=str(self.games))
        swap.start()
        self.addCleanup(swap.stop)

    def save(self, **more):
        scan = port_setup.scan(self.app)
        port = {k: scan[k] for k in ("folder", "exe", "title", "bits", "mac_profile")}
        port.update(scan["suggested"], files=[], steam_app_id=0, game_files="inside", **more)
        dest = port_setup.port_folder(scan["folder"], scan["title"])
        port_setup.save(dest, port, scan)
        return dest, port

    def test_every_way_to_drop_it(self):
        subprocess.run(["ditto", "-c", "-k", "--keepParent", self.app, self.root / "Probe.zip"], check=True)
        disk = self.root / "disk"
        shutil.copytree(self.app, disk / "Probe.app", symlinks=True)
        (disk / "Applications").symlink_to("/Applications")
        subprocess.run(["hdiutil", "create", "-quiet", "-srcfolder", disk, self.root / "Probe.dmg"], check=True)
        for path in (self.app, self.app.parent, self.app / "Contents/MacOS/probe", self.root / "Probe.zip", self.root / "Probe.dmg"):
            with self.subTest(path=path.name):
                found = port_setup.scan(path)
                self.assertEqual((found["title"], found["exe"], found["mac_profile"], found["stop"], found["bits"]), ("Probe", "Contents/MacOS/probe", "generic", "", 64))
                self.assertEqual(port_setup.port_folder(found["folder"], found["title"]), self.games / "probe/work/app")
                self.assertTrue((Path(found["folder"]) / "Contents/Frameworks/libhelper.dylib").is_symlink())
        self.assertNotIn(str(self.root), subprocess.check_output(["mount"], text=True))
        self.assertFalse([p for p in self.games.rglob("*") if p.is_symlink() and not p.resolve().is_relative_to(self.games)])

    def test_what_is_not_a_mac_game(self):
        windows = self.root / "windows"
        windows.mkdir()
        (windows / "Game.EXE").touch()
        shutil.copytree(self.app, windows / "Tool.app", symlinks=True)
        self.assertIsNone(mac_port.scan(windows))
        (self.root / "bad.zip").write_bytes(b"nothing")
        with zipfile.ZipFile(self.root / "out.zip", "w") as z:
            z.writestr("../Probe.app/x", "x")
        for name, why in (("bad.zip", "not a ZIP"), ("out.zip", "outside its folder")):
            with self.assertRaisesRegex(SystemExit, why):
                mac_port.scan(self.root / name, self.games)
        self.assertFalse((self.root / "Probe.app").exists())
        shutil.copytree(self.app, self.app.parent / "Other.app", symlinks=True)
        with self.assertRaisesRegex(SystemExit, "more than one"):
            port_setup.scan(self.app.parent)

    def test_what_cannot_run_is_said(self):
        for name, words in (("libmonobdwgc-2.0.dylib", "Mono"), ("libjvm.dylib", "Java")):
            shutil.copy(self.app / "Contents/Frameworks/libhelper.1.dylib", self.app / "Contents/Frameworks" / name)
            self.assertIn(words, port_setup.scan(self.app)["stop"])
            (self.app / "Contents/Frameworks" / name).unlink()
        clang("-arch", "x86_64", HERE / "helper.c", "-Dhelper=main", "-o", self.app / "Contents/MacOS/probe")
        found = port_setup.scan(self.app)
        self.assertEqual(found["mac_arch"], "x86_64")
        self.assertIn("Intel", found["stop"])

    def test_settings(self):
        dest, port = self.save()
        config, sets = port_setup.config.load(dest)
        self.assertEqual(config["architecture"], "mac-arm64")
        self.assertEqual(port_setup.config.flat(config), port)
        port_setup.save(dest, dict(port, launch='-window "two words"'))
        self.assertEqual(json.loads((dest / "port.json").read_text())["launch"], '-window "two words"')
        with self.assertRaises(SystemExit):
            port_setup.build(dest, "iphone")
        with self.assertRaises(SystemExit):
            port_setup.save(dest, dict(port, game_files="blocks"))

    def test_presets(self):
        for name, spec in mac_port.presets().items():
            with self.subTest(preset=name):
                self.assertEqual(mac_port.preset_for(spec.get("bundle", ""), spec.get("program", "x"))[0], name)
        folder = self.root / "presets"
        folder.mkdir()
        (folder / "probe.json").write_text(json.dumps(dict(title="The Probe", bundle="local.transplant.test.probe", arguments=["-fast"], environment={"PROBE_LEVEL": "2"})))
        self.addCleanup(mac_port.presets.cache_clear)
        with patch.object(mac_port, "PRESETS", folder):
            mac_port.presets.cache_clear()
            found = port_setup.scan(self.app)
            self.assertEqual((found["preset"], found["title"], found["suggested"]["launch"]), ("probe", "The Probe", "-fast"))
            for bad in ({"environment": {"DYLD_INSERT_LIBRARIES": "x"}}, {"environment": {"HOME": "/"}}, {"script": "rm"}, {"arguments": [1]}):
                (folder / "probe.json").write_text(json.dumps(dict(title="P", bundle="b", **bad)))
                mac_port.presets.cache_clear()
                with self.assertRaisesRegex(SystemExit, "not a usable preset"):
                    mac_port.presets()

    @unittest.skipUnless(importlib.util.find_spec("capstone"), "library tools require Capstone")
    def test_package(self):
        before = {p: p.read_bytes() for p in self.app.rglob("*") if p.is_file()}
        dest, _ = self.save()
        for sdk in ("iphoneos", "iphonesimulator"):
            with self.subTest(sdk=sdk), patch.dict(os.environ, TRANSPLANT_LIBRARY_SDK=sdk):
                port_setup.build(dest, "library")
                result = json.loads((dest / "done-library.json").read_bytes())
                self.assertTrue(result["package_version"].endswith("-mac2"))
                with zipfile.ZipFile(result["package"]) as z:
                    info = plistlib.loads(z.read("Info.plist"))
                    game = "Mac/Probe.app/Contents/"
                    self.assertEqual(set(z.namelist()), {"Info.plist", "game.dylib", game + "MacOS/probe", game + "Info.plist",
                                                         game + "Frameworks/libhelper.1.dylib", game + "PlugIns/extra.so", game + "Resources/level.txt"})
                    self.assertEqual((info["TransplantSDK"], info["CFBundleIdentifier"], info["TransplantProgram"]), (sdk, "local.transplant.test.probe", game + "MacOS/probe"))
                    self.assertEqual(set(info["TransplantCode"]), {"game.dylib", game + "MacOS/probe", game + "Frameworks/libhelper.1.dylib", game + "PlugIns/extra.so"})
                    self.assertEqual(info["TransplantLinks"], {game + "Frameworks/libhelper.dylib": "libhelper.1.dylib"})
                    out = self.root / sdk
                    z.extractall(out)
                for name in info["TransplantCode"]:
                    image = mac_image.Image(out / name)
                    self.assertEqual((image.kind, image.platform), (mac_image.BUNDLE if name.endswith(".so") else mac_image.DYLIB, 7 if sdk == "iphonesimulator" else 2))
                    for library, _ in image.links:      # the game reaches only its own files and what iOS has
                        self.assertRegex(library, r"^(@|/usr/lib/|/System/Library/)")
                        self.assertNotRegex(library, r"Cocoa|AppKit|Carbon")
                    signature = subprocess.run(["codesign", "-dv", out / name], capture_output=True, text=True)
                    self.assertIn("not signed", signature.stderr)
        self.assertEqual(before, {p: p.read_bytes() for p in self.app.rglob("*") if p.is_file()})
        (self.app / "Contents/Frameworks/libhelper.1.dylib").unlink()
        kept = Path(result["package"]).read_bytes()
        with self.assertRaisesRegex(SystemExit, "libhelper"):
            port_setup.build(dest, "library")
        self.assertEqual(Path(result["package"]).read_bytes(), kept)

    def test_compressed_textures(self):
        """Blocks.c against this Mac's GPU, on random blocks. BC7 has one right answer. For the others GPUs may round."""
        kit = ROOT / "macios/kit"
        clang("-fobjc-arc", "-O2", "-I", kit, HERE / "blocks.m", kit / "Blocks.c", "-framework", "Metal", "-framework", "Foundation", "-framework", "CoreGraphics", "-o", self.root / "blocks")
        said = subprocess.check_output([self.root / "blocks"], text=True)
        if said.startswith("skip"):
            self.skipTest("this GPU has no BC textures")
        worst = {int(k): float(v) for k, v in re.findall(r"^\D*(\d+)\D+([\d.]+)", said, re.M)}
        self.assertEqual(set(worst), {1, 2, 3, 4, 5, 7, 14, 15}, said)
        self.assertEqual(worst[7], 0)
        self.assertLess(max(worst.values()), 3)


if __name__ == "__main__":
    unittest.main()
