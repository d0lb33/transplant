"""Geometry shaders that a build makes from the game's files draw what those made for one vertex layout draw (tools/geometry.py)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import array
import math
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

import test_dxbc as T  # puts pe2mac on the path
import dxbc
import test_own12  # puts tools on the path

ROOT = Path(__file__).resolve().parents[2]
import convert_learned_stages as learned  # noqa: E402
import dx12_library  # noqa: E402
import geometry  # noqa: E402

KIT = test_own12.KIT
LINK = "struct V { float2 p : POSITION; float4 c : COLOR0; nointerpolation uint k : KEY; };\n"
VS = LINK + """cbuffer C : register(b0) { float4 m; }; StructuredBuffer<uint> S : register(t2);
V main(float2 p : POSITION, TYPE4 v : VALUE, float2 s : SHIFT1, uint i : SV_VertexID, uint n : SV_InstanceID) {
    V o; o.p = p * m.y + s; o.c = MAKE; o.k = S[0] + i + 100 * n; return o; }"""
GS = LINK + """cbuffer C : register(b0) { float4 size; }; StructuredBuffer<uint> S : register(t2); struct O { float4 p : SV_Position; float4 c : COLOR0; nointerpolation uint k : KEY; };
[maxvertexcount(3)] void main(point V v[1], inout TriangleStream<O> s) { for (uint i = 0; i < 3; i++) { O o; o.p = float4(v[0].p + float2(i & 1, i >> 1) * size.xy, 0, 1); o.c = v[0].c; o.k = v[0].k + 1000 * S[0]; s.Append(o); } }"""
PS = """cbuffer K : register(b1) { uint add; }; float4 main(float4 p : SV_Position, float4 c : COLOR0, nointerpolation uint k : KEY) : SV_Target { return float4(c.xyz + c.w * 0.001, k + add); }"""
ROOT12 = ("RootFlags(ALLOW_INPUT_ASSEMBLER_INPUT_LAYOUT),CBV(b0,visibility=SHADER_VISIBILITY_VERTEX),CBV(b0,visibility=SHADER_VISIBILITY_GEOMETRY),DescriptorTable(SRV(t0,numDescriptors=8),visibility=SHADER_VISIBILITY_VERTEX),"
          "DescriptorTable(SRV(t2),visibility=SHADER_VISIBILITY_GEOMETRY),RootConstants(num32BitConstants=1,b1,visibility=SHADER_VISIBILITY_PIXEL)")


def tokens():
    """the same in Direct3D 11's code: a vertex shader for each kind of number, a geometry and a pixel shader"""
    out = lambda r, m=15: T.operand(dxbc.OUTPUT, r, mask=m)  # noqa: E731
    v = lambda r, **k: T.operand(dxbc.INPUT, r, **k)  # noqa: E731
    cb = T.ins("dcl_constantbuffer", T.operand(dxbc.CB, 0, 1))
    link = [("POSITION", 0, 0, 3, 0, 15), ("COLOR", 0, 0, 3, 1, 15)]
    made = {}
    for name, kind, turn in (("vsf", 3, "mov"), ("vsu", 1, "utof"), ("vsi", 2, "itof")):
        head = [cb, T.ins("dcl_input", v(0, mask=3)), T.ins("dcl_input", v(1, mask=15)), T.ins("dcl_input", v(2, mask=3)), T.ins("dcl_output", out(0)), T.ins("dcl_output", out(1)), T.ins("dcl_temps", tail=[2])]
        made[name] = T.container("vs", head + [
            T.ins("mul", T.R(0, mask=3), v(0), T.operand(dxbc.CB, 0, 0, one=1)), T.ins("add", out(0, 3), T.R(0), v(2)), T.ins("mov", out(0, 12), T.number(0, 0, 0, 0x3f800000)),
            T.ins(turn, T.R(1, mask=15), v(1)), T.ins("mul", out(1), T.R(1), T.operand(dxbc.CB, 0, 0, one=0)), T.ins("ret")],
            [("POSITION", 0, 0, 3, 0, 3), ("VALUE", 0, 0, kind, 1, 15), ("SHIFT", 1, 0, 3, 2, 3)], link)
    ends = [("SV_Position", 0, 1, 3, 0, 15), ("COLOR", 0, 0, 3, 1, 15)]
    corner = lambda r: T.operand(dxbc.INPUT, 0, r)  # noqa: E731
    gs = [cb, T.ins("dcl_input", T.operand(dxbc.INPUT, 1, 0, mask=15)), T.ins("dcl_input", T.operand(dxbc.INPUT, 1, 1, mask=15)), T.ins("dcl_temps", tail=[1]), T.ins("dcl_inputprimitive", bits=1 << 11),
          T.ins("dcl_outputtopology", bits=5 << 11), T.ins("dcl_output_siv", out(0), tail=[1]), T.ins("dcl_output", out(1)), T.ins("dcl_maxout", tail=[3])]
    for x, y in ((0, 0), (0x3f800000, 0), (0, 0x3f800000)):
        gs += [T.ins("mad", out(0, 3), T.operand(dxbc.CB, 0, 0), T.number(x, y, 0, 0), corner(0)), T.ins("mov", out(0, 12), T.number(0, 0, 0, 0x3f800000)), T.ins("mov", out(1), corner(1)), T.ins("emit")]
    made["gs"] = T.container("gs", gs + [T.ins("ret")], link, ends)
    made["ps"] = T.container("ps", [T.ins("dcl_input_ps", v(1, mask=15), bits=2 << 11), T.ins("dcl_output", out(0)), T.ins("mov", out(0), v(1)), T.ins("ret")], ends, [("SV_Target", 0, 0, 3, 0, 15)])
    return made


def probe(name, out, *more):
    subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-Wno-everything", *more, *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")), "-undefined", "dynamic_lookup",
                    *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)), Path(__file__).with_name(name), ROOT / "w64/disk_memory.c", "-o", out], check=True)


@unittest.skipUnless((KIT / "bin/conv12").is_file() and (KIT / "bin/dxbc2dxil").is_file(), "needs the DAISY app's shader tools")
class Geometry(unittest.TestCase):
    def same(self, one, two, size, least):
        """two files of pictures: a format, a way to draw, then size bytes"""
        a, b = one.read_bytes(), two.read_bytes()
        self.assertEqual(len(a), len(b))
        for at in range(0, len(a), size + 8):
            what = tuple(array.array("I", a[at:at + 8]))
            with self.subTest(format=what[0], how=what[1]):
                self.assertEqual(a[at:at + 8], b[at:at + 8])
                x, y = (array.array("f", p[at + 8:at + 8 + size]) for p in (a, b))
                drawn = sum(v != 9 for v in x[3::4])
                self.assertGreater(drawn, least)
                self.assertEqual([(i, p, q) for i, (p, q) in enumerate(zip(x, y)) if not math.isclose(p, q, rel_tol=1e-6) and not (p != p and q != q)][:4], [])

    def test_direct3d_12(self):
        self.direct3d_12("6_0")

    def test_direct3d_12_from_shader_model_6_6(self):       # its code names registers in another way
        self.direct3d_12("6_6")

    def test_direct3d_12_with_shaders_in_the_older_form(self):
        """as Unity gives them: the Direct3D 11 code, with a root signature that names its registers as they are"""
        self.direct3d_12(None)

    def test_direct3d_11(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            for name in ("in", "library", "learn"):
                (tmp / name).mkdir()
            made = tokens()
            for name, code in made.items():
                (tmp / f"in/{name}.dxbc").write_bytes(code)
            self.assertEqual(geometry.write([{(n[:2], c) for n, c in made.items()}], tmp / "library/geometry"), (3, 0))
            said = []
            geometry.prepare(tmp / "library", "macosx", said.append)
            self.assertIn("Geometry shaders ready for any vertex layout: 3 of 3", said)
            probe("geometry64.m", tmp / "probe", "-DDAISY_SHADERS_HERE", "-DDAISY_DXBC_TOOL", ROOT / "w64/dxbc.c")

            def run(sc, out, how, **env):
                r = subprocess.run([tmp / "probe", tmp / "in", tmp / out, how], capture_output=True, text=True, timeout=300,
                                   env={**os.environ, "MTL_DEBUG_LAYER": "1", "CFFIXED_USER_HOME": str(tmp), "W64_SC": str(sc), **env})
                if "no GPU" in r.stdout:
                    self.skipTest("no GPU")
                self.assertEqual(r.returncode, 0, r.stdout + r.stderr[-3000:])
            run(tmp / "library/sc", "any", "any", W64_LEARN_DIR=str(tmp / "learn"))
            learned.convert(tmp / "learn", tmp / "exact", KIT)
            for f in (tmp / "library/sc").glob("ps_*"):
                shutil.copy(f, tmp / "exact")
            run(tmp / "exact", "one", "exact")
            self.same(tmp / "one", tmp / "any", 32 * 32 * 16, 50)

    def direct3d_12(self, model):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            for name in ("in", "game", "library/sc", "learn", "none"):
                (tmp / name).mkdir(parents=True)

            def make(name, profile, text, entry="main"):
                (tmp / "s.hlsl").write_text(text)
                subprocess.run([KIT / "bin/dxc", "-T", profile, "-E", entry, "-Qstrip_rootsignature", "-Fo", tmp / "in" / name, tmp / "s.hlsl"], check=True, capture_output=True)
                return (tmp / "in" / name).read_bytes()
            vs = model and [make(f"vs{k}.dxc", f"vs_{model}", VS.replace("TYPE", t).replace("MAKE", m)) for k, t, m in (
                ("f", "float", "v * m.x"), ("u", "uint", "float4(v & 65535) * m.x"), ("i", "int", "float4(v % 65536) * m.x"))]
            gs, ps = model and make("gs.dxc", f"gs_{model}", GS), model and make("ps.dxc", f"ps_{model}", PS)
            make("root.rts", "rootsig_1_1", f'#define RS "{ROOT12}"\n', "RS")
            if model:
                test_own12.archive(tmp / "game/a.utoc", [test_own12.group(c) for c in (*vs, gs, ps)], kinds=[0, 0, 0, 4, 3])
            else:                       # what tools/find_d3d11_shaders.py --older leaves
                (tmp / "library/dxil").mkdir()
                made = tokens()
                for name, code in made.items():
                    (tmp / f"in/{name}.dxc").write_bytes(code)
                    if name != "gs":
                        (tmp / f"library/dxil/own_{learned.fnv(code):016x}.dxc").write_bytes(code)
                geometry.write([{(n[:2], c) for n, c in made.items()}], tmp / "library/geometry")
            dx12_library.build(tmp / "game", tmp / "library/sc/dx12.own", "macosx", tmp / "library/dxil", report=lambda t: None, jobs=2)
            said = []
            geometry.find12(tmp / "game", tmp / "library", said.append)
            geometry.prepare(tmp / "library", "macosx", said.append)
            self.assertIn("Direct3D 12 geometry shaders in the game's files: 1, with 3 vertex shaders", said)
            self.assertIn(f"Geometry shaders ready for any vertex layout: {'3 of 3' if model else '6 of 6'}", said)     # the older ones for Direct3D 11 too
            before = len(said)
            geometry.find12(tmp / "game", tmp / "library", said.append)
            geometry.prepare(tmp / "library", "macosx", said.append)
            self.assertEqual(len(said), before)          # a second build has nothing to do
            probe("geometry12.m", tmp / "probe")

            def run(sc, out, how, **env):
                r = subprocess.run([tmp / "probe", sc, tmp / "in", tmp / out, how], capture_output=True, text=True, timeout=300, env={**os.environ, "MTL_DEBUG_LAYER": "1", **env})
                if "no GPU" in r.stdout:
                    self.skipTest("no GPU")
                return r
            r = run(tmp / "library/sc", "any", "any", W64_LEARN_DIR=str(tmp / "learn"))
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr[-3000:])
            learned.convert(tmp / "learn", tmp / "exact", KIT)      # what that run recorded, as the next build makes it
            shutil.copy(tmp / "library/sc/dx12.own", tmp / "exact")
            r = run(tmp / "exact", "one", "exact")
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr[-3000:])
            self.same(tmp / "one", tmp / "any", 32 * 32 * 16, 50)


if __name__ == "__main__":
    unittest.main()
