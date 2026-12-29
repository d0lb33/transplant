"""Local ARM64 Unity AOT input checks. No player or Mono checkout needed."""
import sandbox  # noqa: F401
import hashlib
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
import build_ios
import rebuild_ios
import unity


class UnityImages(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.game = Path(tmp.name).resolve()
        self.aot = self.game / "AOT"
        self.exe = self.game / "Player.exe"
        self.assembly = self.game / "Managed/Game.dll"
        self.runtime = self.aot / "runtime/libmono-2.0.dylib"
        self.image = self.aot / "managed/Game.dll.dylib"
        for path in (self.assembly, self.aot / "managed/Game.dll", self.runtime, self.image):
            path.parent.mkdir(exist_ok=True, parents=True)
            path.write_bytes(path.name.encode())
        self.manifest = self.aot / "manifest.txt"
        self.manifest.write_text("unity 2022.3\narches arm64\nnoexec --enable-minimal=jit,interpreter\n" +
                                 "".join(f"{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.relative_to(self.aot)}\n"
                                         for p in (self.runtime, self.image)))
        patch = mock.patch.object(unity, "detect", return_value=dict(route="aot", bits=64, flavour="bleedingedge",
                                                                  version="2022.3", folder=self.game, managed="Managed"))
        patch.start()
        self.addCleanup(patch.stop)

    def test_only_images(self):
        self.assertEqual(build_ios.unity_images(self.exe, self.aot), [str(self.runtime), str(self.image)])

    def test_refresh_preserves_unrelated_libraries(self):
        def ref(folder, name):
            return (f'isa = PBXFileReference; lastKnownFileType = compiled.mach-o.dylib; '
                    f'name = {name}; path = "old images/{folder}/{name}"; sourceTree = "<group>";')
        helper = ref("helper", "extra.dylib")
        refs = "\n".join((ref("runtime", self.runtime.name), ref("managed", self.image.name), helper))
        new = rebuild_ios.unity_references(refs, self.game, [self.runtime, self.image])
        self.assertIn(helper, new)
        self.assertIn('path = "AOT/runtime/libmono-2.0.dylib";', new)
        self.assertIn("path = AOT/managed/Game.dll.dylib;", new)
        with self.assertRaises(SystemExit):
            rebuild_ios.unity_references(refs, self.game, [self.runtime])
        with self.assertRaises(SystemExit):
            rebuild_ios.unity_references(refs, self.game, [self.runtime, self.image, self.game / "new.dll.dylib"])

    def test_changed_assembly(self):
        self.assembly.write_bytes(b"update")
        with self.assertRaisesRegex(SystemExit, "assembly changed"):
            build_ios.unity_images(self.exe, self.aot)

    def test_removed_assembly(self):
        self.assembly.unlink()
        with self.assertRaisesRegex(SystemExit, "assembly list"):
            build_ios.unity_images(self.exe, self.aot)

    def test_incomplete_build(self):
        self.image.unlink()
        with self.assertRaisesRegex(SystemExit, "Game.dll.dylib"):
            build_ios.unity_images(self.exe, self.aot)

    def test_changed_runtime(self):
        self.runtime.write_bytes(b"another runtime")
        with self.assertRaisesRegex(SystemExit, "libmono"):
            build_ios.unity_images(self.exe, self.aot)

    def test_mismatched_build(self):
        good = self.manifest.read_text()
        for before, after in (("2022.3", "2021.3"), ("arm64", "x86_64"), ("jit,", "")):
            with self.subTest(before=before), self.assertRaisesRegex(SystemExit, "ARM64"):
                self.manifest.write_text(good.replace(before, after))
                build_ios.unity_images(self.exe, self.aot)
