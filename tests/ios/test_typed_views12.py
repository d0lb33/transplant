"""Shaders from Apple's converter read a typed view of a buffer from where it starts, also between two multiples of 16 bytes (tools/msc12/target_os.c)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import places  # noqa: E402
import convert_learned_stages as stages  # noqa: E402
import dx12_library as library  # noqa: E402

KIT = places.part("kit/sc")
HLSL = """Buffer<uint> A : register(t0); Buffer<uint> B : register(t1); Buffer<uint> C : register(t2); RWBuffer<uint> O : register(u0);
[numthreads(8, 1, 1)] void main(uint i : SV_DispatchThreadID) { O[i] = A[i]; O[i + 8] = B[i]; O[i + 16] = C[i]; }"""


class Old(unittest.TestCase):
    def test_what_was_converted_otherwise_is_made_again(self):
        with tempfile.TemporaryDirectory() as tmp:
            sc, new = Path(tmp) / "sc", Path(tmp) / "new"
            stages.drop_old(sc)
            self.assertFalse(sc.exists())
            for folder in (sc, new):
                folder.mkdir()
            for name in ("ps_1_2.metallib", "ps_1_2.json", "vx_1_2.pull", "dx12.own"):
                (sc / name).touch()
            stages.drop_old(sc)
            self.assertEqual({p.name for p in sc.iterdir()}, {"dx12.own", "converter.txt"})
            (new / "ps_1_2.metallib").touch()
            stages.keep_new(new, sc)
            stages.drop_old(sc)
            self.assertTrue((sc / "ps_1_2.metallib").exists())


@unittest.skipUnless((KIT / "bin/conv12").is_file() and (KIT / "bin/dxc").is_file(), "needs the DAISY app's shader tools")
class Typed(unittest.TestCase):
    def test_starts_anywhere(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            for name in ("in", "pairs", "own", "plain"):
                (tmp / name).mkdir()
            (tmp / "cs.hlsl").write_text(HLSL)
            (tmp / "all.hlsl").write_text('#define RS "DescriptorTable(SRV(t0,numDescriptors=3),UAV(u0))"\n')
            subprocess.run([KIT / "bin/dxc", "-T", "cs_6_0", "-E", "main", "-Fo", tmp / "in/cs.dxc", tmp / "cs.hlsl"], check=True, capture_output=True)
            subprocess.run([KIT / "bin/dxc", "-T", "rootsig_1_1", "-E", "RS", "-Fo", tmp / "in/all.rts", tmp / "all.hlsl"], check=True, capture_output=True)
            code, root = (tmp / "in/cs.dxc").read_bytes(), (tmp / "in/all.rts").read_bytes()
            key, mark = f"{stages.fnv(code):016x}", f"{stages.fnv(root):016x}"
            (tmp / f"pairs/{key}.dxc").write_bytes(code)
            (tmp / f"pairs/{mark}.rts").write_bytes(root)
            (tmp / f"pairs/cs_{key}_{mark}.req").touch()
            stages.convert(tmp / "pairs", tmp / "sc", KIT)
            subprocess.run([KIT / "bin/conv12", tmp / "pairs", tmp / "plain"], check=True, capture_output=True)
            (tmp / "loose").mkdir()
            (tmp / f"loose/own_{key}.dxc").write_bytes(code)
            self.assertEqual(library.build(tmp / "in", tmp / "own/dx12.own", "macosx", tmp / "loose", jobs=1, report=lambda s: None), 1)
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-fsanitize=address", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", *(x for f in ("Cocoa", "Metal", "QuartzCore") for x in ("-framework", f)),
                            Path(__file__).with_name("d3d12_typed.m"), ROOT / "w64/disk_memory.c", "-o", tmp / "probe"], check=True)
            for sc, said in (("sc", "ok\n"), ("own", "ok\n"), ("plain", "wrong\n")):    # the last: that the switch is what does it
                r = subprocess.run([tmp / "probe", tmp / sc, tmp / "in"], capture_output=True, text=True, timeout=120, env={**os.environ, "MTL_DEBUG_LAYER": "1"})
                if "no GPU" in r.stdout:
                    self.skipTest("no GPU")
                self.assertEqual(r.returncode, 0, r.stderr[-3000:])
                self.assertTrue(r.stdout.endswith(said), f"{sc}: {r.stdout}{r.stderr[-1500:]}")


if __name__ == "__main__":
    unittest.main()
