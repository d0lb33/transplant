"""Direct3D 12 passes overlap on the GPU where the program's barriers allow it, and wait where they do not (w64/d3d12_order.h)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
METAL = """#include <metal_stdlib>
using namespace metal;
struct I { float4 p [[attribute(11)]]; };
vertex float4 vs_in(I i [[stage_in]]) { return i.p; }
struct D { ulong va; texture2d<float> t; ulong m; };
vertex float4 vs_tex(uint i [[vertex_id]], constant D *heap [[buffer(0)]]) { return heap[0].t.read(uint2(i, 0)); }
fragment float4 ps() { return float4(0, 1, 0, 1); }
"""


class Order(unittest.TestCase):
    def test_passes(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "a.metal").write_text(METAL)
            (tmp / "sc").mkdir()
            subprocess.run(["xcrun", "metal", "-o", tmp / "a.metallib", tmp / "a.metal"], check=True)
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-fsanitize=address", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)),
                            Path(__file__).with_name("d3d12_order.m"), ROOT / "w64/disk_memory.c", "-o", tmp / "probe"], check=True)
            for args, want in (((), "shaders ok\nrule ok\norder ok\nrow ok\nlater ok\nqueues ok\n"), (("0",), "shaders ok\norder ok\nrow ok\nlater ok\nqueues ok\n")):
                r = subprocess.run([tmp / "probe", tmp / "a.metallib", tmp / "sc", *args], capture_output=True, text=True, timeout=90, env={"MTL_DEBUG_LAYER": "1"})
                if "no GPU" in r.stdout:
                    self.skipTest("no GPU")
                self.assertEqual((r.returncode, r.stdout), (0, want), r.stderr[-3000:])


if __name__ == "__main__":
    unittest.main()
