"""A translated part is taken from the build cache only when the compiler would see exactly what it saw before (tools/buildcache.py)."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(HERE / "tools"))
import buildcache  # noqa: E402
import sign_masks  # noqa: E402


class CompilerInput(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.dir = Path(t.name)
        for d in ("a", "b"):
            (self.dir / d).mkdir()
        self.write("b/used.h", "#include \"deep.h\"\n#define N 1\n")
        self.write("b/deep.h", "static int deep(void) { return 1; }\n")
        self.write("b/other.h", "int other;\n")
        self.write("p.c", "#include \"used.h\"\n#if __has_include(\"maybe.h\")\nint more;\n#endif\nint f(void) { return N + deep(); }\n")
        self.cc = ["clang", "-arch", "arm64", "-O1", "-I", str(self.dir / "a"), "-I", str(self.dir / "b")]

    def write(self, name, text):
        (self.dir / name).write_text(text)

    def key(self, *cc, more=()):
        return buildcache.compiler_input([*self.cc, *cc], str(self.dir / "p.c"), *more)

    def test_what_it_does_not_use_does_not_count(self):
        k = self.key()
        self.assertTrue(k)
        self.write("b/other.h", "int another;\n")
        self.write("b/new.h", "int new;\n")
        os.utime(self.dir / "b/used.h", (1, 1))
        self.assertEqual(self.key(), k)

    def test_everything_it_uses_counts(self):
        seen = [self.key()]

        def changed(what, k):
            self.assertTrue(k, what)
            self.assertNotIn(k, seen, what)
            seen.append(k)
        changed("an option", self.key("-O2"))
        changed("a definition", self.key("-DX=1"))
        changed("the target", self.key("-mmacosx-version-min=14.0"))
        changed("the step after the compiler", self.key(more=("sign masks 2",)))
        with mock.patch.dict(os.environ, MACOSX_DEPLOYMENT_TARGET="13.0"):
            buildcache._driver.clear()                      # a build of its own
            changed("the target, from the environment", self.key())
        buildcache._driver.clear()
        self.assertEqual(self.key(), seen[0])
        self.write("p.c", (self.dir / "p.c").read_text() + "int g;\n")
        changed("the part", self.key())
        self.write("b/used.h", "#include \"deep.h\"\n#define N 2\n")
        changed("a header", self.key())
        self.write("b/deep.h", "static int deep(void) { return 2; }\n")
        changed("a header of a header", self.key())
        self.write("b/maybe.h", "")
        changed("a header that it only looks for", self.key())
        self.write("a/used.h", "#define N 3\nstatic int deep(void) { return 3; }\n")
        changed("a header that is found first now", self.key())

    def test_a_file_the_text_only_names(self):
        self.write("p.c", "__asm__(\".incbin \\\"image\\\"\");\n")
        self.assertIsNone(self.key())
        self.write("p.c", "#include \"gone.h\"\n")
        self.assertIsNone(self.key())

    def test_a_damaged_copy_is_not_used(self):
        with mock.patch.dict(os.environ, DAISY_BUILD_CACHE=str(self.dir / "cache")):
            self.write("p.o", "object")
            buildcache.put("t", "k", {"o": str(self.dir / "p.o")})
            out = str(self.dir / "out.o")
            self.assertTrue(buildcache.get("t", "k", {"o": out}))
            self.assertEqual(Path(out).read_text(), "object")
            (self.dir / "cache/t/k/o").write_text("objecT")
            self.assertFalse(buildcache.get("t", "k", {"o": out}))

    def test_reused_objects_count_as_checked(self):
        import port_setup
        with mock.patch.dict(os.environ, DAISY_BUILD_CACHE=str(self.dir / "cache")):
            buildcache.put("guest-obj", "key", {"o": self.dir / "p.c"})
            cached = self.dir / "cache/guest-obj/key/o"
            os.utime(cached, (1, 1))
            progress = port_setup.Progress(self.dir, 1, "")
            progress.total = 1
            out = self.dir / "obj64_iphoneos/lift_00000.o"
            self.assertTrue(buildcache.get("guest-obj", "key", {"o": out}))
            self.assertEqual(cached.stat().st_mtime, 1)
            with mock.patch.object(progress.stop, "wait", side_effect=[False, True]), \
                    mock.patch.object(port_setup, "say") as say:
                progress.count()
            say.assert_called_once_with("compile", 0.8, "Checked 1 of 1 parts")

    def test_mac_and_ios_reuse_a_part(self):
        """The same function for both. A second build compiles nothing; one with another used header compiles that part."""
        sdk = subprocess.run(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], capture_output=True, text=True, check=True).stdout.strip()
        ios = ["xcrun", "--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios18.0", "-isysroot", sdk, *self.cc[3:]]
        src, obj, made = str(self.dir / "p.c"), str(self.dir / "p.o"), []
        real = sign_masks.compile
        with mock.patch.dict(os.environ, DAISY_BUILD_CACHE=str(self.dir / "cache")), \
                mock.patch.object(sign_masks, "compile", lambda cc, *a, **k: made.append(cc[0]) or real(cc, *a, **k)):
            def build(cc):
                r = buildcache.compile_guest(cc, src, obj, env=dict(os.environ))
                self.assertEqual(r.returncode, 0, r.stderr)
                return Path(obj).read_bytes()
            mac, phone = build(self.cc), build(ios)
            self.assertNotEqual(mac, phone)
            self.assertEqual((build(self.cc), build(ios), made), (mac, phone, ["clang", "xcrun"]))
            self.write("b/other.h", "changed")
            self.assertEqual((build(ios), len(made)), (phone, 2))
            self.write("b/used.h", "#include \"deep.h\"\n#define N 7\n")
            self.assertNotEqual(build(ios), phone)
            self.assertEqual(len(made), 3)

    def test_the_builders_use_it(self):
        """Neither builder compiles translated code on its own (AGENTS.md, Build and test)."""
        for name in ("daisy64.py", "build_ios.py", "build.py"):
            text = (HERE / "tools" / name).read_text()
            self.assertIn("buildcache.compile_guest(", text, name)
            self.assertNotIn("sign_masks.compile(", text, name)

    def test_its_own_checks(self):
        r = subprocess.run([sys.executable, "-B", str(HERE / "tools/buildcache.py"), "--selftest"], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()
