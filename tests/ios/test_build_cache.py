"""A translated part is taken from the build cache only when the compiler would see exactly what it saw before (tools/buildcache.py)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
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
            cached = self.dir / "cache/guest-obj/key/o.gz"
            os.utime(cached, (1, 1))
            progress = port_setup.Progress(self.dir, 1, "")
            progress.total = 1
            out = self.dir / "obj64_iphoneos/lift_00000.o"
            self.assertTrue(buildcache.get("guest-obj", "key", {"o": out}))
            self.assertEqual(cached.stat().st_mtime, 1)
            with mock.patch.object(progress.stop, "wait", side_effect=[False, True]), \
                    mock.patch.object(port_setup, "bar") as bar:
                progress.count()
            bar.assert_called_once_with(0.8, "Compiling and reusing game code", 1, 1, "compile")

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

    def remembered(self, *cc):
        """(the key without the preprocessor if nothing changed, whether it had to run)"""
        ran, real = [], buildcache._preprocessed
        with mock.patch.dict(os.environ, DAISY_BUILD_CACHE=str(self.dir / "cache")), \
                mock.patch.object(buildcache, "_preprocessed", lambda *a: ran.append(1) or real(*a)):
            return buildcache._guest_input([*self.cc, *cc], str(self.dir / "p.c"), (), None)[0], bool(ran)

    def test_the_second_look_needs_no_preprocessor(self):
        self.write("p.c", "#include <stdint.h>\n#include <math.h>\n#include <string.h>\n" + (self.dir / "p.c").read_text())
        k = self.key()
        self.assertEqual(self.remembered(), (k, True))
        self.assertEqual(self.remembered(), (k, False))
        self.write("b/other.h", "int another;\n")                              # not used
        os.utime(self.dir / "b/used.h", (1, 1))
        self.assertEqual(self.remembered(), (k, False))
        for note in (self.dir / "cache/guest-seen").glob("*/note"):
            note.write_bytes(b"damaged")
        self.assertEqual(self.remembered(), (k, True))
        self.assertEqual(self.remembered(), (k, False))

    def test_the_second_look_is_never_out_of_date(self):
        """After every change, the same key as the preprocessor's own text gives."""
        start = (self.dir / "p.c").read_text()
        (self.dir / "b/sub").mkdir()
        (self.dir / "a/sub").mkdir()
        self.write("b/sub/in.h", "#include \"../deep.h\"\n#include \"near.h\"\n")
        self.write("b/near.h", "int near;\n")
        deep = "static int deep(void) { return 1; }\n"
        guarded = "#ifndef D\n#define D\n" + deep + "#endif\n"
        steps = [("b/deep.h", guarded), ("p.c", "#include <sub/in.h>\n" + start), ("p.c", "#include <sub/in.h>\n#include <math.h>\n" + start),
                 ("b/deep.h", guarded.replace("1;", "2;")), ("b/deep.h", guarded),                       # there and back
                 ("b/maybe.h", ""), ("b/maybe.h", None), ("a/maybe.h", ""),
                 ("b/sub/near.h", "int nearer;\n"), ("b/sub/near.h", None),                             # beside the header that asks
                 ("a/used.h", "#define N 3\n#include \"deep.h\"\n"), ("a/used.h", None),
                 ("used.h", "#define N 4\n#include \"deep.h\"\n"), ("used.h", None),                    # beside the part
                 ("a/math.h", "int mine;\n"), ("a/math.h", None),                                       # before the SDK's
                 ("a/sub/in.h", "int first;\n"), ("a/sub/in.h", None), ("p.c", start), ("b/used.h", start and "#define N 9\n#include \"deep.h\"\n")]
        for n, (name, text) in enumerate(steps):
            with self.subTest(n=n, name=name):
                if text is None:
                    (self.dir / name).unlink()
                else:
                    self.write(name, text)
                right = self.key()
                self.assertTrue(right)
                self.assertEqual(self.remembered()[0], right)
                self.assertEqual(self.remembered(), (right, False))
        for option in ("-O2", "-DN2=1", "-mmacosx-version-min=14.0", "-I" + str(self.dir / "b/sub")):
            self.assertEqual(self.remembered(option), (self.key(option), True), option)
            self.assertEqual(self.remembered(option), (self.key(option), False), option)

    def test_what_it_cannot_be_sure_of_is_not_remembered(self):
        for what, text in (("a name from a macro", "#define H \"used.h\"\n#include H\n"), ("the time", "const char *t = __TIME__;\n"),
                           ("a macro asked for", "#define M \"maybe.h\"\n#if __has_include(M)\nint more;\n#endif\n"),
                           ("another name for a file", "#line 1 \"gone.c\"\nint a;\n")):
            with self.subTest(what):
                self.write("p.c", text)
                self.assertTrue(self.remembered()[0])
                self.assertTrue(self.remembered()[1])
        self.write("p.c", "int a;\n")
        self.assertTrue(self.remembered("-include", str(self.dir / "b/used.h"))[0])
        self.assertTrue(self.remembered("-include", str(self.dir / "b/used.h"))[1])

    def test_a_file_that_changes_meanwhile_is_not_remembered(self):
        real = buildcache._preprocessed

        def changing(*a):
            got = real(*a)
            self.write("b/deep.h", "static int deep(void) { return 5; }\n")
            return got
        with mock.patch.dict(os.environ, DAISY_BUILD_CACHE=str(self.dir / "cache")), mock.patch.object(buildcache, "_preprocessed", changing):
            buildcache._guest_input(self.cc, str(self.dir / "p.c"), (), None)
        self.assertEqual(self.remembered(), (self.key(), True))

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
