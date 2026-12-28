"""Games played from their zip: ios/zip_stream.m through the importer and the calls the runtime makes. Needs macOS."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import array
import math
import os
from pathlib import Path
import random
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import game_data


def lifelike(n, seed=1):
    """n bytes of what games keep in archives: samples, vertices, textures, text and already compressed parts."""
    rng = random.Random(seed)
    out = bytearray()
    while len(out) < n:
        k = rng.randrange(6)
        if k < 2:
            f, loud = rng.uniform(20, 90), rng.choice((3000, 40000))
            wave = [int(loud * math.sin(i // (k + 1) / f)) + rng.randrange(-9, 9) for i in range(60001)]
            out += array.array("h", [max(-32768, min(32767, v)) for v in wave]).tobytes()
        elif k == 2:
            out += b"".join(struct.pack("fffHH", i / 7, math.sin(i / 90), 1, i, i + 1) for i in range(12000))
        elif k == 3:
            out += b"".join(struct.pack("BB6xHHI", 200, i // 50 & 255, i // 9 & 0xffff, 7, rng.randrange(9)) for i in range(16000))
        else:
            out += rng.randbytes(90000) if k == 4 else b"material = grass; layer = %d\n" % rng.randrange(99) * 5000
    return bytes(out[:n])


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("clang"), "needs clang on macOS")
class ZipStreamTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.build = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.build.cleanup)
        cls.exe = Path(cls.build.name) / "zip_stream"
        subprocess.run(["clang", "-fobjc-arc", "-g", "-O1", "-DDAISY_ZIP=1", "-Wall", "-Wextra", "-Werror", "-Wno-implicit-fallthrough",
                        "-fsanitize=address,undefined", ROOT / "ios/game_import.m", ROOT / "ios/zip_stream.m", ROOT / "ios/zip_blocks.c", ROOT / "ios/seed_data.m",
                        ROOT / "tests/ios/zip_stream_main.m", "-framework", "Foundation", "-lz", "-o", cls.exe], check=True)

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.game = self.tmp / "Game"
        for rel, body in {"Game.exe": b"MZ code", "Data/big.pak": lifelike(5 * game_data.STREAM_ABOVE + 12345),
                          "settings.ini": b"q=1"}.items():
            p = self.game / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(body)
        self.manifest = self.tmp / "GameFiles.plist"
        game_data.write_manifest(self.game, self.manifest, "Test", ["Game.exe"])
        self.zip = self.tmp / "game.zip"

    def run_all(self):
        def spoil(name, body):
            """The same size in another version. In blocks it is the header's hash that tells."""
            at = 40 if name.endswith(game_data.BLOCKS) else len(body) - 1
            return body[:at] + bytes([body[at] ^ 1]) + body[at + 1:]
        with zipfile.ZipFile(self.zip) as src, zipfile.ZipFile(self.tmp / "other-version.zip", "w") as dst:
            for i in src.infolist():
                body = src.read(i)
                dst.writestr(i, spoil(i.filename, body) if "big.pak" in i.filename.lower() else body, zipfile.ZIP_STORED)
        shutil.copytree(self.game, self.exe.parent / "data")          # what a full build has in its bundle
        self.addCleanup(shutil.rmtree, self.exe.parent / "data", True)
        r = subprocess.run([self.exe, self.manifest, self.tmp / "Root", self.zip, self.game], capture_output=True, text=True)
        self.assertEqual((r.returncode, r.stdout), (0, "ok\n"), r.stderr)
        self.assertFalse(list(self.tmp.rglob("*.daisy-zip")))

    def test_many_files(self):
        """A game with tens of thousands of files opens soon: the work must not grow with the square of their number."""
        for k in range(15000):
            p = self.game / f"Loose/{k // 500}/{k}.txt"
            if k % 500 == 0:
                p.parent.mkdir(parents=True)
            p.write_bytes(b"%d" % k)
        game_data.write_manifest(self.game, self.manifest, "Test", ["Game.exe"])
        game_data.write_zip(self.game, self.zip)
        subprocess.run([self.exe, self.manifest, self.tmp / "Root", self.zip, "open"], check=True, timeout=15, capture_output=True)   # 7 seconds, and 22 when it did

    def test_in_blocks(self):
        game_data.write_zip(self.game, self.zip)
        with zipfile.ZipFile(self.zip) as z:
            self.assertLess(z.getinfo("Data/big.pak" + game_data.BLOCKS).file_size, 4 * game_data.STREAM_ABOVE)
        self.run_all()
        game_data.unzip(self.zip, self.tmp / "Again")
        for p in self.game.rglob("*"):
            if p.is_file():
                self.assertEqual((self.tmp / "Again" / p.relative_to(self.game)).read_bytes(), p.read_bytes())

    def test_as_it_is(self):
        """What does not shrink is stored."""
        (self.game / "Data/big.pak").write_bytes(os.urandom(2 * game_data.STREAM_ABOVE + 12345))
        game_data.write_manifest(self.game, self.manifest, "Test", ["Game.exe"])
        game_data.write_zip(self.game, self.zip)
        with zipfile.ZipFile(self.zip) as z:
            self.assertIn("Data/big.pak", z.namelist())
        self.run_all()

    def test_made_from_the_last_zip(self):
        """What is no longer listed leaves unused parts between the files."""
        for blocks in (True, False):
            with self.subTest(blocks=blocks):
                last = self.tmp / f"last {blocks}.zip"
                for k in range(40):                                  # so that what is replaced is a small part of the zip
                    (self.game / f"Data/noise{k}.bin").write_bytes(os.urandom(game_data.STREAM_ABOVE))
                (self.game / "settings.ini").write_bytes(b"q=1")
                game_data.write_zip(self.game, last, blocks)
                (self.game / "settings.ini").write_bytes(b"q=1 and more")
                (self.game / "Data/big.pak").write_bytes(lifelike(2 * game_data.STREAM_ABOVE + 999, 2 + blocks))
                game_data.write_manifest(self.game, self.manifest, "Test", ["Game.exe"])
                self.zip = self.tmp / f"game {blocks}.zip"
                game_data.write_zip(self.game, self.zip, blocks, last=last)
                with zipfile.ZipFile(self.zip) as z:
                    self.assertGreater(z.start_dir, sum(i.compress_size for i in z.infolist()) + 4096)
                self.run_all()
                shutil.rmtree(self.exe.parent / "data")
                shutil.rmtree(self.tmp / "Root", ignore_errors=True)
                (self.tmp / "again.zip").unlink()

    def test_folder_inside_the_zip(self):
        with zipfile.ZipFile(self.zip, "w") as z:
            for p in self.game.rglob("*"):
                if p.is_file():
                    z.write(p, "My Game/" + p.relative_to(self.game).as_posix().upper())
        self.run_all()


if __name__ == "__main__":
    unittest.main()
