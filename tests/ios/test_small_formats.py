"""Shaders that an iPhone or iPad makes itself store what is too large as the largest number of a small format, as in Direct3D, and leave 32-bit ones alone (runtime/small_formats.h)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "pe2mac"), str(ROOT / "tools"), str(ROOT / "tests/ios")]
import dxbc  # noqa: E402
from test_d3d9_shaders import name, words  # noqa: E402
from test_dxbc import DCL, IN, OUT, R, container, ins, number, operand  # noqa: E402

BIG = struct.unpack("<4I", struct.pack("<4f", 1e5, float("inf"), float("nan"), -1e5))


@unittest.skipUnless(sys.platform == "darwin", "needs Metal")
class Small(unittest.TestCase):
    def test_what_is_stored(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)

            def put(n, code):
                (tmp / f"{n}.metal").write_text(dxbc.rewrite(code, n)[0])
            put("ps_big", container("ps", DCL[1:] + [ins("mov", operand(dxbc.OUTPUT, 0, mask=15), number(*BIG)), ins("ret")], IN, OUT))
            floats = 0
            for dim in (1, 2, 3, 5, 7, 8):
                for kind in (0x5555, 0x4444, 0x3333):           # float, uint, int
                    code = [ins("dcl_uav_typed", operand(dxbc.UAV, 1), bits=dim << 11, tail=[kind]), ins("dcl_temps", tail=[2]), ins("dcl_thread_group", tail=[1, 1, 1]),
                            ins("store_uav_typed", operand(dxbc.UAV, 1, mask=15), R(1), number(*BIG)), ins("ret")]
                    try:
                        put(f"store_{dim}_{kind:x}", container("cs", code))
                    except dxbc.Bad:
                        continue
                    floats += kind == 0x5555
                    if (dim, kind) == (3, 0x5555):
                        put("cs_big", container("cs", code))
            nine = [0xFFFF0300, 0x05000051, 0xA00F0000, BIG[0], 0, 0x3F800000, BIG[3], 0x02000001, 0x800F0800, 0xA0E40000, 0xFFFF]
            (tmp / "game").write_bytes(words(nine))
            subprocess.run([sys.executable, "-B", ROOT / "tools/find_d3d9_shaders.py", tmp, tmp / "recipes"], check=True, capture_output=True)
            subprocess.run(["clang", "-O1", "-w", "-DDAISY_BUILDER", "-o", tmp / "shtool", *(ROOT / f for f in ("tools/shtool.c", "runtime/d3d9_shader.c", "runtime/d3d9_ff.c"))], check=True)
            subprocess.run([tmp / "shtool", tmp / f"recipes/{name(nine)}.recipe", tmp / f"{name(nine)}.metal", name(nine)], check=True)
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-fsanitize=address", "-Wno-everything", "-DSMALL_FORMATS=1", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)), Path(__file__).with_name("small_formats.m"), "-o", tmp / "probe"], check=True)
            run = subprocess.run([tmp / "probe", tmp, name(nine)], capture_output=True, text=True, timeout=60, env={"MTL_DEBUG_LAYER": "1"})
            if "no GPU" in run.stdout:
                self.skipTest("no GPU")
            self.assertEqual((run.returncode, run.stdout.splitlines()), (0, [
                "whole 100000 inf nan -100000", "half 65504 inf nan -65504", "rg11b10 65024 inf nan -65504", "other 100000 inf nan -100000",
                "cs whole 100000 inf nan -100000", "cs half 65504 inf nan -65504", "9 whole 100000 0 1 -100000", "9 half 65504 0 1 -65504", f"{floats} capped"]), run.stderr[-3000:])


if __name__ == "__main__":
    unittest.main()
