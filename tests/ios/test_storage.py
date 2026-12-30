"""How much room each part of a game takes, and where it is (tools/storage.py)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import places  # noqa: E402
import storage  # noqa: E402

MB = 1 << 20


class Storage(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="storage-")).resolve()
        self.addCleanup(shutil.rmtree, self.tmp, True)
        env = mock.patch.dict(os.environ, TRANSPLANT_HOME=str(self.tmp / "home"), DAISY_BUILD_CACHE=str(self.tmp / "home/Cache/build"))
        env.start()
        self.addCleanup(env.stop)

    def file(self, path, size=MB):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(os.urandom(size))
        return path

    def game(self, name="One", folder=None):
        dest = places.games() / name / places.SETTINGS
        dest.mkdir(parents=True)
        (dest / "port.json").write_text(json.dumps({"title": name, "folder": str(folder or places.game(dest) / "Original/game")}))
        return dest

    def parts(self, dest, seen=None):
        return {p["kind"]: p for p in storage.of_game(dest, set() if seen is None else seen)}

    def test_each_part_and_where_it_is(self):
        dest = self.game()
        home = places.game(dest)
        self.file(home / "Original/game/data.pak", 3 * MB)
        self.file(home / "Original/readme.txt", MB)
        for n in ("a", "b"):
            self.file(places.zips(dest) / f"{n}-files.zip", 2 * MB)
        self.file(home / "Builds/macOS/App/x.app/x", MB)
        self.file(home / "Builds/iOS/One.transplant", 5 * MB)
        self.file(home / "Builds/Shared/shaders11/s.metallib", MB)
        got = self.parts(dest)
        self.assertEqual({k: v["bytes"] // MB for k, v in got.items() if k != "settings"}, {"files": 4, "zips": 4, "mac": 1, "device": 5, "shaders": 1})
        self.assertEqual(got["zips"]["count"], 2)
        self.assertEqual(got["files"]["path"], str(home / "Original/game"))
        self.assertEqual(got["device"]["path"], str(home / "Builds/iOS"))

    def test_a_game_and_a_zip_that_were_moved(self):
        away = self.tmp / "Drive"
        self.file(away / "game/data.pak", 2 * MB)
        zipped = self.file(away / "Zips/a-files.zip", MB)
        dest = self.game(folder=away / "game")
        (dest / "zip.json").write_text(json.dumps({"blocks": {"zip": str(zipped)}}))
        got = self.parts(dest)
        self.assertEqual((got["files"]["bytes"], got["files"]["path"]), (2 * MB, str(away / "game")))
        self.assertEqual((got["zips"]["bytes"], got["zips"]["path"]), (MB, str(zipped)))

    def test_a_copy_that_shares_its_room_counts_once(self):
        dest = self.game()
        data = self.file(places.game(dest) / "Original/game/data.pak", 2 * MB)
        clone = places.game(dest) / "Builds/macOS/data.pak"
        clone.parent.mkdir(parents=True)
        if subprocess.run(["cp", "-c", data, clone], capture_output=True).returncode:
            self.skipTest("this disk has no clones")
        os.link(data, clone.with_name("link.pak"))
        self.assertNotIn("mac", self.parts(dest))
        shutil.rmtree(places.game(dest) / "Original")
        self.assertEqual(self.parts(dest)["mac"]["bytes"], 2 * MB)

    def test_links_are_not_followed(self):
        dest = self.game()
        self.file(self.tmp / "elsewhere/big", 2 * MB)
        (places.game(dest) / "Original").mkdir()
        (places.game(dest) / "Original/link").symlink_to(self.tmp / "elsewhere")
        self.assertNotIn("files", self.parts(dest))

    def test_everything(self):
        dest = self.game()
        self.file(places.game(dest) / "Original/game/data.pak", MB)
        self.file(places.cache("build") / "guest-obj/k/o", MB)
        self.file(places.cache("unity") / "mono/x", MB)
        self.file(places.phone_app() / "Transplant.ipa", MB)
        got = storage.everything()
        self.assertEqual([g["folder"] for g in got["games"]], [str(dest)])
        self.assertEqual({p["kind"]: p["bytes"] for p in got["shared"]}, {"old": MB, "tools": MB, "phone": MB})
        self.assertGreater(got["size"], got["free"])

    def test_an_empty_library(self):
        got = storage.everything()
        self.assertEqual((got["games"], got["shared"]), ([], []))
        self.assertFalse(places.home().exists(), "looking makes nothing")


if __name__ == "__main__":
    unittest.main()
