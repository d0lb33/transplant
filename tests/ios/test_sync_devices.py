"""Two iPads as two commands on this Mac: they pair with each other, keep saves, launch options and covers the same, and send a
game's files (ios/Nearby.m, ios/NearbyOut.m, ios/SyncLink.m). Finding each other with Bonjour needs real devices."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
import time
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


class Device:
    def __init__(self, tool, at, ident, game=True):
        self.tool, self.at, self.ident, self.process = tool, at / ident, ident, None
        self.at.mkdir()
        if game:
            (self.at / "game/data").mkdir(parents=True)
            (self.at / "game/data/game.exe").write_bytes(b"MZ")
            (self.at / "GameFiles.plist").write_bytes(plistlib.dumps({"format": 1, "files": [{"path": "game.exe", "size": 2, "sha256": "0"}]}))
        self.start()

    def start(self):
        self.out = open(self.at / "out", "w")
        self.process = subprocess.Popen([self.tool, "-DaisyNearbyID", self.ident], stdout=self.out, stderr=subprocess.STDOUT, env={**os.environ, "DAISY_NEARBY_TEST_DIR": str(self.at)})

    def stop(self):
        if self.process: self.process.kill(); self.process.wait(); self.process = None; self.out.close()

    @property
    def said(self): return (self.at / "out").read_text(errors="replace")

    def last(self, word):
        found = re.findall(rf"^{word} ?(.*)$", self.said, re.M)
        return found[-1].strip() if found else None

    def port(self, pair=False):
        return re.findall(rf"_transplant{'-pair' if pair else ''}\._tcp on port (\d+)", self.said)[-1]

    def do(self, line):
        (self.at / "do.new").write_text(line)
        (self.at / "do.new").rename(self.at / "do")
        for _ in range(200):
            if not (self.at / "do").exists(): return
            time.sleep(.02)
        raise AssertionError(f"{self.ident} does not listen: {self.said[-2000:]}")

    def play(self, text, file="slot.sav"):
        f = self.at / "game/data/save" / file
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(text)
        self.do("look")

    def save(self, file="slot.sav"):
        f = self.at / "game/data/save" / file
        return f.read_text() if f.exists() else None


@unittest.skipUnless(sys.platform == "darwin", "needs macOS")
class Sync(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.made = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.made.cleanup)
        cls.tool = Path(cls.made.name) / "sync_device"
        subprocess.run(["clang", "-fobjc-arc", "-fmodules", "-fsanitize=address,undefined", "-Wall", "-Werror", "-DDAISY_NEARBY_TEST", "-I", str(ROOT / "ios"), "-I", str(ROOT / "runtime"), str(ROOT / "tests/ios/sync_device.m"),
                        *(str(ROOT / "ios" / n) for n in ("Nearby.m", "NearbyOut.m", "SyncLink.m", "SaveSync.m", "Saves.m", "game_import.m", "zip_stream.m", "zip_blocks.c")),
                        "-framework", "Foundation", "-framework", "Network", "-framework", "Security", "-lz", "-lcompression", "-o", str(cls.tool)], check=True)

    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.at = Path(self.dir.name).resolve()
        self.devices = []
        self.addCleanup(self.check)

    def check(self):
        for d in self.devices:
            code = d.process.poll() if d.process else None
            said = d.said
            d.stop()
            self.assertIsNone(code, said[-4000:])
            self.assertNotIn("Sanitizer", said)
            self.assertNotIn("runtime error", said)

    def device(self, ident, **k):
        d = Device(self.tool, self.at, ident, **k)
        self.devices.append(d)
        self.until(lambda: "-pair._tcp on port" in d.said, "no listener")
        return d

    def until(self, what, why, seconds=20):
        end = time.time() + seconds
        while time.time() < end:
            if what(): return
            time.sleep(.03)
        self.fail(f"{why}\n" + "\n".join(f"--- {d.ident}\n{d.said[-2500:]}" for d in self.devices))

    def pair(self, a, b):
        a.do(f"pair {b.ident} {b.port(True)}")
        self.until(lambda: b.ident in (a.last("paired") or "") and a.ident in (b.last("paired") or ""), "not paired")
        self.assertEqual(a.last("number").split()[0], b.last("number").split()[0])
        time.sleep(.3)
        self.near(a, b)

    def near(self, a, b):
        self.until(lambda: re.search(r"_transplant\._tcp on port", b.said) and re.search(r"_transplant\._tcp on port", a.said), "not open")
        a.do(f"near {b.ident} {b.port()}"); b.do(f"near {a.ident} {a.port()}")
        self.until(lambda: b.ident in (a.last("linked") or "") and a.ident in (b.last("linked") or ""), "not linked")

    def test_all_of_it(self):
        a, b = self.device("a"), self.device("b")
        a.play("level 1")
        (b.at / "cover").write_bytes(b"picture"); (b.at / "cover.at").write_text("1000")
        (a.at / "options.plist").write_bytes(plistlib.dumps({"line": "-windowed", "at": 1000}))
        self.pair(b, a)                                     # whoever begins, the lower one connects later
        self.until(lambda: b.save() == "level 1", "the saves did not come")
        self.until(lambda: a.last("is").startswith("same") and b.last("is").startswith("same"), "not in step")
        self.until(lambda: (b.at / "options.plist").exists() and plistlib.loads((b.at / "options.plist").read_bytes())["line"] == "-windowed", "no options")
        self.until(lambda: (a.at / "cover").exists(), "no cover")
        b.play("level 2")
        self.until(lambda: a.save() == "level 2", "they did not go back")
        for i in range(3, 8):
            x, y = (a, b) if i % 2 else (b, a)
            x.play(f"level {i}")
            self.until(lambda: y.save() == f"level {i}", "one got lost")

    def split(self, a, b, n):
        a.do(f"off {b.ident}")
        self.until(lambda: a.last("linked") == "", "still linked")
        a.play(f"{n} from a"); b.play(f"{n} from b"); time.sleep(.3)
        a.do("on")
        self.until(lambda: a.last("is").startswith("split") and b.last("is").startswith("split"), "nobody asks")
        time.sleep(.5)
        self.assertEqual((a.save(), b.save()), (f"{n} from a", f"{n} from b"))

    def test_both_played(self):
        a, b = self.device("a"), self.device("b")
        a.play("start"); self.pair(a, b); self.until(lambda: b.save() == "start", "no start")
        self.split(a, b, 1)
        a.do("keep")
        self.until(lambda: b.save() == "1 from a", "the chosen one did not go")
        self.until(lambda: a.last("is").startswith("same") and b.last("is").startswith("same"), "asks again")
        self.split(a, b, 2)
        a.do("take b")
        self.until(lambda: a.save() == "2 from b", "the chosen one did not come")
        self.until(lambda: a.last("is").startswith("same") and b.last("is").startswith("same"), "asks again")
        for d, text in (a, b"2 from a"), (b, b"1 from b"):
            kept = [zipfile.ZipFile(z) for z in (d.at / "Backups").glob("*.zip")]
            self.assertIn(("Not chosen", text), [(json.loads(z.read("Transplant Save.json")).get("why"), z.read("data/save/slot.sav")) for z in kept])

    def test_not_while_it_is_played(self):
        a, b = self.device("a"), self.device("b")
        a.play("start"); self.pair(a, b); self.until(lambda: b.save() == "start", "no start")
        b.do("play"); a.play("later"); time.sleep(1)
        self.assertEqual(b.save(), "start")
        self.until(lambda: b.last("is").startswith("waiting"), "does not say that a later one waits")
        b.do("look")
        self.until(lambda: b.save() == "later", "did not come after the game")
        b.do("hold"); self.until(lambda: b.last("held") == "1", "not held")
        a.play("later still"); time.sleep(1)
        self.assertEqual(b.save(), "later")
        b.do("free")
        self.until(lambda: b.save() == "later still", "did not come after it was free")

    def test_one_in_the_middle_that_has_no_game(self):
        a, m, b = self.device("a"), self.device("m", game=False), self.device("z")
        a.play("far")
        self.pair(a, m)
        self.until(lambda: m.last("is").startswith("same"), "not kept")
        a.stop(); self.devices.remove(a)
        self.pair(m, b)
        self.until(lambda: b.save() == "far", "not passed on")

    def test_a_lost_connection(self):
        a, b = self.device("a"), self.device("b")
        a.play("start"); self.pair(a, b); self.until(lambda: b.save() == "start", "no start")
        b.stop()
        big = os.urandom(30 << 20).hex()
        a.play(big); b.start()
        self.until(lambda: "_transplant._tcp on port" in b.said, "not back")
        a.do(f"near b {b.port()}")
        time.sleep(1.2); b.stop(); b.start()               # in the middle of it, most likely
        self.until(lambda: "_transplant._tcp on port" in b.said, "not back")
        self.assertIn(b.save(), ("start", big))
        self.near(a, b)
        self.until(lambda: b.save() == big, "did not come in the end", 120)       # 60 MB, on a computer that may be busy
        self.until(lambda: not list((b.at / "notes").glob("Coming-*")), "what came is not cleaned up")

    def test_a_person_says_no(self):
        a, b = self.device("a"), self.device("b")
        (b.at / "refuse").touch()
        a.do(f"pair b {b.port(True)}")
        self.until(lambda: a.last("problem"), "nothing is said")
        self.assertFalse((a.at / "kept.plist").exists() and plistlib.loads((a.at / "kept.plist").read_bytes()))
        (b.at / "refuse").unlink()
        self.pair(a, b)

    def test_send_a_game(self):
        a, b = self.device("a"), self.device("b")
        self.pair(b, a)
        data = os.urandom(200 << 20)
        (b.at / "Files.zip").write_bytes(data)
        b.do("send a")
        self.until(lambda: (b.last("out") or "").startswith("sending"), "not sent")
        b.do("pause")
        self.until(lambda: b.last("out") == "paused" or b.last("out") == "done", "not paused")
        b.do("resume")
        self.until(lambda: b.last("out") == "done", "not done", 40)
        self.assertEqual((a.at / "got-Files.zip").read_bytes(), data)


if __name__ == "__main__":
    unittest.main()
