"""A game's Steam add-ons: what the build asks Steam on the Mac, and what the app then answers."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import steam_ios_helper as helper  # noqa: E402
import steam_sdk  # noqa: E402

RECORD = '''"AppState"
{
	"appid"		"100"
	"buildid"		"55"
	"InstalledDepots"
	{
		"1" { "manifest" "9" }
		"2"
		{
			"size"		"5"
			"dlcappid"		"101"
		}
	}
	"SharedDepots" { "7" "8" }
}
'''


class Steam:
    app_id = 100

    def __init__(self, owned=True):
        self.owned = owned

    def dispatch(self, op):
        return {"low": 1, "high": 2, "owned": self.owned}

    def dlc(self):
        return [(101, "One", True), (102, "Two", True), (103, "Three", False)]


class AddOns(unittest.TestCase):
    def profile(self, game):
        with tempfile.TemporaryDirectory() as tmp:
            return {d["app_id"]: (d["owned"], d["installed"]) for d in plistlib.loads(helper.provision(Steam(), tmp, game).read_bytes())["dlc"]}

    def test_only_what_was_downloaded_is_installed(self):
        want = {101: (True, True), 102: (True, False), 103: (False, False)}
        with tempfile.TemporaryDirectory() as tmp:
            game = Path(tmp) / "common" / "Game"
            game.mkdir(parents=True)
            self.assertEqual(self.profile(game), {101: (True, True), 102: (True, True), 103: (False, False)})    # no record: owned is enough
            (Path(tmp) / "appmanifest_100.acf").write_text(RECORD)                       # a Steam library
            self.assertEqual(self.profile(game), want)
            (Path(tmp) / "appmanifest_100.acf").unlink()
            (game / "steamapps").mkdir()
            (game / "steamapps" / "appmanifest_100.acf").write_text(RECORD)              # steamcmd
            self.assertEqual(self.profile(game), want)

    def test_the_record_of_the_folder(self):
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / "steamapps").mkdir()
            (Path(tmp) / "steamapps" / "appmanifest_100.acf").write_text(RECORD)
            got = plistlib.loads(helper.provision(Steam(), Path(tmp) / "out", tmp).read_bytes())
        self.assertEqual((got["depots"], got["build"]), ([1, 2], 55))

    def test_nothing_without_the_game(self):
        with tempfile.TemporaryDirectory() as tmp, self.assertRaises(RuntimeError):
            helper.provision(Steam(owned=False), tmp, None)

    @unittest.skipUnless(Path(steam_sdk.folder(), "steam_answers.h").is_file(), "needs DAISY_STEAM_CACHE, a folder with the tables of tools/steam_sdk.py")
    def test_answers(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe, sdk = Path(tmp) / "probe", subprocess.run(["xcrun", "--show-sdk-path"], capture_output=True, text=True, check=True).stdout.strip()
            subprocess.run(["clang", "-target", "arm64-apple-ios17.0-macabi", "-isysroot", sdk, "-O1", "-g", "-w", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")), "-I", steam_sdk.folder(),
                            Path(__file__).with_name("steam_dlc64.c"), "-o", probe], check=True)
            run = subprocess.run([probe], capture_output=True, text=True, timeout=60)
            self.assertEqual((run.returncode, run.stdout), (0, "passed\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
