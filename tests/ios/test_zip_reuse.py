"""A new game zip takes the files that did not change from the last one (tools/game_data.py). Needs macOS."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import contextlib
import io
import os
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest import mock
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
import game_data  # noqa: E402
import game_place  # noqa: E402

BIG = game_data.STREAM_ABOVE + 54321


def words(seed, n):
    return (b"%d " % seed + bytes(range(256)) * (n // 256 + 1))[:n]


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("clang"), "needs clang on macOS")
class Reuse(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name).resolve()
        self.game, self.old, self.new = self.tmp / "Game", self.tmp / "old.zip", self.tmp / "new.zip"
        for rel, body in {"Data/a.pak": words(1, BIG), "Data/b.pak": words(2, 2 * BIG), "Data/noise.bin": os.urandom(4 * BIG), "Game.exe": b"MZ code",
                          "Ünï/notes.txt": b"map " * 999, "gone.txt": b"bye", "empty.dat": b""}.items():
            self.put(rel, body)
        (self.game / "Saves").mkdir()

    def put(self, rel, body):
        path = self.game / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(body)

    def make(self, last=None, blocks=True, to=None, sums=None):
        """Makes the zip and returns the names of the files that were compressed or stored for it, and what it said."""
        to, wrote, add, said = to or self.new, [], game_data.add, io.StringIO()

        def adding(z, root, files, *rest):
            wrote.append(list(files))
            return add(z, root, files, *rest)
        before = last and Path(last).read_bytes()
        with mock.patch.object(game_data, "add", adding), contextlib.redirect_stdout(said):
            game_data.write_zip(self.game, to, blocks, last=last, sums=sums)
        if last:
            self.assertEqual(Path(last).read_bytes(), before, "the last zip was changed")
        self.assertEqual([p.name for p in self.tmp.iterdir() if p.is_dir()], ["Game"])
        with zipfile.ZipFile(to) as z:
            self.assertIsNone(z.testzip())
        out = self.tmp / "out"
        game_data.unzip(to, out)
        self.assertEqual(self.contents(out), self.contents(self.game))
        for p in self.game.rglob("*"):
            if p.is_file():
                self.assertLess(abs(p.stat().st_mtime - (out / p.relative_to(self.game)).stat().st_mtime), 2.01, p)
        shutil.rmtree(out)
        return sorted(wrote[-1]), said.getvalue()

    @staticmethod
    def contents(folder):
        return {p.relative_to(folder).as_posix(): p.read_bytes() if p.is_file() else None for p in folder.rglob("*")}

    def change(self):
        """One of each kind of change. The large files that stay are 80% of the zip."""
        date = os.stat(self.game / "Data/a.pak").st_mtime_ns
        self.put("Data/a.pak", words(3, BIG))                    # the same size and date
        os.utime(self.game / "Data/a.pak", ns=(date, date))
        os.utime(self.game / "Data/b.pak", (1e9, 1e9))           # another date, and the same contents
        (self.game / "gone.txt").unlink()
        (self.game / "Saves").rmdir()
        (self.game / "Mods").mkdir()
        self.put("empty.dat", b"no longer")
        self.put("Data/new.pak", words(4, BIG))
        return ["Data/a.pak", "Data/new.pak", "empty.dat"]

    def test_only_changes_are_compressed(self):
        for blocks in (True, False):
            with self.subTest(blocks=blocks):
                old, new = self.tmp / f"old {blocks}.zip", self.tmp / f"new {blocks}.zip"
                self.put("Data/filler.bin", os.urandom(40 * BIG))    # so that what is replaced is a small part of the zip
                self.make(to=old, blocks=blocks)
                changed = self.change()
                wrote, said = self.make(old, blocks, new)
                self.assertEqual(wrote, changed)
                self.assertIn(f"Reused 5 of 8 files from {old.name}", said)
                with zipfile.ZipFile(old) as a, zipfile.ZipFile(new) as b:
                    end = a.start_dir                                # files before it are where they were
                    self.assertEqual(old.read_bytes()[:end], new.read_bytes()[:end])
                    kept = {i.filename: i.header_offset for i in b.infolist() if i.header_offset < end}
                    self.assertEqual(len(kept), 5)
                    self.assertTrue(all(a.getinfo(n).header_offset == at for n, at in kept.items()))
                # and once more, from a zip that has unused parts
                self.put("Game.exe", b"MZ other")
                self.assertEqual(self.make(new, blocks, self.tmp / f"third {blocks}.zip")[0], ["Game.exe"])
                shutil.rmtree(self.game / "Mods")
                self.setUp()

    def test_unused_parts_do_not_pile_up(self):
        self.make(to=self.old)
        self.put("Data/b.pak", words(5, 2 * BIG))
        (self.game / "Data/noise.bin").unlink()                     # nearly all of the zip
        self.assertEqual(self.make(self.old)[0], ["Data/b.pak"])
        self.assertLess(self.new.stat().st_size, self.old.stat().st_size / 10)

    def test_a_disk_without_clones(self):
        self.make(to=self.old)
        with mock.patch.object(game_place, "clone", return_value=False):
            changed = self.change()
            self.assertEqual(self.make(self.old)[0], changed)

    def test_a_locked_zip_is_only_read(self):
        self.make(to=self.old)
        self.old.chmod(0o444)
        os.chflags(self.old, 2)                                      # UF_IMMUTABLE, "Locked" in Finder
        self.addCleanup(os.chflags, self.old, 0)
        self.put("Game.exe", b"MZ other")
        self.assertEqual(self.make(self.old)[0], ["Game.exe"])
        self.assertTrue(os.access(self.new, os.W_OK))

    def test_a_bad_zip_is_not_trusted(self):
        self.make(to=self.old)
        whole = self.old.read_bytes()
        every = sorted(k for k, v in self.contents(self.game).items() if v is not None)
        with zipfile.ZipFile(self.old) as z:
            at = {i.filename: i.header_offset + 30 + len(i.filename.encode()) for i in z.infolist()}

        def spoiled(where):
            return whole[:where] + bytes([whole[where] ^ 1]) + whole[where + 1:]
        cases = {"cut short": (whole[:-30], every), "not a zip": (b"hello" * 99, every), "empty": (b"", every),
                 "a damaged file": (spoiled(at["Data/noise.bin"] + 20 + 99), every),       # 20: its ZIP64 field
                 "a damaged file in blocks": (spoiled(at["Data/a.pak.daisyz"] + 20 + 40), every)}
        for name, (body, wrote) in cases.items():      # one is enough to start over
            with self.subTest(name):
                self.old.write_bytes(body)
                got, said = self.make(self.old, to=self.tmp / f"{name}.zip")
                self.assertEqual(got, wrote)
                self.assertIn("All files are compressed again", said)

    def test_a_failed_check_starts_over(self):
        self.make(to=self.old)
        check, asked = game_data.check, []

        def failing(*a):
            asked.append(1)
            return len(asked) > 1 and check(*a)
        with mock.patch.object(game_data, "check", failing):
            wrote, said = self.make(self.old)
        self.assertEqual(len(wrote), 7)
        self.assertIn("failed verification", said)

    def test_the_other_kind_of_zip(self):
        """Large files in blocks are no use to a plain zip, but small ones are, and those that do not shrink."""
        self.make(to=self.old)
        self.assertEqual(self.make(self.old, blocks=False)[0], ["Data/a.pak", "Data/b.pak"])

    def test_nothing_in_common(self):
        other = self.tmp / "other.zip"
        with zipfile.ZipFile(other, "w") as z:
            z.writestr("readme", "x")
        self.assertEqual(len(self.make(other)[0]), 7)

    def test_the_sums_that_a_build_has(self):
        """tools/build_ios.py has read every file already. A file that is not what its sum says is compressed."""
        self.make(to=self.old)
        files = game_data.scan(self.game)[0]
        sums = {rel: game_data.sha256(self.game / rel) for rel in files}
        with mock.patch.object(game_data, "sha256", side_effect=AssertionError):
            self.assertEqual(self.make(self.old, sums=sums)[0], [])


if __name__ == "__main__":
    unittest.main()
