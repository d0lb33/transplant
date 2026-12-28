"""Exercise the PE32 mouse packet ABI and D3D9 clipped Metal clears."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Host(unittest.TestCase):
    def probe(self, source, *flags):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / 'probe'
            subprocess.run(['xcrun', 'clang', '-O2', '-I', ROOT / 'runtime', *flags,
                            Path(__file__).with_name(source), '-o', binary], check=True)
            subprocess.run([binary], check=True, timeout=30)

    def test_raw_mouse(self):
        self.probe('raw-test.c', '-fsanitize=address,undefined', '-fno-sanitize-recover=all')

    def test_metal_clear(self):
        self.probe('clear-test.m', '-framework', 'Foundation', '-framework', 'Metal')
