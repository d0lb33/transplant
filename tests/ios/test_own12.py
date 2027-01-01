"""Shaders that a build finds in the game's files work with whatever root signature the game makes (tools/dx12_library.py,
tools/dx12_own.py, tools/unreal_archives.py, w64/d3d12_own.h)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
import zlib

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import build_ios  # noqa: E402
import places  # noqa: E402
import dx12_library as library  # noqa: E402
import dx12_own as own  # noqa: E402
import unreal_archives as unreal  # noqa: E402
from convert_learned_stages import fnv  # noqa: E402

KIT = places.part("kit/sc")
CS_ROOT = ("RootConstants(num32BitConstants=4,b1),CBV(b0),DescriptorTable(SRV(t0,numDescriptors=8),CBV(b2)),DescriptorTable(UAV(u0)),"
           "SRV(t0,space=1),StaticSampler(s0,filter=FILTER_MIN_MAG_MIP_POINT),StaticSampler(s1,filter=FILTER_MIN_MAG_MIP_LINEAR,addressU=TEXTURE_ADDRESS_CLAMP)")
GS_ROOT = ("RootFlags(ALLOW_INPUT_ASSEMBLER_INPUT_LAYOUT),DescriptorTable(SRV(t0),visibility=SHADER_VISIBILITY_VERTEX),"
           "DescriptorTable(SRV(t0),visibility=SHADER_VISIBILITY_PIXEL),CBV(b0)")
SHADERS = {
    "cs": ("cs_6_0", """cbuffer A : register(b0) { uint4 a; }; cbuffer K : register(b1) { uint4 k; }; cbuffer T : register(b2) { uint4 t; };
StructuredBuffer<uint> S : register(t3); ByteAddressBuffer R : register(t0, space1); Texture2D<float4> X : register(t4);
SamplerState P : register(s0); SamplerState Q : register(s1); RWStructuredBuffer<uint> O : register(u0);
[numthreads(1, 1, 1)] void main() { uint n, s; S.GetDimensions(n, s); O[a.w] = a.y; O[a.w + 1] = k.y; O[a.w + 2] = S[2]; O[a.w + 3] = t.y; O[a.w + 4] = R.Load(12);
O[a.w + 5] = round(X.SampleLevel(P, float2(.25, .5), 0).x * 255); O[a.w + 6] = round(X.SampleLevel(Q, float2(.5, .5), 0).x * 255); O[a.w + 7] = n; }"""),
    # t0 is another buffer in each stage. The root signature says which table is whose
    "vs": ("vs_6_0", """StructuredBuffer<uint> S : register(t0); struct V { float4 p : SV_Position; nointerpolation uint c : TEXCOORD0; };
V main(float2 p : POSITION) { V v; v.p = float4(p, 0, 1); v.c = S[0]; return v; }"""),
    "ps": ("ps_6_0", """StructuredBuffer<uint> S : register(t0); cbuffer C : register(b0) { float4 c; }; struct V { float4 p : SV_Position; nointerpolation uint c : TEXCOORD0; };
float4 main(V v) : SV_Target { return float4(c.xy * S[0], v.c, 255) / 255; }"""),
    "ms": ("ms_6_5", """StructuredBuffer<uint> S : register(t0, space0); cbuffer C : register(b0) { float4 c; }; struct V { float4 p : SV_Position; nointerpolation uint c : TEXCOORD0; };
[outputtopology("triangle")] [numthreads(1, 1, 1)] void main(out vertices V v[3], out indices uint3 t[1]) { SetMeshOutputCounts(3, 1); for (uint i = 0; i < 3; i++) { v[i].p = float4(i == 2 ? 3 : -1, i == 1 ? 3 : -1, 0, 1); v[i].c = c.x + 2; } t[0] = uint3(0, 1, 2); }"""),
}


def shaders(folder):
    """compiled, without a root signature in them, and the two root signatures of the program"""
    for name, (profile, text) in SHADERS.items():
        (folder / f"{name}.hlsl").write_text(text)
        subprocess.run([KIT / "bin/dxc", "-T", profile, "-E", "main", "-Qstrip_rootsignature", "-Fo", folder / f"{name}.dxc", folder / f"{name}.hlsl"], check=True, capture_output=True)
    for name, text in (("cs", CS_ROOT), ("gs", GS_ROOT)):
        (folder / f"{name}r.hlsl").write_text(f'#define RS "{text}"\n')
        subprocess.run([KIT / "bin/dxc", "-T", "rootsig_1_1", "-E", "RS", "-Fo", folder / f"{name}.rts", folder / f"{name}r.hlsl"], check=True, capture_output=True)


def group(*shaders):
    """as Unreal writes a group: for each shader its own table, then the container, then more of its own"""
    return b"".join(struct.pack("<3I", 1, 2, 3) + s + b"\x02UE" for s in shaders)


def archive(path, groups, encrypted=False, block=65536, kinds=None):
    """an Unreal container with one shader library, in zlib. kinds: the stage of the shader in each group, as Unreal numbers them"""
    ids = [struct.pack("<QHBB", 77 + i, 0, 0, unreal.CODE) for i in range(len(groups))]
    packed = [zlib.compress(g) for g in groups]
    array = lambda items: struct.pack("<I", len(items)) + b"".join(items)
    # the groups are packed by the container alone here, so their packed size is their size
    lib = struct.pack("<I", 1) + array([bytes(20)]) + array([bytes([i]) * 20 for i in range(len(groups))]) + array(ids) + array([struct.pack("<II", 0, len(groups))]) \
        + array([struct.pack("<Q", k | i << 4) for i, k in enumerate(kinds)] if kinds else [struct.pack("<Q", 5)] * len(groups)) + array([struct.pack("<4I", i, 1, len(g), len(g)) for i, g in enumerate(groups)]) + array([struct.pack("<I", i) for i in range(len(groups))])
    chunks = [(struct.pack("<QHBB", 5, 0, 0, unreal.LIBRARY), lib), *zip(ids, groups)]
    data, places, blocks = b"", b"", b""
    logical = 0
    for _, body in chunks:
        places += logical.to_bytes(5, "big") + len(body).to_bytes(5, "big")
        for i in range(0, len(body), block):
            part = zlib.compress(body[i:i + block])
            blocks += len(data).to_bytes(5, "little") + len(part).to_bytes(3, "little") + len(body[i:i + block]).to_bytes(3, "little") + b"\1"
            data += part + bytes(-len(part) % 16)
            logical += block
    head = bytearray(144)
    head[:16], head[16] = b"-==--==--==--==-", 8
    struct.pack_into("<9I", head, 20, 144, len(chunks), len(blocks) // 12, 12, 1, 32, block, 0, 1)
    head[80] = 2 if encrypted else 1
    struct.pack_into("<IQI", head, 84, 0, 2**64 - 1, 0)
    path.write_bytes(bytes(head) + b"".join(k for k, _ in chunks) + places + blocks + b"Zlib".ljust(32, b"\0"))
    path.with_suffix(".ucas").write_bytes(data)
    self_check = unreal.Container(path) if not encrypted else None
    assert packed and (encrypted or self_check.count == len(chunks))


class Archives(unittest.TestCase):
    def test_reads_what_is_open_and_leaves_what_is_encrypted(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            groups = [os.urandom(100), b"a" * 200000, b"b" * 70000]
            archive(tmp / "a.utoc", groups)
            archive(tmp / "b.utoc", groups, encrypted=True)
            (tmp / "c.utoc").write_bytes(b"-==--==--==--==-" + bytes(40))
            jobs, libraries, why = library.search(tmp, print)
            self.assertEqual(libraries, 1)
            self.assertEqual([w.split(":")[0] for w in why], ["b.utoc", "c.utoc"])
            self.assertIn("encrypted", why[0])
            self.assertEqual([len(j[1]) for j in jobs], [3])
            self.assertEqual(list(library.groups(*jobs[0])), groups)

    @unittest.skipUnless(unreal.unpacker() or unreal.cargo(), "needs Rust")
    def test_the_unpacker_is_made_from_the_repository(self):
        with mock.patch.dict(os.environ, DAISY_OODLE=""):
            program = unreal.cache()
            if not program.is_file():
                self.assertEqual(unreal.make_unpacker(), program)
        oodle = unreal.Oodle(program)
        try:        # blocks that Oodle stores as they are, and one that is damaged between them
            self.assertEqual(oodle([(b"\xcc\x06hello world 1234", 16), (b"\xffrubbish", 9), (b"\xcc\x06again...", 8)]), [b"hello world 1234", None, b"again..."])
        finally:
            oodle.close()

    def test_without_rust_the_reason_is_said(self):
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, DAISY_OODLE_CACHE=tmp), mock.patch.object(unreal, "cargo", return_value=None):
            with self.assertRaisesRegex(unreal.Unreadable, "needs Rust"):
                unreal.make_unpacker()
        fails = [Path("/usr/bin/false")]
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, DAISY_OODLE_CACHE=tmp), mock.patch.object(unreal, "cargo", side_effect=lambda: fails[0]):
            with self.assertRaisesRegex(unreal.Unreadable, "could not be made"):
                unreal.make_unpacker()
            self.assertFalse(unreal.cache().exists())

    def test_a_damaged_shader_has_no_places(self):
        self.assertIsNone(own.places(b"DXBC" + bytes(100)))
        self.assertIsNone(own.places(b"DXBC" + b"\xff" * 100))
        self.assertEqual(list(library.containers(b"xxDXBC" + b"\xff" * 40)), [])


@unittest.skipUnless((KIT / "bin/conv12").is_file() and (KIT / "bin/dxc").is_file(), "needs the DAISY app's shader tools")
class Own(unittest.TestCase):
    def test_all(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            for name in ("in", "game", "exact", "learn", "any", "bad"):
                (tmp / name).mkdir()
            shaders(tmp / "in")
            codes = {k: (tmp / f"in/{k}.dxc").read_bytes() for k in SHADERS}
            self.assertEqual(own.places(codes["cs"])[0], "cs")
            self.assertCountEqual(own.places(codes["cs"])[1], [("b", 0, 0, 1), ("b", 1, 0, 1), ("b", 2, 0, 1), ("t", 3, 0, 1), ("t", 4, 0, 1), ("t", 0, 1, 1), ("s", 0, 0, 1), ("s", 1, 0, 1), ("u", 0, 0, 1)])
            # what a build does with the game's archives. The same shader twice is one
            archive(tmp / "game/a.utoc", [group(codes["cs"], codes["vs"]), group(codes["ps"]), group(codes["ms"], codes["cs"])])
            said = []
            self.assertEqual(library.build(tmp / "game", tmp / "any/dx12.own", "macosx", report=said.append, jobs=2), 4)
            self.assertIn("Direct3D 12 shaders in the game's files: 4, from 1 shader libraries", said)
            lib, note = library.read(tmp / "any/dx12.own", fnv(codes["vs"]), "vs")
            self.assertEqual((lib[:4], note["own"]), (b"MTLB", [["t", 0, 0, 1]]))
            # the usual way, for comparison: each shader with the program's own root signature
            for name in SHADERS:
                root = (tmp / f"in/{'cs' if name == 'cs' else 'gs'}.rts").read_bytes()
                (tmp / f"learn/{fnv(codes[name]):016x}.dxc").write_bytes(codes[name])
                (tmp / f"learn/{fnv(root):016x}.rts").write_bytes(root)
                (tmp / f"learn/{name}_{fnv(codes[name]):016x}_{fnv(root):016x}.req").touch()
            subprocess.run([KIT / "bin/conv12", tmp / "learn", tmp / "exact"], check=True, capture_output=True)
            shutil.copy(tmp / "any/dx12.own", tmp / "bad/dx12.own")
            os.truncate(tmp / "bad/dx12.own", 200)
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-fsanitize=address", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)),
                            Path(__file__).with_name("d3d12_own.m"), ROOT / "w64/disk_memory.c", "-o", tmp / "probe"], check=True)

            def run(sc, *args):
                r = subprocess.run([tmp / "probe", tmp / sc, tmp / "in", *args], capture_output=True, text=True, timeout=120, env={**os.environ, "MTL_DEBUG_LAYER": "1"})
                if "no GPU" in r.stdout:
                    self.skipTest("no GPU")
                return r
            for r in (run("exact"), run("any", "any")):
                self.assertEqual((r.returncode, r.stdout), (0, "".join(f"{k} ok\n" for k in ("compute", "indirect", "graphics", "indirect draw", "mesh"))), r.stderr[-3000:])
            self.assertIn("5 from the library", r.stderr)
            self.assertRegex(r.stderr, r"d3d12: 1 of 1 compute shaders ready after")      # Metal has them before the program asks
            r = run("bad", "any")
            self.assertIn("dx12.own) are damaged", r.stderr)


if __name__ == "__main__":
    unittest.main()
