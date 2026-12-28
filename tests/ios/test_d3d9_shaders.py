import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest
import zipfile
import zlib

ROOT = Path(__file__).resolve().parents[2]
VS = [0xFFFE0300, 0x0200001F, 0x80000000, 0x900F0000, 0x0200001F, 0x80000000, 0xE00F0000, 0x02000001, 0xE00F0000, 0x90E40000, 0xFFFF]
PS = [0xFFFF0300, 0x0002FFFE, 0x42415443, 0, 0x05000051, 0xA00F0000, 0x3F800000, 0, 0, 0, 0x02000001, 0x800F0800, 0xA0E40000, 0xFFFF]
PS2 = [0xFFFF0200, 0x05000051, 0xA00F0000, 0, 0, 0, 0, 0x02000001, 0x800F0800, 0xA0E40000, 0xFFFF]
PS11 = [0xFFFF0101, 81, 0xA00F0000, 0x3F000000, 0, 0, 0, 1, 0x800F0000, 0xA0E40000, 0xFFFF]


def words(code):
    return struct.pack(f"<{len(code)}I", *code)


def name(code):
    h = 0xCBF29CE484222325
    for c in words(code):
        h = (h ^ c) * 0x100000001B3 & (1 << 64) - 1
    return f"{'ps' if code[0] >> 16 == 0xFFFF else 'vs'}_{h:016x}"


@unittest.skipUnless(sys.platform == "darwin", "needs clang")
class FindTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)

    def run_tool(self, tool, *args):
        r = subprocess.run([sys.executable, "-I", "-B", ROOT / "tools" / tool, *args], capture_output=True, text=True, timeout=120)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        return r.stdout

    def test_finds_them_however_they_are_stored(self):
        game, recipes = self.tmp / "game", self.tmp / "recipes"
        (game / "sub").mkdir(parents=True)
        (game / "empty").touch()
        (game / "game.dll").write_bytes(b"MZ\1" + words(VS) + b"xyz")
        with zipfile.ZipFile(game / "data.pak", "w", zipfile.ZIP_DEFLATED) as z:
            z.writestr("a.fx", b"12345" + words(PS))
        # an archive of the game's own: two streams, a broken one, and one with a shader that is there twice
        (game / "sub/level.rpack").write_bytes(b"RP\x78\x9c" + zlib.compress(b"text" * 99) + b"\0" + zlib.compress(b"ab" + words(PS2) + words(VS), 1)
                                               + zlib.compress(words(PS11) * 2)[:-1] + b"\x78\xda" + zlib.compress(b"?" + words(PS11), 9))
        near = [[0xFFFF0300, 0xFFFF], [0xFFFF0300, 0x02000001, 0x000F0800, 0xA0E40000, 0xFFFF],         # nothing in it; a register without its mark
                [0xFFFF0102, 0x074A0001, 0xFFFF1323, 0xFFFF], [0xFFFF0300, 0x02000001, 0x800F0800], [0xFFFE0300, 0x02000070, 0x800F0800, 0xA0E40000, 0xFFFF]]
        (game / "noise.bin").write_bytes(b"".join(b"\7" + words(n) + b"\x12\x34\x56\x78\xff" * 3 for n in near))
        self.assertIn("files: 4", self.run_tool("find_d3d9_shaders.py", game, recipes))
        self.assertEqual({f.name for f in recipes.iterdir()}, {name(s) + ".recipe" for s in (VS, PS, PS2, PS11)})
        kept = recipes / (name(PS) + ".recipe")
        self.assertTrue(kept.read_bytes().endswith(words(PS)))
        kept.write_bytes(b"from the Mac app")                    # one that is there already is left alone
        self.run_tool("find_d3d9_shaders.py", game, recipes)
        self.assertEqual(kept.read_bytes(), b"from the Mac app")

    @unittest.skipIf(subprocess.run(["xcrun", "metal", "--version"], capture_output=True).returncode, "needs the Metal compiler")
    def test_only_new_ones_are_compiled_again(self):
        game, recipes, out = self.tmp / "game", self.tmp / "recipes", self.tmp / "out/shaders.metallib"
        game.mkdir()
        (game / "a").write_bytes(words(VS) + words(PS))
        self.run_tool("find_d3d9_shaders.py", game, recipes)
        (recipes / "ps_broken.recipe").write_bytes(b"no shader")
        said = self.run_tool("ios_shaderlib.py", recipes, out, "--sdk", "maccatalyst")
        self.assertIn("1 of 3 shaders failed", said)
        self.assertIn("with 2 shaders", said)
        (recipes / "ps_broken.recipe").unlink()
        airs = {f: f.stat().st_mtime_ns for f in (self.tmp / "out/shaders-air").iterdir()}
        (game / "a").write_bytes(words(PS2))
        self.run_tool("find_d3d9_shaders.py", game, recipes)
        os.unlink(recipes / (name(VS) + ".recipe"))
        self.assertIn("with 2 shaders", self.run_tool("ios_shaderlib.py", recipes, out, "--sdk", "maccatalyst"))
        now = {f: f.stat().st_mtime_ns for f in (self.tmp / "out/shaders-air").iterdir()}
        same = [f for f in now if airs.get(f) == now[f]]
        self.assertEqual((len(now), [f.name[:19] for f in same]), (2, [name(PS)]))


if __name__ == "__main__":
    unittest.main()
