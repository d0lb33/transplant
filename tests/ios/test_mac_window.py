"""On a Mac a game's full screen is the Mac's, and what the person did with the green button stands until the game's setting changes (ios/MacWindow.m, ios/MacAsks.h).
tests/ios/window.sh does it with real windows."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))


class MacWindow(unittest.TestCase):
    def test_when_the_window_follows(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-Wall", "-Werror", "-fsanitize=address,undefined", Path(__file__).with_name("mac_asks.c"), "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=30)
        self.assertEqual((run.returncode, run.stdout), (0, "ok\n"), run.stderr[-2000:])

    def test_compiles_for_every_sdk(self):
        """Nothing of it is in an app for an iPhone or iPad."""
        mac = subprocess.run(["xcrun", "--show-sdk-path"], capture_output=True, text=True, check=True).stdout.strip()
        phone = subprocess.run(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], capture_output=True, text=True, check=True).stdout.strip()
        with tempfile.TemporaryDirectory() as tmp:
            for flags, there in ((["-target", "arm64-apple-ios17.0-macabi", "-isysroot", mac, "-iframework", f"{mac}/System/iOSSupport/System/Library/Frameworks"], True),
                                 (["-target", "arm64-apple-ios17.0", "-isysroot", phone], False)):
                out = Path(tmp) / "o.o"
                subprocess.run(["xcrun", "clang", "-Wall", "-Werror", "-fobjc-arc", *flags, "-c", ROOT / "ios/MacWindow.m", "-o", out], check=True)
                names = subprocess.run(["nm", out], capture_output=True, text=True, check=True).stdout
                self.assertEqual("_daisy_mac_asks" in names, there)

    def test_every_kind_of_picture_says_what_the_game_asks_for(self):
        for name, call in (("w64/d3d11.m", "w64_ios_shown(*(void **)(s->st + 12), full_is(s))"), ("runtime/d3d9_device.m", "pe2_shown(d->hwnd, !d->pp[8])"),
                           ("runtime/ddraw.m", "pe2_shown(d->hwnd, (d->coop & 0x11) != 0)"), ("ios/AppHost.m", "daisy_mac_window(ws)"), ("ios/AppHost64.m", "daisy_mac_window(ws)")):
            text = (ROOT / name).read_text()
            self.assertEqual(text.count(call), 1, name)
            self.assertIn("TARGET_OS_MACCATALYST", text[text.index(call) - 120:text.index(call)], name)

    def test_both_kinds_of_apps_have_it(self):
        import build_ios
        self.assertIn("MacWindow.m", [name for name, _ in build_ios.HOST64])
        self.assertNotIn("MacWindow.m", build_ios.IOS32_SKIP)

    def test_nothing_changes_while_the_app_launches(self):
        """Catalyst ends an app whose full screen began then (NSAssertion in UINSUIKitBackgroundingController). It did 7 times of 8."""
        text = (ROOT / "ios/MacWindow.m").read_text()
        self.assertIn("if (wanted < 0 || closing || !ready) return;", text)
        self.assertEqual(text.count("ready = YES"), 1)
        self.assertIn("ready = YES", text[text.index("static void started("):text.index("void daisy_mac_asks(")])
        self.assertEqual(text.count("toggleFullScreen:"), 1)


if __name__ == "__main__":
    unittest.main()
