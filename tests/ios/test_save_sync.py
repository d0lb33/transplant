"""ios/SaveSync.m: which device's saves are later, and that none are lost, whatever the devices do. Needs macOS."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import json
import os
import plistlib
import random
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


@unittest.skipUnless(sys.platform == "darwin", "needs macOS")
class SaveSync(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.made = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.made.cleanup)
        cls.tool = Path(cls.made.name) / "sync"
        subprocess.run(["clang", "-fobjc-arc", "-fsanitize=address,undefined", "-Wall", "-Werror", "-DDAISY_SAVES_TEST", "-I", str(ROOT / "ios"), "-I", str(ROOT / "runtime"),
                        str(ROOT / "tests/ios/save_sync_main.m"), *(str(ROOT / "ios" / n) for n in ("SaveSync.m", "Saves.m", "game_import.m", "zip_stream.m", "zip_blocks.c")),
                        "-framework", "Foundation", "-lz", "-lcompression", "-o", str(cls.tool)], check=True)

    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.at = Path(self.dir.name).resolve()
        self.clock = 1700000000

    def device(self, name):
        root = self.at / name
        (root / "game/data").mkdir(parents=True)
        (root / "game/data/game.exe").write_bytes(b"MZ")
        (root / "GameFiles.plist").write_bytes(plistlib.dumps({"format": 1, "files": [{"path": "game.exe", "size": 2, "sha256": "0"}]}))
        return root

    def play(self, name, text, file="slot.sav"):
        self.clock += 10
        f = self.at / name / "game/data/save" / file
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(text)
        os.utime(f, (self.clock, self.clock))

    def saves(self, name):
        d = self.at / name / "game/data/save"
        return {p.name: p.read_text() for p in d.iterdir()} if d.is_dir() else {}

    def run_(self, *a, code=0):
        r = subprocess.run([self.tool, self.at, *map(str, a)], capture_output=True, text=True)
        self.assertEqual(r.returncode, code, r.stdout + r.stderr)
        self.assertNotIn("Sanitizer", r.stderr)
        self.assertNotIn("runtime error", r.stderr)
        return r.stdout.strip()

    def look(self, name): return json.loads(self.run_(name, "look"))

    def backups(self, name, file="slot.sav"):
        """What every backup there has in one file, by why it was made."""
        all_ = []
        for z in sorted((self.at / name / "Backups").glob("*.zip")):
            with zipfile.ZipFile(z) as f:
                info = json.loads(f.read("Transplant Save.json"))
                if "data/save/" + file in f.namelist():
                    all_.append((info.get("why") or z.name.split(" Saves")[0], f.read("data/save/" + file).decode()))
        return all_

    def test_goes_on_from_one_to_the_next(self):
        for n in "ab": self.device(n)
        self.assertEqual(self.run_("a", "is", "b"), "same")
        self.play("a", "level 1")
        self.assertEqual(self.run_("a", "is", "b"), "ours")
        self.assertEqual(self.run_("a", "give", "b"), "given")
        self.assertEqual(self.saves("b"), {"slot.sav": "level 1"})
        self.assertEqual(self.run_("a", "is", "b"), "same")
        self.play("b", "level 2")
        self.assertEqual(self.run_("a", "is", "b"), "theirs")
        self.assertIn("here changed too", self.run_("a", "give", "b", code=1))       # the older one never goes over it
        self.assertEqual(self.run_("b", "give", "a"), "given")
        self.assertEqual(self.saves("a"), {"slot.sav": "level 2"})
        self.assertEqual(self.backups("a"), [("Before syncing", "level 1")])

    def test_the_clock_does_not_decide(self):
        for n in "ab": self.device(n)
        self.play("a", "one"); self.run_("a", "give", "b")
        self.clock = 1000000000
        self.play("b", "later, on a device whose clock is years behind")
        self.assertEqual(self.run_("b", "is", "a"), "ours")

    def split(self):
        for n in "ab": self.device(n)
        self.play("a", "start"); self.run_("a", "give", "b")
        self.play("a", "from a"); self.play("b", "from b")
        self.assertEqual(self.run_("a", "is", "b"), "split")
        for x, y in ("ab", "ba"):
            self.assertIn("error", self.run_(x, "give", y, code=1))
        self.assertEqual((self.saves("a"), self.saves("b")), ({"slot.sav": "from a"}, {"slot.sav": "from b"}))

    def test_both_played_and_this_one_is_kept(self):
        self.split()
        self.run_("a", "keep", "b")
        self.assertEqual(self.run_("a", "is", "b"), "ours")
        self.run_("a", "give", "b")
        self.assertEqual(self.saves("b"), {"slot.sav": "from a"})
        self.assertIn(("Not chosen", "from b"), self.backups("b"))
        self.assertEqual(self.run_("a", "is", "b"), "same")
        for i in range(6):
            self.play("a", f"more {i}"); self.run_("a", "give", "b")
        kept = self.backups("b")
        self.assertIn(("Not chosen", "from b"), kept)                               # it is never cleaned up
        self.assertEqual(len([k for k in kept if k[0] == "Before syncing"]), 3)

    def test_both_played_and_the_other_is_chosen(self):
        self.split()
        self.run_("b", "give", "a", "chosen")
        self.assertEqual(self.saves("a"), {"slot.sav": "from b"})
        self.assertIn(("Not chosen", "from a"), self.backups("a"))
        self.assertEqual(self.run_("a", "is", "b"), "same")
        self.play("b", "goes on")
        self.assertEqual(self.run_("b", "is", "a"), "ours")

    def test_both_choose_their_own_and_are_asked_again(self):
        self.split()
        shutil.copytree(self.at / "a", self.at / "was")
        self.run_("a", "keep", "b")
        shutil.copytree(self.at / "a/notes", self.at / "chose")
        shutil.rmtree(self.at / "a/notes"); shutil.copytree(self.at / "was/notes", self.at / "a/notes")
        self.run_("b", "keep", "a")
        shutil.rmtree(self.at / "a/notes"); shutil.copytree(self.at / "chose", self.at / "a/notes")
        self.assertEqual(self.run_("a", "is", "b"), "split")
        self.run_("b", "keep", "a")
        self.assertEqual(self.run_("b", "is", "a"), "ours")
        self.run_("b", "give", "a")
        self.assertEqual(self.saves("a"), {"slot.sav": "from b"})

    def test_the_same_saves_on_both_are_no_question(self):
        for n in "ab": self.device(n); self.play(n, "brought over by hand")
        self.assertEqual(self.run_("a", "is", "b"), "same")
        self.run_("a", "give", "b")
        self.play("a", "on")
        self.assertEqual(self.run_("a", "is", "b"), "ours")

    def test_first_meeting_of_two_that_were_played(self):
        for n in "ab": self.device(n); self.play(n, "mine " + n)
        self.assertEqual(self.run_("a", "is", "b"), "split")

    def test_by_way_of_a_mac_without_the_game(self):
        for n in "ab": self.device(n)
        self.play("a", "one"); self.assertEqual(self.run_("a", "give", "-mac"), "given")
        self.assertEqual(self.run_("-mac", "give", "b"), "given")
        self.assertEqual(self.saves("b"), {"slot.sav": "one"})
        self.play("b", "two"); self.run_("b", "give", "-mac")
        self.assertEqual(self.run_("-mac", "is", "a"), "ours")
        self.run_("-mac", "give", "a")
        self.assertEqual(self.saves("a"), {"slot.sav": "two"})
        self.assertEqual([t for _, t in self.backups("mac")], ["one"])
        self.play("a", "three"); self.run_("a", "give", "-mac")
        first = next((self.at / "mac/Backups").glob("Earlier*"))
        self.run_("-mac", "use", first)
        self.assertEqual(self.run_("-mac", "is", "a"), "ours")
        self.run_("-mac", "give", "a")
        self.assertIn(self.saves("a")["slot.sav"], ("one", "two"))

    def test_kept_saves_go_into_a_game_that_is_built_later(self):
        self.device("a"); self.play("a", "far"); self.run_("a", "give", "-mac")
        self.device("tmp"); shutil.move(self.at / "tmp/game", self.at / "mac/game"); shutil.move(self.at / "tmp/GameFiles.plist", self.at / "mac/GameFiles.plist")
        self.look("mac")
        self.assertEqual(self.saves("mac"), {"slot.sav": "far"})
        self.assertEqual(self.run_("mac", "is", "a"), "same")

    def test_a_new_game_does_not_go_over_kept_saves(self):
        self.device("a"); self.play("a", "far"); self.run_("a", "give", "-mac")
        self.device("tmp"); shutil.move(self.at / "tmp/game", self.at / "mac/game"); shutil.move(self.at / "tmp/GameFiles.plist", self.at / "mac/GameFiles.plist")
        self.play("mac", "just begun")
        self.assertEqual(self.run_("mac", "is", "a"), "split")
        self.assertIn("far", [t for _, t in self.backups("mac")])

    def test_a_game_as_a_zip_for_another_device(self):
        """The same bytes every time, so that a transfer that was cut off goes on."""
        g = self.at / "g.game"
        (g / "data/Größe").mkdir(parents=True)
        (g / "data/Größe/big.bin").write_bytes(bytes(range(256)) * 9000)
        (g / "data/empty.txt").write_bytes(b"")
        (g / "Info.plist").write_text("info"); (g / "mine").write_text("not to be sent")
        for n in ("one", "two"): self.run_("a", "zip", g, self.at / n); os.utime(g / "Info.plist")
        self.assertEqual((self.at / "one").read_bytes(), (self.at / "two").read_bytes())
        with zipfile.ZipFile(self.at / "one") as z:
            self.assertIsNone(z.testzip())
            self.assertEqual({i.filename for i in z.infolist() if not i.is_dir()}, {"data/Größe/big.bin", "data/empty.txt", "Info.plist"})
            self.assertEqual(z.read("data/Größe/big.bin"), bytes(range(256)) * 9000)

    def test_a_folder_out_of_reach_for_a_while(self):
        """On a Mac the person can stop Transplant from reading the game's folder, and let it again. The old saves in it are not new then."""
        for n in "am": self.device(n)
        self.play("m", "level 1")
        self.assertEqual(self.run_("m", "give", "a"), "given")
        self.look("-m")
        self.play("a", "level 2")
        self.assertEqual(self.run_("a", "give", "-m"), "given")
        self.assertEqual(self.saves("m"), {"slot.sav": "level 1"})
        self.assertEqual(self.run_("m", "is", "a"), "same")
        self.assertEqual(self.saves("m"), {"slot.sav": "level 2"})
        self.assertIn(("Before syncing", "level 1"), self.backups("m"))
        self.look("-m"); self.look("m")                                               # nothing came meanwhile
        self.assertEqual(self.run_("m", "is", "a"), "same")
        self.look("-m")
        self.play("m", "level 3")
        self.assertEqual(self.run_("m", "is", "a"), "ours")                           # still played on from what both had

    def test_a_folder_out_of_reach_where_somebody_played(self):
        for n in "am": self.device(n)
        self.play("m", "level 1")
        self.run_("m", "give", "a"); self.look("-m")
        self.play("a", "level 2"); self.run_("a", "give", "-m")
        self.play("m", "level 2 on the Mac")
        self.assertEqual(self.run_("m", "is", "a"), "split")
        self.assertEqual(self.saves("m"), {"slot.sav": "level 2 on the Mac"})
        self.assertIn("level 2", [k[1] for k in self.backups("m")])
        self.assertEqual(self.run_("a", "give", "m", "chosen"), "given")
        self.assertIn(("Not chosen", "level 2 on the Mac"), self.backups("m"))

    def test_a_folder_that_comes_and_goes_loses_nothing(self):
        r = random.Random(7)
        for _ in range(4):
            for n in "am": shutil.rmtree(self.at / n, ignore_errors=True); self.device(n)
            m, texts, turn = "m", [], 0
            for _ in range(14):
                what = r.choice(["play a", "play m", "away", "sync", "sync"])
                turn += 1
                if what == "away": m = "-m" if m == "m" else "m"; self.look(m)
                elif what == "sync":
                    is_ = self.run_("a", "is", m)
                    if is_ == "ours" or is_ == "split" and r.random() < .5: self.run_("a", "give", m, "chosen")
                    elif is_ in ("theirs", "split"): self.run_(m, "give", "a", "chosen")
                elif what == "play a" or m == "m":
                    who = what[-1]
                    before = self.saves(who).get("slot.sav", "")
                    self.play(who, f"{before}{who}{turn}.")
                    texts.append(self.saves(who)["slot.sav"])
            m == "m" or self.look("m")
            now = [self.saves(n).get("slot.sav", "") for n in "am"]
            for text in texts:                                                        # played on from, or in a backup
                old = [b[1] for n in "am" for b in self.backups(n)]
                self.assertTrue(any(x.startswith(text) for x in now + old), (text, now, old))

    def test_a_game_folder_that_was_deleted(self):
        for n in "ab": self.device(n)
        self.play("a", "far"); self.run_("a", "give", "b")
        shutil.rmtree(self.at / "b/game")
        self.assertEqual(self.run_("a", "is", "b"), "ours")                          # they come back
        (self.at / "b/game/data").mkdir(parents=True)
        self.run_("a", "give", "b")
        self.assertEqual(self.saves("b"), {"slot.sav": "far"})
        shutil.rmtree(self.at / "b/game"); self.play("b", "just begun")
        self.assertEqual(self.run_("a", "is", "b"), "split")

    def test_deleted_on_purpose(self):
        for n in "ab": self.device(n)
        self.play("a", "far"); self.run_("a", "give", "b")
        self.run_("b", "cleared")
        self.assertEqual(self.run_("a", "is", "b"), "same")                          # neither comes back nor goes there
        self.assertEqual((self.saves("a"), self.saves("b")), ({"slot.sav": "far"}, {}))
        self.play("b", "from the start")
        self.assertEqual(self.run_("b", "is", "a"), "ours")
        self.run_("b", "give", "a")
        self.assertIn(("Not chosen", "far"), self.backups("a"))
        self.run_("b", "cleared"); self.play("a", "again")
        self.assertEqual(self.run_("a", "is", "b"), "ours")

    def test_the_app_ends_or_the_disk_fails_while_saves_go_in(self):
        for n in "ab": self.device(n)
        for f in ("slot.sav", "two.sav", "three.sav"): self.play("a", "old", f)
        self.run_("a", "give", "b")
        for f in ("slot.sav", "two.sav", "three.sav"): self.play("a", "new", f)
        for how, code in (("dies", 9), ("fails", 1)):
            self.run_("a", how, "b", code=code)
            self.look("b")
            self.assertEqual(self.saves("b"), dict.fromkeys(("slot.sav", "two.sav", "three.sav"), "old"), how)
            self.assertEqual(self.run_("a", "is", "b"), "ours", how)
        self.run_("a", "give", "b")
        self.assertEqual(set(self.saves("b").values()), {"new"})

    def test_what_is_no_save_does_not_count(self):
        self.device("a"); self.play("a", "one")
        was = self.look("a")
        for f in ("pipelines.cache", "TEMP/x.tmp", "learn/d3d9/x.recipe"):
            p = self.at / "a/game" / f; p.parent.mkdir(parents=True, exist_ok=True); p.write_text("x")
        self.play("a", "one")                                                        # written again, but the same
        self.assertEqual(self.look("a"), was)

    def test_any_order_of_play_and_sync_loses_nothing(self):
        """Three devices do things in a random order. Whatever was the newest somewhere is still there, or in a backup that stays,
        unless it was played on from."""
        r = random.Random(7)
        for n in "abc": self.device(n)
        came = {n: [] for n in "abc"}                                                # the texts that led to what each has
        kept, turn = [], 0
        for _ in range(110):
            x, y = r.sample("abc", 2)
            if r.random() < .4:
                turn += 1
                came[x] = came[x] + [f"turn {turn}"]
                self.play(x, f"turn {turn}")
                continue
            is_ = self.run_(x, "is", y)
            a, b = came[x], came[y]
            if is_ == "same": self.assertTrue(a == b, (a, b))
            elif is_ == "theirs": self.assertTrue(b, (a, b))
            if is_ == "ours":
                if b and b[-1] not in a: kept.append((y, b[-1]))
                self.run_(x, "give", y); came[y] = a
            elif is_ == "split":
                self.assertTrue(b[-1] not in a and a[-1] not in b, (a, b))
                kept.append((x, a[-1])); self.run_(y, "give", x, "chosen"); came[x] = b
            for n in "abc":
                if came[n]: self.assertEqual(self.saves(n)["slot.sav"], came[n][-1])
        self.assertGreater(len(kept), 5)
        for n, text in kept:
            self.assertIn(("Not chosen", text), self.backups(n))


if __name__ == "__main__":
    unittest.main()
