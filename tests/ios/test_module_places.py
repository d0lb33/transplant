"""A game's modules stay where they were, whatever comes with them (tools/module_places.py, tools/build_ios.py)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import json
from pathlib import Path
import struct
import sys
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(HERE / "tools"))
import module_places  # noqa: E402
try:
    import build_ios  # noqa: E402
    import rebuild_ios  # noqa: E402
except ImportError:
    build_ios = rebuild_ios = None


@unittest.skipUnless(build_ios, "needs Capstone")
class Places(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.dir = Path(t.name)
        self.file = self.dir / "Shared/modules.json"

    def build(self, modules, sdk="iphoneos", path=None):
        """{name: (number, address)} as one build has them"""
        names, sizes = list(modules), list(modules.values())
        record = module_places.Record(path or self.file)
        numbers = record.number(names)
        at, _ = build_ios.layout64(sdk, names, [f"m{n}" for n in numbers], [True] * len(names), sizes, lambda *a: False,
                                   bases=build_ios.settled64(record, names))
        build_ios.keep64(record, names, sizes, at)
        taken = sorted((a, a + n) for a, n in zip(at, sizes))
        self.assertTrue(all(b + 0x10000 <= c for (_, b), (c, _) in zip(taken, taken[1:])), "two overlap")
        self.assertEqual(len(set(numbers)), len(numbers))
        return dict(zip(names, zip(numbers, at)))

    GAME = {f"{k}.dll": 0x40000 * (k % 7 + 1) for k in range(40)} | {"game.exe": 0x900000}

    def test_a_first_build_is_as_without_the_file(self):
        got = self.build(self.GAME)
        self.assertEqual([v[1] for v in got.values()], build_ios.bases64(list(self.GAME.values()), "iphoneos"))
        self.assertEqual([v[0] for v in got.values()], list(range(len(self.GAME))))

    def test_another_order_a_new_one_and_one_left_out(self):
        first = self.build(self.GAME)
        turned = dict(reversed(list(self.GAME.items())))
        self.assertEqual(self.build(turned), first)
        more = {"new.dll": 0x700000, **self.GAME}
        second = self.build(more)
        self.assertEqual({k: second[k] for k in first}, first)
        fewer = {k: v for k, v in turned.items() if k != "3.dll"}
        self.assertEqual(self.build(fewer), {k: first[k] for k in fewer})
        self.assertEqual(self.build(more), second, "what another file set has keeps its place")

    def test_a_mac_and_an_iphone_build_have_the_same(self):
        first = self.build(self.GAME)
        self.assertEqual(self.build(dict(reversed(list(self.GAME.items()))), "maccatalyst"), first)

    def test_only_one_that_grew_moves(self):
        first = self.build(self.GAME)
        second = self.build(self.GAME | {"5.dll": 0x5000000})
        self.assertEqual([k for k in first if first[k] != second[k]], ["5.dll"])
        self.assertEqual(second["5.dll"][0], first["5.dll"][0])

    def test_many_modules_with_little_room(self):
        many = {f"{k}.dll": 0x100000 * (k % 30 + 1) for k in range(230)}
        first = self.build(many)
        second = self.build({"one more.dll": 0x200000, **dict(reversed(list(many.items())))})
        self.assertEqual({k: second[k] for k in many}, first)

    def test_others_give_way_when_there_is_no_room(self):
        self.build({f"old {k}.dll": 0x3000000 for k in range(60)} | {"game.exe": 0x100000})
        self.assertEqual(len(self.build({f"new {k}.dll": 0x3000000 for k in range(60)} | {"game.exe": 0x100000})), 61)
        with self.assertRaises(SystemExit):
            self.build({f"{k}.dll": 0x3000000 for k in range(190)})

    def test_a_damaged_file_is_a_first_build(self):
        first = self.build(self.GAME)
        for text in ("", "[]", "{}", '{"version": 1}', '{"version": 1, "numbers": {"a": 1, "b": 1}, "at": {}}', '{"version": 9}'):
            self.file.write_text(text)
            self.assertEqual(self.build(self.GAME), first, text)
        self.assertEqual(json.loads(self.file.read_text())["version"], module_places.VERSION)

    def test_two_with_one_name(self):
        self.assertEqual(module_places.names_of(["Bin/A.dll", "x/b.dll", "y\\B.dll"]), ["a.dll", "x/b.dll", "y/b.dll"])

    def dll(self, name, size, base=0x400000):
        b = bytearray(1024)
        b[:2], b[60:64], b[64:68] = b"MZ", struct.pack("<I", 64), b"PE\0\0"
        struct.pack_into("<I", b, 64 + 24 + 28, base)
        struct.pack_into("<I", b, 64 + 24 + 56, size)
        (self.dir / name).write_bytes(b)

    def test_32_bit(self):
        self.dll("game.exe", 0x300000)
        for k, n in enumerate("abcdef"):
            self.dll(n + ".dll", 0x30000 * (k + 1))

        def build(*names, places=self.file):
            jobs, regs = build_ios.guest_modules(str(self.dir), "/out", str(self.dir / "game.exe"), [n + ".dll" for n in names], ("iphoneos", ""),
                                                 "18.0", "", places=places)
            taken = sorted((j[2], j[2] + r[2]) for j, r in zip(jobs, regs))
            self.assertTrue(all(b <= c for (_, b), (c, _) in zip(taken, taken[1:])))
            return {j[1]: j[2] for j in jobs}
        first = build(*"abcde")
        self.assertEqual(first, build(*"abcde", places=None))
        self.assertEqual(build(*"edcba"), first)
        more = build(*"fbacde")
        self.assertEqual({k: more[k] for k in first}, first)

    def test_the_order_of_loading_is_not_that_of_the_numbers(self):
        src = self.dir / "src64"
        src.mkdir()
        for n in (0, 7, 3, 5):
            (src / f"m{n}.s").write_text(f".quad {n << 20:#x}, 0x1000, 0x0\n.byte {ord('a') + n}, 0\n")
        (src / "mods.c").write_text(build_ios.mods_source(["m7", "m0", "m3"]))
        self.assertEqual([m[:2] for m in rebuild_ios.modules(src)], [("m7", "h"), ("m0", "a"), ("m3", "d")])


if __name__ == "__main__":
    unittest.main()
