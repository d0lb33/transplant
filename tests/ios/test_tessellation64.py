"""Tessellated Direct3D 11 draws on Metal's tessellator (w64/d3d11_tess.h, pe2mac/dxbc.py), and buffers that shaders append to and consume from.

The shaders are made of tokens here and go through tools/build_dx11lib.py, as a game's do."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

import test_dxbc as T  # puts pe2mac on the path
import dxbc

ROOT = Path(__file__).resolve().parents[2]


def counters():
    u, r = T.operand(dxbc.UAV, 0), T.R
    head = [T.ins("dcl_uav_structured", u, tail=[4]), T.ins("dcl_temps", tail=[2]), T.ins("dcl_thread_group", tail=[8, 1, 1])]
    store = lambda value: T.ins("store_structured", T.operand(dxbc.UAV, 0, mask=1), r(0, one=0), T.number(0), value)
    return {"append": head + [T.ins("imm_atomic_alloc", r(0, mask=1), u), T.ins("iadd", r(1, mask=1), T.operand(dxbc.TID, one=0), T.number(1)), store(r(1, one=0)), T.ins("ret")],
            "consume": head + [T.ins("imm_atomic_consume", r(0, mask=1), u), store(T.number(99)), T.ins("ret")]}


class Tessellation(unittest.TestCase):
    def test_draws(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "dxbc").mkdir()
            for quad in (0, 1):
                for points in (0, 1):
                    for name, b in T.tessellation(bool(quad), bool(points)).items():
                        (tmp / f"dxbc/{name}{quad}{points}.dxbc").write_bytes(b)
            for name, c in counters().items():
                (tmp / f"dxbc/{name}.dxbc").write_bytes(T.container("cs", c))
            files, seen = sorted((tmp / "dxbc").iterdir()), {}
            (tmp / "all").mkdir()
            for f in files:      # by what they hold: some are the same
                seen.setdefault(f.read_bytes(), f.name)
            for b in seen:
                kind = {1: "vs", 0: "ps", 3: "hs", 4: "ds", 5: "cs"}[dxbc.Shader(b).ver >> 16]
                (tmp / f"all/{kind}_{seen[b]}").write_bytes(b)
            made = subprocess.run([sys.executable, "-B", ROOT / "tools/build_dx11lib.py", tmp / "all", tmp / "lib"], capture_output=True, text=True)
            self.assertEqual(made.returncode, 0, made.stderr)
            probe, here = tmp / "probe", tmp / "here"
            for exe, more in (probe, []), (here, ["-DDAISY_SHADERS_HERE", "-DDAISY_DXBC_TOOL", ROOT / "w64/dxbc.c"]):      # the second makes its shaders itself, as an iPhone does
                subprocess.run(["clang", *more, "-arch", "arm64", "-O1", "-g", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                                "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)),
                                Path(__file__).with_suffix("").with_name("tessellation64.m"), ROOT / "w64/disk_memory.c", "-o", exe], check=True)
            for exe, layer in (probe, {}), (probe, {"MTL_DEBUG_LAYER": "1"}), (here, {"NO_LIBRARY": "1"}):      # as a program runs, and with Metal checking each call
                run = subprocess.run([exe, tmp / "dxbc"], capture_output=True, text=True, timeout=120, env={**os.environ, "W64_SHADERS": str(tmp / "lib"), "CFFIXED_USER_HOME": str(tmp), **layer})
                if "no GPU" in run.stdout:
                    self.skipTest("no GPU")
                self.assertEqual((run.returncode, run.stdout), (0, "draws ok\ncounters ok\n"), run.stdout + made.stdout + run.stderr[-3000:])


if __name__ == "__main__":
    unittest.main()
