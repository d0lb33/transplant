"""Calls from our code into a 64-bit program never jump to its pages, which ends the app on an iPhone or iPad (w64/a64entry.h)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class EntryPoints(unittest.TestCase):
    def test_calls_with_every_entry_point_in_use(self):
        for _ in range(8):
            with tempfile.TemporaryDirectory() as tmp:
                run = subprocess.run([sys.executable, "-B", ROOT / "tests/arm64/cbcall.py"], capture_output=True, text=True, timeout=120, cwd=tmp)
            if "address 0x7300000000 is taken" not in run.stdout:      # now and then macOS has put something of its own there
                break
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr[-2000:])
        self.assertIn("ok   with every entry point in use the CRT's calls still take no fault", run.stdout)

    def test_what_runs_once_takes_no_entry_point(self):
        """A game can have 100,000 functions that start or end it, and there are 4096 entry points."""
        for name, starts in (("w64/crt.c", ("static void run_ax", "static void run_atx", "C(_initterm_e,", "C(_execute_onexit_table,")), ("w64/natives.c", ("W64(msvcrt, _initterm,",))):
            lines = (ROOT / name).read_text().splitlines()
            for start in starts:
                line = next(x for x in lines if x.startswith(start))
                self.assertIn("A64_ONCE(", line)
                self.assertNotIn("A64_FN(", line)

    def test_methods_of_a_program_go_through_an_entry_point(self):
        raw = re.compile(r"\(\((?:WINAPI64|H) [\w *]+\(\*\)\([^()]*\)\)(?:vt\[|\(\*\(void \*\*\*\))")
        found = [f"{p.name}:{n}" for p in sorted((ROOT / "w64").glob("*.[chm]")) for n, x in enumerate(p.read_text(errors="replace").splitlines(), 1)
                 if raw.search(x) and "GCALL(" not in x]
        self.assertEqual(found, [])


if __name__ == "__main__":
    unittest.main()
