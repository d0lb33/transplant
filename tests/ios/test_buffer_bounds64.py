"""A compute shader that goes past the end of its Direct3D 11 buffers changes nothing there and reads zeros (Halo: Reach moved
32,768 particles in a buffer for 512, and what lay behind it was the constants of other draws)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

from test_dxbc import R, container, dxbc, ins, number, operand

ROOT = Path(__file__).resolve().parents[2]


def shader():
    u, t = lambda n, **k: operand(dxbc.UAV, n, **k), operand(dxbc.RES, 0)
    me, twelve, zero, one = operand(dxbc.TID, one=0), number(12), number(0), number(0x3F800000)
    return container("cs", [
        ins("dcl_globalFlags"), ins("dcl_resource_structured", t, tail=[16]), ins("dcl_uav_structured", u(0), tail=[16]), ins("dcl_uav_raw", u(1)),
        ins("dcl_uav_raw", u(2)), ins("dcl_uav_structured", u(3), tail=[16]), ins("dcl_temps", tail=[3]), ins("dcl_thread_group", tail=[64, 1, 1]),
        ins("ld_structured", R(0, mask=1), me, twelve, u(0, swizzle=(0, 0, 0, 0))), ins("add", R(0, mask=1), R(0, one=0), one), ins("store_structured", u(0, mask=1), me, twelve, R(0, one=0)),
        ins("ishl", R(1, mask=1), me, number(4)), ins("ld_raw", R(0, mask=1), R(1, one=0), u(1, swizzle=(0, 0, 0, 0))), ins("add", R(0, mask=1), R(0, one=0), one), ins("store_raw", u(1, mask=1), R(1, one=0), R(0, one=0)),
        ins("imm_atomic_iadd", R(2, mask=1), u(2), R(1, one=0), number(1)),
        ins("ld_structured", R(0, mask=1), me, zero, operand(dxbc.RES, 0, swizzle=(0, 0, 0, 0))), ins("store_structured", u(3, mask=1), me, zero, R(0, one=0)), ins("ret")])


class BufferBounds(unittest.TestCase):
    def test_past_the_end(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            text, bind = dxbc.rewrite(shader(), "cs")
            (tmp / "cs.metal").write_text(text)
            (tmp / "cs.json").write_text(json.dumps(bind))
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)),
                            Path(__file__).with_name("buffer_bounds64.m"), "-o", tmp / "probe"], check=True)
            run = subprocess.run([tmp / "probe", tmp / "cs.metal", tmp / "cs.json"], capture_output=True, text=True, timeout=60)
            if "no GPU" in run.stdout:
                self.skipTest("no GPU")
            self.assertEqual((run.returncode, run.stdout), (0, "ok\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
