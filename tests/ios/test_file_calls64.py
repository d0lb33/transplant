"""ReadFileEx and WriteFileEx: the program's routine runs on the same thread, in its next wait that allows it.
ReOpenFile: a second handle to the same file, or INVALID_HANDLE_VALUE."""
import sandbox  # noqa: F401  first: no test uses a person's folders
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
REOPEN = r'''
#include <limits.h>
#include <strings.h>
#include <sys/stat.h>
static char *g_doc[0x10000 - 0x100]; static uint64_t pipe_open(const char *n) { return 0; } static void keeplog_open(int d, int w) {}
static int hpath(const char *w, char *o, int n) { return snprintf(o, n, "%s", w) < n; } static void herrp(const char *p) { last = 2; }
'''
REOPEN_MAIN = r'''
int main(int c, char **v) {
    char t[4] = {0}; const uint32_t R = 0x80000000, W = 0x40000000; uint64_t bad = ~0ull;
    uint64_t h = cfile(v[1], R | W, 2, 3); assert(h != bad && write(FD(h), "header", 6) == 6);
    uint64_t r = ReOpenFile(h, R, 3, 0); assert(r != bad && r != h);
    assert(read(FD(r), t, 3) == 3 && !strcmp(t, "hea") && lseek(FD(h), 0, 1) == 6 && write(FD(r), "x", 1) < 0);   /* its own position and rights */
    share_close(FD(h)); close(FD(h)); assert(read(FD(r), t, 3) == 3 && !strcmp(t, "der"));                         /* it outlives the first */
    assert(ReOpenFile(r, W, 2, 0) == bad && last == 32); assert(ReOpenFile(0, R, 1, 0) == bad && last == 6);
    assert(ReOpenFile(h, R, 1, 0) == bad && last == 6); puts("passed"); }
'''


class FileCalls(unittest.TestCase):
    def test_file_type(self):
        source = (ROOT / "w64/k32.c").read_text()
        start = source.index("K(GetFileType,")
        body = source[start:source.index("static uint64_t wft(", start)]
        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, "type.c").write_text(HEAD + "#include <sys/stat.h>\n" + body + r'''
int main(int argc, char **argv) {
    int dir = open(argv[1], O_RDONLY), file = open(argv[2], O_RDONLY), ends[2];
    assert(dir >= 0 && file >= 0 && pipe(ends) == 0);
    assert(GetFileType(0x100 + dir) == 1 && GetFileType(0x100 + file) == 1);
    assert(GetFileType(0x100 + ends[0]) == 3 && GetFileType(0x100 + ends[1]) == 3);
    assert(GetFileType(0x100000100ull + file) == 0 && last == 6);
    close(dir); last = 0;
    assert(GetFileType(0x100 + dir) == 0 && last == 6);
}
''')
            subprocess.run(["clang", f"{tmp}/type.c", "-o", f"{tmp}/type"], check=True)
            subprocess.run([f"{tmp}/type", tmp, f"{tmp}/type.c"], check=True)

    def test_directory_query(self):
        source = (ROOT / "w64/k32.c").read_text()
        body = HEAD + r'''
#include <sys/stat.h>
#include <ctype.h>
#include <dirent.h>
#define DaisyModDir DIR
#define daisy_mod_open opendir
#define daisy_mod_next readdir
#define daisy_mod_close closedir
#define daisy_mod_stat stat
#define w_KERNEL32_MultiByteToWideChar MultiByteToWideChar
#define w_KERNEL32_WideCharToMultiByte WideCharToMultiByte
'''
        for a, b in (("K(MultiByteToWideChar,", "K(GetProcessHeap,"), ("static uint32_t sattr(", "static uint32_t attrs("),
                     ("static uint64_t ft(time_t t) {", "K(GetFileAttributesExW,"),
                     ("typedef struct { int kind; DaisyModDir", "static uint64_t ffirst("),
                     ("static struct { dev_t dev; ino_t ino;", "/* the open flags"),
                     ('#include "directory_query.h"', 'K(GetFullPathNameW,')):
            start = source.index(a)
            body += source[start:source.index(b, start)]
        body += r'''
int main(int argc, char **argv) {
    int fd = open(argv[1], O_RDONLY);
    assert(fd >= 0);
    uint64_t h = 0x100 + fd, io[2];
    uint8_t data[256];
    uint16_t mask[] = {'*','.','t','x','t'};
    query_pattern p = {10, 10, mask};
    #define QUERY(n,k,one,pat,re) NtQueryDirectoryFile(h,0,0,0,io,data,n,k,one,pat,re)
    assert(QUERY(68,2,0,&p,0) == 0x80000005 && io[1] == 0);
    assert(!QUERY(80,2,0,0,0) && io[1] == 78 && data[68] == 'a' && data[40] == 3 && !data[0]);
    assert(!QUERY(256,2,1,0,0) && data[68] == 'B' && data[60] == 10);
    assert(QUERY(256,2,0,0,0) == 0x80000006 && !io[1]);
    assert(!QUERY(256,2,0,0,1) && io[1] == 158 && data[0] == 80 && data[148] == 'B' && !data[80]);
    assert(!QUERY(256,12,1,0,1) && data[12] == 'a' && io[1] == 22);
    directory_closed(fd);
    assert(!QUERY(256,1,1,&p,0) && data[64] == 'a');
    directory_closed(fd);
    assert(share_open(fd, 1, 7));
    uint16_t child[] = {'s','u','b','!'};
    query_pattern name = {6, 8, child};
    nt_attributes attr = {sizeof attr, h, &name};
    uint64_t sub = 0;
    #define CHILD(opt) NtCreateFile(&sub,1,&attr,io,0,0,7,1,opt,0,0)
    assert(CHILD(33) == 0xc0000034 && !io[1]);
    assert(!mkdirat(fd, "sub", 0700));
    assert(!CHILD(33) && !io[0] && io[1] == 1 && g_share[FD(sub)].on == 2);
    assert(NtQueryDirectoryFile(sub,0,0,0,io,data,256,1,1,&p,0) == 0xc000000f);
    directory_closed(FD(sub)); share_close(FD(sub)); close(FD(sub));
    name.length = 5; assert(CHILD(33) == 0xc000000d);
    name.length = 4; child[0] = child[1] = '.'; assert(CHILD(33) == 0xc0000033);
    assert(CHILD(0x1021) == 0xc00000bb);
    share_close(fd);
    close(fd);
    assert(QUERY(256,1,1,0,0) == 0xc0000008);
}
'''
        with tempfile.TemporaryDirectory() as tmp:
            for name in ("B.txt", "a.txt", "ignore.bin"):
                Path(tmp, name).write_bytes(b"abc")
            Path(tmp, "query.c").write_text(body)
            subprocess.run(["clang", "-fsanitize=address,undefined", "-I", ROOT / "w64",
                            f"{tmp}/query.c", "-o", f"{tmp}/query"], check=True)
            subprocess.run([f"{tmp}/query", tmp], check=True)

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

    def test_a_file_opened_again(self):
        source = (ROOT / "w64/k32.c").read_text()
        start = source.index("static struct { dev_t dev;")
        body = source[start:source.index("K(CreateFileA,", start)]
        start = source.index("K(ReOpenFile,")
        body += source[start:source.index("\nK(", start)]
        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, "f.c").write_text(HEAD + REOPEN + body + REOPEN_MAIN)
            subprocess.run(["clang", "-w", "-fsanitize=address,undefined", f"{tmp}/f.c", "-o", f"{tmp}/f"], check=True)
            run = subprocess.run([f"{tmp}/f", f"{tmp}/save"], capture_output=True, text=True, timeout=30)
            self.assertEqual((run.returncode, run.stdout), (0, "passed\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
