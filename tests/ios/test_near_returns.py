"""A translated function ends in a `ret` of its own (runtime/arm64/pinned.h, A64_RETURN), and the linker keeps functions that are the same, so
none is far from who uses it (tools/buildcache.py, LINK_GUEST)."""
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
    def test_a_function_returns_itself(self):
        for guest in (["-DGUEST64=1"], []):
            with tempfile.TemporaryDirectory() as tmp:
                src = Path(tmp) / "f.c"
                src.write_text('#include "x86cpu.h"\nA64_BLOCK void f(A64_PARAMS) { A64_LOCALS A64_RET(%s + 5); }\n' % ("rax" if guest else "eax"))
                text = subprocess.run(["clang", "-arch", "arm64", "-O2", "-w", "-DA64_PINNED_REGS=1", *guest, f"-I{ROOT / 'runtime/arm64'}", f"-I{ROOT / 'runtime'}", "-S", "-o", "-", src],
                                      check=True, capture_output=True, text=True).stdout
            code = [ln.split(";")[0].split() for ln in text.split("_f:", 1)[1].split(".cfi_endproc")[0].splitlines()]
            self.assertEqual([c[0] for c in code if c and c[0][0] not in ".;L"], ["add", "ret"])

    def test_linker_keeps_each(self):
        line = '__asm__(".text\\n.p2align 2\\n_same: ret\\n");'
        with tempfile.TemporaryDirectory() as tmp:
            objs = []
            for i in range(FILES):
                src = Path(tmp) / f"f{i}.c"
                src.write_text(f"{line}\nvoid same(void);\nint f{i}(int x) {{ x = x * {i + 3}; __attribute__((musttail)) return ((int (*)(int))same)(x); }}\n")
                objs.append(src.with_suffix(".o"))
                subprocess.run(["clang", "-arch", "arm64", "-O2", "-w", "-c", src, "-o", objs[-1]], check=True)

            def kept(*flags):
                lib = Path(tmp) / "lib.dylib"
                subprocess.run(["clang", "-arch", "arm64", "-O2", "-dynamiclib", *flags, *objs, "-o", lib], check=True)
                return len(re.findall(r" _same$", subprocess.run(["nm", lib], capture_output=True, text=True, check=True).stdout, re.M))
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
