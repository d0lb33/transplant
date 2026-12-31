"""How many files a build works on at once (tools/build_jobs.py)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from concurrent.futures import ThreadPoolExecutor
import contextlib
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
import build  # noqa: E402
import build_jobs  # noqa: E402
from build_jobs import GB, choose  # noqa: E402

VM = """Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                               100.
Pages active:                            9000.
Pages inactive:                            20.
Pages speculative:                          3.
Pages wired down:                        9000.
Pages purgeable:                         5000.
"""
NAMES = ("DAISY_JOBS", "DAISY_COMPILE_JOBS", "DAISY_TRANSLATE_JOBS")


class Jobs(unittest.TestCase):
    def setUp(self):
        clean = mock.patch.dict(os.environ)
        clean.start()
        self.addCleanup(clean.stop)
        for name in (*NAMES, "DAISY_COMPILE_SLICES"):
            os.environ.pop(name, None)

    def start(self, phase, tasks, free, cores=18, **more):
        """(workers, the @JOBS line, what it warned)"""
        out, err = io.StringIO(), io.StringIO()
        how = {"side_effect": free} if isinstance(free, (Exception, list)) else {"return_value": free}
        with mock.patch.object(build_jobs, "free_memory", **how), mock.patch.object(build_jobs.os, "cpu_count", return_value=cores), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            n = build_jobs.start(phase, tasks, "maccatalyst", **more)
        text = out.getvalue()
        return n, json.loads(text.removeprefix("@JOBS ")) if text else None, err.getvalue()

    def test_memory_and_cores(self):
        for cores, free, translate, compile in ((18, 68, 6, 16), (10, 8, 1, 2), (18, 0, 1, 1), (1, 68, 1, 1), (2, 68, 2, 1)):
            with self.subTest(cores=cores, free=free):
                self.assertEqual(choose("translate", 3000, cores, free * GB).workers, translate)
                self.assertEqual(choose("compile", 3000, cores, free * GB).workers, compile)
        self.assertEqual(choose("compile", 3000, 18, 68 * GB).reason, "cores")
        self.assertEqual(choose("compile", 3000, 18, 20 * GB).reason, "memory")

    def test_few_tasks(self):
        self.assertEqual(choose("compile", 1, 18, 68 * GB).workers, 1)
        self.assertEqual(choose("compile", 0, 18, 68 * GB).workers, 0)
        self.assertEqual(self.start("compile", 0, 68 * GB), (1, None, ""))      # an empty pool is not reported

    def test_reads_vm_stat(self):
        self.assertEqual(build_jobs.free_memory(VM), 123 * 16384)               # purgeable pages are not counted again
        for text in ("", VM.replace("page size", "size"), VM.replace("Pages inactive", "Pages idle")):
            with self.assertRaises(ValueError):
                build_jobs.free_memory(text)
        self.assertGreater(build_jobs.free_memory(), 0)

    def test_unknown_memory_is_low_and_says_so(self):
        for phase, n in (("translate", 1), ("compile", 2)):
            workers, line, warned = self.start(phase, 3000, ValueError("no answer"))
            self.assertEqual((workers, line["reason"]), (n, "memory unknown"))
            self.assertIn("no answer", warned)

    def test_settings(self):
        os.environ["DAISY_JOBS"] = "3"
        self.assertEqual(self.start("compile", 100, 68 * GB)[0], 3)
        self.assertEqual(self.start("translate", 100, 68 * GB)[0], 3)
        os.environ["DAISY_COMPILE_JOBS"] = "5"
        n, line, _ = self.start("compile", 100, 68 * GB)
        self.assertEqual((n, line["source"], line["reason"]), (5, "DAISY_COMPILE_JOBS", "setting"))
        self.assertEqual(self.start("translate", 100, 68 * GB)[1]["source"], "DAISY_JOBS")
        self.assertEqual(self.start("compile", 2, 68 * GB)[0], 2)
        os.environ["DAISY_COMPILE_JOBS"] = "0"                                  # automatic, whatever DAISY_JOBS says
        self.assertEqual(self.start("compile", 100, 68 * GB)[0], 16)
        self.assertEqual(self.start("translate", 100, 68 * GB)[0], 3)
        os.environ.update(DAISY_JOBS="", DAISY_COMPILE_JOBS=" ")
        self.assertEqual(self.start("compile", 100, 68 * GB)[0], 16)

    def test_a_setting_past_the_memory_warns(self):
        os.environ["DAISY_JOBS"] = "9"
        n, _, warned = self.start("compile", 100, 8 * GB)
        self.assertEqual(n, 9)
        self.assertIn("DAISY_JOBS", warned)
        self.assertEqual(self.start("compile", 100, 68 * GB)[2], "")

    def test_wrong_settings(self):
        for name in NAMES:
            for value in ("-1", "many", "2.5", "1e3"):
                with self.subTest(name=name, value=value), self.assertRaisesRegex(ValueError, name):
                    build_jobs.check({name: value})
        build_jobs.check({"DAISY_JOBS": "4", "DAISY_COMPILE_JOBS": ""})
        os.environ["DAISY_JOBS"] = "-1"
        with self.assertRaisesRegex(SystemExit, "error: DAISY_JOBS"):
            self.start("compile", 1, 68 * GB)

    def test_memory_is_read_for_each_pool(self):
        free = [68 * GB, 10 * GB]
        self.assertEqual(self.start("translate", 100, [free[0]])[0], 6)
        n, line, _ = self.start("compile", 100, [free[1]])
        self.assertEqual((n, line["sliced"]), (7, True))
        os.environ["DAISY_COMPILE_SLICES"] = "0"                                # whole files take more
        n, line, _ = self.start("compile", 100, [free[1]])
        self.assertEqual((n, "sliced" in line), (3, False))

    def test_a_limit_of_the_caller(self):
        n, line, _ = self.start("translate", 100, 68 * GB, most=2)
        self.assertEqual((n, line["reason"]), (2, "module size"))
        os.environ["DAISY_JOBS"] = "4"
        self.assertEqual(self.start("translate", 100, 68 * GB, most=2)[0], 4)

    def test_record(self):
        record = {"jobs": None}
        for phase, workers in (("translate", 6), ("compile", 16), ("compile", 2)):
            build_jobs.note(record, "@JOBS " + json.dumps({"phase": phase, "workers": workers}))
        self.assertEqual(record["jobs"], 16)
        self.assertEqual([w["workers"] for w in record["workers"]], [6, 16, 2])


class Mac32(unittest.TestCase):
    """tools/build.py: one pool of compilers for all modules, and not one for each."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.jobs = []
        for n in range(6):
            image = self.dir / f"m{n}.dll"
            image.write_bytes(b"x" * (n + 1))
            self.jobs.append((str(image), f"m{n}", n << 20, str(self.dir / f"m{n}"), "arm64"))
        self.lock, self.now, self.top, self.made = threading.Lock(), 0, 0, []

    def lift(self, job):
        if job[1] == "m4":
            return job, None, "LIFT FAILED", 0
        if job[1] == "m5":
            return job, None, "m5.dll: up to date", 7
        return job, [f"{job[3]}.a64/{job[1]}_{k:03d}.c" for k in range(8)], "m: base 0x0, lifted", 8

    def compile(self, c):
        with self.lock:
            self.now += 1
            self.top = max(self.top, self.now)
        time.sleep(0.005)
        with self.lock:
            self.now -= 1
        return c, int(c.endswith("m2_003.c")), "why", c.endswith("_000.c")

    def test_one_pool_for_all_modules(self):
        out, seen = io.StringIO(), []
        stats = build.buildcache.BuildStats()
        with mock.patch.dict(os.environ, DAISY_COMPILE_JOBS="3", DAISY_TRANSLATE_JOBS="4"), \
                mock.patch.object(build, "ProcessPoolExecutor", ThreadPoolExecutor), mock.patch.object(build.buildcache, "stats", stats), \
                mock.patch.object(build, "lift_a64", self.lift), mock.patch.object(build, "compile_a64", self.compile), \
                mock.patch.object(build, "combine_a64", lambda job, cs: self.made.append((job[1], len(cs)))), contextlib.redirect_stdout(out):
            build.all_a64(self.jobs, progress=seen.append)
        self.assertEqual(self.top, 3)
        self.assertEqual(self.made, [("m0", 8), ("m1", 8), ("m3", 8)])          # in order, and none for one that failed
        self.assertEqual(out.getvalue().count("COMPILE FAILED"), 1)
        self.assertEqual((stats.counts["c_reused"], stats.counts["c_compiled"]), (7 + 4, 28))
        self.assertEqual(seen, sorted(seen))
        self.assertEqual(seen[-1], 1)


if __name__ == "__main__":
    unittest.main()
