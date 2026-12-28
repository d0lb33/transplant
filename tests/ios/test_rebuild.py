"""tools/rebuild_ios.py: where an added DLL goes. The whole tool is covered by rebuild.sh."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(HERE / "tools"), str(HERE)]
try:
    import capstone  # noqa: F401
    import rebuild_ios as r
except ImportError:
    r = None


@unittest.skipUnless(r, "needs Capstone")
class Add(unittest.TestCase):
    ORDER = [("unity.dll", {"kernel32.dll", "plug.dll"}), ("base.dll", set()), ("game.dll", {"base.dll"}), ("game.exe", {"unity.dll"})]

    def test_load_order(self):
        self.assertEqual(r.load_position("new.dll", {"kernel32.dll"}, self.ORDER), 3)   # last, before the program
        self.assertEqual(r.load_position("plug.dll", set(), self.ORDER), 0)             # before the module that needs it
        self.assertEqual(r.load_position("new.dll", {"game.dll"}, self.ORDER), 3)
        with self.assertRaises(SystemExit):
            r.load_position("plug.dll", {"game.dll"}, self.ORDER)

    def test_address(self):
        mods = [(0x716A000000, 0x1BB1000), (0x717C000000, 0xA5000), (0x140000000, 0x5000)]
        at = r.free_base(0x80000, mods, "iphoneos")
        self.assertTrue(r.build_ios.DEVICE_FLOOR64 <= at and at + 0x80000 <= 0x716A000000 and at % 0x1000000 == 0, hex(at))
        with self.assertRaises(SystemExit):
            r.free_base(6 << 30, mods, "iphoneos")
        with self.assertRaises(SystemExit):
            r.free_base(0x80000, [(0x7041000000, 0x1000)], "iphoneos")
        self.assertGreaterEqual(r.free_base(0x80000, [(1 << 40, 0x2345678)], "iphonesimulator"), (1 << 40) + 0x2345678)

    def test_imports_of_a_translated_image(self):
        with tempfile.TemporaryDirectory() as t:
            subprocess.run([sys.executable, HERE / "tests/ios/tiny_dll.py", Path(t) / "b.dll", "a.dll"], check=True)
            pe = r.pe64.PE64(str(Path(t) / "b.dll"))
            self.assertEqual(r.imported(pe.img[:pe.size]), {"a.dll"})


@unittest.skipUnless(r, "needs Capstone")
class Refresh(unittest.TestCase):
    def make(self, t, host, defines, thunks=()):
        """A project whose ios/ files are `host`, and whose w64_thk/ files are `thunks`."""
        b, out, ios = r.build_ios, Path(t), HERE / "ios"
        (out / "GameFiles.plist").write_text("")
        with mock.patch.object(b, "HOST_DEFINES", defines):
            b.write_xcodeproj(str(out), "Game", "local.game", "18.0", "universal", None,
                              [(str(out / "cfg.c"), "")] + [(str(ios / n), f) for n, f in host] + [(str(out / "w64_thk" / n), f) for n, f in thunks], [(str(out / "GameFiles.plist"), False)],
                              None, str(HERE / "runtime"), str(ios), supported_platforms="iphoneos", sdkroot="iphoneos")
        return out / "Game.xcodeproj/project.pbxproj"

    def lists(self, pbx):
        """What Xcode reads from it: compiled files with their flags, resources, and the defines."""
        p = json.loads(subprocess.run(["plutil", "-convert", "json", "-o", "-", pbx], check=True, capture_output=True).stdout)["objects"]
        phase = lambda kind: [p[f] for o in p.values() if o["isa"] == kind for f in o["files"]]
        name = lambda f: Path(p[f["fileRef"]]["path"]).name
        groups = [Path(p[c]["path"]).name for o in p.values() if o["isa"] == "PBXGroup" for c in o["children"] if p[c]["isa"] == "PBXFileReference"]
        return ({name(f): f.get("settings", {}).get("COMPILER_FLAGS", "") for f in phase("PBXSourcesBuildPhase")},
                sorted(map(name, phase("PBXResourcesBuildPhase"))), sorted(groups),
                [set(o["buildSettings"]["GCC_PREPROCESSOR_DEFINITIONS"]) for o in p.values() if "GCC_PREPROCESSOR_DEFINITIONS" in o.get("buildSettings", {})])

    @unittest.skipUnless(sys.platform == "darwin", "needs plutil")
    def test_older_project(self):
        b = r.build_ios
        new = ("zip_stream.m", "zip_blocks.c", "GameSource.m", "Launcher.m")
        old = [x for x in b.HOST64 if x[0] not in new] + [("ImportUI.m", "")]
        with tempfile.TemporaryDirectory() as t, tempfile.TemporaryDirectory() as u:
            pbx, fresh = self.make(t, old, [d for d in b.HOST_DEFINES if "ZIP" not in d]), self.make(u, b.HOST64, b.HOST_DEFINES)
            self.assertNotEqual(self.lists(pbx), self.lists(fresh))
            r.refresh(Path(t).resolve())
            self.assertEqual(self.lists(pbx), self.lists(fresh))
            same = pbx.read_text()
            r.refresh(Path(t).resolve())
            self.assertEqual(pbx.read_text(), same)
            for kind in ("png", "jpg"):                                      # a new cover takes the place of the old one
                art = Path(u) / f"cover.{kind}"
                art.write_bytes(b"image")
                r.refresh(Path(t).resolve(), art)
                self.assertEqual(self.lists(pbx)[1], ["GameFiles.plist", f"LauncherArt.{kind}"])

    @unittest.skipUnless(sys.platform == "darwin", "needs plutil")
    def test_new_runtime_file(self):
        """A 64-bit project gets the runtime files that w64/ has now, and loses the ones it no longer has."""
        b = r.build_ios
        now = [(f"{Path(f).stem}.a64{Path(f).suffix}", "-fno-objc-arc -w" if f.endswith(".m") else "-w") for f in r.runtime64()]
        old = [x for x in now if x[0] not in ("engines.a64.c", "more.a64.m")] + [("removed.a64.c", "-w")]
        with tempfile.TemporaryDirectory() as t, tempfile.TemporaryDirectory() as u:
            pbx, fresh = self.make(t, b.HOST64, b.HOST_DEFINES, old), self.make(u, b.HOST64, b.HOST_DEFINES, now)
            self.assertNotEqual(self.lists(pbx), self.lists(fresh))
            r.refresh(Path(t).resolve())
            self.assertEqual(self.lists(pbx), self.lists(fresh))
            same = pbx.read_text()
            r.refresh(Path(t).resolve())
            self.assertEqual(pbx.read_text(), same)


if __name__ == "__main__":
    unittest.main()
