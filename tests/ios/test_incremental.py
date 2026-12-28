"""Run both PE fixtures through real translation and guest compilation in an isolated tree."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
PYTHON = Path("/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3")
if not PYTHON.exists():
    PYTHON = Path(sys.executable)


class Incremental(unittest.TestCase):
    def setUp(self):
        if subprocess.run([PYTHON, "-I", "-B", "-c", "import capstone"], capture_output=True).returncode:
            self.skipTest("requires Capstone in isolated Python")
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        for folder in ("tools", "pe2mac", "w64", "runtime", "ios", "m32/shim"):
            shutil.copytree(ROOT / folder, self.root / folder, ignore=shutil.ignore_patterns("__pycache__"))
        self.env = dict(os.environ, DAISY_BUILD_CACHE=str(self.root / "cache"), DAISY_JOBS="2", DAISY_A64_ORDER="light")

    def run_build(self, bits, sdk, label="out", **env):
        source, name = ("ipados", "loader-test.exe") if bits == 32 else ("ipados64", "probe64.exe")
        out = self.root / label
        result = subprocess.run([PYTHON, "-I", "-B", "tools/build_ios.py", ROOT / "tests" / source / "data",
                                 out, name, "--auto", "--name", "Fixture", "--sdk", sdk, "--external-data",
                                 "--no-prepared-shaders"], cwd=self.root, capture_output=True, text=True,
                                env={**self.env, **env}, timeout=120)
        self.assertEqual(result.returncode, 0, result.stdout[-500:] + result.stderr[-1500:])
        stats = json.loads((out / "build-stats.json").read_text())
        self.assertIn("@CACHE " + json.dumps(stats), result.stdout)
        self.assertEqual(stats["modules_checked"], 1)
        self.assertEqual(stats["modules_reused"] + stats["modules_translated"], 1)
        self.assertGreater(stats["c_reused"] + stats["c_compiled"], 0)
        return stats["modules_translated"], stats["c_compiled"]

    def test_runtime_and_compiler_inputs(self):
        for bits, sdk in ((32, "iphoneos"), (64, "maccatalyst")):
            with self.subTest(bits=bits):
                def run(**env):
                    return self.run_build(bits, sdk, str(bits), **env)
                translated, compiled = run()
                self.assertEqual(translated, 1)
                self.assertGreater(compiled, 0)
                for file in ("w64/k32.c", "runtime/k32_core.c", "pe2mac/dxbc.py", "tools/build_ios.py"):
                    with (self.root / file).open("a") as f:
                        f.write("\n")
                self.assertEqual(run(), (0, 0))
                if bits == 32:
                    obj, = (self.root / str(bits)).glob("*.ios.o")
                    obj.write_bytes(b"damaged")
                    self.assertEqual(run(), (0, 0))
                    self.assertNotEqual(obj.read_bytes(), b"damaged")
                for header in ("x86cpu.h", "pinned.h"):
                    with (self.root / "runtime/arm64" / header).open("a") as f:
                        f.write(f"\nextern int changed_{bits}_{header[:-2]};\n")
                    self.assertEqual(run(), (0, compiled))
                self.assertEqual(run(DAISY_A64_LOOPS="0")[0], 1)
                self.assertEqual(run(DAISY_BUILD_CACHE="off"), (1, compiled))

    def test_mac_and_ios_32(self):
        self.assertEqual(self.run_build(32, "iphoneos")[0], 1)
        script = """
import sys
sys.path.insert(0, "tools")
import build
job = (sys.argv[1], "m_loader_test_exe", 0x400000, "mac", "arm64")
if __name__ == "__main__":
    build.all_a64([job])
"""
        for expected in ("reused translation", "up to date"):
            run = subprocess.run([PYTHON, "-I", "-B", "-c", script, ROOT / "tests/ipados/data/loader-test.exe"],
                                 cwd=self.root, capture_output=True, text=True, env=self.env, timeout=60)
            self.assertEqual(run.returncode, 0, run.stderr)
            self.assertIn(expected, run.stdout)
