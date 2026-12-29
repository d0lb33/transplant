"""Named pipes of 64-bit programs when the temporary folder's path is longer than a socket's may be, also in the Mac's sandbox."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
HEAD = r'''
#include <assert.h>
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdlib.h>
#include <strings.h>
#include <time.h>
#include <unistd.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#define K(name, ret, ...) static ret name(__VA_ARGS__)
static uint32_t last; static void err(uint32_t e) { last = e; } static void herr(void) { last = errno == EACCES || errno == EPERM ? 5 : 1000 + errno; }
static int wide(const uint16_t *n, char *b, int z) { return 0; }
void w64_sleep_ms(uint32_t ms) { usleep(ms * 1000); } void w64_io_signal(uint64_t h, uint64_t *ov) {}
static const char *test_dir;
#undef confstr
#define confstr(a, b, n) (test_dir ? strlcpy(b, test_dir, n) + 1 : confstr(a, b, n))
'''
MAIN = r'''
int main(int c, char **v) {
    if (c > 2 && *v[2]) test_dir = v[2];
    if (!strcmp(v[1], "open")) { uint64_t h = pipe_open("Crash_PAD.1"); if (h == ~0ull) { printf("not found %u\n", last); return 1; } assert(send((int)h - 0x100, "hello", 5, 0) == 5); return 0; }
    assert(pipe_open("crash_pad.1") == ~0ull && last == 2);
    uint64_t one = mkpipe("crash_pad.1", 0), two = mkpipe("crash_pad.2", 0);
    if (one == ~0ull || two == ~0ull) { printf("no pipe: error %u in %zu characters\n", last, strlen(w64_tmpdir())); return 1; }
    char line[3000]; snprintf(line, sizeof line, "'%s' open '%s'", v[0], test_dir ?: ""); assert(!system(line));      /* another process, another spelling */
    assert(ConnectNamedPipe(one, 0)); char b[8] = {0}; assert(recv((int)one - 0x100, b, 5, MSG_WAITALL) == 5 && !strcmp(b, "hello"));
    struct pollfd p = { g_pp[two - 0x100].lfd, POLLIN, 0 }; assert(poll(&p, 1, 0) == 0);                              /* not the other one's */
    pipe_close((int)one - 0x100); pipe_close((int)two - 0x100);
    assert(pipe_open("crash_pad.1") == ~0ull && last == 2); struct sockaddr_un a; char k[24]; pipe_addr("crash_pad.1", &a, k);
    assert(access(a.sun_path, F_OK)); printf("%zu %s\n", strlen(w64_tmpdir()), a.sun_path);
}
'''


class PipePlace(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = Path(tempfile.mkdtemp(dir="/tmp")).resolve()
        source = (ROOT / "w64/k32.c").read_text()
        body = source[source.index("#include <sys/socket.h>\n#include <sys/un.h>\n#include <poll.h>"):source.index("K(DisconnectNamedPipe,")]
        (cls.tmp / "p.c").write_text(HEAD + body + MAIN)
        subprocess.run(["clang", "-w", "-g", "-fsanitize=address,undefined", f"-I{ROOT}/w64", cls.tmp / "p.c", "-o", cls.tmp / "p"], check=True)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp)

    def pipes(self, folder):
        r = subprocess.run([self.tmp / "p", "serve", f"{folder}/"], capture_output=True, text=True, timeout=60)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(os.listdir(folder), [])                # nothing stays
        size, path = r.stdout.split()
        self.assertLessEqual(len(path), 103)
        return int(size), path

    def folder(self, length):
        """A folder whose path has this many characters, with the slash at its end."""
        f = self.tmp / ("x" * (length - 2 - len(str(self.tmp))))
        f.mkdir()
        self.assertEqual(len(str(f)) + 1, length)
        return f

    def test_short_folder_keeps_the_name(self):
        f = self.folder(76)
        self.assertRegex(self.pipes(f)[1], f"^{f}/daisy-pipe-[0-9a-f]{{16}}$")

    def test_as_long_as_on_an_iphone(self):
        f = self.folder(89)
        self.assertRegex(self.pipes(f)[1], f"^{f}/p[0-9a-v]{{13}}$")

    def test_longer_than_a_socket_may_be(self):
        for n in (90, 104, 122, 200):
            self.assertRegex(self.pipes(self.folder(n))[1], r"^/\.vol/\d+/\d+/p[0-9a-v]{13}$")

    def test_in_the_sandbox_with_a_long_bundle_id(self):
        ident = "io.github.d0lb33.transplant.test.pipes.with.a.long.bundle.identifier"
        (self.tmp / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": ident}))
        (self.tmp / "s.plist").write_bytes(plistlib.dumps({"com.apple.security.app-sandbox": True}))
        exe = self.tmp / "boxed"
        subprocess.run(["clang", "-w", f"-I{ROOT}/w64", self.tmp / "p.c", "-o", exe, f"-Wl,-sectcreate,__TEXT,__info_plist,{self.tmp}/Info.plist"], check=True)
        subprocess.run(["codesign", "-f", "-s", "-", "--entitlements", self.tmp / "s.plist", exe], check=True, capture_output=True)
        r = subprocess.run([exe, "serve"], capture_output=True, text=True, timeout=60, env={**os.environ, "HOME": os.path.expanduser("~")})
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)          # its second process is in the same sandbox
        self.assertIn("/.vol/", r.stdout)


if __name__ == "__main__":
    unittest.main()
