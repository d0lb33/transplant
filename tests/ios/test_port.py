"""Fast checks for the portable parts of iOS builds. See ports.sh for real SDK builds."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from contextlib import redirect_stderr
from io import StringIO
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import build_ios
import package_ios


class PortTest(unittest.TestCase):
    def test_sdk(self):
        for sdk, xcrun, suffix in [("iphoneos", "iphoneos", ""), ("iphonesimulator", "iphonesimulator", "-simulator"),
                                   ("maccatalyst", "macosx", "-macabi")]:
            cmd = build_ios._ios_cc((sdk, "/SDK Root"), "18.0")
            self.assertEqual(cmd[cmd.index("--sdk") + 1], xcrun)
            self.assertEqual(cmd[cmd.index("-target") + 1], "arm64-apple-ios18.0" + suffix)
            self.assertEqual(cmd[cmd.index("-isysroot") + 1], "/SDK Root")

    def test_reject_before_build(self):
        with tempfile.TemporaryDirectory() as tmp:
            game = Path(tmp) / "Game"
            out = Path(tmp) / "Out"
            game.mkdir()
            for args in [["--ipa", "test.ipa", "--sdk", "iphonesimulator"], ["--ipa", "test.ipa", "--sdk", "maccatalyst"],
                         ["--build-number", "0"], ["--app-version", "beta"], ["--sdk", "both", "--shader-library", "shaders.metallib"],
                         ["--ipa", str(game / "game.ipa")], ["--shader-library", "a", "--shader-recipes", "b"]]:
                argv = ["build_ios.py", str(game), str(out), "test.exe", *args]
                with patch.object(sys, "argv", argv), redirect_stderr(StringIO()), self.assertRaises(SystemExit) as exc:
                    build_ios.main()
                self.assertEqual(exc.exception.code, 2)
                self.assertFalse(out.exists())

    def test_catalyst_project(self):
        with tempfile.TemporaryDirectory() as tmp:
            for target, catalyst in (("iphoneos", False), ("maccatalyst", True)):
                out = Path(tmp) / target
                out.mkdir()
                build_ios.write_info_plist(out, "Test", "local.daisy.Test", 0, catalyst=catalyst)
                build_ios.write_xcodeproj(str(out), "Test", "local.daisy.Test", "18.0", "universal", "", [], [], None,
                                          str(ROOT / "runtime"), str(ROOT / "ios"), supported_platforms=target, sdkroot=target)
                project = (out / "Test.xcodeproj" / "project.pbxproj").read_text()
                self.assertEqual("SUPPORTS_MACCATALYST = YES" in project, catalyst)
                self.assertIn("SDKROOT = iphoneos", project)
                self.assertNotIn("SDKROOT = maccatalyst", project)
                self.assertEqual("LSRequiresIPhoneOS" in plistlib.loads((out / "Info.plist").read_bytes()), not catalyst)
                self.assertEqual((out / "Mac.entitlements").exists(), catalyst)
            rights = plistlib.loads((out / "Mac.entitlements").read_bytes())
            self.assertTrue(rights["com.apple.security.app-sandbox"])

    def test_diagnostics_identity(self):
        with tempfile.TemporaryDirectory() as tmp:
            build_ios.write_info_plist(tmp, "Test", "local.daisy.Test", 0, "Test Game", 42)
            info = plistlib.loads((Path(tmp) / "Info.plist").read_bytes())
            self.assertEqual(info["CFBundleDisplayName"], "Test Game")
            self.assertEqual(info["CFBundleVersion"], "42")

    def test_keep_games_separate(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            game = root / "Game"
            game.mkdir()
            build_ios.link_data(root, game)
            build_ios.link_data(root, game)
            with self.assertRaises(SystemExit):
                build_ios.link_data(root, root / "Another")
            self.assertEqual((root / "data").resolve(), game.resolve())
            (root / "data").unlink()
            (root / "data").mkdir()
            with self.assertRaises(SystemExit):
                build_ios.link_data(root, game)

    def test_inventory(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "asset").write_bytes(b"test")
            self.assertEqual(package_ios.inventory(root), {Path("asset"): 4})
            (root / "link").symlink_to("asset")
            with self.assertRaises(SystemExit):
                package_ios.inventory(root)

    @unittest.skipUnless(shutil.which("cc"), "needs a C compiler")
    def test_bc(self):
        with tempfile.TemporaryDirectory() as tmp:
            prog = Path(tmp) / "bc"
            subprocess.run(["cc", "-std=c11", "-Wall", "-Werror", ROOT / "tests/ios/test_bc.c",
                            "-o", prog], check=True)
            subprocess.run([prog], check=True)
