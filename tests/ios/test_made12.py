"""Direct3D 12 shaders that the device makes itself (w64/dxil_metal.cpp, w64/d3d12_made.h, tools/dxil_kit.py) do what
those from Apple's converter do."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "tools"), str(ROOT / "pe2mac")]
sys.path.insert(0, str(Path(__file__).parent))
import dx12_own  # noqa: E402
import dxbc  # noqa: E402
import dxil_kit  # noqa: E402
import test_dxbc as T  # noqa: E402
import test_own12  # noqa: E402
from convert_learned_stages import fnv  # noqa: E402

KIT = test_own12.KIT
RS = ("RootFlags(ALLOW_INPUT_ASSEMBLER_INPUT_LAYOUT),CBV(b0),DescriptorTable(SRV(t0,numDescriptors=8),UAV(u0,numDescriptors=4)),CBV(b1),"
      "StaticSampler(s0,filter=FILTER_MIN_MAG_MIP_POINT),StaticSampler(s1,filter=FILTER_MIN_MAG_MIP_LINEAR,addressU=TEXTURE_ADDRESS_CLAMP),"
      "StaticSampler(s2,filter=FILTER_COMPARISON_MIN_MAG_LINEAR_MIP_POINT,comparisonFunc=COMPARISON_LESS_EQUAL)")
HEAD = """struct E { float4 a; uint4 b; float3 c; uint d; };
cbuffer I : register(b0) { uint4 ci[64]; }; cbuffer F : register(b1) { float4 cf[64]; };
ByteAddressBuffer raw : register(t0); StructuredBuffer<E> st : register(t1); Buffer<uint> ty : register(t2); Buffer<float4> tf : register(t3);
Texture2D<float4> tx : register(t4); Texture2DArray<float4> ta : register(t5); TextureCube<float4> tc : register(t6); Texture2D<float> td : register(t7);
RWByteAddressBuffer o : register(u0); RWStructuredBuffer<uint4> os : register(u1); RWBuffer<uint> ot : register(u2); RWTexture2D<float4> ow : register(u3);
SamplerState P : register(s0); SamplerState L : register(s1); SamplerComparisonState C : register(s2);
"""
CS = {      # name: (profile, threads, body). i is the thread, l the thread in its group
    "buffers": ("6_0", "8,1,1", """uint n, s; st.GetDimensions(n, s); o.Store4(i * 16, raw.Load4(i * 20)); os[i] = st[i].b + asuint(st[i].a) + uint4(n, s, 0, st[i].d); ot[i] = ty[i * 3] + ci[i].y;
        uint m; raw.GetDimensions(m); o.Store(512 + 4 * i, m); ty.GetDimensions(m); o.Store(640 + 4 * i, m); o.Store3(1024 + 12 * i, asuint(st[i].c + tf[i].xyz * cf[i].w));"""),
    "atomics": ("6_0", "32,1,1", """uint a, b, c; o.InterlockedAdd(0, i + 1, a); o.InterlockedMax(4, i * 7 % 13, b); o.InterlockedXor(8, i << 3); o.InterlockedCompareExchange(12 + 4 * i, 0, i + 5, c);
        InterlockedAdd(ot[2], ty[i]); InterlockedOr(ot[3], 1u << (i % 31)); InterlockedMin(os[1].y, i); InterlockedAdd(grp[l % 4], i); GroupMemoryBarrierWithGroupSync(); o.Store(1024 + 4 * i, grp[l % 4]);"""),
    "textures": ("6_0", "8,8,1", """float2 u = (float2(d.xy) + .3) / float2(16, 8); uint w, h, v; tx.GetDimensions(1, w, h, v); float4 r = tx.SampleLevel(L, u, 1.5) + tx.SampleLevel(P, u, 0, int2(1, -1)) + tx.Load(int3(d.xy, 0));
        r += tx.GatherGreen(L, u) + ta.SampleLevel(P, float3(u, d.x % 6), 0) + tc.SampleLevel(L, float3(u - .5, .7), 0) + td.SampleCmpLevelZero(C, u, .5) + td.GatherCmp(C, u, .3) + float4(w, h, v, 0);
        r += tx.SampleGrad(L, u, float2(.1, 0), float2(0, .2)); ow[d.xy] = r; ow[d.xy + 16] = tx[d.xy] * cf[d.x]; os[d.y * 16 + d.x] = asuint(r);"""),
    "waves": ("6_0", "64,1,1", """uint n = WaveGetLaneCount(), k = WaveGetLaneIndex(); uint x = ty[i]; uint4 b = WaveActiveBallot(x & 1); os[i] = uint4(WaveActiveSum(x), WavePrefixSum(x), WaveReadLaneFirst(x + i), b.x);
        os[i + 128] = uint4(WaveActiveMax(x), WaveActiveMin(x + 1), WaveActiveCountBits(x > 9), WavePrefixCountBits(x > 9)); os[i + 256] = uint4(WaveActiveAllTrue(x < 40), WaveActiveAnyTrue(x == 7), WaveReadLaneAt(x, 5), WaveIsFirstLane());
        o.Store4(16 * i, uint4(n, k, WaveActiveBitOr(1u << (x & 31)), WaveActiveProduct(1 + (x & 1)))); o.Store2(4096 + 8 * i, uint2(asuint(WaveActiveSum(float(x))), QuadReadAcrossX(x) + 100 * QuadReadLaneAt(x, 3)));"""),
    "maths": ("6_0", "32,1,1", """float f = cf[i].x, g = cf[i].y; int k = asint(ty[i]) - 9; uint z = ty[i + 40]; os[i] = uint4(asuint(sin(f)), asuint(pow(abs(f) + .1, g)), asuint(atan2(f, g)), asuint(fmod(f, .7)));
        os[i + 64] = uint4(firstbithigh(k), firstbitlow(z), reversebits(z), countbits(z)); os[i + 128] = uint4(f32tof16(f), asuint(f16tof32(z * 997)), (uint)(k >> 2), z >> (k & 31)); os[i + 192] = uint4(asuint(saturate(f)), asuint(round(g * 3)), asuint(frac(f)), asuint(exp2(f)));
        os[i + 256] = uint4((uint)k * z, (uint)clamp(k, -2, 3), isnan(sqrt(f)) ? 1 : 0, asuint(min(f, sqrt(-1 - abs(g))))); os[i + 320] = uint4((uint)(int)(f * 100), (uint)(g * -100), asuint((float)k), asuint(rsqrt(abs(f) + 1)));
        uint64_t q = (uint64_t)z * 0x100000003ull + (uint)k; os[i + 416] = uint4(f32tof16(f * 40000), f32tof16(f * 1e-7), f32tof16(f * 1.0007), f32tof16(1 / (f - f))); os[i + 384] = uint4((uint)q, (uint)(q >> 32), (uint)(q / 7), (uint)(q % 1000));"""),
    "half": ("6_2", "32,1,1", """float16_t a = (float16_t)cf[i].x; half b = (half)cf[i].y; uint16_t q = (uint16_t)ty[i]; int16_t r = (int16_t)(q - 20); os[i] = uint4(asuint((float)(a * b + a)), (uint)(q * q), (uint)(int)(r * r - r), asuint((float)max(a, b)));
        o.Store<float16_t>(2 * i, a); o.Store(256 + 4 * i, asuint((float)raw.Load<float16_t>(40000 + 2 * i)));"""),
    "counters": ("6_0", "1,1,1", """if (i) return;       // two groups run at once, and only one may use these
        uint a = ot[4], b = ot[5 + ci[0].x]; float c = ow[uint2(1, 2)].x; ot[4] = 7; ot[5] = 1; ow[uint2(1, 2)] = 8; AllMemoryBarrier(); o.Store4(16, ot[4]); o.Store3(0, uint3(a, b, asuint(c)));"""),
    "counter": ("6_0", "16,1,1", """uint k = os.IncrementCounter(); os[k] = uint4(k, 1, 2, 3); o.InterlockedAdd(0, k);"""),
    "counted": ("6_0", "16,1,1", """uint k = os.DecrementCounter(); os[k] = uint4(k, 1, 2, 3); o.InterlockedAdd(0, k);"""),
    "loops": ("6_0", "16,1,1", """uint a = 0; float4 t[6]; for (uint j = 0; j < 6; j++) t[j] = cf[(i + j) % 32]; [loop] for (uint j = 0; j < ty[i]; j++) { if ((j ^ i) % 5 == 3) continue; if (a > 200) break; a += raw.Load(4 * (j + i)); grp[j % 64] = a; }
        switch (a % 4) { case 0: a += 7; break; case 1: a *= 3; case 2: a ^= 0x55; break; default: a = ~a; } os[i] = uint4(a, asuint(t[a % 6].xyz));"""),
}
PAIRS = {
    "plain": ("struct V { float4 p : SV_Position; float2 u : TEXCOORD0; nointerpolation uint2 k : TEXCOORD3; noperspective float3 q : COLOR1; centroid float w : BANANA2; };",
              "V main(float3 p : POSITION, float2 u : TEXCOORD0, uint k : TEXCOORD1, uint id : SV_VertexID, uint in_ : SV_InstanceID) { V v; v.p = float4(p.xy * (1 + p.z), .4, 1 + p.z); v.u = u + cf[id].x; v.k = uint2(k + id * 100, in_ + ci[1].x); v.q = tx.SampleLevel(L, u, 0).xyz; v.w = st[id].d; return v; }",
              "struct T { float4 a : SV_Target0; float4 b : SV_Target1; }; T main(V v, bool f : SV_IsFrontFace) { T t; t.a = tx.Sample(L, v.u) + float4(v.k, 0, f); t.b = float4(v.q, v.w) + float4(ddx(v.p.x), fwidth(v.u.y), v.p.xy) + tx.SampleBias(P, v.u, 1); return t; }"),
    "discard": ("struct V { float4 p : SV_Position; float2 u[2] : TEXCOORD2; float4 c : COLOR; };",
                "V main(float3 p : POSITION, float2 u : TEXCOORD0) { V v; v.p = float4(p, 1); v.u[0] = u; v.u[1] = u.yx * 2; v.c = tf[3]; return v; }",
                "[earlydepthstencil] float4 main(V v, out float4 b : SV_Target1) : SV_Target0 { uint2 at = v.p.xy; if ((at.x + at.y) % 3 == 0) discard; b = v.c; ow[at] = v.u[1].xyxy; o.InterlockedAdd(64, 1); clip(v.u[0].x - .2); return td.SampleCmp(C, v.u[1], .5) + v.u[0].xyyx; }"),
}
PAIRS["one"] = (PAIRS["plain"][0], PAIRS["plain"][1], "void main(V v, out float a : SV_Target0, out float2 b : SV_Target1) { a = v.u.x; b = v.q.xy; }")
NOT = {     # what cannot be made is missing, and the program goes on
    "cs_array": "Buffer<uint> many[4] : register(t0); RWByteAddressBuffer o : register(u0); cbuffer I : register(b0) { uint k; }; [numthreads(1,1,1)] void main() { o.Store(0, many[k & 3][0]); }",
}


def older():
    """Direct3D 11's bytecode, as Unity gives it to Direct3D 12: a compute shader that reads and writes each kind of buffer, and a pair in which the
    pixel shader reads less than the vertex shader gives"""
    R, O, ins, number = T.R, T.operand, T.ins, T.number
    t, u, out = (lambda kind: lambda n, **k: O(kind, n, **k)), lambda n, **k: O(dxbc.UAV, n, **k), lambda n, m=15: O(dxbc.OUTPUT, n, mask=m)  # noqa: E731
    t, v, me = t(dxbc.RES), t(dxbc.INPUT), O(dxbc.TID, one=0)
    cb, picture = ins("dcl_constantbuffer", O(dxbc.CB, 0, 64)), [ins("dcl_resource", t(4), bits=3 << 11, tail=[0x5555]), ins("dcl_sampler", O(dxbc.SAMP, 1))]
    cs = [cb, ins("dcl_resource_raw", t(0)), ins("dcl_resource_structured", t(1), tail=[48]), ins("dcl_resource", t(2), bits=1 << 11, tail=[0x4444]), *picture,
          ins("dcl_uav_raw", u(0)), ins("dcl_uav_structured", u(1), bits=1 << 23, tail=[16]), ins("dcl_input", O(dxbc.TID, mask=1)), ins("dcl_temps", tail=[6]), ins("dcl_thread_group", tail=[8, 1, 1]),
          ins("ishl", R(0, mask=1), me, number(4)), ins("iadd", R(0, mask=14), R(0, one=0), number(0, 1024, 2048, 4096)), ins("ld_raw", R(1, mask=15), R(0, one=0), t(0)), ins("store_raw", u(0, mask=15), R(0, one=0), R(1)),
          ins("ld_structured", R(2, mask=15), me, number(16), t(1)), ins("ld", R(3, mask=15), O(dxbc.TID, swizzle=(0, 0, 0, 0)), t(2)), ins("iadd", R(2, mask=15), R(2), R(3)), ins("mov", R(5, mask=1), me), ins("iadd", R(2, mask=15), R(2), O(dxbc.CB, 0, (1, R(5, one=0)))),
          ins("store_raw", u(0, mask=15), R(0, one=1), R(2)), ins("utof", R(4, mask=3), O(dxbc.TID, swizzle=(0, 0, 0, 0))), ins("mul", R(4, mask=3), R(4), number(0x3dcccccd)), ins("sample_l", R(4, mask=15), R(4), t(4), O(dxbc.SAMP, 1), number(0)),
          ins("store_raw", u(0, mask=15), R(0, one=2), R(4)), ins("imm_atomic_alloc", R(5, mask=1), u(1)), ins("store_structured", u(1, mask=15), R(5, one=0), number(0), number(5, 6, 7, 8)), ins("ret")]
    link = [("SV_Position", 0, 1, 3, 0, 15), ("TEXCOORD", 1, 0, 3, 1, 15), ("KEY", 0, 0, 1, 2, 3)]
    vs = [cb, ins("dcl_input", v(0, mask=7)), ins("dcl_input", v(1, mask=3)), ins("dcl_input_sgv", v(2, mask=1), tail=[6]), ins("dcl_output_siv", out(0), tail=[1]), ins("dcl_output", out(1)), ins("dcl_output", out(2, 3)),
          ins("mov", out(0, 7), v(0)), ins("mov", out(0, 8), number(0x3f800000)), ins("mov", out(1), v(1, swizzle=(0, 1, 1, 0))), ins("iadd", out(2, 3), v(2, swizzle=(0, 0, 0, 0)), O(dxbc.CB, 0, 2)), ins("ret")]
    ps = [*picture, ins("dcl_input_ps", v(1, mask=3), bits=2 << 11), ins("dcl_input_ps", v(2, mask=1), bits=1 << 11), ins("dcl_output", out(0)), ins("dcl_output", out(1)), ins("dcl_temps", tail=[1]),
          ins("sample", out(0), v(1), t(4), O(dxbc.SAMP, 1)), ins("utof", R(0, mask=1), v(2, one=0)), ins("mov", out(1, 3), v(1)), ins("mov", out(1, 12), R(0, one=0)), ins("ret")]
    return {"cs_older": T.container("cs", cs), "vs_older": T.container("vs", vs, [("POSITION", 0, 0, 3, 0, 7), ("TEXCOORD", 0, 0, 3, 1, 3), ("SV_VertexID", 0, 6, 1, 2, 1)], link),
            "ps_older": T.container("ps", ps, [link[0] + (0,), link[1] + (3,), link[2] + (1,)], [("SV_Target", n, 0, 3, n, 15) for n in (0, 1)])}


def compiled(folder):
    folder.mkdir()
    texts = {f"cs_{k}": ("cs_" + p, HEAD + f"groupshared uint grp[64]; [numthreads({t})] void main(uint3 d : SV_DispatchThreadID, uint l : SV_GroupIndex) {{ uint i = d.x; {b} }}") for k, (p, t, b) in CS.items()}
    for k, (v, vs, ps) in PAIRS.items():
        texts[f"vs_{k}"], texts[f"ps_{k}"] = ("vs_6_0", HEAD + v + vs), ("ps_6_0", HEAD + v + ps)
    texts.update({k: ("cs_6_0", t) for k, t in NOT.items()})
    for name, (profile, text) in texts.items():
        (folder / f"{name}.hlsl").write_text(text)
        r = subprocess.run([KIT / "bin/dxc", "-T", profile, "-E", "main", *(["-enable-16bit-types"] if profile.endswith("6_2") else []), "-Fo", folder / f"{name}.dxc", folder / f"{name}.hlsl"], capture_output=True, text=True)
        assert not r.returncode, f"{name}: {r.stderr}"
    (folder / "all.hlsl").write_text(f'#define RS "{RS}"\n')
    subprocess.run([KIT / "bin/dxc", "-T", "rootsig_1_1", "-E", "RS", "-Fo", folder / "all.rts", folder / "all.hlsl"], check=True, capture_output=True)
    for name, code in older().items():
        (folder / f"{name}.dxc").write_bytes(code)
    whole = (folder / "cs_maths.dxc").read_bytes()      # damaged: half of its code is gone, and one with nothing after its list of parts
    (folder / "cs_zcut.dxc").write_bytes(whole[:len(whole) // 2])
    (folder / "cs_zhead.dxc").write_bytes(whole[:60])


def apple(folder, learn, out):
    """each with the root signature, the way a build prepares them"""
    learn.mkdir()
    root = (folder / "all.rts").read_bytes()
    (learn / f"{fnv(root):016x}.rts").write_bytes(root)
    for f in folder.glob("*.dxc"):
        if "_z" not in f.stem and f.stem not in NOT:
            b = f.read_bytes()
            (learn / f"{fnv(b):016x}.dxc").write_bytes(dx12_own.modern(b, {**os.environ, "DAISY_DXBC2DXIL": str(KIT / "bin/dxbc2dxil")}) if "_older" in f.stem else b)
            (learn / f"{f.stem[:2]}_{fnv(b):016x}_{fnv(root):016x}.req").touch()
    subprocess.run([KIT / "bin/conv12", learn, out], check=True, capture_output=True)


def program(source, out, made):
    subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-fsanitize=address", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                    "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)), *(["-DDAISY_MAKE12=1", made, "-lc++"] if made else []),
                    Path(__file__).with_name(source), ROOT / "w64/disk_memory.c", "-o", out], check=True)


def near(a, b):
    """the same, but for the last digits of a fraction"""
    if a == b:
        return True
    x, y = struct.unpack("<2f", struct.pack("<2I", a, b))
    return x != x and y != y or abs(x - y) <= 2e-4 * max(1e-2, abs(x), abs(y)) and abs(x) > 1e-30 and abs(y) > 1e-30


@unittest.skipUnless((KIT / "bin/conv12").is_file() and (KIT / "bin/dxc").is_file(), "needs the DAISY app's shader tools")
class Made(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        try:
            cls.library = dxil_kit.library("macosx")
        except (OSError, subprocess.CalledProcessError) as e:
            raise unittest.SkipTest(f"the translator's sources are not here: {e}")
        cls.tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.tmp.cleanup)

    def run_probe(self, probe, *args, learn=None, **env):
        env = {**os.environ, "MTL_DEBUG_LAYER": "1", **({"W64_LEARN_DIR": str(learn)} if learn else {}), **env}
        r = subprocess.run([probe, *args], capture_output=True, text=True, timeout=120, env=env)
        if "no GPU" in r.stdout:
            self.skipTest("no GPU")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr[-3000:])
        return r

    def test_the_same_as_the_converter(self):
        tmp = Path(self.tmp.name) / "same"
        tmp.mkdir()
        compiled(tmp / "in")
        apple(tmp / "in", tmp / "req", tmp / "exact")
        for d in ("none", "a", "b", "c", "learn"):
            (tmp / d).mkdir()
        program("d3d12_made.m", tmp / "probe", self.library)
        self.run_probe(tmp / "probe", tmp / "exact", tmp / "in", tmp / "a", W64_MAKE12="0")
        r = self.run_probe(tmp / "probe", tmp / "none", tmp / "in", tmp / "b", learn=tmp / "learn")
        good = sorted([f"cs_{k}" for k in (*CS, "older")] + [f"vs_{k}" for k in (*PAIRS, "older")])
        self.assertEqual(sorted(p.name for p in (tmp / "a").iterdir()), good)
        for name in good:
            self.assertIn(f"{name} ran", r.stdout, r.stderr)
            a, b = ((tmp / d / name).read_bytes() for d in "ab")
            a, b = (struct.unpack(f"<{len(x) // 4}I", x) for x in (a, b))
            wrong = [(i, hex(x), hex(y)) for i, (x, y) in enumerate(zip(a, b)) if not near(x, y)]
            self.assertTrue(any(a), name)
            with self.subTest(name):
                self.assertFalse(wrong, f"{name}: {len(wrong)} of {len(a)} differ: {wrong[:12]}")
        for name, why in (("cs_array", "an array of resources"), ("cs_zcut", "a damaged container"), ("cs_zhead", "a damaged container")):
            self.assertIn(f"{name} is missing", r.stdout)
            self.assertIn(why, r.stderr)
        # the next launch has them from the first, and gives the same
        again = self.run_probe(tmp / "probe", tmp / "none", tmp / "in", tmp / "c", learn=tmp / "learn")
        self.assertIn("d3d12: made cs_", r.stderr)
        self.assertNotIn("d3d12: made", again.stderr)
        for name in good:
            self.assertEqual((tmp / "b" / name).read_bytes(), (tmp / "c" / name).read_bytes(), name)
        # off: missing, as before
        off = self.run_probe(tmp / "probe", tmp / "none", tmp / "in", tmp / "c", W64_MAKE12="0")
        self.assertEqual(off.stdout.count("is missing"), len(good) + 3)

    def test_a_write_does_not_overtake_the_read_before_it(self):
        """The GPU does that without a fence, a few hundred times in this shader. Apple's converter has the same fault, so this is not compared with it."""
        tmp = Path(self.tmp.name) / "order"
        for d in ("in", "none", "out", "learn"):
            (tmp / d).mkdir(parents=True)
        text = HEAD + """[numthreads(32, 32, 1)] void main(uint3 d : SV_DispatchThreadID) { if (d.x >= 32) return; uint e = 0, f = 0, at = d.y * 32 + d.x; ow[d.xy] = 0; ot[at] = 0;
            for (uint j = 0; j < 200; j++) { float v = ow[d.xy].x; ow[d.xy] = j + 1; if (v != j) e++; uint w = ot[at]; ot[at] = j + 1; if (w != j) f++; }
            o.InterlockedAdd(0, e); o.InterlockedAdd(4, f); o.InterlockedAdd(8, 1); }"""
        (tmp / "in/cs_order.hlsl").write_text(text)
        (tmp / "in/all.hlsl").write_text(f'#define RS "{RS}"\n')
        subprocess.run([KIT / "bin/dxc", "-T", "cs_6_0", "-E", "main", "-Fo", tmp / "in/cs_order.dxc", tmp / "in/cs_order.hlsl"], check=True, capture_output=True)
        subprocess.run([KIT / "bin/dxc", "-T", "rootsig_1_1", "-E", "RS", "-Fo", tmp / "in/all.rts", tmp / "in/all.hlsl"], check=True, capture_output=True)
        program("d3d12_made.m", tmp / "probe", self.library)
        self.run_probe(tmp / "probe", tmp / "none", tmp / "in", tmp / "out", learn=tmp / "learn")
        self.assertEqual(struct.unpack("<3I", (tmp / "out/cs_order").read_bytes()[:12]), (0, 0, 1024))

    def test_every_kind_of_root_argument(self):
        tmp = Path(self.tmp.name) / "roots"
        for d in ("in", "none", "learn"):
            (tmp / d).mkdir(parents=True)
        test_own12.shaders(tmp / "in")
        program("d3d12_own.m", tmp / "probe", self.library)
        r = self.run_probe(tmp / "probe", tmp / "none", tmp / "in", "made", learn=tmp / "learn")
        self.assertEqual(r.stdout, "".join(f"{k} ok\n" for k in ("compute", "indirect", "graphics", "indirect draw")), r.stderr[-3000:])
        self.assertIn("0 from the library", r.stderr)

    def test_a_build_without_it_has_no_part_of_it(self):
        out = Path(self.tmp.name) / "plain"
        program("d3d12_made.m", out, None)
        self.assertNotIn("dxil_metal", subprocess.run(["nm", out], capture_output=True, text=True, check=True).stdout)


if __name__ == "__main__":
    unittest.main()
