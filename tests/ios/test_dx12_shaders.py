"""Preparations shared by Catalyst and iOS. No game or shader compiler needed."""
import sandbox  # noqa: F401  first: no test uses a person's folders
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
import convert_learned_stages as learned_stages
import dx12_merged as merged
import dx12_shaders as shaders
import port_setup


def container(kind):
    root = struct.pack("<4s7I", b"RTS0", 24, 1, 0, 24, 0, 24, 0)
    code = struct.pack("<4sIHHI4sIII", b"DXIL", 24, 0x60, kind, 6, b"DXIL", 1, 16, 0)
    return struct.pack("<4s16x5I", b"DXBC", 1, 40+len(root)+len(code), 2, 40, 40+len(root)) + root + code


class ShaderPairs(unittest.TestCase):
    def test_merged_layouts_travel_with_their_inputs_and_rebuild_only_when_incomplete(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            learned, kept = folder / "learn", folder / "kept"
            learned.mkdir()

            def record(data, suffix):
                key = f"{shaders.fnv(data):016x}"
                (learned / (key + suffix)).write_bytes(data)
                return key

            vs, gs = (record(container(kind), ".dxc") for kind in (1, 2))
            root = record(b"root signature", ".rts")
            folded = merged.folded_name(vs, gs, root)
            marker = folded.split("_")[1] + f"_{vs}_{gs}_{root}.reqm"
            (learned / marker).touch()
            layout = f"{vs} {gs} - - 0\nATTRIBUTE 0 2 0 0 0 0\n".encode()
            key = f"{shaders.fnv(layout):016x}_{root}"
            request = key + ".reqx"
            (learned / request).write_bytes(layout)
            geom = learned / (gs + ".dxc")
            geom.write_bytes(container(2)[:-1])
            merged.keep(learned, kept)
            self.assertFalse((kept / request).exists())
            self.assertFalse((kept / marker).exists())
            geom.write_bytes(container(2))
            merged.keep(learned, kept)
            learned.rename(folder / "removed")
            self.assertEqual((kept / request).read_bytes(), layout)

            def convert(src, output, kit, sdk):
                self.assertEqual((src / request).read_bytes(), layout)
                self.assertTrue((src / marker).exists())
                self.assertEqual((src / (gs + ".dxc")).read_bytes(), container(2))
                self.assertEqual((src / (vs + ".dxc")).read_bytes(), container(1))
                self.assertEqual((src / (root + ".rts")).read_bytes(), b"root signature")
                output.mkdir()
                name = folded if sdk == "iphoneos" else "vx_" + key
                if name.startswith("vx_"):
                    (output / (name + ".pull")).write_text("3 3 3 3 0\n")
                (output / (name + ".metallib")).write_text(sdk)
                (output / (name + ".json")).write_text("{}")

            with patch.object(merged, "convert", side_effect=convert) as job:
                for sdk in ("iphoneos", "maccatalyst"):
                    for _ in range(2):
                        merged.prepare(kept, folder / sdk, sdk)
                self.assertEqual(job.call_count, 2)
                pull = folder / "maccatalyst" / "sc" / ("vx_" + key + ".pull")
                pull.unlink()
                merged.prepare(kept, folder / "maccatalyst", "maccatalyst")
                self.assertTrue(pull.is_file())
                self.assertEqual(job.call_count, 3)

    def test_incomplete_or_untrusted_layouts_are_not_forwarded(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            v, g, r = ("a"*16, "b"*16, "c"*16)
            for name in (v + ".dxc", r + ".rts"):
                (folder / name).write_bytes(b"x")
            (folder / (g + ".dxc")).symlink_to(folder / (v + ".dxc"))
            for text in (f"{v} {g} - - 0\n", f"{v} ../outside - - 0\n",
                         f"{v} p1 - - 0\nATTRIBUTE 0 2\n", f"{v} p1 - - 0"):
                (folder / f"{shaders.fnv(text.encode()):016x}_{r}.reqx").write_text(text)
            (folder / f"{v}_{r}.reqx").write_text(f"{v} p1 - - 0\n")
            self.assertEqual(list(merged.complete_merges(folder)), [])

    def test_a_missing_tool_is_said_plainly(self):
        """Apple's converter is needed for every shader, and Microsoft's tools only for merged ones and Direct3D 11 bytecode."""
        with tempfile.TemporaryDirectory() as tmp:
            kit, learn = Path(tmp) / "kit", Path(tmp) / "learn"
            for f in (kit / "bin/conv12", kit / "lib/libmetalirconverter.dylib", learn / "ps_1_2.req", learn / "1.dxc"):
                f.parent.mkdir(parents=True, exist_ok=True)
                f.write_bytes(b"DXBC DXIL")
            for tool, args in ((learned_stages.NO_CONVERTER, (learn, Path(tmp) / "no kit")), (learned_stages.NO_MERGER, (learn, kit))):
                with self.assertRaises(SystemExit) as e:
                    learned_stages.convert(args[0], Path(tmp) / "out", args[1])
                self.assertEqual(str(e.exception), tool)
                (learn / "1_2.reqx").touch()
            (learn / "1_2.reqx").unlink()
            with patch.object(learned_stages.subprocess, "run") as run, self.assertRaisesRegex(SystemExit, "No Metal libraries"):
                learned_stages.convert(learn, Path(tmp) / "out", kit)       # nothing else is asked for
            self.assertEqual(run.call_count, 3)       # the settings, the compiler of root signatures, the converter

    def test_d3d11_build_failure_does_not_lose_dxil(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)

            def run(tool, *args):
                if tool.name == "build_dx11lib.py":
                    return False
                _, dxbc, option, dxil, more, _ = args       # no --older: that is for a game that starts with Direct3D 12
                self.assertEqual((option, more), ("--dxil", "--geometry"))
                dxbc.mkdir(parents=True)
                (dxbc / "broken.dxbc").touch()
                dxil.mkdir()
                (dxil / "vs_1234567890abcdef.dxc").write_bytes(container(1))
                return True

            self.assertFalse(port_setup.library_11(folder, {"folder": tmp}, folder, run))
            saved = port_setup.library_place(folder) / "dxil" / "vs_1234567890abcdef.dxc"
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
            port = {"folder": str(game), "exe": "main.exe", "bits": 64}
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
                for sdk in ("iphoneos", "iphoneos"):      # the Mac app loads the same
                    lib = port_setup.library_place(folder)
                    for _ in range(2):
                        port_setup.game_shaders(folder, port)
                        shaders.prepare(game / "main.exe", folder / "absent", lib, sdk)
                    self.assertEqual({f.stem: f.read_text() for f in (lib / "sc").glob("*.metallib")},
                                     dict.fromkeys(expected, sdk))
                    self.assertFalse((lib / "shaders.metallib").exists())
                self.assertEqual(job.call_count, 1)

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
