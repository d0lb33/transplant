"""The starter of the iPhone and iPad app and its engines (ios/Starter.m, ios/Engine.m), as a small Mac app: which engine runs,
what is refused and why, and going back to the one in the app."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import types
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import build_library  # noqa: E402

IOS = ROOT / "ios"


class EngineUpdate(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.made = Path(tempfile.mkdtemp()).resolve()
        cc = ["clang", "-target", "arm64-apple-macos14.0", "-fobjc-arc", "-fmodules", "-Wall", "-Wextra", "-Werror", f"-I{IOS}", f"-I{ROOT}/runtime"]
        jobs = [subprocess.Popen([*cc, "-g", IOS / "Starter.m", "-framework", "Foundation", "-o", cls.made / "starter"]),
                subprocess.Popen([*cc, "-dynamiclib", "-fvisibility=hidden", "-Wno-main", ROOT / "tests/ios/engine_update.m", *(IOS / n for n in ("Engine.m", "GameSign.m", "game_import.m", "zip_stream.m", "zip_blocks.c")),
                                  "-framework", "Foundation", "-framework", "Security", "-lz", "-lcompression", "-o", cls.made / "engine.dylib"])]
        if any(p.wait() for p in jobs):
            raise SystemExit("It did not compile")

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.made)

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp()).resolve()
        self.addCleanup(shutil.rmtree, self.tmp)
        self.now = self.tmp / "home/Library/Application Support/Engine/Now"
        self.app(1, 100)

    def info(self, number, made, **more):
        return {"CFBundleVersion": str(number), "CFBundleShortVersionString": "1.0", "CFBundleSupportedPlatforms": ["MacOSX"], "MinimumOSVersion": "14.0",
                "TransplantMade": made, "TransplantStarter": 1, "TransplantShell": "abc"} | more

    def app(self, number, made):
        """Installs the app, as another one over it does: the person's files stay."""
        c = self.tmp / "T.app/Contents"
        shutil.rmtree(c, ignore_errors=True)
        for d in ("MacOS", "Frameworks"):
            (c / d).mkdir(parents=True)
        shutil.copy(self.made / "starter", c / "MacOS/T")
        shutil.copy(self.made / "engine.dylib", c / "Frameworks/engine.dylib")
        (c / "Info.plist").write_bytes(plistlib.dumps(self.info(number, made) | {"CFBundleIdentifier": f"local.daisy.enginetest.{os.getpid()}", "CFBundleExecutable": "T"}))

    def package(self, number, made, code=None, **more):
        p = self.tmp / f"{number}-{len(list(self.tmp.iterdir()))}.transplantengine"
        with zipfile.ZipFile(p, "w", zipfile.ZIP_DEFLATED) as z:
            z.writestr("Info.plist", plistlib.dumps(self.info(number, made) | {"TransplantEngine": 1} | more))
            if code is not False:
                z.writestr("engine.dylib", code or (self.made / "engine.dylib").read_bytes())
        return str(p)

    def start(self, *does, code=0):
        r = subprocess.run([self.tmp / "T.app/Contents/MacOS/T", *does], capture_output=True, text=True, timeout=60, env={**os.environ, "CFFIXED_USER_HOME": str(self.tmp / "home")})
        self.assertEqual(r.returncode, code, r.stdout + r.stderr)
        return r.stdout.splitlines()

    def about(self):
        return json.loads(next(line for line in self.start("about") if line.startswith("about "))[6:])

    def test_an_update_runs_from_the_next_start_on(self):
        self.assertEqual(self.start("why", self.package(2, 200), "has"), ["runs 1", "why -", "took it, waits 1", "has 1"])
        self.assertEqual(self.start("check", "lives", "why"), ["runs 2", "why -"])
        self.assertEqual(self.about(), {"build": "2", "made": 200, "starter": 1, "shell": "abc"})
        self.start("lives")
        self.assertEqual(self.start(self.package(3, 300), "about")[1:], ["took it, waits 1", 'about {"build":"2","made":200,"shell":"abc","starter":1}'])     # what runs, not what came
        self.assertEqual(self.start("lives")[0], "runs 3")
        self.assertEqual(sorted(p.name for p in self.now.parent.iterdir()), ["Now"])

    def test_one_that_closes_early_is_left_after_two_starts(self):
        self.start(self.package(2, 200))
        for _ in range(2):
            self.assertEqual(self.start("dies", code=9), ["runs 2"])
        self.assertEqual(self.start("check", "why", "why"), ["runs 1", "why It closed each time it started", "why -"])        # said once
        self.assertEqual(self.about() | {"why": ""}, {"build": "1", "made": 100, "starter": 1, "shell": "abc", "failed": 200, "why": ""})
        self.start(self.package(2, 200), "lives")                       # sent again, it gets another try
        self.assertEqual(self.start("lives"), ["runs 2"])
        self.start("dies", code=9)
        self.start("lives")                                             # a start that worked counts from the beginning
        self.start("dies", code=9)
        self.assertEqual(self.start("lives"), ["runs 2"])

    def test_one_that_does_not_load(self):
        self.start(self.package(2, 200))
        code = self.now / "engine.dylib"
        whole = code.read_bytes()
        for broken in (whole[:len(whole) // 2], b"not code"):
            code.write_bytes(broken)
            lines = self.start("why")
            self.assertEqual(lines[0], "runs 1")
        self.assertFalse((self.now / "Tries").exists())
        (self.now / "Info.plist").write_bytes(b"?")
        self.assertEqual(self.start()[0], "runs 1")

    def test_what_is_refused(self):
        for package, why in ((self.package(2, 200, TransplantStarter=2), "newer Transplant app"), (self.package(2, 200, CFBundleSupportedPlatforms=["iPhoneOS"]), "another kind of device"),
                             (self.package(2, 200, MinimumOSVersion="99.0"), "needs iOS 99.0"), (self.package(2, 200, TransplantEngine=2), "not a complete"),
                             (self.package(2, 200, code=False), "not a complete"), (self.package(2, 100), "as new or newer"), (self.package(2, 200, code=b"x" * 5000), "")):
            line = self.start(package)[1]
            self.assertTrue(line.startswith("refused: "), line)
            self.assertIn(why, line)
        self.assertEqual(self.start(__file__)[1][:9], "refused: ")
        self.assertEqual(list(self.now.parent.iterdir()), [])
        self.start(self.package(2, 200))
        self.start("lives", self.package(3, 300, TransplantStarter=2))  # the one that works stays
        self.assertEqual(self.start("lives"), ["runs 2"])

    def test_a_newer_app_takes_the_place_of_an_update(self):
        self.start(self.package(2, 200))
        self.app(3, 300)
        self.assertEqual(self.start("check", "why"), ["runs 3", "why -"])
        self.assertFalse(self.now.exists())
        self.start(self.package(4, 400))
        self.app(3, 300)                                                # the same app again, as a tool that renews its signature installs it
        self.assertEqual(self.start("check"), ["runs 4"])

    def test_games_are_signed_under_the_name_of_the_app(self):
        """A sideloader signs the engine as a library of its own name, and iOS loads a game only under the app's (errno 1)."""
        c = self.tmp / "T.app/Contents"
        for name, code in (("engine", c / "Frameworks/engine.dylib"), ("local.test.app", c / "MacOS/T")):
            subprocess.run(["codesign", "-f", "-s", "-", "-i", name, code], check=True, capture_output=True)
        self.assertEqual(self.start("app"), ["runs 1", "app local.test.app"])
        self.start(self.package(2, 200))                                # and from an engine that came later
        self.assertEqual(self.start("app", "lives"), ["runs 2", "app local.test.app"])

    def test_signed_again_when_the_signature_is_no_longer_good(self):
        self.start(self.package(2, 200))
        subprocess.run(["codesign", "--remove-signature", self.now / "engine.dylib"], check=True)
        self.assertEqual(self.start("check"), ["runs 1"])
        self.assertEqual(self.start("check", "lives"), ["runs 2"])


class Shell(unittest.TestCase):
    def test_only_what_an_ipa_changes_counts(self):
        args = types.SimpleNamespace(asset_catalog=None, min_ios="18.0", device_shaders=False)
        one = build_library.shell({"CFBundleVersion": "1", "NSBonjourServices": ["a"]}, args)
        self.assertEqual(one, build_library.shell({"NSBonjourServices": ["a"], "CFBundleVersion": "2"}, args))
        self.assertNotEqual(one, build_library.shell({"CFBundleVersion": "1", "NSBonjourServices": ["b"]}, args))


if __name__ == "__main__":
    unittest.main()
