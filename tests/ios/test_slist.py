"""Lists that a program's threads share through Windows (InterlockedPushEntrySList) say how many entries they hold.
Halo: Reach asks that before it reads its messages; a depth of 0 left the game waiting on a black screen."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Lists(unittest.TestCase):
    def lists(self, source, first, *flags):
        text = (ROOT / source).read_text()
        lines = [line for line in text[text.index(first):].splitlines() if re.search(r"g_sl|counted|slist_set|SList", line) and not line.startswith(("/*", "   "))]
        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, "slists.inc").write_text("\n".join(lines) + "\n")
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-w", "-Werror=implicit-function-declaration", f"-I{tmp}", *flags,
                            Path(__file__).with_name("slist.c"), "-o", f"{tmp}/probe"], check=True)
            run = subprocess.run([f"{tmp}/probe"], capture_output=True, text=True, timeout=60)
        self.assertEqual((run.returncode, run.stdout), (0, "passed\n"), run.stderr[-2000:])

    def test_a_64_bit_program(self):
        self.lists("w64/gap.c", "static pthread_mutex_t g_sl ")

    def test_a_32_bit_program(self):
        self.lists("runtime/sys_more.c", "static pthread_mutex_t g_slist ", "-DGUEST32")


if __name__ == "__main__":
    unittest.main()
