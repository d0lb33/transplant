"""Geometry shaders and tessellation that a build makes from the game's files draw what those made for one vertex layout draw (tools/geometry.py)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import array
import math
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor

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
HS = LINK + """cbuffer C : register(b0) { float4 size; }; struct F { float e[3] : SV_TessFactor; float i : SV_InsideTessFactor; float2 add : ADD; };
F whole(InputPatch<V, 3> v, uint id : SV_PrimitiveID) { F f; f.e[0] = 2 + id % 3; f.e[1] = 3; f.e[2] = 4; f.i = 3; f.add = size.xy; return f; }
[domain("tri")] [partitioning("integer")] [outputtopology("triangle_cw")] [outputcontrolpoints(3)] [patchconstantfunc("whole")] V main(InputPatch<V, 3> v, uint i : SV_OutputControlPointID) { return v[i]; }"""
DS = LINK + """struct F { float e[3] : SV_TessFactor; float i : SV_InsideTessFactor; float2 add : ADD; }; StructuredBuffer<uint> S : register(t2); struct O { float4 p : SV_Position; float4 c : COLOR0; nointerpolation uint k : KEY; };
[domain("tri")] O main(F f, float3 u : SV_DomainLocation, const OutputPatch<V, 3> v) { O o; o.p = float4(v[0].p * u.x + v[1].p * u.y + v[2].p * u.z + f.add * u.yz, 0, 1); o.c = v[0].c * u.x + v[1].c * u.y + v[2].c * u.z; o.k = v[0].k + 1000 * S[0]; return o; }"""
# A target full of patches. Neighbors share the factor of the side between them, and everything inside is a little uneven.
FULL = """cbuffer C : register(b0) { uint seed; float big; uint cells; }; struct V { float2 p : POSITION; }; struct F { float e[SIDES] : SV_TessFactor; INNER : SV_InsideTessFactor; };
float some(uint x) { x = x * 747796405u + seed * 2891336453u + 1; x = ((x >> ((x >> 28) + 4)) ^ x) * 277803737u; x ^= x >> 22; return (x & 3) == 0 ? 1 : 1 + (x >> 8 & 0xffff) / 65535. * (big - 1); }
float side(uint x, uint y, uint way) { return some(4 * (y * 64 + x) + way); }
// just above a whole step two rings of points all but meet, and bending would put one over the other, on Windows too: not in here
float inner(uint x) { float f = some(x); return PAR < 0 ? f : 2 * ceil((f - PAR) / 2) + PAR + (f < 1.5 ? 2 : 0) - .5 * frac(f * 7); }
float2 bent(float2 p) { float2 in_ = saturate(p) * saturate(cells - p); return p + .04 / big * in_.x * in_.y * sin(p.x * 9.3) * sin(p.y * 8.1 + 1); }"""
FULL_VS = "V main(uint i : SV_VertexID) { uint at = i / SIDES, k = i % SIDES; V o; o.p = CORNER; return o; }"
FULL_HS = """F whole(InputPatch<V, SIDES> v, uint id : SV_PrimitiveID) { F f; uint at = id / PER, x = at % cells, y = at / cells; FACTORS return f; }
[domain(DOMAIN)] [partitioning(STEPS)] [outputtopology(WAY)] [outputcontrolpoints(SIDES)] [patchconstantfunc("whole")] V main(InputPatch<V, SIDES> v, uint i : SV_OutputControlPointID) { return v[i]; }"""
FULL_DS = "[domain(DOMAIN)] float4 main(F f, WHERE u : SV_DomainLocation, const OutputPatch<V, SIDES> v) : SV_Position { float2 p = bent(MIX); return float4(p / cells * 2 - 1, 0, 1); }"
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
    def same(self, one, two, size, least, near=1e-6):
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
                self.assertEqual([(i, p, q) for i, (p, q) in enumerate(zip(x, y)) if not math.isclose(p, q, rel_tol=near) and not (p != p and q != q)][:4], [])

    def test_direct3d_12(self):
        self.direct3d_12("6_0")

    def test_direct3d_12_from_shader_model_6_6(self):       # its code names registers in another way
        self.direct3d_12("6_6")

    def test_direct3d_12_with_shaders_in_the_older_form(self):
        """as Unity gives them: the Direct3D 11 code, with a root signature that names its registers as they are"""
        self.direct3d_12(None)

    def test_direct3d_12_tessellation(self):
        self.direct3d_12("6_0", patch=True)

    def test_every_pixel_of_many_patches_once(self):
        """what tools/tessellate.hlsl puts together has neither gaps nor triangles that lie over each other"""
        corner = "float2(at % cells + (k == 1 || k == 2), at / cells + (k > 1))"
        half = "float2(at / 2 % cells + (at & 1 ? k != 1 : k == 1), at / 2 / cells + (at & 1 ? k != 2 : k == 2))"     # both go round the same way
        kinds = [(sides, steps, way) for sides in (3, 4) for steps, way in (("integer", "cw"), ("fractional_odd", "ccw"), ("fractional_even", "cw"), ("pow2", "ccw"))]

        def one(kind):
            sides, steps, way = kind
            with tempfile.TemporaryDirectory() as tmp:
                tmp = Path(tmp)
                (tmp / "in").mkdir()
                names = {"SIDES": sides, "INNER": "float i" if sides == 3 else "float i[2]", "DOMAIN": '"tri"' if sides == 3 else '"quad"', "STEPS": f'"{steps}"', "WAY": f'"triangle_{way}"',
                         "CORNER": half if sides == 3 else corner, "WHERE": "float3" if sides == 3 else "float2",
                         "FACTORS": "f.e[0] = side(x, y, 2); f.e[1] = side(x + (id & 1), y, 0); f.e[2] = side(x, y + (id & 1), 1); f.i = inner(~id);" if sides == 3 else
                                    "f.e[0] = side(x, y, 0); f.e[1] = side(x, y, 1); f.e[2] = side(x + 1, y, 0); f.e[3] = side(x, y + 1, 1); f.i[0] = inner(~id); f.i[1] = inner(id + 99999);",
                         "PER": 5 - sides, "PAR": {"fractional_odd": 1, "fractional_even": 0}.get(steps, -1),
                         "MIX": "v[0].p * u.x + v[1].p * u.y + v[2].p * u.z" if sides == 3 else "lerp(lerp(v[0].p, v[1].p, u.x), lerp(v[3].p, v[2].p, u.x), u.y)"}
                if way == "cw":         # the corners go the other way round too, so both show their front
                    names["CORNER"] = names["CORNER"].replace("float2(", "float2(cells - (").replace(", at", "), at", 1)
                code = {}
                for name, text in (("vs", FULL + FULL_VS), ("hs", FULL + FULL_HS), ("ds", FULL + FULL_DS), ("ps", "float main() : SV_Target { return 1; }")):
                    (tmp / f"{name}.hlsl").write_text(text)
                    subprocess.run([KIT / "bin/dxc", "-T", name + "_6_0", "-E", "main", *(x for k, v in names.items() for x in ("-D", f"{k}={v}")), "-Fo", tmp / f"in/{name}.dxc", tmp / f"{name}.hlsl"], check=True, capture_output=True)
                    code[name] = (tmp / f"in/{name}.dxc").read_bytes()
                (tmp / "r.hlsl").write_text('#define RS "RootConstants(num32BitConstants=3,b0)"\n')
                subprocess.run([KIT / "bin/dxc", "-T", "rootsig_1_1", "-E", "RS", "-Fo", tmp / "in/root.rts", tmp / "r.hlsl"], check=True, capture_output=True)
                (tmp / "in/sides").write_text(str(sides))
                (tmp / "library/dxil").mkdir(parents=True)
                (tmp / "game").mkdir()
                for name in ("vs", "ps"):
                    (tmp / f"library/dxil/own_{learned.fnv(code[name]):016x}.dxc").write_bytes(code[name])
                geometry.write([set(code.items())], tmp / "library/geometry", twelve=True)
                dx12_library.build(tmp / "game", tmp / "library/sc/dx12.own", "macosx", tmp / "library/dxil", report=lambda t: None, jobs=2)
                geometry.find12(tmp / "game", tmp / "library", lambda t: None)
                geometry.prepare(tmp / "library", "macosx", lambda t: None)
                return subprocess.run([self.full, tmp / "library/sc", tmp / "in"], capture_output=True, text=True, timeout=300, env={**os.environ, "MTL_DEBUG_LAYER": "1", "NSZombieEnabled": "YES"})
        with tempfile.TemporaryDirectory() as tmp:
            self.full = Path(tmp) / "probe"
            probe("tessellate12.m", self.full)
            with ThreadPoolExecutor(4) as pool:
                for kind, r in zip(kinds, pool.map(one, kinds)):
                    if "no GPU" in r.stdout:
                        self.skipTest("no GPU")
                    with self.subTest(kind):
                        self.assertEqual((r.returncode, r.stdout.splitlines()[-1:]), (0, ["every pixel once"]), r.stdout[-1500:] + r.stderr[-1500:])

    def test_components_of_a_mesh_shader_in_order(self):
        """Apple's converter crashes when a mesh shader writes y before x. What was converted from older shaders does that."""
        look = """import sys, re, stagemerge, gsmerge
vs, hs, ds = (gsmerge.text(p) for p in sys.argv[1:])
lines = ds.splitlines()
at = [i for i, l in enumerate(lines) if "@dx.op.storeOutput.f32(i32 5" in l]
for i, l in zip(at, [lines[i] for i in reversed(at)]):
    lines[i] = l
mesh = stagemerge.patches(vs, None, hs, "\\n".join(lines), gsmerge.frame)[1]
print(len(at), [tuple(map(int, x)) for x in re.findall(r"storeVertexOutput.f32\\(i32 171, i32 (\\d+), i32 (\\d+), i8 (\\d), float %o", mesh)])"""
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            for name, text in (("vs", VS.replace("TYPE", "float").replace("MAKE", "v * m.x")), ("hs", HS), ("ds", DS)):
                (tmp / f"{name}.hlsl").write_text(text)
                subprocess.run([KIT / "bin/dxc", "-T", name + "_6_0", "-E", "main", "-Fo", tmp / name, tmp / f"{name}.hlsl"], check=True, capture_output=True)
            env = {**os.environ, "PYTHONPATH": str(ROOT / "tools"), "DAISY_DXC": str(KIT / "bin/dxc"), "DAISY_DXASM": str(KIT / "bin/dxasm"), "DAISY_DXLIB": str(KIT / "lib/libdxcompiler.dylib")}
            r = subprocess.run([sys.executable, "-B", "-c", look, *(tmp / n for n in ("vs", "hs", "ds"))], env=env, capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stderr)
            count, order = r.stdout.split(" ", 1)
            order = eval(order)
            self.assertGreater(int(count), 4)
            self.assertEqual((len(order), order), (int(count), sorted(order)))

    def test_what_tessellation_puts_together(self):
        """what the hull shader takes, what it says of a point, and what it says of the whole patch have to be there"""
        def part(name, *entries):
            words = b"".join(n + b"\0" for n in entries)
            at = [8 + 24 * len(entries) + sum(len(n) + 1 for n in entries[:i]) for i in range(len(entries))]
            body = struct.pack("<2I", len(entries), 8) + b"".join(struct.pack("<6I", a, 0, 0, 3, i, 15) for i, a in enumerate(at)) + words
            return name + struct.pack("<I", len(body)) + body

        def code(*parts):
            head = 32 + 4 * len(parts)
            at = [head + sum(map(len, parts[:i])) for i in range(len(parts))]
            return b"DXBC" + bytes(16) + struct.pack("<3I", 1, head + sum(map(len, parts)), len(parts)) + struct.pack(f"<{len(parts)}I", *at) + b"".join(parts)
        vs, more, other = (code(part(b"ISGN"), part(b"OSGN", *n)) for n in ((b"POS", b"UV"), (b"POS", b"UV", b"EXTRA"), (b"POS",)))
        hs = code(part(b"ISGN", b"POS", b"UV"), part(b"OSGN", b"P"), part(b"PCSG", b"EDGE", b"IN"))
        ds, wants = code(part(b"ISGN", b"P"), part(b"OSGN", b"Q"), part(b"PCSG", b"EDGE")), code(part(b"ISGN", b"P"), part(b"OSGN", b"Q"), part(b"PCSG", b"NONE"))
        group = [("vs", vs), ("vs", more), ("vs", other), ("hs", hs), ("ds", ds), ("ds", wants)]
        self.assertEqual(geometry.patches(group), [(vs, hs, ds), (more, hs, ds)])
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(geometry.write([group], Path(tmp) / "no"), (0, 0))
            self.assertFalse((Path(tmp) / "no").exists())
            self.assertEqual(geometry.write([group], Path(tmp) / "yes", twelve=True), (0, 0))
            self.assertEqual(sorted(p.stem for p in (Path(tmp) / "yes").glob("*.patch")), sorted("_".join(f"{learned.fnv(c):016x}" for c in t) for t in geometry.patches(group)))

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
            self.assertIn("Geometry and tessellation shaders ready for any vertex layout: 3 of 3", said)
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

    def direct3d_12(self, model, patch=False):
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
            gs, ps = model and not patch and make("gs.dxc", f"gs_{model}", GS), model and make("ps.dxc", f"ps_{model}", PS)
            make("root.rts", "rootsig_1_1", f'#define RS "{ROOT12 if not patch else ROOT12.replace("(b0,visibility=SHADER_VISIBILITY_GEOMETRY", "(b0,visibility=SHADER_VISIBILITY_HULL").replace("GEOMETRY", "DOMAIN")}"\n', "RS")
            if patch:                   # one of Unity's shaders, as tools/find_d3d11_shaders.py leaves it
                (tmp / "library/dxil").mkdir()
                for code in (*vs, ps):
                    (tmp / f"library/dxil/own_{learned.fnv(code):016x}.dxc").write_bytes(code)
                geometry.write([{*(("vs", c) for c in vs), ("hs", make("hs.dxc", f"hs_{model}", HS)), ("ds", make("ds.dxc", f"ds_{model}", DS)), ("ps", ps)}], tmp / "library/geometry", twelve=True)
            elif model:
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
            self.assertIn("Tessellation in the game's files, for Direct3D 12: 3 sets of a vertex, a hull and a domain shader, 3 of them usable" if patch else "Direct3D 12 geometry shaders in the game's files: 1, with 3 vertex shaders", said)
            self.assertIn(f"Geometry and tessellation shaders ready for any vertex layout: {'3 of 3' if model else '6 of 6'}", said)     # the older ones for Direct3D 11 too
            before = len(said)
            geometry.find12(tmp / "game", tmp / "library", said.append)
            geometry.prepare(tmp / "library", "macosx", said.append)
            self.assertEqual(len(said), before)          # a second build has nothing to do
            probe("geometry12.m", tmp / "probe")

            def run(sc, out, how, **env):
                r = subprocess.run([tmp / "probe", sc, tmp / "in", tmp / out, how], capture_output=True, text=True, timeout=300, env={**os.environ, "MTL_DEBUG_LAYER": "1", "NSZombieEnabled": "YES", **env})
                if "no GPU" in r.stdout:
                    self.skipTest("no GPU")
                return r
            r = run(tmp / "library/sc", "any", "any", W64_LEARN_DIR=str(tmp / "learn"))
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr[-3000:])
            learned.convert(tmp / "learn", tmp / "exact", KIT)      # what that run recorded, as the next build makes it
            shutil.copy(tmp / "library/sc/dx12.own", tmp / "exact")
            r = run(tmp / "exact", "one", "exact")
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr[-3000:])
            self.same(tmp / "one", tmp / "any", 32 * 32 * 16, 50, 1e-5 if patch else 1e-6)


if __name__ == "__main__":
    unittest.main()
