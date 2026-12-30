"""Large Direct3D 11 buffers that only the GPU writes are in files, which do not count against the memory limit of iOS: a city
builder's menu had 324 MB of them. They hold the same as before, and are gone when the program lets go of them."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from test_dxbc import R, container, dxbc, ins, number, operand

ROOT = Path(__file__).resolve().parents[2]


def shader():
    u, me, zero = lambda **k: operand(dxbc.UAV, 0, **k), operand(dxbc.TID, one=0), number(0)
    return container("cs", [
        ins("dcl_globalFlags"), ins("dcl_uav_structured", u(), tail=[4]), ins("dcl_temps", tail=[1]), ins("dcl_thread_group", tail=[256, 1, 1]),
        ins("ld_structured", R(0, mask=1), me, zero, u(swizzle=(0, 0, 0, 0))), ins("iadd", R(0, mask=1), R(0, one=0), number(1)),
        ins("store_structured", u(mask=1), me, zero, R(0, one=0)), ins("ret")])


class FiledBuffers(unittest.TestCase):
    def test_same_contents_and_not_counted(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            text, bind = dxbc.rewrite(shader(), "cs")
            (tmp / "cs.metal").write_text(text)
            (tmp / "cs.json").write_text(json.dumps(bind))
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)),
                            Path(__file__).with_name("filed_buffers64.m"), ROOT / "w64/disk_memory.c", "-o", tmp / "probe"], check=True)
            for off in (False, True):
                run = subprocess.run([tmp / "probe", tmp / "cs.metal", tmp / "cs.json", *(["off"] if off else [])], capture_output=True, text=True, timeout=60,
                                     env={**os.environ, "W64_DISK_MEMORY": "0" if off else "1"})
                if "no GPU" in run.stdout:
                    self.skipTest("no GPU")
                if os.environ.get("SHOW"):
                    print(run.stderr[-900:])
                self.assertEqual((run.returncode, run.stdout), (0, "ordinary 1\nok\n" if off else "counted 0\nok\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
