"""Exercise translations with small PE fixtures and a private, disposable cache."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import ast
import os
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import lift_cache

try:
    import capstone
except ImportError:
    capstone = None


class Inputs(unittest.TestCase):
    def test_local_imports_covered(self):
        folder = ROOT / "pe2mac"
        local = {f.stem for f in folder.glob("*.py")}
        for name in lift_cache.TRANSLATOR:
            for node in ast.walk(ast.parse((folder / name).read_text())):
                if isinstance(node, ast.ImportFrom) and node.module not in (None, "pe2mac"):
                    modules = [node.module]
                elif isinstance(node, (ast.Import, ast.ImportFrom)):
                    modules = [a.name for a in node.names]
                else:
                    continue
                for module in modules:
                    part = module.removeprefix("pe2mac.").split(".")[0]
                    if part in local:
                        self.assertIn(part + ".py", lift_cache.TRANSLATOR, name)


@unittest.skipUnless(capstone, "needs capstone")
class Translation(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.cache = self.root / "cache"
        self.image = self.root / "game.exe"
        shutil.copyfile(ROOT / "tests/ipados64/data/probe64.exe", self.image)
        env = mock.patch.dict(os.environ, DAISY_BUILD_CACHE=str(self.cache))
        env.start()
        self.addCleanup(env.stop)

    def test_inputs(self):
        def key():
            return lift_cache.translation_key(64, self.image, "m3", None)
        original = key()
        with mock.patch.dict(os.environ, DAISY_A64_ORDER="changed"):
            self.assertNotEqual(key(), original)
        with mock.patch.object(capstone, "__version__", "different"):
            self.assertNotEqual(key(), original)
        with mock.patch.object(lift_cache, "ROOT", self.root):
            for f in (*("pe2mac/" + n for n in lift_cache.TRANSLATOR), "pe2mac/dxbc.py", "tools/build_ios.py",
                      "tools/port_setup.py", "runtime/arm64/x86cpu.h", "runtime/arm64/pinned.h"):
                dst = self.root / f
                dst.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOT / f, dst)
            for f in ("pe2mac/dxbc.py", "tools/build_ios.py", "tools/port_setup.py", "runtime/arm64/x86cpu.h",
                      "runtime/arm64/pinned.h"):
                (self.root / f).write_bytes(b"changed")
            self.assertEqual(key(), original)
            (self.root / "pe2mac/lift_a64.py").write_bytes(b"changed")
            self.assertNotEqual(key(), original)

    def test_same_output_and_checksum_required(self):
        def run(folder, hit):
            out = self.root / folder
            _, msg, _, _ = lift_cache.lift64(str(self.image), "m3", None, str(out))
            self.assertEqual("reused translation" in msg, hit)
            return {f.relative_to(out): f.read_bytes() for f in out.rglob("*") if f.is_file() and f.suffix != ".json"}
        expected = run("first", False)
        self.assertEqual(run("second", True), expected)
        entry, = (self.cache / "lift64").iterdir()
        source = next(entry.glob("*.c.gz"))
        source.write_bytes(b"truncated")
        self.assertEqual(run("compressed", False), expected)
        (entry / ".sums").unlink()
        self.assertEqual(run("missing", False), expected)
        (entry / "image.gz").write_bytes(b"bad")
        self.assertEqual(run("damaged", False), expected)
        with mock.patch.dict(os.environ, DAISY_BUILD_CACHE="off"):
            self.assertEqual(run("uncached", False), expected)
