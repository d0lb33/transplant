"""GetEnvironmentVariableA answers the size a buffer needs, with the closing 0, when the one it is given is too small."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]


class Environment(unittest.TestCase):
    def test_the_size_asked_for_first_is_enough(self):
        body = re.search(r"^K\(GetEnvironmentVariableA,.*$", (HERE / "w64/k32.c").read_text(), re.M).group(0)
        with tempfile.TemporaryDirectory() as t:
            Path(t, "e.c").write_text("""#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#define K(n, r, ...) static r n(__VA_ARGS__)
static uint32_t last; static void err(uint32_t e) { last = e; }
static const char *w64_pgetenv(const char *n) { return strcmp(n, "A") ? 0 : "word"; }
""" + body + """
int main(void) {
    char b[5] = "....";
    assert(GetEnvironmentVariableA("A", 0, 0) == 5 && GetEnvironmentVariableA("A", b, 4) == 5);
    assert(GetEnvironmentVariableA("A", b, 5) == 4 && !strcmp(b, "word"));
    assert(!GetEnvironmentVariableA("B", b, 5) && last == 203);
    puts("passed");
}
""")
            subprocess.run(["clang", "-w", f"{t}/e.c", "-o", f"{t}/e"], check=True)
            r = subprocess.run([f"{t}/e"], capture_output=True, text=True)
            self.assertIn("passed", r.stdout, r.stderr)


if __name__ == "__main__":
    unittest.main()
