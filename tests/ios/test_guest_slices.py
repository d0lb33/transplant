"""A file of translated code compiled a slice at a time has the same functions as one compiled whole (tools/guest_slices.py)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import threading
import time
import unittest
from unittest import mock

import test_guest_parts as files
from test_guest_parts import BODIES, buildcache, guest_parts, lift_a64
import build_jobs
import guest_slices

GB = build_jobs.GB


@unittest.skipUnless(lift_a64, "needs Capstone")
class Slices(files.Parts):
    """The files of test_guest_parts.py, whose own tests stay there."""

    def setUp(self):
        super().setUp()
        kinds = [k for k in BODIES if k != "helper"]
        self.many = [(f"{4096 + n:x}", kinds[n % len(kinds)], n) for n in range(60)]
        self.compiled = []
        real = guest_parts.compiled
        for p in (mock.patch.object(guest_slices, "SLICE", 2000),
                  mock.patch.object(guest_parts, "compiled", lambda cc, src, *a: self.compiled.append(Path(src).name) or real(cc, src, *a))):
            p.start()
            self.addCleanup(p.stop)

    def build(self, functions, on=True, cache="cache"):
        """(the object, slices) through the build's own way in"""
        src, obj = self.dir / "m_000.c", self.dir / "m_000.o"
        src.write_text(functions if isinstance(functions, str) else self.text(functions))
        self.compiled.clear()
        with mock.patch.dict(os.environ, {guest_slices.NAME: "1" if on else "0", "DAISY_BUILD_CACHE": str(self.dir / cache)}):
            r = buildcache.compile_guest(self.cc(), str(src), str(obj), env=dict(os.environ))
        self.assertEqual((r.returncode, self.problems), (0, []), r.stderr)
        return obj.read_bytes(), getattr(r, "slices", None)

    def test_the_same_as_whole(self):
        whole, none = self.build(self.many, on=False, cache="other")
        self.assertIsNone(none)
        self.assertEqual(self.compiled, ["m_000.c"])
        sliced, n = self.build(self.many)
        self.assertGreater(n, 3)
        self.assertEqual(self.compiled, ["slice.c"] * n + ["left.c"])
        self.assertEqual(sliced, whole)

    def test_one_that_uses_a_helper_of_its_file_is_compiled_at_the_end(self):
        mixed = self.many[:20] + [("2000", "helper", 5)] + [(f"{0x3000 + n:x}", k, n) for n, (_, k, _) in enumerate(self.many)]
        whole, _ = self.build(mixed, on=False, cache="other")
        sliced, n = self.build(mixed)
        self.assertGreater(n, 3)
        self.assertEqual(sliced, whole)

    def test_only_what_changed_is_compiled_the_next_time(self):
        self.build(self.many)
        changed = [(n, k, v + 1000 if i == 7 else v) for i, (n, k, v) in enumerate(self.many)]
        sliced, n = self.build(changed)
        self.assertEqual((n, self.compiled), (0, ["left.c"]))
        self.assertEqual(sliced, self.build(changed, on=False, cache="other")[0])

    def test_small_files_are_not_cut(self):
        self.assertEqual(self.build(self.many[:3])[1], 0)
        self.assertEqual(self.compiled, ["m_000.c"])

    def test_a_file_of_another_kind_is_compiled_whole(self):
        text = "int a;\n" + "".join(f"int f{n}(int x) {{ return x * {n}; }}\n" for n in range(200))
        obj, n = self.build(text)
        self.assertIsNone(n)
        self.assertEqual(obj, self.build(text, on=False, cache="other")[0])

    def test_an_error_names_the_file(self):
        src = self.dir / "bad.c"
        src.write_text(self.text(self.many).replace("rax = rax + 0;", "rax = nothing_here;"))
        r = buildcache.compile_guest(self.cc(), str(src), str(self.dir / "bad.o"), env=dict(os.environ))
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("bad.c", r.stderr)
        self.assertIn("nothing_here", r.stderr)

    def test_not_without_a_cache(self):
        with mock.patch.dict(os.environ, DAISY_BUILD_CACHE="off"):
            self.assertFalse(guest_slices.on())
        self.assertTrue(guest_slices.on())
        with mock.patch.dict(os.environ, {guest_slices.NAME: "0"}):
            self.assertFalse(guest_slices.on())

    def test_large_whole_files_take_turns(self):
        src, now, top, lock = self.dir / "big.c", [0], [0], threading.Lock()
        src.write_text("x" * 50)

        def one():
            with guest_slices.turn(str(src)):
                with lock:
                    now[0] += 1
                    top[0] = max(top[0], now[0])
                time.sleep(0.02)
                with lock:
                    now[0] -= 1
        for limit, most in ((10, 1), (100, 4)):
            top[0] = 0
            with mock.patch.object(guest_slices, "LARGE", limit):
                ts = [threading.Thread(target=one) for _ in range(4)]
                [t.start() for t in ts]
                [t.join() for t in ts]
            self.assertLessEqual(top[0], most)

    def test_more_compilers_fit(self):
        for cores, free, whole, sliced in ((8, 3, 1, 2), (8, 6, 1, 4), (8, 8, 2, 6), (18, 68, 16, 16)):
            with self.subTest(cores=cores, free=free):
                self.assertEqual(build_jobs.choose("compile", 3000, cores, free * GB).workers, whole)
                self.assertEqual(build_jobs.choose("compile", 3000, cores, free * GB, sliced=True).workers, sliced)
        self.assertEqual(build_jobs.choose("translate", 3000, 8, 8 * GB, sliced=True).workers, 1)


# the tests of test_guest_parts.py run there
for name in [n for n in dir(files.Parts) if n.startswith("test_") and n not in vars(Slices)]:
    setattr(Slices, name, None)


def load_tests(loader, tests, pattern):
    return loader.loadTestsFromTestCase(Slices)


if __name__ == "__main__":
    unittest.main()
