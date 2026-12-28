"""Shaders from Apple's converter store a number that is too large as the largest one of the format, also on iOS, which would make it infinite (tools/msc12/target_os.c)."""
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import build_ios  # noqa: E402
import convert_learned_stages as stages  # noqa: E402
import dx12_library as library  # noqa: E402

KIT = build_ios.SHADER_KIT
SHADERS = {"ps": "float4 main(float4 p : SV_Position) : SV_Target { return 1 / (p.x * 1e-9); }",
           "cs": "RWTexture2D<float4> O : register(u0); [numthreads(8, 8, 1)] void main(uint2 p : SV_DispatchThreadID) { O[p] = p.x * 1e9; }"}


@unittest.skipUnless((KIT / "bin/conv12").is_file() and (KIT / "bin/dxc").is_file(), "needs the DAISY app's shader tools")
class Rounding(unittest.TestCase):
    def said(self, lib, folder):
        """how a Metal library rounds what it writes"""
        (folder / "one.metallib").write_bytes(lib)
        dump = subprocess.run(["xcrun", "metal-objdump", "--disassemble", folder / "one.metallib"], check=True, capture_output=True, text=True).stdout
        return set(re.findall(r'"air\.rounding_mode", !"(\w+)"|air\.write_texture_2d\.(rt\w)\.', dump))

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
                self.assertEqual(self.said(library.read(tmp / "own/dx12.own", keys["ps"], "ps")[0], tmp), {("rtz", "")})
                self.assertEqual(self.said(library.read(tmp / "own/dx12.own", keys["cs"], "cs")[0], tmp), {("", "rtz")})


if __name__ == "__main__":
    unittest.main()
