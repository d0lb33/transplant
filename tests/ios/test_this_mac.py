"""What the Mac app says a Mac lacks before it can build a game (app/transplant/ThisMac.swift), for made-up Macs."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parent


class ThisMac(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.dir.cleanup)
        cls.probe = Path(cls.dir.name) / "probe"
        subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-swift-version", "5", "-parse-as-library", "-target", "arm64-apple-macos14.0",
                        HERE.parents[1] / "app/transplant/ThisMac.swift", HERE / "this_mac.swift", "-o", cls.probe], check=True)

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.mac = Path(tmp.name)

    def program(self, path, says=""):
        p = self.mac / path
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text("#!/bin/sh\n" + says + "\n")
        p.chmod(0o755)

    def xcode(self, fails="never"):
        self.program("Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild",
                     f'case "$1" in {fails}) exit 69;; -version) echo "Xcode 99.1"; echo "Build version 1A2";; esac')

    def look(self, selected="-", room=200_000_000_000, steam="open"):
        r = subprocess.run([self.probe, self.mac, selected, str(room), steam], capture_output=True, text=True, check=True)
        return {k: (state, does) for k, state, does in (line.split("|") for line in r.stdout.splitlines() if line.count("|") == 2)}, \
            r.stdout.splitlines()[-1].split("|")[1]

    def test_a_new_mac(self):
        needs, developer = self.look(room=31_000_000_000, steam="none")
        self.assertEqual(needs, {"rosetta": ("note", "How to Get It support.apple.com"), "xcode": ("missing", "Get Xcode apps.apple.com"),
                                 "steam": ("note", "Get Steam store.steampowered.com"), "room": ("note", "")})
        self.assertEqual(developer, "none")

    def test_everything_is_there(self):
        self.xcode()
        self.program("rosetta")
        self.program("Applications/Xcode.app/Contents/Developer/usr/bin/simctl", 'echo "== Runtimes =="; echo "iOS 99.0 (99.0 - 1A2) - com.apple"')
        needs, _ = self.look()
        needs.pop("metal")          # xcrun finds none in a made-up Xcode
        self.assertEqual(needs, dict.fromkeys(("xcode", "steam", "room"), ("good", "")))

    def test_parts_of_xcode_that_it_gets_later(self):
        self.xcode()
        self.program("rosetta")
        self.program("Applications/Xcode.app/Contents/Developer/usr/bin/simctl", 'echo "== Runtimes =="')
        needs, _ = self.look()
        self.assertEqual({k: needs[k] for k in ("metal", "ios")}, {"metal": ("note", "Open Xcode"), "ios": ("note", "Open Xcode")})

    def test_xcode_was_never_opened(self):
        for fails in ("-license", "-checkFirstLaunchStatus"):
            with self.subTest(fails):
                self.xcode(fails)
                self.assertEqual(self.look()[0]["xcode"], ("missing", "Open Xcode"))

    def test_command_line_tools_are_not_xcode(self):
        """They stay selected when Xcode is installed after them. The builds get the Xcode that is there."""
        (self.mac / "CommandLineTools/usr/bin").mkdir(parents=True)
        tools = self.mac / "CommandLineTools"
        self.assertEqual(self.look(tools)[0]["xcode"][0], "missing")
        self.xcode()
        needs, developer = self.look(tools)
        self.assertEqual((needs["xcode"][0], developer), ("good", "/Applications/Xcode.app/Contents/Developer"))

    def test_steam_is_closed(self):
        self.assertEqual(self.look(steam="closed")[0]["steam"], ("note", "Open Steam"))


if __name__ == "__main__":
    unittest.main()
