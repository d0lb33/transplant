"""Preparations shared by Catalyst and iOS. No game or shader compiler needed."""
import lzma
from pathlib import Path
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
import dx12_shaders as shaders
import port_setup


def container(kind):
    root = struct.pack("<4s7I", b"RTS0", 24, 1, 0, 24, 0, 24, 0)
    code = struct.pack("<4sIHHI4sIII", b"DXIL", 24, 0x60, kind, 6, b"DXIL", 1, 16, 0)
    return struct.pack("<4s16x5I", b"DXBC", 1, 40+len(root)+len(code), 2, 40, 40+len(root)) + root + code


class ShaderPairs(unittest.TestCase):
    def test_d3d11_build_failure_does_not_lose_dxil(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)

            def run(tool, *args):
                if tool.name == "build_dx11lib.py":
                    return False
                _, dxbc, option, dxil = args
                self.assertEqual(option, "--dxil")
                dxbc.mkdir(parents=True)
                (dxbc / "broken.dxbc").touch()
                dxil.mkdir()
                (dxil / "vs_1234567890abcdef.dxc").write_bytes(container(1))
                return True

            self.assertFalse(port_setup.library_11(folder, {"folder": tmp}, folder, run))
            saved = port_setup.library_place(folder, "iphone") / "dxil" / "vs_1234567890abcdef.dxc"
            self.assertEqual(saved.read_bytes(), container(1))

    def test_first_build_from_archives_without_learning_or_d3d11(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            game = folder / "game"
            game.mkdir()
            (game / "main.exe").write_bytes(b"MZ")
            vs, ps, cs = container(1), container(0), container(5)
            # An archive with LZMA properties but no size or end marker.
            packed = lzma.compress(b"header" + vs + b"source" * 100, lzma.FORMAT_ALONE)
            (game / "levels.bin").write_bytes(packed[:5] + packed[13:-5] + b"trailer" + zlib.compress(ps))
            with zipfile.ZipFile(game / "extra.zip", "w", zipfile.ZIP_DEFLATED) as z:
                z.writestr("shaders", cs + ps + vs[:-1])
            port = {"folder": str(game), "bits": 64}
            expected = {}
            for kind, data in (("vs", vs), ("ps", ps), ("cs", cs)):
                key = f"{shaders.fnv(data):016x}"
                expected[f"{kind}_{key}_{key}"] = data

            def convert(src, output, kit, sdk):
                output.mkdir()
                for req in src.glob("*.req"):
                    _, code, root = req.stem.split("_")
                    self.assertEqual((src / (code + ".dxc")).read_bytes(), expected[req.stem])
                    self.assertEqual((src / (root + ".rts")).read_bytes(), expected[req.stem])
                    (output / (req.stem + ".metallib")).write_text(sdk)
                    (output / (req.stem + ".json")).write_text("{}")

            with patch.object(shaders, "convert", side_effect=convert) as job:
                for target, sdk in (("mac", "maccatalyst"), ("library", "iphoneos")):
                    lib = port_setup.library_place(folder, target)
                    for _ in range(2):
                        port_setup.game_shaders(folder, port, target=target)
                        shaders.prepare(game / "main.exe", folder / "absent", lib, sdk)
                    self.assertEqual({f.stem: f.read_text() for f in (lib / "sc").glob("*.metallib")},
                                     dict.fromkeys(expected, sdk))
                    self.assertFalse((lib / "shaders.metallib").exists())
                self.assertEqual(job.call_count, 2)

    def test_pairs_survive_a_new_mac_container_and_a_fresh_sdk_build(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            learned, kept = folder / "Mac", folder / "shaders12"
            learned.mkdir()
            code, root = container(0), container(1)
            a, b = (f"{shaders.fnv(data):016x}" for data in (code, root))
            (learned / f"{a}.dxc").write_bytes(code)
            signature = learned / f"{b}.rts"
            signature.write_bytes(root[:-1])
            request = f"ps_{a}_{b}.req"
            (learned / request).touch()
            shaders.keep(learned, kept)
            self.assertFalse((kept / request).exists())
            signature.write_bytes(root)
            shaders.keep(learned, kept)
            learned.rename(folder / "OldMac")
            shaders.keep(learned, kept)

            def convert(src, output, kit, sdk):
                self.assertTrue((src / request).exists())
                self.assertEqual((src / f"{a}.dxc").read_bytes(), code)
                self.assertEqual((src / f"{b}.rts").read_bytes(), root)
                output.mkdir()
                (output / Path(request).with_suffix(".metallib")).write_text(sdk)
                (output / Path(request).with_suffix(".json")).write_text("{}")

            with patch.object(shaders, "convert", side_effect=convert):
                for sdk in ("maccatalyst", "iphoneos"):
                    shaders.prepare(folder / "game.exe", kept, folder / sdk, sdk, lambda _: None)
                    lib = folder / sdk / "sc" / Path(request).with_suffix(".metallib")
                    self.assertEqual(lib.read_text(), sdk)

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
