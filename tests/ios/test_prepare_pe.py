"""Static PE preparation, with generated Windows fixtures and an isolated build cache."""
import sandbox  # noqa: F401
import contextlib
import io
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT), str(ROOT / "tools")]
import buildcache
import game_data
import places
import port_setup
import prepare_pe
import variants64


class Preparation(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.folder, self.dest = self.base / "Fixture", self.base / "Settings"
        self.folder.mkdir()
        cache = mock.patch.dict(os.environ, DAISY_BUILD_CACHE=str(self.base / "cache"))
        cache.start()
        self.addCleanup(cache.stop)
        self.exe = self.folder / "play.exe"
        shutil.copyfile(ROOT / "tests/ipados64/data/probe64.exe", self.exe)
        self.settings = dict(folder=str(self.folder), exe=self.exe.name, bits=64, title="Fixture", files=[],
                             steam="none", steam_app_id=0, launch="", touch="xinput", menu_escape=False,
                             game_files="blocks", prepared_shaders=False)
        port_setup.save(self.dest, self.settings)
        self.dll = self.folder / "nested" / "extra.dll"
        self.dll.parent.mkdir()
        subprocess.run([sys.executable, "-B", str(ROOT / "tests/ios/tiny_dll.py"), str(self.dll)], check=True)
        self.plain = self.dll.read_bytes()
        self.packed = self.plain[:2] + b"UPX!" + self.plain[6:]
        self.dll.write_bytes(self.packed)

    def decode(self, kind, data, out, tool):
        self.assertEqual(kind, "UPX")
        out.write_bytes(self.plain)

    def copies(self):
        return prepare_pe.copies([("nested/extra.dll", self.dll)], self.notes.append)

    def test_cache_is_verified_and_keyed_by_bytes_and_decoder(self):
        self.notes = []
        with mock.patch.object(prepare_pe, "decode", side_effect=self.decode) as unpack:
            for _ in range(2):
                with self.copies() as prepared:
                    out = prepared["nested/extra.dll"]
                    self.assertEqual(out.read_bytes(), self.plain)
                    self.assertEqual(out.stat().st_mtime_ns, self.dll.stat().st_mtime_ns)
                self.assertFalse(out.exists())
            self.assertEqual(unpack.call_count, 1)
            self.assertIn("Reused", self.notes[-1])
            cached, = (Path(buildcache.root()) / "pe").glob("*/module")
            cached.write_bytes(b"broken")
            with self.copies():
                self.assertEqual(unpack.call_count, 2)
            before = self.dll.stat()
            self.dll.write_bytes(self.packed[:-1] + b"!")
            os.utime(self.dll, ns=(before.st_atime_ns, before.st_mtime_ns))
            with self.copies():
                self.assertEqual(unpack.call_count, 3)
            with mock.patch.object(prepare_pe, "VERSION", 999), self.copies():
                self.assertEqual(unpack.call_count, 4)

    def test_protection_wins_and_bad_output_is_never_cached(self):
        self.notes = []
        self.dll.write_bytes(self.packed.replace(b".text", b".bind"))
        with mock.patch.object(prepare_pe, "decode") as unpack, self.copies() as output:
            self.assertEqual(output, {})
            unpack.assert_not_called()
        self.dll.write_bytes(self.packed)
        for bad in (b"MZ", self.packed, self.exe.read_bytes()):
            with mock.patch.object(prepare_pe, "decode", side_effect=lambda k, d, out, t: out.write_bytes(bad)):
                with self.assertRaisesRegex(places.Problem, "Cannot unpack nested/extra.dll"), self.copies():
                    self.fail("accepted invalid output")
        self.assertFalse(list(Path(buildcache.root()).glob("pe/*/module")))
        self.assertEqual(self.dll.read_bytes(), self.packed)

    def test_explicit_provider_and_imported_file_take_precedence(self):
        def edit(op, value, path="nested/extra.dll"):
            return port_setup.variant(self.dest, dict(op=op, value=value, path=path))
        replacement = self.base / "my.dll"
        replacement.write_bytes(self.plain)
        with mock.patch.object(prepare_pe, "decode", side_effect=self.decode) as unpack:
            self.assertFalse(edit("provider", "data")["problem"])
            self.assertFalse(edit("import", str(replacement))["problem"])
            result = edit("provider", "guest")
            self.assertFalse(result["problem"])
            unpack.assert_not_called()
            self.assertEqual(result["plan"]["files"]["nested/extra.dll"], game_data.sha256(replacement))
            # A packed added file has a prepared build identity but retains its original import identity.
            replacement.write_bytes(self.packed)
            result = edit("import", str(replacement))
            self.assertFalse(result["problem"])
            self.assertEqual(result["files"]["nested/extra.dll"], game_data.sha256(replacement))
            self.assertNotEqual(result["files"], result["plan"]["files"])
            self.assertTrue(result["preparation"])
            self.assertEqual(unpack.call_count, 1)
            self.assertEqual(variants64.active(self.dest)[1]["files"], result["files"])

    def test_automatic_file_set_preview_build_and_zip_agree(self):
        self.dll = self.dll.rename(self.dll.with_name("steam_api64.dll"))
        rel = "nested/steam_api64.dll"
        with mock.patch.object(prepare_pe, "decode", side_effect=self.decode):
            result = port_setup.variant(self.dest, {"op": "steam", "value": "game"})
            self.assertEqual(result["problem"], "")
            self.assertEqual(result["files"], {})
            self.assertTrue(variants64.plain(result["active"], result["sets"][result["active"]], self.settings))

            def inspect(dest, target, real, plan, no_zip=False, unpacked=None):
                path = Path(real) / rel
                self.assertEqual(path.read_bytes(), self.plain)
                self.assertEqual(unpacked[rel], game_data.sha256(path))
                self.assertEqual(variants64.resolve_folder(real, plan["name"], plan), result["plan"])
                zipped = self.base / (target + ".zip")
                game_data.write_zip(real, zipped, blocks=False)
                import zipfile
                with zipfile.ZipFile(zipped) as z:
                    self.assertEqual(z.read(rel), self.plain)
                self.assertFalse(plan["files"])
                port = dict(self.settings, overlay=unpacked)
                if target == "mac":
                    old = {"zip": str(zipped), "game": port_setup.fingerprint(real), "files": unpacked}
                    (self.dest / "zip.json").write_text(json.dumps({"blocks": old}))
                self.assertEqual(port_setup.game_zip(dest, port, real), (self.base / "mac.zip", False))
                port["overlay"] = {rel: "different decoded bytes"}
                self.assertTrue(port_setup.game_zip(dest, port, real)[1])

            for target in ("mac", "library", "iphone"):
                with mock.patch.object(port_setup, "build_port", side_effect=inspect) as start, contextlib.redirect_stdout(io.StringIO()):
                    port_setup.build(self.dest, target)
                    start.assert_called_once()
                self.assertFalse(Path(start.call_args.args[2]).exists())
        self.assertEqual(self.dll.read_bytes(), self.packed)

    def test_real_upx_intake_and_unmodified_original(self):
        tool = places.part("bin/upx")
        if not tool.is_file():
            self.skipTest("UPX is not installed")
        self.dll.write_bytes(self.plain)
        # Enlarge the last section with repeated data so UPX can compress the small program.
        data = bytearray(self.exe.read_bytes())
        opt = struct.unpack_from("<I", data, 60)[0] + 24
        last = opt + 240 + 80
        struct.pack_into("<I", data, opt + 56, 0x13000)
        for offset in (8, 16):
            struct.pack_into("<I", data, last + offset, 65536)
        data.extend(b"PeTest!!" * 8128)
        self.exe.write_bytes(data)
        subprocess.run([tool, "-q", self.exe], capture_output=True, check=True)
        original = self.exe.read_bytes()
        result = port_setup.scan(self.folder, self.exe.name)
        self.assertEqual(result["folder"], str(self.folder))
        self.assertFalse(result["stop"])
        self.assertIn("Unpacked play.exe (UPX)", result["notes"])
        self.assertNotIn("transplant-view-", json.dumps(result))
        with mock.patch.object(port_setup, "build_port") as start, contextlib.redirect_stdout(io.StringIO()):
            port_setup.build(self.dest, "mac")
            self.assertIn("play.exe", start.call_args.kwargs["unpacked"])
            self.assertFalse(Path(start.call_args.args[2]).exists())
        self.assertEqual(original, self.exe.read_bytes())

    def test_rebuild_prepares_again_for_both_architectures(self):
        import rebuild_ios
        for target, sdk in (("mac", ""), ("library", "iphoneos")):
            out = port_setup.app_folder(self.dest, target, sdk)
            out.mkdir(parents=True)
            if target == "mac":
                (out / "src64").mkdir()
            else:
                (out / "ios_manifest.c").touch()
            note = dict(target=target, sdk=sdk, no_zip=True)
            (out / "prepared-build.json").write_text(json.dumps(note))
            with mock.patch.object(sys, "argv", ["rebuild_ios.py", str(out), "build"]), mock.patch.dict(os.environ), \
                    mock.patch.object(port_setup, "build") as build:
                rebuild_ios.main()
                build.assert_called_once_with(self.dest, target, no_zip=True)

    def test_real_upx_32_bit_dll(self):
        tool = places.part("bin/upx")
        if not tool.is_file():
            self.skipTest("UPX is not installed")
        # Use a complete linker-generated PE for this static DLL-flag round trip.
        data = bytearray((ROOT / "tests/pe-packers/prebuilt/target32.exe").read_bytes())
        pe = struct.unpack_from("<I", data, 60)[0]
        data[pe + 23] |= 0x20
        self.dll.write_bytes(data)
        subprocess.run([tool, "-q", self.dll], capture_output=True, check=True)
        original = self.dll.read_bytes()
        self.notes = []
        with self.copies() as prepared:
            output = prepared["nested/extra.dll"].read_bytes()
            self.assertEqual(prepare_pe.identity(output), (0x14c, True))
            def entry(blob):
                sections, start = prepare_pe.packers.parse(blob)
                return prepare_pe.packers.entry_bytes(blob, sections, start)
            self.assertTrue(entry(data))
            self.assertEqual(entry(output), entry(data))
        self.assertEqual(self.dll.read_bytes(), original)

    def test_compressed_neighbour_kept_as_data_still_checks_protection(self):
        path = self.dll.rename(self.folder / "extra.dll")
        choice = dict(op="provider", value="data", path="extra.dll")
        with mock.patch.object(prepare_pe, "decode") as decode:
            result = port_setup.variant(self.dest, choice)
            decode.assert_not_called()
        plan = result["plan"]
        self.assertEqual(port_setup.packed_data(self.folder, self.exe.name, plan), [path.name])
        check = ("--packer-stop", self.folder, self.exe.name)
        self.assertIn("UPX", port_setup.intake(*check)[1])
        self.assertEqual(port_setup.intake(*check, path.name)[:2], (0, ""))
        plan["modules"].append({"path": "EXTRA.dll"})
        self.assertFalse(port_setup.packed_data(self.folder, self.exe.name, plan))
        plan["modules"].pop()
        path.write_bytes(self.plain.replace(b".text", b".bind"))
        self.assertFalse(port_setup.packed_data(self.folder, self.exe.name, plan))
        self.assertIn("SteamStub", port_setup.intake(*check, path.name)[1])
