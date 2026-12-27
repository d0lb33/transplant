"""ReadFileEx and WriteFileEx: the program's routine runs on the same thread, in its next wait that allows it."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
HEAD = r'''
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#define WINAPI64
#define A64_FN(f) (f)
#define FD(h) ((int)(h) - 0x100)
#define K(name, ret, ...) static ret name(__VA_ARGS__)
static uint32_t last; static void err(uint32_t e) { last = e; } static void herr(void) { last = 6; }
static int pipe_is(int fd) { return 0; } static void keeplog_write(int fd, const void *b, size_t n) {}
'''
TAIL = r'''
static int calls; static uint32_t sizes[4]; static void *which[4];
static void done(uint32_t e, uint32_t n, void *ov) { assert(!e); sizes[calls] = n; which[calls++] = ov; }
static void again(uint32_t e, uint32_t n, void *ov) { done(e, n, ov); if (calls < 4) assert(ReadFileEx(*(uint64_t *)((char *)ov + 32), malloc(4), 2, ov, again)); }
static void *other(void *a) { assert(!alerted(1)); return 0; }
int main(int c, char **v) {
    uint64_t h = 0x100 + open(v[1], O_RDWR | O_CREAT, 0600), a[5] = {0, 0, 3, 77, 0}, b[5] = {0, 0, 0, 0, h}; char t[8] = {0};
    assert(WriteFileEx(h, "abcdef", 6, b, done) && !calls && b[1] == 6);
    assert(ReadFileEx(h, t, 8, a, done) && !calls && !strcmp(t, "def") && a[1] == 3 && a[3] == 77);
    assert(!alerted(0) && !calls); pthread_t p; pthread_create(&p, 0, other, 0); pthread_join(p, 0); assert(!calls);
    assert(alerted(1) && calls == 2 && sizes[0] == 6 && sizes[1] == 3 && which[0] == b && which[1] == a && !alerted(1));
    a[2] = 6; assert(!ReadFileEx(h, t, 8, a, done) && last == 38); assert(!ReadFileEx(h, t, 8, a, 0) && last == 87); assert(!ReadFileEx(0x100 + 900, t, 8, b, done) && last == 6 && !alerted(1));
    assert(ReadFileEx(h, t, 2, b, again) && alerted(1) && calls == 4); puts("passed"); }   /* a routine that starts the next read */
'''


class FileCalls(unittest.TestCase):
    def test_routine_runs_in_an_alertable_wait(self):
        source = (ROOT / "w64/k32.c").read_text()
        start = source.index("typedef struct due {")
        body = source[start:source.index("K(GetFileSizeEx,", start)]
        for wait in ("SleepEx", "WaitForSingleObjectEx", "WaitForMultipleObjectsEx", "SignalObjectAndWait"):
            line = source[source.index(f"K({wait},"):].splitlines()[0]
            self.assertIn("alerted(", line)
        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, "f.c").write_text(HEAD + body + TAIL)
            subprocess.run(["clang", "-w", "-fsanitize=address,undefined", f"{tmp}/f.c", "-o", f"{tmp}/f"], check=True)
            run = subprocess.run([f"{tmp}/f", f"{tmp}/data"], capture_output=True, text=True, timeout=30)
            self.assertEqual((run.returncode, run.stdout), (0, "passed\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
