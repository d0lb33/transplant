"""Preparations shared by Catalyst and iOS. No game or shader compiler needed."""
from pathlib import Path
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
import dx12_shaders as shaders


def container(kind):
    root = struct.pack("<4s7I", b"RTS0", 24, 1, 0, 24, 0, 24, 0)
    code = struct.pack("<4sIHHI4sIII", b"DXIL", 24, 0x60, kind, 6, b"DXIL", 1, 16, 0)
    return struct.pack("<4s16x5I", b"DXBC", 1, 40+len(root)+len(code), 2, 40, 40+len(root)) + root + code


class ShaderPairs(unittest.TestCase):
    def test_only_complete_self_contained_stages(self):
        cs = container(5)
        vs = container(1)
        self.assertEqual(list(shaders.embedded(b"xyz"+vs+cs)), [("vs", vs), ("cs", cs)])
        for invalid in [cs[:-1], cs.replace(b"RTS0", b"SFI0"), cs.replace(b"DXIL", b"ISGN"),
                        cs[:32]+bytes([255])*4+cs[36:], container(3)]:
            self.assertEqual(list(shaders.embedded(invalid)), [])

    def test_only_new_shader_root_pairs(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            program = folder / "test.exe"
            program.write_bytes(container(5))
            captured = folder / "learn"
            captured.mkdir()
            lib = folder / "library"
            a, b = "a"*16, "b"*16
            (captured / f"{a}.dxc").write_bytes(container(0))
            (captured / f"{b}.rts").write_bytes(container(1))
            (captured / f"ps_{a}_{b}.req").touch()
            (captured / f"vs_{b}_{a}.req").touch()  # incomplete

            def convert(src, output, kit, sdk):
                self.assertEqual(sdk, "maccatalyst")
                output.mkdir()
                for file in src.glob("*.req"):
                    _, code, root = file.stem.split("_")
                    self.assertTrue((src / (code + ".dxc")).is_file())
                    self.assertTrue((src / (root + ".rts")).is_file())
                    (output / (file.stem + ".metallib")).write_bytes(b"MTLB")
                    (output / (file.stem + ".json")).write_text("{}")

            with patch.object(shaders, "convert", side_effect=convert) as job:
                for _ in range(2):
                    shaders.prepare(program, captured, lib, "maccatalyst", lambda _: None)
                self.assertEqual(job.call_count, 1)
                self.assertEqual(len(list((lib / "sc").glob("*.metallib"))), 2)
                self.assertTrue((lib / "sc" / f"ps_{a}_{b}.json").is_file())


if __name__ == "__main__":
    unittest.main()
