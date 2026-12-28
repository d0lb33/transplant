"""A build for the Mac and one for an iPhone or iPad use each other's work (tools/buildcache.py, tools/build_ios.py: layout64, share_earlier)."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(HERE / "tools"))
import buildcache  # noqa: E402
import sign_masks  # noqa: E402
try:
    import build_ios  # noqa: E402
    import rebuild_ios  # noqa: E402
except ImportError:
    build_ios = rebuild_ios = None
PYTHON = Path("/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3")
if not PYTHON.exists():
    PYTHON = Path(sys.executable)
SDK = {n: subprocess.run(["xcrun", "--sdk", n, "--show-sdk-path"], capture_output=True, text=True).stdout.strip() for n in ("iphoneos", "macosx", "iphonesimulator")}
# with a constant that sign_masks.py has to make another way, so the step after the compiler is covered too
CODE = """#include <stdint.h>
#include <math.h>
#include "used.h"
typedef double two __attribute__((vector_size(16)));
two clear(two v) { typedef uint64_t bits __attribute__((vector_size(16))); return (two)((bits)v & (bits){0x7fffffffffffffff, 0x7fffffffffffffff}); }
double f(double x) { return N * sqrt(x) + fabs(x); }
"""


def system(obj):
    return subprocess.run(["xcrun", "vtool", "-show-build", obj], capture_output=True, text=True, check=True).stdout.split("platform ")[1].split()[0]


class Parts(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.dir = Path(t.name)
        self.made = []
        real = sign_masks.compile
        for p in (mock.patch.dict(os.environ, DAISY_BUILD_CACHE=str(self.dir / "cache")),
                  mock.patch.object(sign_masks, "compile", lambda cc, *a, **k: self.made.append(cc) or real(cc, *a, **k))):
            p.start()
            self.addCleanup(p.stop)
        for place in ("phone", "mac"):
            self.write(place)

    def write(self, place, code=CODE, header="#define N 2\n", name="m0a_000.c"):
        folder = self.dir / place / "m0_a64"
        folder.mkdir(parents=True, exist_ok=True)
        (folder / name).write_text(code)
        (self.dir / place / "include").mkdir(exist_ok=True)
        (self.dir / place / "include/used.h").write_text(header)

    def cc(self, place, on, *more, least="18.0", cpu=("-mcpu=apple-a14",)):
        sdk, end = {"phone": ("iphoneos", ""), "mac": ("macosx", "-macabi"), "simulator": ("iphonesimulator", "-simulator")}[on]
        return ["xcrun", "--sdk", sdk, "clang", "-target", f"arm64-apple-ios{least}{end}", "-isysroot", SDK[sdk], "-O2", "-w", *cpu, *more, "-I", str(self.dir / place / "include")]

    def build(self, place, on=None, *more, name="m0a_000.c", **kw):
        """(the object, how it was found: False, True or "shared")"""
        src = self.dir / place / "m0_a64" / name
        obj = src.with_suffix(".o")
        obj.unlink(missing_ok=True)
        r = buildcache.compile_guest(self.cc(place, on or place, *more, **kw), str(src), str(obj), env=dict(os.environ))
        self.assertEqual(r.returncode, 0, r.stderr)
        return obj.read_bytes(), getattr(r, "reused", False)

    def alone(self, place, *more):
        """the object without a cache"""
        with mock.patch.dict(os.environ, DAISY_BUILD_CACHE="off"):
            return self.build(place, None, *more)[0]

    def test_each_takes_the_others_and_it_is_the_same_as_its_own(self):
        for first, then, says in (("phone", "mac", "MACCATALYST"), ("mac", "phone", "IOS")):
            with self.subTest(first=first):
                shutil.rmtree(self.dir / "cache", ignore_errors=True)
                self.assertEqual(self.build(first)[1], False)
                self.made.clear()
                got, how = self.build(then)
                self.assertEqual((how, self.made), ("shared", []))
                self.assertEqual(system(self.dir / then / "m0_a64/m0a_000.o"), says)
                self.assertEqual(self.build(then), (got, "shared"))
                self.assertEqual(self.build(first)[1], True)
                self.assertEqual(got, self.alone(then))         # to the last byte

    def test_nothing_is_kept_twice(self):
        self.build("phone")
        self.build("mac")
        self.assertEqual(len(list((self.dir / "cache/guest-obj").iterdir())), 1)

    def test_what_is_not_the_same_is_compiled(self):
        self.build("phone")
        for what, change in (("an option", dict(more=["-O1"])), ("a definition", dict(more=["-DX"])), ("a processor", dict(more=["-mcpu=apple-a15"])),
                             ("no processor, so each system has its own", dict(cpu=())),
                             ("the oldest system", dict(least="17.0")), ("debugging data, which has paths", dict(more=["-g"]))):
            with self.subTest(what):
                kw = dict(change)
                self.assertFalse(self.build("mac", None, *kw.pop("more", ()), **kw)[1])
        self.write("mac", header="#define N 3\n")
        self.assertFalse(self.build("mac")[1], "a header")
        self.write("mac", CODE + "int more;\n")
        self.assertFalse(self.build("mac")[1], "the part")
        self.write("mac", name="m0a_001.c")
        self.assertFalse(self.build("mac", name="m0a_001.c")[1], "another part")

    def test_the_simulator_and_the_desktop_keep_their_own(self):
        self.build("phone")
        self.assertFalse(self.build("mac", "simulator")[1])
        src, obj = self.dir / "mac/m0_a64/m0a_000.c", self.dir / "desktop.o"
        r = buildcache.compile_guest(["clang", "-arch", "arm64", "-O2", "-w", "-I", str(self.dir / "mac/include")], str(src), str(obj), env=dict(os.environ))
        self.assertFalse(getattr(r, "reused", False))
        self.assertEqual(system(obj), "MACOS")

    def test_code_that_knows_its_system_or_place_is_compiled(self):
        for what, code in (("system", "#include <TargetConditionals.h>\nint f(void) { return TARGET_OS_MACCATALYST; }\n"), ("place", "const char *f(void) { return __FILE__; }\n")):
            with self.subTest(what):
                self.write("phone", code)
                self.write("mac", code)
                self.assertFalse(self.build("phone")[1])
                self.assertFalse(self.build("mac")[1])
                self.assertEqual(self.build("mac")[0], self.alone("mac"))

    def test_a_damaged_or_missing_copy_is_compiled(self):
        cache = self.dir / "cache"
        for what in ("object", "name", "no object", "no name", "another object"):
            with self.subTest(what):
                shutil.rmtree(cache, ignore_errors=True)
                self.build("phone")
                obj, = (cache / "guest-obj").glob("*/o")
                name, = (cache / "guest-same").glob("*/of")
                if what == "object":
                    obj.write_bytes(obj.read_bytes()[:-1] + b"?")
                elif what == "name":
                    name.write_text("../../elsewhere")
                elif what == "no object":
                    shutil.rmtree(obj.parent)
                elif what == "no name":
                    shutil.rmtree(name.parent)
                else:                                       # whole, but not an object for ARM64
                    k = obj.parent.name
                    (self.dir / "x").write_bytes(b"not an object")
                    buildcache.put("guest-obj", k, {"o": str(self.dir / "x")})
                got, how = self.build("mac")
                self.assertFalse(how)
                self.assertEqual(got, self.alone("mac"))
                self.assertTrue(self.build("mac")[1])

    def test_the_name_moves_to_an_object_that_is_there(self):
        self.build("phone")
        shutil.rmtree(self.dir / "cache/guest-obj")             # its place was needed
        self.assertFalse(self.build("mac")[1])
        self.assertEqual(self.build("phone")[1], "shared")
        shutil.rmtree(self.dir / "cache/guest-same")
        self.assertTrue(self.build("mac")[1])                   # its own, and it is named again
        self.assertEqual(self.build("phone")[1], "shared")

    def test_without_a_cache(self):
        with mock.patch.dict(os.environ, DAISY_BUILD_CACHE="off"):
            self.assertFalse(self.build("phone")[1])
            self.assertFalse(self.build("mac")[1])
            self.assertFalse(buildcache.ready(self.cc("mac", "mac"), str(self.dir / "mac/m0_a64/m0a_000.c")))
            self.assertEqual(buildcache.unnamed(), [])

    def test_ready_says_what_a_build_finds(self):
        src = str(self.dir / "mac/m0_a64/m0a_000.c")
        self.assertFalse(buildcache.ready(self.cc("mac", "mac"), src))
        self.build("phone")
        self.assertTrue(buildcache.ready(self.cc("mac", "mac"), src))
        self.write("mac", header="#define N 9\n")
        self.assertFalse(buildcache.ready(self.cc("mac", "mac"), src))

    def from_folder(self, folder, *a):
        old = os.getcwd()
        buildcache._driver.clear()                              # as in a build of its own
        os.chdir(folder)
        try:
            return self.build(*a)
        finally:
            os.chdir(old)
            buildcache._driver.clear()

    def test_where_a_build_is_started_does_not_matter(self):
        """The Transplant app starts one in /, a person in the checkout."""
        got = self.from_folder("/", "phone")
        self.assertEqual(self.from_folder(self.dir, "phone"), (got[0], True))
        self.assertEqual(self.from_folder(self.dir / "mac", "mac")[1], "shared")
        self.assertFalse(self.from_folder("/", "phone", None, "-g")[1])          # debugging data names the folder
        self.assertFalse(self.from_folder(self.dir, "phone", None, "-g")[1])

    # caches from before

    def older(self):
        """the cache as the earlier tools left it"""
        shutil.rmtree(self.dir / "cache/guest-same", ignore_errors=True)
        for note in list((self.dir / "cache/guest-seen").glob("*/note")):
            was = json.loads(buildcache.zlib.decompress(note.read_bytes()))
            was.pop("same", None)
            new = self.dir / "note"
            new.write_bytes(buildcache.zlib.compress(json.dumps(was).encode(), 1))
            buildcache.put("guest-seen", note.parent.name, {"note": str(new)})

    def test_an_earlier_build_is_used_by_its_own_system_at_once(self):
        first = self.build("mac")[0]
        src = str(self.dir / "mac/m0_a64/m0a_000.c")
        k = buildcache.compiler_input(self.cc("mac", "mac"), src, ("file", sign_masks.__file__), env=dict(os.environ))
        self.assertTrue(buildcache.has("guest-obj", k))         # an entry has the name that the earlier tools look for
        self.older()
        with mock.patch.object(buildcache, "_preprocessed", side_effect=AssertionError("slow")):
            self.assertEqual(self.build("mac"), (first, True))

    def test_an_earlier_build_is_named_for_the_other(self):
        self.build("phone")
        self.older()
        (seen, src, files), = buildcache.unnamed()
        self.assertEqual(src, str(self.dir / "phone/m0_a64/m0a_000.c"))
        self.assertIn(str(self.dir / "phone/include/used.h"), files)
        env = dict(os.environ)
        self.assertTrue(buildcache.name_earlier(seen, src, [self.cc("phone", "mac"), self.cc("phone", "phone")], env))
        self.assertEqual(buildcache.unnamed(), [])
        self.made.clear()
        self.assertEqual((self.build("mac")[1], self.made), ("shared", []))

    def test_an_earlier_build_that_was_started_elsewhere(self):
        real = buildcache._driver_of
        with mock.patch.object(buildcache, "_driver_of", lambda cc, env, began="/": real(cc, env, str(self.dir))):       # as the earlier tools: where they were
            self.build("phone")
        self.older()
        (seen, src, _), = buildcache.unnamed()
        command = [self.cc("phone", "phone")]
        self.assertTrue(buildcache.name_earlier(seen, src, command, dict(os.environ), ("/elsewhere", str(self.dir))))
        self.made.clear()
        self.assertEqual((self.build("phone")[1], self.build("mac")[1], self.made), ("shared", "shared", []))

    def test_an_earlier_part_that_cannot_be_checked_is_left_out(self):
        env = dict(os.environ)
        for what in ("another command", "the part changed", "a header changed", "the part is gone"):
            with self.subTest(what):
                shutil.rmtree(self.dir / "cache", ignore_errors=True)
                self.write("phone")
                self.build("phone")
                self.older()
                right, commands = buildcache.unnamed(), [self.cc("phone", "phone")]
                if what == "another command":
                    commands = [self.cc("phone", "phone", "-DOTHER"), self.cc("phone", "mac")]
                elif what == "the part changed":
                    self.write("phone", CODE + "int more;\n")
                elif what == "a header changed":
                    self.write("phone", header="#define N 5\n")
                else:
                    (self.dir / "phone/m0_a64/m0a_000.c").unlink()
                    self.assertEqual(buildcache.unnamed(), [])
                    continue
                seen, src, _ = right[0]
                self.assertFalse(buildcache.name_earlier(seen, src, commands, env))
                self.write("mac")
                self.assertFalse(self.build("mac")[1])

    def test_only_an_object_gets_another_system(self):
        obj = self.dir / "o"
        for data in (b"", b"\xcf\xfa\xed\xfe", b"\xcf\xfa\xed\xfe" + b"\xff" * 60, b"\0" * 64):
            obj.write_bytes(data)
            self.assertFalse(buildcache._for_system(str(obj), ""))
            self.assertEqual(obj.read_bytes(), data)
        self.build("phone")
        shutil.copyfile(self.dir / "phone/m0_a64/m0a_000.o", obj)
        self.assertTrue(buildcache._for_system(str(obj), "-macabi"))
        self.assertEqual(system(obj), "MACCATALYST")
        self.assertTrue(buildcache._for_system(str(obj), ""))
        self.assertEqual(obj.read_bytes(), (self.dir / "phone/m0_a64/m0a_000.o").read_bytes())


@unittest.skipUnless(build_ios, "needs Capstone")
class Addresses(unittest.TestCase):
    SIZES = [0x80000, 0x220F000, 0xA5000]

    def ways(self, sizes=SIZES):
        return {"new": tuple(build_ios.bases64(sizes, "iphoneos", down=True)), "phone": tuple(build_ios.bases64(sizes, "iphoneos")), "mac": tuple(build_ios.bases64(sizes, "maccatalyst"))}

    def choose(self, kept=(), left=None, sdk="maccatalyst"):
        """kept: {layout: how many translations}, left: {layout: parts to compile}. Returns (the layout, what was translated to count)"""
        ways, kept, lifted, n = self.ways(), dict(kept), [], len(self.SIZES)
        name = {at: k for k, at in ways.items()}
        have = {(f"m{n}", ways[k][n]) for k, count in kept.items() for n in range(count)}       # two layouts can share a place
        at, _ = build_ios.layout64(sdk, [f"{k}.dll" for k in range(n)], [f"m{k}" for k in range(n)], [True] * n, self.SIZES,
                                   lambda path, pfx, b: (pfx, b) in have, lambda place: lifted.append(name[place]) or [name[place]] * 1000, lambda parts: left[parts[0]])
        return name[at], lifted

    def test_a_new_game_has_the_same_for_both(self):
        for sdk in ("maccatalyst", "iphoneos"):
            for kept in ({}, {"new": 3}, {"new": 1}):
                self.assertEqual(self.choose(kept, sdk=sdk), ("new", []))

    def test_the_iphones_code_from_before_stays_good(self):
        for sdk in ("maccatalyst", "iphoneos"):
            self.assertEqual(self.choose({"phone": 3}, sdk=sdk), ("phone", []))
            self.assertEqual(self.choose({"phone": 3, "new": 1}, sdk=sdk), ("phone", []))
        self.assertEqual(self.choose({"mac": 3}, sdk="iphoneos"), ("new", []))                      # a phone has no such addresses

    def test_a_game_that_is_built_for_the_mac_is_not_compiled_again(self):
        self.assertEqual(self.choose({"mac": 3}, {"mac": 0}), ("mac", ["mac"]))
        self.assertEqual(self.choose({"mac": 2}, {"mac": 400}), ("mac", ["mac"]))                   # an update changed a part of it
        self.assertEqual(self.choose({"mac": 3, "phone": 1}, {"mac": 0}), ("mac", ["mac"]))                          # a build for the iPhone was stopped
        self.assertEqual(self.choose({"mac": 3, "phone": 3}, {"phone": 900, "mac": 0}), ("mac", ["phone", "mac"]))      # while it compiled

    def test_a_few_files_that_an_update_left_do_not_keep_it_from_the_iphone(self):
        self.assertEqual(self.choose({"mac": 1}), ("new", []))
        self.assertEqual(self.choose({"mac": 1, "phone": 1}), ("phone", []))
        self.assertEqual(self.choose({"mac": 3}, {"mac": 940}), ("new", ["mac"]))                   # and a build for them was stopped
        self.assertEqual(self.choose({"mac": 3, "phone": 1}, {"mac": 940}), ("phone", ["mac"]))
        self.assertEqual(self.choose({"mac": 3, "phone": 3}, {"mac": 940, "phone": 950}), ("phone", ["phone", "mac"]))

    def test_it_moves_when_that_costs_nothing(self):
        self.assertEqual(self.choose({"mac": 3, "phone": 3}, {"phone": 0}), ("phone", ["phone"]))
        self.assertEqual(self.choose({"mac": 3, "new": 3}, {"new": 0}), ("new", ["new"]))
        self.assertEqual(self.choose({"mac": 3, "phone": 3}, {"phone": 5, "mac": 5}), ("phone", ["phone", "mac"]))      # an update changed one module
        self.assertEqual(self.choose({"mac": 3, "phone": 3}, {"phone": 5, "mac": 9}), ("phone", ["phone", "mac"]))
        self.assertEqual(self.choose({"mac": 1, "phone": 3}), ("phone", []))

    def test_a_game_that_no_iphone_has_room_for(self):
        sizes = [6 << 30]
        args = ["a.dll"], ["m0"], [True], sizes, lambda *a: False
        self.assertEqual(build_ios.layout64("maccatalyst", *args)[0], tuple(build_ios.bases64(sizes, "maccatalyst")))
        with self.assertRaises(SystemExit):
            build_ios.layout64("iphoneos", *args)

    def test_a_module_that_cannot_move(self):
        for sdk in ("maccatalyst", "iphoneos"):
            at, _ = build_ios.layout64(sdk, ["a.dll", "game.exe"], ["m0", "m1"], [True, False], [0x80000], lambda *a: False)
            self.assertIsNone(at[1])
            self.assertTrue(build_ios.DEVICE_FLOOR64 <= at[0] < build_ios.DEVICE_TOP64)

    def test_an_added_module_moves_no_other(self):
        for sizes in (self.SIZES, [0x5000, 0xfff000, 0x100000, 0x4000] * 114):
            at = build_ios.bases64(sizes, "iphoneos", down=True)
            self.assertEqual(build_ios.bases64(sizes + [0x300000], "iphoneos", down=True)[:-1], at)
            self.assertEqual(sorted(at)[0], build_ios.bases64(sizes, "iphoneos")[0])                 # no more room than before
            tops = [build_ios.DEVICE_TOP64] + at
            self.assertTrue(all(a % 0x100000 == 0 and a + n + 0x10000 <= top for a, n, top in zip(at, sizes, tops)))

    def test_an_added_module_goes_beside_the_others(self):
        new, old = [[(b, n) for b, n in zip(build_ios.bases64(self.SIZES, sdk), self.SIZES)] for sdk in ("iphoneos", "maccatalyst")]
        self.assertEqual(rebuild_ios.free_base(0x80000, new, "maccatalyst"), rebuild_ios.free_base(0x80000, new, "iphoneos"))
        self.assertGreater(rebuild_ios.free_base(0x80000, old, "maccatalyst"), build_ios.MAC_BASE64)


class Builds(unittest.TestCase):
    """The real builder and translator, for a 32-bit and a 64-bit game, with an old cache too."""

    def setUp(self):
        if subprocess.run([PYTHON, "-I", "-B", "-c", "import capstone"], capture_output=True).returncode:
            self.skipTest("requires Capstone in isolated Python")
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.dir = Path(t.name)

    def build(self, bits, sdk, *more):
        source, name = (HERE / "tests/ipados/data/loader-test.exe", "loader-test.exe") if bits == 32 else (HERE / "tests/pe-packers/prebuilt/target64.exe", "target64.exe")
        game = self.dir / f"game{bits}"
        if not game.exists():
            game.mkdir()
            shutil.copyfile(source, game / name)
        out = self.dir / f"{sdk}{bits}"
        r = subprocess.run([PYTHON, "-I", "-B", HERE / "tools/build_ios.py", game, out, name, "--auto", "--name", "Fixture", "--sdk", sdk,
                            "--external-data", "--no-prepared-shaders", *more], capture_output=True, text=True, timeout=300,
                           env={**os.environ, "DAISY_BUILD_CACHE": str(self.dir / "cache"), "DAISY_JOBS": "2"})
        self.assertEqual(r.returncode, 0, r.stdout[-800:] + r.stderr[-1500:])
        self.said = r.stdout
        s = json.loads((out / "build-stats.json").read_text())
        return s["modules_translated"], s["c_compiled"], s["c_shared"]

    def objects(self, bits, sdk):
        out = self.dir / f"{sdk}{bits}"
        return sorted(out.glob("m_*.a64/*.ios.o" if bits == 32 else f"obj64_{sdk}/lift_*.o"))

    def test_switching_back_and_forth(self):
        for bits in (32, 64):
            for first, then in (("iphoneos", "maccatalyst"), ("maccatalyst", "iphoneos")):
                with self.subTest(bits=bits, first=first):
                    shutil.rmtree(self.dir / "cache", ignore_errors=True)
                    for sdk in (first, then):
                        shutil.rmtree(self.dir / f"{sdk}{bits}", ignore_errors=True)
                    translated, compiled, shared = self.build(bits, first)
                    self.assertEqual((translated, shared), (1, 0))
                    self.assertGreater(compiled, 0)
                    self.assertEqual(self.build(bits, then), (0, 0, compiled))
                    self.assertEqual({system(o) for o in self.objects(bits, then)}, {"MACCATALYST" if then == "maccatalyst" else "IOS"})
                    self.assertEqual(self.build(bits, first)[:2], (0, 0))
                    self.assertEqual(self.build(bits, then)[:2], (0, 0))

    def test_a_mac_build_from_before_stays_until_the_iphone_has_all(self):
        old = "--base64", "0x10000000000"
        self.assertEqual(self.build(64, "maccatalyst", *old)[0], 1)
        self.assertEqual(self.build(64, "maccatalyst"), (0, 0, 0))              # not compiled again
        self.assertIn("already compiled", self.said)
        compiled = self.build(64, "iphoneos")[1]
        self.assertGreater(compiled, 0)
        self.assertEqual(self.build(64, "maccatalyst"), (0, 0, compiled))
        self.assertIn("the same for a Mac and an iPhone", self.said)
        self.assertEqual(self.build(64, "iphoneos")[:2], (0, 0))

    def test_a_cache_of_the_earlier_tools_in_another_checkout(self):
        """What a build with the tools from before left for one system is used for the other, and nothing in it is made again."""
        tree = self.dir / "earlier"
        got = subprocess.run(["git", "archive", "9a50c8b", "tools", "pe2mac", "w64", "runtime", "ios", "m32/shim"], cwd=HERE, capture_output=True)
        if got.returncode:
            self.skipTest("the commit from before is not in this clone")
        tree.mkdir()
        subprocess.run(["tar", "-x", "-C", tree], input=got.stdout, check=True)
        same = [f for f in ("tools/lift_cache.py", "tools/sign_masks.py", "pe2mac/lift_a64.py", "runtime/arm64/x86cpu.h") if (tree / f).read_bytes() != (HERE / f).read_bytes()]
        if same:
            self.skipTest(f"changed since: {same}")
        for bits in (32, 64):
            with self.subTest(bits=bits):
                out = self.dir / f"iphoneos{bits}"
                game = self.dir / f"game{bits}"
                game.mkdir()
                source = HERE / ("tests/ipados/data/loader-test.exe" if bits == 32 else "tests/pe-packers/prebuilt/target64.exe")
                shutil.copyfile(source, game / source.name)
                r = subprocess.run([PYTHON, "-I", "-B", tree / "tools/build_ios.py", game, out, source.name, "--auto", "--name", "Fixture", "--sdk", "iphoneos", "--external-data",
                                    "--no-prepared-shaders"], capture_output=True, text=True, timeout=300, env={**os.environ, "DAISY_BUILD_CACHE": str(self.dir / "cache"), "DAISY_JOBS": "2"})
                self.assertEqual(r.returncode, 0, r.stderr[-1500:])
                compiled = json.loads((out / "build-stats.json").read_text())["c_compiled"]
                self.assertEqual(self.build(bits, "maccatalyst"), (0, 0, compiled), self.said)
                self.assertIn(f"{compiled} of them can be used", self.said)
                self.assertEqual(self.build(bits, "maccatalyst")[:2], (0, 0))
                self.assertNotIn("Checking", self.said.split("Compiling")[0])   # once
                self.assertEqual(self.build(bits, "iphoneos")[:2], (0, 0))


if __name__ == "__main__":
    unittest.main()
