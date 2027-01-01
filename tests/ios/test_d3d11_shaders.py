"""Direct3D 11 shaders come out of a game's files and into a library for iPhone."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import json
import lzma
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest
import zipfile
import zlib

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "tools"), str(ROOT / "tests/ios")]
import unity_shaders  # noqa: E402
from test_dxbc import DCL, IN, OUT, container, ins, operand, dxbc  # noqa: E402


def shader(kind, n):
    """a different one for each n"""
    return container(kind, DCL[1:] + [ins("mov", operand(dxbc.OUTPUT, 0, mask=15), [2 | dxbc.IMM << 12, n, n, n, n]), ins("ret")], IN if kind == "ps" else (),
                     OUT if kind == "ps" else [("SV_Position", 0, 1, 3, 0, 15)])


def name(kind, code):
    return f"{kind}_{unity_shaders.fnv(code):016x}"


class FindTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.game = self.tmp / "game"
        self.game.mkdir()

    def run_tool(self, tool, *args, code=0):
        r = subprocess.run([sys.executable, "-I", "-B", ROOT / "tools" / tool, *args], capture_output=True, text=True, timeout=120)
        self.assertEqual(r.returncode, code, r.stdout + r.stderr)
        return r.stdout + r.stderr

    def test_finds_them_however_they_are_stored(self):
        a, b, c, d, e = shader("ps", 1), shader("vs", 2), shader("ps", 3), shader("vs", 4), shader("ps", 5)
        (self.game / "empty").touch()
        (self.game / "game.exe").write_bytes(b"MZ\1" + a + b"xyz" + b + a)
        with zipfile.ZipFile(self.game / "data.zip", "w", zipfile.ZIP_DEFLATED) as z:
            z.writestr("a.cso", c)
        (self.game / "level.pak").write_bytes(b"PK?" + zlib.compress(b"ab" + d))
        (self.game / "like_unity.bin").write_bytes(struct.pack(">6I", 1, 2, 20, 3, 0, 0) + b"??" + e)   # the start of a Unity file, but not one
        newer = bytearray(shader("ps", 6))
        at = newer.index(b"SHEX") + 8
        newer[at] = 0x51                                                                                  # Direct3D 12
        (self.game / "no.bin").write_bytes(bytes(newer) + b"DXBC" * 9 + bytes(16) + struct.pack("<3I", 1, 40, 31) + bytes(8) + shader("ps", 7)[:-4])
        out = self.tmp / "out"
        self.assertIn("files: 5", self.run_tool("find_d3d11_shaders.py", self.game, out))
        self.assertEqual({f.stem for f in out.iterdir()}, {name(k, s) for k, s in (("ps", a), ("vs", b), ("ps", c), ("vs", d), ("ps", e))})

    def test_direct3d_12_gets_the_older_ones_if_the_game_gives_it_those(self):
        a, b, c = shader("ps", 1), shader("vs", 2), bytearray(shader("vs", 6))
        c[c.index(b"SHEX") + 8] = 0x51
        (self.game / "game.exe").write_bytes(b"MZ" + a + b + c)
        for n, (more, want) in enumerate((((), {bytes(c)}), (("--older",), {a, b, bytes(c)}), (("--older-alone",), {bytes(c)}),       # version 5.1 is for nothing else
                                          (("--older-alone",), {a, b}))):
            if n == 3:
                (self.game / "game.exe").write_bytes(b"MZ" + a + b)
            out = self.tmp / f"out{n}"
            self.run_tool("find_d3d11_shaders.py", self.game, out / "11", "--dxil", out / "12", *more)
            self.assertEqual({f.stem for f in (out / "11").iterdir()}, {name("ps", a), name("vs", b)})
            self.assertEqual({f.name: f.read_bytes() for f in (out / "12").iterdir()}, {f"{name('own', x)}.dxc": x for x in want})

    def test_finds_them_in_lzma(self):
        """With and without the size after the settings, one after another with no mark at their end, and next to things that only look like it."""
        def packed(data, window=18):
            return lzma.compress(data, lzma.FORMAT_ALONE, filters=[{"id": lzma.FILTER_LZMA1, "dict_size": 1 << window}])
        def bare(data, window=18):      # no size, and cut where the data ends, as an archive with its own index does
            whole = packed(data, window)
            return whole[:5] + whole[13:]
        some = [shader("ps" if n % 2 else "vs", n) for n in range(1, 9)]
        many = b"".join(shader("ps", n) for n in range(100, 400))
        (self.game / "own.pack").write_bytes(b"PACK" + b"".join(struct.pack("<I", 5) + bare(b"\0name" + s, 16 + n) + bytes(range(n + 9)) for n, s in enumerate(some[:6])))
        (self.game / "a.lzma").write_bytes(packed(some[6]))
        with zipfile.ZipFile(self.game / "data.zip", "w", zipfile.ZIP_STORED) as z:
            z.writestr("b.bin", b"??" + bare(some[7]) + b"\xff" * 40)
        (self.game / "big.pack").write_bytes(bare(many) + b"\x5d\0\0\4\0" * 50 + b"\x5d\0\0\4\0\0" + bytes(90))
        out = self.tmp / "out"
        self.assertIn("files: 308", self.run_tool("find_d3d11_shaders.py", self.game, out))
        self.assertLessEqual({name("ps" if n % 2 else "vs", s) for n, s in enumerate(some, 1)}, {f.stem for f in out.iterdir()})

    def test_none(self):
        (self.game / "a.txt").write_text("DXBC")
        self.assertIn("files: 0", self.run_tool("find_d3d11_shaders.py", self.game, self.tmp / "out"))
        self.assertEqual(list((self.tmp / "out").iterdir()), [])

    @unittest.skipIf(subprocess.run(["xcrun", "-sdk", "iphoneos", "--find", "metal"], capture_output=True).returncode, "needs the Metal toolchain")
    def test_library(self):
        found = self.tmp / "found"
        found.mkdir()
        good, broken = shader("ps", 1), bytearray(shader("ps", 2))
        broken[broken.index(b"ISGN") + 8] = 0xFF                 # says it has 255 inputs
        (found / f"{name('ps', good)}.dxbc").write_bytes(good)
        (found / "ps_broken.dxbc").write_bytes(broken)
        self.assertIn("1 shaders built, 1 not", self.run_tool("build_dx11lib.py", found, self.tmp / "lib", "--sdk", "iphoneos"))
        self.assertEqual(list(json.loads((self.tmp / "lib/shaders.json").read_text())), [name("ps", good)])
        self.assertEqual((self.tmp / "lib/shaders.metallib").read_bytes()[:4], b"MTLB")
        # what is compiled is kept: only a new shader is compiled, and the libraries are the same as without
        kept, more = self.tmp / "kept", shader("ps", 3)
        args = ("--sdk", "iphoneos", "--cache", kept)
        self.assertIn("0 of 1 shaders are ready", self.run_tool("build_dx11lib.py", found, self.tmp / "lib", *args))
        first = {f.name: f.stat().st_ino for f in kept.iterdir()}
        (found / f"{name('ps', more)}.dxbc").write_bytes(more)
        self.assertIn("1 of 2 shaders are ready", self.run_tool("build_dx11lib.py", found, self.tmp / "lib", *args))
        self.assertIn("2 of 2 shaders are ready", self.run_tool("build_dx11lib.py", found, self.tmp / "again", *args))
        self.assertEqual({f.name: f.stat().st_ino for f in kept.iterdir() if f.name in first}, first)
        self.run_tool("build_dx11lib.py", found, self.tmp / "plain", "--sdk", "iphoneos")
        for made in ("shaders.json", "shaders.metallib"):
            self.assertEqual((self.tmp / "again" / made).read_bytes(), (self.tmp / "plain" / made).read_bytes())
        self.assertIn("0 of 2 shaders are ready", self.run_tool("build_dx11lib.py", found, self.tmp / "sim", "--sdk", "iphonesimulator", "--cache", kept))
        (found / f"{name('ps', more)}.dxbc").unlink()
        (found / f"{name('ps', good)}.dxbc").unlink()
        self.assertIn("None of 1 shaders", self.run_tool("build_dx11lib.py", found, self.tmp / "none", "--sdk", "iphoneos", code=1))


if __name__ == "__main__":
    unittest.main()
