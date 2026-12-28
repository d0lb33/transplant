"""The app's log keeps the program's output and what stopped it."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]


class Log(unittest.TestCase):
    def test_output_moved_to_a_file_stays_in_the_log_too(self):
        with tempfile.TemporaryDirectory() as t:
            subprocess.run(["clang", "-Wall", HERE / "tests/ios/keep_log.c", "-o", f"{t}/k"], check=True)
            self.assertIn("passed", subprocess.run([f"{t}/k", t], capture_output=True, text=True, check=True).stdout)

    def test_a_crash_names_its_callers(self):
        """report_frames from w64/a64glue.c in a program that aborts three calls deep; atos finds the functions."""
        source = (HERE / "w64/a64glue.c").read_text()
        body = re.search(r"static void report_frames\(.*?\n}\n", source, re.S)[0]
        with tempfile.TemporaryDirectory() as t:
            Path(t, "c.c").write_text("""#include <mach/mach.h>
#include <mach-o/ldsyms.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/ucontext.h>
#include <unistd.h>
""" + body + """
static void on(int s, siginfo_t *i, void *uc) { report_frames(uc); _exit(3); }
__attribute__((noinline)) void inner(int n) { if (n) abort(); }
__attribute__((noinline)) void middle(int n) { inner(n); __asm__(""); }
int main(int c, char **v) { struct sigaction a = {0}; a.sa_sigaction = on; a.sa_flags = SA_SIGINFO; sigaction(SIGABRT, &a, 0); middle(c); __asm__(""); return 0; }
""")
            subprocess.run(["clang", "-g", "-w", f"{t}/c.c", "-o", f"{t}/c"], check=True)
            r = subprocess.run([f"{t}/c"], capture_output=True, text=True)
            self.assertEqual(r.returncode, 3, r.stderr)
            at = [hex(0x100000000 + int(x, 16)) for x in re.findall(r" (0x[0-9a-f]+)", r.stderr) if int(x, 16) < 1 << 24]
            names = subprocess.run(["atos", "-o", f"{t}/c", "-l", "0x100000000", *at], capture_output=True, text=True).stdout
            for f in ("inner", "middle", "main"):
                self.assertIn(f + " ", names)


if __name__ == "__main__":
    unittest.main()
