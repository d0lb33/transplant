"""Shaders store a number that is too large as the largest one of the format, also on iOS, which would make it infinite: Direct3D 12 (tools/msc12/target_os.c), 11 (tools/build_dx11lib.py) and 9 (tools/ios_shaderlib.py)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "tools"), str(ROOT / "tests/ios")]
import places  # noqa: E402
import convert_learned_stages as stages  # noqa: E402
import dx12_library as library  # noqa: E402

KIT = places.part("kit/sc")
SHADERS = {"ps": "float4 main(float4 p : SV_Position) : SV_Target { return 1 / (p.x * 1e-9); }",
           "cs": "RWTexture2D<float4> O : register(u0); [numthreads(8, 8, 1)] void main(uint2 p : SV_DispatchThreadID) { O[p] = p.x * 1e9; }"}


def said(lib):
    """how a Metal library rounds what it writes"""
    dump = subprocess.run(["xcrun", "metal-objdump", "--disassemble", lib], check=True, capture_output=True, text=True).stdout
    return set(re.findall(r'"air\.rounding_mode", !"(\w+)"|air\.write_texture_2d\.(rt\w)\.', dump))


@unittest.skipIf(subprocess.run(["xcrun", "-sdk", "iphoneos", "--find", "metal"], capture_output=True).returncode, "needs the Metal toolchain")
class Older(unittest.TestCase):
    """a Mac does it by itself, so nothing of its builds changes"""

    def tool(self, *args):
        subprocess.run([sys.executable, "-B", ROOT / "tools" / args[0], *args[1:]], check=True, capture_output=True)

    def test_direct3d_11(self):
        from test_d3d11_shaders import name, shader
        with tempfile.TemporaryDirectory() as tmp:
            tmp, code = Path(tmp), shader("ps", 1)
            (tmp / "in").mkdir()
            (tmp / f"in/{name('ps', code)}.dxbc").write_bytes(code)
            for sdk, how in (("iphoneos", {("rtz", "")}), ("maccatalyst", set())):
                self.tool("build_dx11lib.py", tmp / "in", tmp / sdk, "--sdk", sdk)
                self.assertEqual(said(tmp / sdk / "shaders.metallib"), how, sdk)

    def test_direct3d_9(self):
        from test_d3d9_shaders import PS, words
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "game").mkdir()
            (tmp / "game/a").write_bytes(words(PS))
            self.tool("find_d3d9_shaders.py", tmp / "game", tmp / "recipes")
            for sdk, how in (("iphoneos", {("rtz", "")}), ("maccatalyst", set())):
                self.tool("ios_shaderlib.py", tmp / "recipes", tmp / sdk / "shaders.metallib", "--sdk", sdk)
                self.assertEqual(said(tmp / sdk / "shaders.metallib"), how, sdk)


@unittest.skipUnless((KIT / "bin/conv12").is_file() and (KIT / "bin/dxc").is_file(), "needs the DAISY app's shader tools")
class Rounding(unittest.TestCase):
    def test_towards_zero(self):
        for sdk in ("macosx", "iphoneos"):
            with self.subTest(sdk), tempfile.TemporaryDirectory() as tmp:
                tmp = Path(tmp)
                for name in ("in", "loose", "own"):
                    (tmp / name).mkdir()
                keys = {}
                for kind, text in SHADERS.items():
                    (tmp / "s.hlsl").write_text(text)
                    subprocess.run([KIT / "bin/dxc", "-T", kind + "_6_0", "-E", "main", "-Fo", tmp / "s.dxc", tmp / "s.hlsl"], check=True, capture_output=True)
                    code = (tmp / "s.dxc").read_bytes()
                    keys[kind] = stages.fnv(code)
                    (tmp / f"loose/own_{keys[kind]:016x}.dxc").write_bytes(code)
                self.assertEqual(library.build(tmp / "in", tmp / "own/dx12.own", sdk, tmp / "loose", jobs=1, report=lambda s: None), 2)
                for kind, how in (("ps", {("rtz", "")}), ("cs", {("", "rtz")})):
                    (tmp / "one.metallib").write_bytes(library.read(tmp / "own/dx12.own", keys[kind], kind)[0])
                    self.assertEqual(said(tmp / "one.metallib"), how)


if __name__ == "__main__":
    unittest.main()
