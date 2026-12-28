"""A 64-bit program that closes or continues a file search that found nothing gets an error, as on Windows, not a crash."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]


class FindFiles(unittest.TestCase):
    def test_a_search_that_found_nothing_can_be_closed(self):
        text = (HERE / "w64/k32.c").read_text()
        body = text[text.index("typedef struct { int kind; DaisyModDir *d;"):]
        body = body[:body.index("\n", body.index("K(FindClose,"))]
        ex = next(line for line in text.splitlines() if line.startswith("K(FindFirstFileExA,"))
        with tempfile.TemporaryDirectory() as t:
            Path(t, "f.c").write_text("""#include <assert.h>
#include <ctype.h>
#include <dirent.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include "install_path.h"
typedef DIR DaisyModDir;
#define daisy_mod_open opendir
#define daisy_mod_next readdir
#define daisy_mod_close closedir
#define daisy_mod_stat stat
#define K(n, r, ...) static r w_KERNEL32_##n(__VA_ARGS__)
static uint32_t last; static void err(uint32_t e) { last = e; }
static int hpath(const char *n, char *p, int c) { return snprintf(p, c, "%s", n) < c; }
static int wide(const uint16_t *n, char *b, int c) { return 0; }
static uint32_t sattr(const struct stat *s) { return S_ISDIR(s->st_mode) ? 0x10 : 0x80; }
static uint64_t ft(time_t t) { return t; }
K(MultiByteToWideChar, int, uint32_t c, uint32_t f, const uint8_t *s, int n, uint16_t *o, int m) { return 0; }
""" + body + "\n" + ex + """
int main(int c, char **v) {
    uint8_t o[320]; char p[1024]; void *none = (void *)-1;
    snprintf(p, 1024, "%s/absent/*", v[1]);
    assert(w_KERNEL32_FindFirstFileA(p, o) == ~0ull && last == 3);
    snprintf(p, 1024, "%s/*.none", v[1]);
    assert(w_KERNEL32_FindFirstFileExA(p, 0, o, 0, 0, 0) == ~0ull && last == 2);
    last = 0; assert(!w_KERNEL32_FindClose(none) && last == 6);
    last = 0; assert(!w_KERNEL32_FindClose(0) && last == 6);
    last = 0; assert(!w_KERNEL32_FindNextFileA(none, o) && last == 6);
    last = 0; assert(!w_KERNEL32_FindNextFileW(none, o) && last == 6);
    snprintf(p, 1024, "%s/*.c", v[1]);
    void *f = (void *)w_KERNEL32_FindFirstFileExA(p, 0, o, 0, 0, 0);
    assert(f != none && !strcmp((char *)o + 44, "f.c"));
    assert(!w_KERNEL32_FindNextFileA(f, o) && last == 18 && w_KERNEL32_FindClose(f) == 1);
    puts("passed");
}
""")
            subprocess.run(["clang", "-w", "-I", HERE / "w64", f"{t}/f.c", "-o", f"{t}/f"], check=True)
            r = subprocess.run([f"{t}/f", t], capture_output=True, text=True)
            self.assertIn("passed", r.stdout, r.stderr)


if __name__ == "__main__":
    unittest.main()
