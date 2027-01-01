"""Direct3D 12 pipelines are made away from the program's threads, and only draws that need them wait (w64/d3d12_pipes.h)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
COLORS = {"r": "1, 0, 0", "g": "0, 1, 0", "a": "1, 0, 0", "b": "0, 0, 1", "c": "1, 0, 0", "d": "0, 1, 0", "e": "0, 0, 1", "f": "1, 0, 0", "v": "0, 1, 0", **{k: "0, 1, 0" for k in "hijklmno"},
          **{str(i): "1, 0, 0" for i in range(1, 7)}}
METAL = """#include <metal_stdlib>
using namespace metal;
struct I { float4 p [[attribute(11)]]; };
vertex float4 vs_a(uint i [[vertex_id]]) { return float4(i == 2 ? 3 : -1, i == 1 ? 3 : -1, .5, 1); }
vertex float4 vs_in(I i [[stage_in]]) { return i.p; }
kernel void cs() {}
struct Z { float4 c [[color(0)]]; float d [[depth(any)]]; };
fragment Z ps_z() { return {float4(0, 1, 0, 1), .1}; }
""" + "".join(f"fragment float4 ps_{k}() {{ return float4({v}, 1); }}\n" for k, v in COLORS.items())


class Later(unittest.TestCase):
    def test_draws(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "a.metal").write_text(METAL)
            (tmp / "sc").mkdir()
            subprocess.run(["xcrun", "metal", "-o", tmp / "a.metallib", tmp / "a.metal"], check=True)
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-fsanitize=address", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)),
                            Path(__file__).with_name("d3d12_later.m"), ROOT / "w64/disk_memory.c", "-o", tmp / "probe"], check=True)

            def run(*args):
                r = subprocess.run([tmp / "probe", tmp / "a.metallib", tmp / "sc", *args], capture_output=True, text=True, timeout=90,
                                   env={"MTL_DEBUG_LAYER": "1", "W64_LEARN_DIR": str(tmp)})
                if "no GPU" in r.stdout:
                    self.skipTest("no GPU")
                return r
            r = run()
            self.assertEqual((r.returncode, r.stdout), (0, "first ok\nlater ok\nkept ok\nown ok\nturns ok\nscreen ok\nstride ok\nblended ok\nonce ok\ndeep ok\nparts ok\nfull ok\n"), r.stderr[-3000:])
            self.assertRegex(r.stderr, r"the program waited \d+ ms for the pipeline vs_\S+ ps_\S+ rs_\S+ \(no depth test\)")
            self.assertIn("(may cover the picture)", r.stderr)
            self.assertIn("(target may keep its picture)", r.stderr)
            kept = tmp / "strides12.cache"
            whole = kept.read_bytes()
            self.assertEqual(len(whole), 4 * 152)
            r = run("again")
            self.assertEqual((r.returncode, r.stdout), (0, "again ok\n"), r.stderr[-3000:])
            self.assertIn("4 vertex strides known", r.stderr)
            kept.write_bytes(whole + whole[:40] + b"\0" * 112 + whole[:-9])     # one damaged, one cut short
            self.assertEqual(run("again").returncode, 0)
            self.assertEqual(kept.read_bytes(), whole)


if __name__ == "__main__":
    unittest.main()
