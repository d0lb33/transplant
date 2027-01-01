"""A thread that gives its turn away again and again rests, but not in a short wait or when it works in between (runtime/yield.h)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import os
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Yield(unittest.TestCase):
    def test_rests(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "yield"
            subprocess.run(["clang", "-O1", "-Wall", "-Wextra", "-Werror", "-DYIELD_RESTS=1", Path(__file__).with_name("yield.c"), "-o", probe], check=True)
            for rest, long in (("1", "rested"), ("0", "no rest")):
                with self.subTest(rest=rest):
                    r = subprocess.run([probe], capture_output=True, text=True, timeout=20, env={**os.environ, "PE2_SPIN_REST": rest})
                    said, idle = r.stdout.split("idle: ")
                    self.assertEqual(said, f"short: no rest\nwork: no rest\nlong: {long}\n", r.stderr)
                    if rest == "1": self.assertEqual(idle, "yes\n", r.stderr)    # (without rests it depends on how busy the Mac is)

    def test_both_runtimes_use_it(self):
        for name, call in (("w64/k32.c", "K(SwitchToThread, int, void) { yield_turn();"), ("w64/natives.c", "else yield_turn();"), ("runtime/k32_core.c", "NATIVE(kernel32, SwitchToThread, 0) { yield_turn();")):
            self.assertIn(call, (ROOT / name).read_text())


if __name__ == "__main__":
    unittest.main()
