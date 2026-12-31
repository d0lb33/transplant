"""Geometry shaders as mesh shaders draw the picture the merged vertex shader draws (tools/stagemerge.py, tools/gsmerge.py)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import os
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
KIT = Path(os.environ.get("DAISY_KIT", "/Applications/DAISY.app/Contents/Resources/kit")) / "sc"
sys.path.insert(0, str(ROOT / "tools"))
import convert_learned_stages as learned
import gsmerge

VS = "struct V { float3 p : POSITION; }; V main(V v, uint i : SV_InstanceID) { v.p.x += i * 0.01; return v; }"
HEAD = """struct V { float3 p : POSITION; }; struct O { float4 p : SV_Position; float4 c : COLOR0; };
O at(float3 p, float2 d, float k) { O o; o.p = float4(p.xy + d * 0.03, 0.5, 1); o.c = float4(frac(p.z * 0.37), k, frac(p.z * 0.11), 0.6); return o; }
"""
PS = "float4 main(float4 p : SV_Position, float4 c : COLOR0) : SV_Target { return c; }"
# a blade of up to four triangles, of which some inputs emit fewer and most emit nothing; two cut strips; separate triangles;
# without a loop; lines; several runs of the geometry shader for one input; more vertices emitted than declared
GS = {
    "blade": "[maxvertexcount(6)] void main(point V v[1], inout TriangleStream<O> s) { uint k = (uint)v[0].p.z; if (k % 3) return; for (uint i = 0; i < 3 + k % 4; i++) s.Append(at(v[0].p, float2(i & 1, i * 0.5), i / 6.0)); }",
    "cut": "[maxvertexcount(8)] void main(point V v[1], inout TriangleStream<O> s) { for (uint i = 0; i < 8; i++) { s.Append(at(v[0].p, float2(i & 1, i * 0.5), i / 8.0)); if (i == 3) s.RestartStrip(); } }",
    "wide": "[maxvertexcount(3)] void main(triangle V v[3], inout TriangleStream<O> s) { for (uint i = 0; i < 3; i++) s.Append(at(v[0].p, float2(i & 1, i), i / 3.0)); }",
    "flat": "[maxvertexcount(4)] void main(point V v[1], inout TriangleStream<O> s) { s.Append(at(v[0].p, float2(0, 0), 0.1)); s.Append(at(v[0].p, float2(1, 0), 0.2)); s.Append(at(v[0].p, float2(0, 1), 0.3)); s.Append(at(v[0].p, 1, 0.4)); }",
    "line": "[maxvertexcount(4)] void main(point V v[1], inout LineStream<O> s) { for (uint i = 0; i < 4; i++) s.Append(at(v[0].p, float2(i & 1, i), i / 4.0)); }",
    "again": "[instance(3)] [maxvertexcount(3)] void main(point V v[1], uint n : SV_GSInstanceID, inout TriangleStream<O> s) { for (uint i = 0; i < 3; i++) s.Append(at(v[0].p, float2(i & 1, i + n), i / 3.0)); }",
}


@unittest.skipUnless((KIT / "bin/dxc").is_file(), "needs DAISY's shader tools")
class Meshed(unittest.TestCase):
    def test_same_picture(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            learn = tmp / "learn"
            learn.mkdir()

            def dxc(profile, text):
                (tmp / "s.hlsl").write_text(text)
                entry = "RS" if profile.startswith("rootsig") else "main"
                subprocess.run([KIT / "bin/dxc", "-T", profile, "-E", entry, tmp / "s.hlsl", "-Fo", tmp / "s.out"], check=True)
                return (tmp / "s.out").read_bytes()

            def keep(data, end):
                name = f"{learned.fnv(data):016x}"
                (learn / f"{name}.{end}").write_bytes(data)
                return name
            rs = keep(dxc("rootsig_1_0", '#define RS "RootFlags(ALLOW_INPUT_ASSEMBLER_INPUT_LAYOUT), CBV(b0)"'), "rts")
            vs, ps = keep(dxc("vs_6_0", VS), "dxc"), keep(dxc("ps_6_0", PS), "dxc")
            (learn / f"ps_{ps}_{rs}.req").touch()
            made = {}
            for name, text in GS.items():
                gs = keep(dxc("gs_6_0", HEAD + text), "dxc")
                request = f"{vs} {gs} - - 0\nPOSITION 0 6 0 0 0 0\n"
                made[name] = f"{learned.fnv(request.encode()):016x}"
                (learn / f"{made[name]}_{rs}.reqx").write_text(request)
            learned.convert(learn, tmp / "sc", KIT)
            subprocess.run(["clang", "-fobjc-arc", "-O1", "-framework", "Foundation", "-framework", "Metal",
                            Path(__file__).with_name("meshed.m"), "-o", tmp / "meshed"], check=True)
            for name, merged in made.items():
                for points, instances in ((3, 1), (3001, 2), (66000, 1)):
                    mesh = f"{int(merged, 16) ^ gsmerge.MESH:016x}"
                    run = subprocess.run([tmp / "meshed", tmp / "sc", f"vx_{merged}_{rs}", f"vx_{mesh}_{rs}", f"ps_{ps}_{rs}",
                                          str(points), str(instances)], capture_output=True, text=True, env={"MTL_DEBUG_LAYER": "1"})
                    with self.subTest(name, points=points):
                        print(name, points, run.stdout.strip())
                        self.assertEqual(run.returncode, 0, run.stdout + run.stderr[-1500:])


if __name__ == "__main__":
    unittest.main()
