"""Independent Apple silicon and Intel fixtures through the desktop library builder."""
import importlib.util
import json
import os
from pathlib import Path
import platform
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import mac_port
import port_setup


class MacPort(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        registry = self.root / "private/mac-ios.json"
        self.profile = registry.parent / "games/probe/work/mac-ios"
        self.profile.mkdir(parents=True)
        self.dest = self.profile.parent / "app"
        self.app = self.root / "Probe.app"
        self.binary = self.app / "Contents/MacOS/probe"
        self.binary.parent.mkdir(parents=True)
        (self.app / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": "probe"}))
        self.binary.write_bytes(b"fixture")
        self.spec = dict(exe="Contents/MacOS/probe", title="Probe", edition="v1", version="1",
                         engine="Test", notes=[], host="window", bundle="local.transplant.test.probe")
        registry.write_text('["probe"]')
        swap = patch.object(mac_port, "REGISTRY", registry)
        swap.start()
        self.addCleanup(swap.stop)
        self.register()

    def register(self):
        self.spec["sha256"] = mac_port.digest(self.binary)
        (self.profile / "profile.json").write_text(json.dumps(self.spec))

    def save(self):
        scan = port_setup.scan(self.app)
        port = {k: scan[k] for k in ("folder", "exe", "title", "bits", "mac_profile")}
        if scan["mac_arch"] != "arm64":
            port["mac_arch"] = scan["mac_arch"]
        port.update(**scan["suggested"], files=[], steam_app_id=0, game_files="inside")
        port_setup.save(self.dest, port, scan)
        return port

    def test_selection(self):
        self.assertEqual(port_setup.scan(self.binary)["mac_profile"], "probe")
        self.assertEqual(port_setup.scan(self.root)["folder"], str(self.app))
        (self.root / "Game.EXE").touch()
        self.assertIsNone(mac_port.scan(self.root))
        port = self.save()
        config, sets = port_setup.config.load(self.dest)
        self.assertEqual(config["architecture"], "mac-arm64")
        self.assertEqual(port_setup.config.flat(config), port)
        self.assertEqual((self.dest / "options.args").read_bytes(), b"")
        with self.assertRaises(mac_port.Problem):
            port_setup.build(self.dest, "iphone")
        with self.assertRaises(mac_port.Problem):
            port_setup.config.upgrade(config, dict(sets, variants={"extra": {}}))
        with self.assertRaises(mac_port.Problem):
            port_setup.save(self.dest, dict(port, game_files="blocks"))

    def test_same_executable_name(self):
        other = mac_port.REGISTRY.parent / "games/intel/work/mac-ios"
        other.mkdir(parents=True)
        mac_port.REGISTRY.write_text('["probe","intel"]')
        self.binary.write_bytes(b"intel")
        intel = dict(self.spec, arch="x86_64", edition="v2", sha256=mac_port.digest(self.binary))
        (other / "profile.json").write_text(json.dumps(intel))
        for path in (self.app, self.root, self.binary):
            self.assertEqual(port_setup.scan(path)["mac_profile"], "intel")
        port = self.save()
        config, _ = port_setup.config.load(self.dest)
        self.assertEqual(config["architecture"], "mac-x86_64")
        self.assertEqual(port_setup.config.flat(config), port)
        with self.assertRaisesRegex(mac_port.Problem, "architecture"):
            mac_port.resolve(dict(port, mac_arch="arm64"))
        self.binary.write_bytes(b"fixture")
        self.assertEqual(port_setup.scan(self.app)["mac_profile"], "probe")
        with self.assertRaisesRegex(mac_port.Problem, "unsupported"):
            mac_port.resolve(port)
        self.binary.write_bytes(b"unknown")
        with self.assertRaisesRegex(mac_port.Problem, "unsupported"):
            port_setup.scan(self.binary)

    @unittest.skipUnless(sys.platform == "darwin" and platform.machine() == "arm64", "needs Apple silicon and Xcode")
    @unittest.skipUnless(importlib.util.find_spec("capstone"), "library tools require Capstone")
    def test_intel_package(self):
        subprocess.run(["xcrun", "clang", "-arch", "x86_64", "-mmacosx-version-min=11.0",
                        Path(__file__).parent / "mac_arm64/guest.c", "-o", self.binary], check=True)
        original = self.binary.read_bytes()
        self.spec["arch"] = "x86_64"
        self.register()
        (self.profile / "host.names").write_text("_display _present")
        (self.profile / "desktop.m").write_text("int present(int x) {return 2*x;}")
        (self.profile / "entry.m").write_text("int transplant_mac_start(void) {return 0;}")
        self.save()
        for sdk in ("iphonesimulator", "iphoneos"):
            with self.subTest(sdk=sdk), patch.dict(os.environ, TRANSPLANT_LIBRARY_SDK=sdk,
                                                   DAISY_BUILD_CACHE=str(self.root / "cache")):
                port_setup.build(self.dest, "library")
                result = json.loads((self.dest / "done-library.json").read_bytes())
                with zipfile.ZipFile(result["package"]) as z:
                    self.assertEqual(plistlib.loads(z.read("Info.plist"))["TransplantSDK"], sdk)
                    guest = z.extract("Frameworks/MacGame.dylib", self.root / sdk)
                self.assertEqual(subprocess.check_output(["lipo", "-archs", guest], text=True).strip(), "arm64")
                names = subprocess.check_output(["nm", guest], text=True)
                for name in ("_transplant_main", "_m64p0_mod", "_present"):
                    self.assertIn(name, names)
                self.assertEqual(original, self.binary.read_bytes())

    def test_version_and_boundaries(self):
        port = self.save()
        self.binary.write_bytes(b"different")
        (self.app / "profile.json").write_text(json.dumps(dict(self.spec, sha256=mac_port.digest(self.binary))))
        with self.assertRaisesRegex(mac_port.Problem, "unsupported"):
            mac_port.resolve(port)
        with self.assertRaisesRegex(mac_port.Problem, "unsupported"):
            port_setup.scan(self.app)
        other = self.root / "other.zip"
        other.write_bytes(b"unknown")
        with self.assertRaisesRegex(mac_port.Problem, "No matching"):
            port_setup.scan(other)
        self.binary.unlink()
        self.binary.symlink_to(other)
        with self.assertRaisesRegex(mac_port.Problem, "outside"):
            port_setup.scan(self.app)
        with self.assertRaises(mac_port.Problem):
            mac_port.adapt(bytearray(512), [(24, 0, 1)])
        with self.assertRaises(mac_port.Problem):
            mac_port.adapt(bytearray(512), [(200, 1, 2)])

    def test_sdl3_backends(self):
        work = self.profile.parent
        headers = work / "SDL3/include/SDL3"
        headers.mkdir(parents=True)
        (headers / "SDL.h").touch()
        for sdk in ("iphoneos", "iphonesimulator"):
            sdl = work / ("sdl-" + sdk) / "libSDL3.a"
            sdl.parent.mkdir()
            sdl.touch()
            with self.subTest(sdk=sdk), patch.object(subprocess, "run") as run:
                def build(host):
                    mac_port.make_adapter(self.profile, {"host": host}, sdk, self.root, None)
                    return [str(a) for a in run.call_args.args[0]]
                metal = build("sdl3-metal")
                self.assertIn(str(sdl), metal)
                self.assertIn("Metal", metal)
                self.assertFalse(any("MoltenVK" in arg or "VulkanHeaders" in arg for arg in metal))
                with self.assertRaisesRegex(mac_port.Problem, "MoltenVK"):
                    build("sdl3-vulkan")
                inc = work / "VulkanHeaders/vulkan"
                inc.mkdir(parents=True, exist_ok=True)
                (inc / "vulkan.h").touch()
                arch = "ios-arm64" if sdk == "iphoneos" else "ios-arm64_x86_64-simulator"
                lib = work / "MoltenVK.xcframework" / arch / "libMoltenVK.a"
                lib.parent.mkdir(parents=True)
                lib.touch()
                self.assertIn(str(lib), build("sdl3-vulkan"))

    def test_resource_root(self):
        resources = self.app / "Contents/Resources"
        resources.mkdir()
        (resources / "sample").write_text("asset")
        spec = dict(resource_root="Contents/Resources", resources=["sample"])
        self.assertEqual(list(mac_port.resources(self.app, spec)), [(resources / "sample", "sample")])
        for reserved in ("Info.plist", "Game.dylib", "Frameworks", "Contents", "LauncherArt.jpg"):
            (resources / reserved).touch()
            with self.subTest(reserved=reserved), self.assertRaisesRegex(mac_port.Problem, "Reserved"):
                list(mac_port.resources(self.app, dict(spec, resources=[reserved])))
        with self.assertRaisesRegex(mac_port.Problem, "outside"):
            list(mac_port.resources(self.app, dict(spec, resource_root="..")))

    @unittest.skipUnless(sys.platform == "darwin" and platform.machine() == "arm64", "needs Apple silicon and Xcode")
    @unittest.skipUnless(importlib.util.find_spec("capstone"), "library tools require Capstone")
    def test_universal_with_symbols(self):
        import mac_game

        marker = self.root / "marker"
        marker.touch()
        source = Path(__file__).parent / "mac_arm64/guest.c"
        subprocess.run(["xcrun", "clang", "-g", "-arch", "arm64", "-arch", "x86_64", "-mmacosx-version-min=11.0",
                        "-Wl,-no_fixup_chains", "-Wl,-headerpad,0x4000", f"-Wl,-sectcreate,__RESTRICT,__restrict,{marker}",
                        source, "-o", self.binary], check=True)
        dwarf = self.binary.parent / "probe.dSYM/Contents/Resources/DWARF/probe"
        subprocess.run(["xcrun", "strip", self.binary], check=True)
        self.spec.update(symbols=str(dwarf.relative_to(self.app)), symbols_sha256=mac_port.digest(dwarf))
        self.register()
        image, _ = mac_port.arm_image(self.binary, self.app, self.spec, self.root)
        self.assertNotIn("_display", mac_game.Image(image.path).names)
        self.assertIn(image.address("_display"), image.starts)
        self.assertIn("__RESTRICT", mac_game.segments(image))
        body = mac_game.link(image, {"_display": "_present"}, True, package=True)
        self.assertIn(b"__RESTRICT", body)
        # Simulate the re-exports seen in older Mac binaries without relying
        # on the installed macOS SDK to choose CoreServices for these imports.
        rebases, binds, weak = mac_game.fixups(image)
        slot = next(addr for addr, (_, name, _) in binds.items() if name == "_strlen")
        with patch.object(mac_game, "fixups", return_value=(rebases, binds, weak)):
            for name in ("_feholdexcept", "_fesetenv", "_modff", "_nan"):
                binds[slot] = ("CoreServices", name, 0)
                linked = mac_game.link(image, {}, True, package=True)
                # Bind ordinal 1 is libSystem, followed by the symbol opcode.
                self.assertIn(b"\x11\x40" + name.encode() + b"\0", linked)
            binds[slot] = ("CoreServices", "_UnknownMacFunction", 0)
            with self.assertRaisesRegex(ValueError, "unsupported import CoreServices"):
                mac_game.link(image, {}, True, package=True)
        self.assertEqual(mac_port.digest(self.binary), self.spec["sha256"])
        with self.assertRaisesRegex(mac_port.Problem, "differ"):
            mac_port.arm_image(self.binary, self.app, dict(self.spec, symbols_sha256="wrong"), self.root)
        other = self.app / "other"
        subprocess.run(["xcrun", "clang", "-arch", "arm64", source, "-o", other], check=True)
        wrong = dict(self.spec, symbols="other", symbols_sha256=mac_port.digest(other))
        with self.assertRaisesRegex(mac_port.Problem, "do not match"):
            mac_port.arm_image(self.binary, self.app, wrong, self.root)

    @unittest.skipUnless(sys.platform == "darwin" and platform.machine() == "arm64", "needs Apple silicon and Xcode")
    @unittest.skipUnless(importlib.util.find_spec("capstone"), "library tools require Capstone")
    def test_package(self):
        subprocess.run(["xcrun", "clang", "-arch", "arm64", "-mmacosx-version-min=11.0", "-Wl,-no_fixup_chains",
                        "-Wl,-headerpad,0x4000", Path(__file__).parent / "mac_arm64/guest.c", "-o", self.binary], check=True)
        original = self.binary.read_bytes()
        self.spec["resources"] = ["assets"]
        (self.app / "assets").mkdir()
        (self.app / "assets/file").write_text("fixture")
        self.register()
        for name, contents in {
            "host.names": "_display _present",
            "redirect.names": "libSystem _strlen _host_length",
            "unbound.names": "",
            "desktop.m": "#include <string.h>\nsize_t host_length(const char *s) {return strlen(s);}\nint present(int x){return 2*x;}",
            "entry.m": """#import <UIKit/UIKit.h>
                int transplant_mac_start(UIView *v, NSBundle *b, NSURL *r, int (*entry)(int, char **)) {
                    char *args[] = {"test", NULL};
                    return entry(1, args) == 26 ? 0 : 1;
                }"""
        }.items():
            (self.profile / name).write_text(contents)
        self.save()
        for sdk in ("iphoneos", "iphonesimulator"):
            with self.subTest(sdk=sdk), patch.dict(os.environ, TRANSPLANT_LIBRARY_SDK=sdk):
                port_setup.build(self.dest, "library")
                result = json.loads((self.dest / "done-library.json").read_bytes())
                self.assertFalse(result["ipa"] or result["zip"])
                self.assertTrue(result["package_version"].endswith("-mac1"))
                package = Path(result["package"])
                self.assertEqual(package.suffix, ".transplant")
                with zipfile.ZipFile(package) as z:
                    self.assertEqual(set(z.namelist()), {"Info.plist", "game.dylib", "Frameworks/MacGame.dylib", "assets/file"})
                    info = plistlib.loads(z.read("Info.plist"))
                    self.assertEqual((info["TransplantSDK"], info["TransplantABI"]), (sdk, result["package_version"]))
                    self.assertNotIn("CFBundleExecutable", info)
                    guest = z.extract("Frameworks/MacGame.dylib", self.root / sdk)
                    self.assertIn("@loader_path/../game.dylib", subprocess.check_output(["otool", "-L", guest], text=True))
                previous = mac_port.digest(package)
                self.binary.write_bytes(b"changed")
                with self.assertRaises(mac_port.Problem):
                    port_setup.build(self.dest, "library")
                self.assertEqual(previous, mac_port.digest(package))
                self.binary.write_bytes(original)


if __name__ == "__main__":
    unittest.main()
