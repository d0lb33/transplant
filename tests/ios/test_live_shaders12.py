"""A Mac app converts the Direct3D 12 shaders it meets while the game runs (w64/d3d12_convert.h, tools/build_ios.py)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import build_ios  # noqa: E402
import places  # noqa: E402
import dx12_own as own  # noqa: E402
from test_d3d11_shaders import shader  # noqa: E402

KIT = places.part("kit/sc")
HLSL = """[RootSignature("RootConstants(num32BitConstants=4, b0)")]
float4 main(float4 at : SV_Position) : SV_Target { return at * tint; }
"""


def catalyst_app(folder, helpers, rights=None):
    """The probe as a Mac Catalyst app that carries helpers, laid out as Xcode does it."""
    app = folder / "Probe.app"
    (app / "Contents/MacOS").mkdir(parents=True)
    (app / "Contents/Info.plist").write_text(
        '<plist version="1.0"><dict><key>CFBundleExecutable</key><string>probe</string><key>CFBundlePackageType</key><string>APPL</string>'
        '<key>CFBundleIdentifier</key><string>local.daisy.liveshaders</string></dict></plist>')
    env, sdk = build_ios.xcode_env("maccatalyst")
    support = Path(sdk) / "System/iOSSupport/System/Library/Frameworks"
    subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-target", build_ios.triple("maccatalyst", "18.0"), "-isysroot", sdk, "-iframework", support,
                    "-O1", "-g", "-Wno-everything", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64", "ios")), "-undefined", "dynamic_lookup",
                    *(x for f in ("UIKit", "Foundation", "Metal", "QuartzCore") for x in ("-framework", f)),
                    Path(__file__).with_name("live_shaders12.m"), "-o", app / "Contents/MacOS/probe"], check=True, env=env)
    for path, place in helpers:
        (app / "Contents" / place).mkdir(exist_ok=True)
        copy = shutil.copy2(path, app / "Contents" / place)
        # as Xcode signs what it copies: the hardened runtime, and the rights it already had
        subprocess.run(["codesign", "-s", "-", "-f", "-o", "runtime", "--preserve-metadata=identifier,entitlements,flags", copy], check=True, capture_output=True)
    subprocess.run(["codesign", "-s", "-", "-f", *(["--entitlements", rights] if rights else []), app], check=True, capture_output=True)
    return app / "Contents/MacOS/probe"


class Packaging(unittest.TestCase):
    def test_only_a_mac_app_of_a_game_that_draws_with_direct3d_12(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "rhi.dll").write_bytes(b"MZ\0D3D12.dll\0")
            (tmp / "other.dll").write_bytes(b"MZ\0d3d11.dll\0")
            self.assertEqual(build_ios.shader_converter(tmp, [tmp / "rhi.dll"], "iphoneos"), [])
            self.assertEqual(build_ios.shader_converter(tmp, [tmp / "other.dll"], "maccatalyst"), [])
            self.assertEqual(build_ios.shader_converter(tmp, [tmp / "rhi.dll"], "maccatalyst", tmp), [])    # no kit: a warning

    def test_project_copies_and_signs_it(self):
        with tempfile.TemporaryDirectory() as tmp:
            make = lambda name, helpers: Path(build_ios.write_xcodeproj(
                str(Path(tmp)), name, "local.daisy.Test", "18.0", "universal", "", [], [], None, str(ROOT / "runtime"), str(ROOT / "ios"),
                supported_platforms="maccatalyst", helpers=helpers), "project.pbxproj").read_text()
            text = make("With", [(f"{tmp}/converter/conv12", "Helpers"), (f"{tmp}/converter/a.dylib", "Frameworks")])
            for place in ("Helpers", "Frameworks"):
                self.assertIn(f'dstPath = "Contents/{place}";', text)
            self.assertEqual(text.count("CodeSignOnCopy"), 2)
            self.assertNotIn("PBXCopyFilesBuildPhase", make("Without", ()))


@unittest.skipUnless((KIT / "bin/conv12").is_file() and (KIT / "bin/dxc").is_file(), "needs the DAISY app's shader tools")
class Live(unittest.TestCase):
    def test_converts_once_and_keeps_it(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "a.hlsl").write_text("cbuffer P : register(b0) { float4 tint; };\n" + HLSL)
            subprocess.run([KIT / "bin/dxc", "-T", "ps_6_0", "-E", "main", "-Fo", tmp / "a.dxc", tmp / "a.hlsl"], check=True, capture_output=True)
            (tmp / "game.exe").write_bytes(b"MZ\0d3d12.dll\0")
            helpers = build_ios.shader_converter(tmp, [tmp / "game.exe"], "maccatalyst")
            self.assertEqual(len(helpers), 4)
            for name in ("with", "without", "learn", "learn2", "learn3", "learn4", "half"):
                (tmp / name).mkdir()

            def run(probe, learn, *shader):
                r = subprocess.run([probe, *(shader or [tmp / "a.dxc"])], capture_output=True, text=True, timeout=60, env={"W64_LEARN_DIR": str(tmp / learn), "HOME": str(tmp)})
                if "no GPU" in r.stdout:
                    self.skipTest("no GPU")
                self.assertEqual(r.returncode, 0, r.stderr[-3000:])
                return r
            probe = catalyst_app(tmp / "with", helpers)
            r = run(probe, "learn")
            self.assertEqual(r.stdout, "8 of 8\n", r.stderr[-3000:])
            self.assertEqual(r.stderr.count("converted ps_"), 1)                   # by eight threads that asked at a time
            self.assertEqual(r.stderr.count("(DXBC"), 20)                         # the damaged one, and 19 of 90
            self.assertIn("80 shaders are missing so far", r.stderr)
            libs = list((tmp / "learn/out2").glob("*.metallib"))
            self.assertEqual(len(libs), 1)
            self.assertEqual(libs[0].read_bytes()[:4], b"MTLB")
            self.assertFalse(list((tmp / "learn").glob("live-*")) + list((tmp / "learn/out2").glob("*.tmp")))
            before = os.stat(libs[0]).st_mtime_ns
            r = run(probe, "learn")                                                 # the next start
            self.assertEqual(r.stdout, "8 of 8\n")
            self.assertNotIn("converted ps_", r.stderr)
            self.assertEqual(os.stat(libs[0]).st_mtime_ns, before)
            # the bytecode of shader model 5, as Unity gives it to Direct3D 12, goes through a second program first
            (tmp / "old.dxc").write_bytes(shader("ps", 1))
            (tmp / "old.rts").write_bytes(own.root([]))
            for _ in range(2):
                r = run(probe, "learn3", tmp / "old.dxc", tmp / "old.rts")
                self.assertEqual(r.stdout, "8 of 8\n", r.stderr[-3000:])
            self.assertNotIn("converted ps_", r.stderr)
            self.assertEqual(next((tmp / "learn3").glob("*.dxc")).read_bytes()[:4], b"DXBC")
            self.assertFalse(list((tmp / "learn3").glob("live-*")))
            r = run(catalyst_app(tmp / "half", [h for h in helpers if "dxbc2dxil" not in h[0]]), "learn4", tmp / "old.dxc", tmp / "old.rts")
            self.assertEqual(r.stdout, "0 of 8\n")
            r = run(catalyst_app(tmp / "without", []), "learn2")                     # an app without it still records
            self.assertEqual(r.stdout, "0 of 8\n")
            self.assertEqual(len(list((tmp / "learn2").glob("*.req"))), 2)


if __name__ == "__main__":
    unittest.main()
