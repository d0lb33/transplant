"""What a 64-bit program is told of memory is measured: how much there is, what is left, and what it holds itself (w64/k32.c, w64/pro.c)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import os
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
HEAD = r"""
#include <TargetConditionals.h>
#include <assert.h>
#include <mach/mach.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/sysctl.h>
#define K(name, ret, ...) static ret name(__VA_ARGS__)
static uint32_t last; static void err(uint32_t e) { last = e; }
"""
TAIL = r"""
int main(int argc, char **argv) {
    enum { N = 512 << 20 }; uint64_t real = 0; size_t z = 8; sysctlbyname("hw.memsize", &real, &z, 0, 0); uint64_t limit = w64_memory_limit();
    uint64_t a[8], b[8], p[10], q[10]; assert(GlobalMemoryStatusEx(a) && K32GetProcessMemoryInfo(0, p, 80));
    assert(a[1] == (limit ? limit : real) && a[2] <= a[1] && a[4] <= a[3] && a[3] >= a[1] && a[6] <= a[5]);
    uint32_t load = ((uint32_t *)a)[1]; assert(load == (a[1] - a[2]) * 100 / a[1]);
    char *m = mmap(0, N, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0); for (size_t i = 0; i < N; i += 4096) m[i] = (char)(i >> 12) | 1;
    assert(GlobalMemoryStatusEx(b) && K32GetProcessMemoryInfo(0, q, 80)); int64_t grew = q[2] - p[2];
    assert(grew > (N - (16 << 20)) && grew < N + (16 << 20) && q[1] >= q[2] && q[9] == q[2]);
    if (limit) { int64_t fell = a[2] - b[2]; assert(fell > N - (16 << 20) && fell < N + (16 << 20)); }
    munmap(m, N); assert(K32GetProcessMemoryInfo(0, p, 72) && p[2] < q[2] - N / 2 && p[1] >= q[2] && *(uint32_t *)p == 72 && !K32GetProcessMemoryInfo(0, p, 40) && last == 122);
    puts("passed"); }
"""


class MemoryNumbers(unittest.TestCase):
    def test_they_are_measured(self):
        k32, pro = (ROOT / "w64/k32.c").read_text(), (ROOT / "w64/pro.c").read_text()
        start = k32.index("#include <mach/mach.h>\n#if TARGET_OS_IOS\n#include <os/proc.h>")
        body = k32[start:k32.index("K(GetCPInfo,", start)]
        start = pro.index("void w64_memory_now(")
        body += pro[start:pro.index("K(QueryFullProcessImageNameW,", start)]
        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, "f.c").write_text(HEAD + body + TAIL)
            subprocess.run(["clang", "-w", "-O1", f"{tmp}/f.c", "-o", f"{tmp}/f"], check=True)
            for limit in ("", "3000"):
                run = subprocess.run([f"{tmp}/f"], capture_output=True, text=True, timeout=30, env={**os.environ, **({"W64_MEMORY_MB": limit} if limit else {})})
                self.assertEqual((run.returncode, run.stdout), (0, "passed\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
