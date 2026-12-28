"""Contended cache operations in independent interpreters, including abrupt exit."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

TOOLS = Path(__file__).resolve().parents[2] / "tools"
sys.path.insert(0, str(TOOLS))
import buildcache

CHILD = """
import os, sys, buildcache as cache
def pause():
    print("ready", flush=True)
    sys.stdin.readline()
with cache.session():
    action, key = sys.argv[1:]
    copy = cache._copy
    def slow(src, dst):
        copy(src, dst)
        pause()
    if action in ("kill", "read"):
        cache._copy = slow
    if action == "read":
        assert cache.get("obj", key, {"o": "output"})
    elif action == "prune":
        cache.prune(cache.root())
    else:
        cache.put("obj", key, {"o": key})
        if action == "hold": pause()
"""


class Processes(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.d = Path(temp.name).resolve()
        self.r = self.d / "cache"
        env = mock.patch.dict(os.environ, DAISY_BUILD_CACHE=str(self.r), PYTHONPATH=str(TOOLS))
        env.start()
        self.addCleanup(env.stop)
        for key in ("a", "b"):
            (self.d / key).write_text(key)

    def child(self, action, key="a", worker=False):
        env = os.environ.copy()
        if not worker:
            env.pop("DAISY_BUILD_SESSION", None)
        p = subprocess.Popen([sys.executable, "-B", "-c", CHILD, action, key], cwd=self.d, env=env,
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        def stop():
            if p.poll() is None:
                p.kill()
            p.communicate()
        self.addCleanup(stop)
        return p

    def done(self, p):
        p.communicate(timeout=15)
        self.assertEqual(p.returncode, 0)

    def test_same_key_and_killed_store(self):
        a, b = self.child("put"), self.child("put")
        self.done(a)
        self.done(b)
        killed = self.child("kill")
        self.assertEqual(killed.stdout.readline().strip(), "ready")
        buildcache.prune(str(self.r))
        self.assertTrue(list((self.r / "obj").glob(".put-*")))
        killed.kill()
        killed.wait(timeout=5)
        buildcache.prune(str(self.r))
        self.assertFalse(list((self.r / "obj").glob(".put-*")))
        self.assertTrue(buildcache.get("obj", "a", {"o": self.d / "result"}))
        self.assertEqual((self.d / "result").read_text(), "a")

    def test_reader_and_eviction(self):
        self.done(self.child("put"))
        with mock.patch.dict(os.environ, DAISY_BUILD_CACHE_GB="0"):
            reader = self.child("read")
            self.assertEqual(reader.stdout.readline().strip(), "ready")
            evict = self.child("prune")
            with self.assertRaises(subprocess.TimeoutExpired):
                evict.wait(timeout=0.2)
            self.done(reader)
            self.done(evict)
            self.assertEqual((self.d / "output").read_text(), "a")
            buildcache.prune(str(self.r))
            self.assertFalse((self.r / "obj/a").exists())

    def test_workers_and_other_build_cannot_evict_pinned_entries(self):
        with mock.patch.dict(os.environ, DAISY_BUILD_CACHE_GB="0"), buildcache.session():
            self.done(self.child("put", worker=True))
            other = self.child("hold", "b")
            self.assertEqual(other.stdout.readline().strip(), "ready")
            self.done(self.child("prune"))
            for k in ("a", "b"):
                self.assertTrue((self.r / "obj" / k).is_dir())
            self.done(other)
            buildcache.prune(str(self.r))
            self.assertTrue((self.r / "obj/a").is_dir())
            self.assertFalse((self.r / "obj/b").exists())
        self.assertTrue((self.r / "obj/a").is_dir())

    def test_independent_copy_with_or_without_clonefile(self):
        for clone in (None, buildcache._clone):
            with mock.patch.object(buildcache, "_clone", clone):
                buildcache.put("obj", "a", {"o": self.d / "a"})
                self.assertTrue(buildcache.get("obj", "a", {"o": self.d / "out"}))
                (self.d / "out").write_text("changed")
                self.assertEqual((self.r / "obj/a/o").read_text(), "a")
                self.assertFalse(os.path.samefile(self.d / "a", self.r / "obj/a/o"))
