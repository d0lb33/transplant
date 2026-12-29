"""Each file of a translated game keeps the `ret` that its returns jump to, so none of them is far away (tools/buildcache.py, LINK_GUEST)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import build_ios  # noqa: E402
import build_library  # noqa: E402
import buildcache  # noqa: E402

FILES = 6


class NearReturns(unittest.TestCase):
    def test_linker_keeps_each(self):
        line = re.search(r'^__asm__\(.*_a64_ret: ret.*\);', (ROOT / "runtime/arm64/pinned.h").read_text(), re.M)[0]
        with tempfile.TemporaryDirectory() as tmp:
            objs = []
            for i in range(FILES):
                src = Path(tmp) / f"f{i}.c"
                src.write_text(f"{line}\nvoid a64_ret(void);\nint f{i}(int x) {{ x = x * {i + 3}; __attribute__((musttail)) return ((int (*)(int))a64_ret)(x); }}\n")
                objs.append(src.with_suffix(".o"))
                subprocess.run(["clang", "-arch", "arm64", "-O2", "-w", "-c", src, "-o", objs[-1]], check=True)

            def kept(*flags):
                lib = Path(tmp) / "lib.dylib"
                subprocess.run(["clang", "-arch", "arm64", "-O2", "-dynamiclib", *flags, *objs, "-o", lib], check=True)
                return len(re.findall(r" _a64_ret$", subprocess.run(["nm", lib], capture_output=True, text=True, check=True).stdout, re.M))
            self.assertEqual(kept(), 1, "the linker does not merge them by itself any more, so LINK_GUEST has no use")
            self.assertEqual(kept(*buildcache.LINK_GUEST), FILES)

    def test_a_project_asks_for_it_with_each_sdk(self):
        for guests in ({}, {"iphoneos": "a.a", "iphonesimulator": "b.a"}):
            with tempfile.TemporaryDirectory() as tmp:
                libs = {k: str(Path(tmp) / v) for k, v in guests.items()}
                made = build_ios.write_xcodeproj(tmp, "Any", "local.daisy.T", "18.0", "ipad", "", [], [], str(Path(tmp) / "libGuest.a"),
                                                 str(ROOT / "runtime"), str(ROOT / "ios"), sdk_guest_libs=libs)
                text = subprocess.run(["plutil", "-convert", "json", "-o", "-", Path(made) / "project.pbxproj"], capture_output=True, check=True).stdout
            found = [(k, v) for o in json.loads(text)["objects"].values() if o["isa"] == "XCBuildConfiguration"
                     for k, v in o["buildSettings"].items() if k.startswith("OTHER_LDFLAGS")]
            self.assertEqual(len(found), 2 * (1 + len(guests)))     # one with an SDK's name is in place of the general one
            for key, flags in found:
                self.assertLessEqual(set(buildcache.LINK_GUEST), {f.strip('"') for f in flags}, key)

    def test_every_builder_asks_for_it(self):
        calls, was = [], subprocess.run

        def run(cmd, *a, **k):
            calls.append([str(x) for x in cmd])
            return subprocess.CompletedProcess(cmd, 1, "", "stop here")
        with tempfile.TemporaryDirectory() as tmp:
            build = Path(tmp)
            (build / "libTestGuest64.a").write_bytes(b"")
            game = build_library.Guest64.__new__(build_library.Guest64)
            game.sdk, game.min_ios = "iphoneos", "17.0"
            try:
                sdk = build_ios.xcode_env(game.sdk)
                build_library.build_ios.xcode_env, kept = (lambda _: sdk), build_ios.xcode_env
                subprocess.run = run
                with self.assertRaises(SystemExit):
                    build_library.link(build, game, build / "game.dylib")
            finally:
                subprocess.run, build_ios.xcode_env = was, kept
        self.assertLessEqual(set(buildcache.LINK_GUEST), set(calls[-1]))


if __name__ == "__main__":
    unittest.main()
