"""Exercise the actual native ZIP reader, profile store and both guest runtimes' filesystem interface."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import json
import os
from pathlib import Path
import plistlib
import stat
import subprocess
import sys
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[2]


@unittest.skipUnless(sys.platform == "darwin", "Foundation required")
class Mods(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.exe = Path(tmp.name) / "probe"
        subprocess.run(["clang", "-fobjc-arc", "-DDAISY_MODS=1", "-Iios", "-Iruntime", "-framework",
                        "Foundation", "-lz", "ios/game_import.m", "ios/zip_stream.m", "ios/zip_blocks.c", "ios/Mods.m", "ios/ModPackage.m",
                        "tests/ios/mods_main.m", "-o", cls.exe], cwd=ROOT, check=True)

    def setUp(self):
        td = tempfile.TemporaryDirectory()
        self.addCleanup(td.cleanup)
        self.tmp = Path(td.name)
        self.game = self.tmp / "game"
        self.data = self.game / "data"
        (self.data / "Art").mkdir(parents=True)

    def package(self, files, name="example.zip"):
        path = self.tmp / name
        with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
            for k, v in files.items():
                z.writestr(k, v)
        return path

    def probe(self, *args, expect=0):
        result = subprocess.run([self.exe, self.game, *args], capture_output=True, text=True)
        self.assertEqual(result.returncode, expect, result.stderr)
        return result.stderr

    def test_documents_inbox(self):
        docs = self.tmp / "Documents"
        docs.mkdir()
        self.probe("--inbox", docs)
        folder = docs / "Mods"
        self.assertTrue(folder.is_dir())
        folder.rename(docs / "mods")
        folder = docs / "mods"
        package = {"manifest.json": '{"name":"Local"}', "files/example.txt": "one"}
        first = self.package(package, folder / "A.ZIP")
        original = first.read_bytes()
        self.package(package, folder / "B.DaisyMod")
        self.package(package, docs / "game.zip")
        (folder / "link.zip").symlink_to(first)
        (folder / "empty.zip").touch()
        (folder / "nested.zip").mkdir()
        (folder / ".copy.zip").write_bytes(original)
        (folder / "readme").write_text("note")
        self.assertEqual(self.probe("--inbox", docs).splitlines(), ["pending A.ZIP", "pending B.DaisyMod"])
        result = self.probe("--inbox", docs, "mods/A.ZIP")
        self.assertNotIn("pending A.ZIP", result)
        self.assertEqual(first.read_bytes(), original)
        self.assertEqual(self.probe("--inbox", docs), "pending B.DaisyMod\n")
        self.package({**package, "files/second": "two"}, first)
        self.assertIn("pending A.ZIP", self.probe("--inbox", docs))
        self.probe("--inbox", docs, "mods/link.zip", expect=2)
        self.package({"../escape": "unsafe"}, folder / "bad.zip")
        self.probe("--inbox", docs, "mods/bad.zip", expect=2)
        self.assertEqual(len(list((self.tmp / ".mods-game/packages").iterdir())), 1)

    def test_documents_inbox_rejects_linked_folder(self):
        docs = self.tmp / "Documents"
        docs.mkdir()
        (docs / "Mods").symlink_to(self.tmp, target_is_directory=True)
        self.probe("--inbox", docs, expect=1)

    def test_profiles_lookup_union_writes_and_removal(self):
        stamps = {}
        for rel in ("Art/Tree.bin", "changed.ini", "deleted.dat"):
            dest = self.data / rel
            dest.write_text("original")
            st = dest.stat()
            stamps[rel] = ["hash", st.st_size, *divmod(st.st_mtime_ns, 10**9)]
        manifest = self.game / ".daisy-import.plist"
        manifest.write_bytes(plistlib.dumps(stamps))
        (self.data / "changed.ini").write_text("user settings")
        (self.data / "deleted.dat").unlink()
        (self.data / "save.dat").write_text("player")
        (self.data / "link").symlink_to(self.tmp)
        (self.data / "Art/original").touch()
        first = self.package({"manifest.json": json.dumps({"name": "A"}), "files/ART/Tree.bin": "mod A",
                              "files/art/new/assets.txt": "new", "files/changed.ini": "no",
                              "files/deleted.dat": "no", "files/save.dat": "no", "files/link/outside": "no"})
        second = self.package({"Pack/Meta.ini": "[Miscellaneous]\nTitle=B\nRequiredHack=CustomFiles\n",
                               "Pack/CustomFiles\\art\\tree.bin": "B"}, "legacy.zip")
        self.probe(first, second)
        self.assertEqual(plistlib.loads(manifest.read_bytes()), stamps)
        self.assertEqual((self.data / "save.dat").read_text(), "player")
        self.assertFalse((self.tmp / "outside").exists())

    def test_unsupported(self):
        for path, reason in [("CustomFiles.ini", "rules"), ("AdditionalFiles/m", "merging"),
                             ("CustomFiles/a.lua", "Lua"), ("native.dll", "plugins"), ("a.exe", "native")]:
            archive = self.package({"Meta.ini": "Title=Test", "CustomFiles/foo": "data", path: "x=y"})
            self.assertIn(reason, self.probe(archive, expect=2))
        archive = self.package({"Meta.ini": "Title=Test\nRequiredHack=Whatever", "CustomFiles/a": ""})
        self.assertIn("Whatever", self.probe(archive, expect=2))

    def test_invalid(self):
        link = zipfile.ZipInfo("files/link")
        link.external_attr = (stat.S_IFLNK | 0o777) << 16
        for bad in ["../evil", "/abs", r"files\..\evil", "C:/escape", "files/NUL.txt", "files//x",
                    "files/name. ", "files/a/B", "files/a/b/c", "files/../", link]:
            with self.subTest(path=bad):
                self.probe(self.package({"manifest.json": '{"name":"A"}', "files/A/b": "a", bad: "x"}), expect=1)
        self.probe(self.package({"manifest.json": '{"name": 42}', "files/a": "a"}), expect=1)
        archive = self.package({"manifest.json": '{"name":"A"}', "files/a": "hi"})
        data = bytearray(archive.read_bytes())
        data[data.rindex(b"PK\1\2") + 16] ^= 1
        archive.write_bytes(data)
        self.probe(archive, expect=1)
        self.assertFalse(any((self.tmp / ".mods-game/packages").iterdir()))
