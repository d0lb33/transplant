"""A 64-bit program that asks for Windows' own folders or the current one with too little room gets the size it needs."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]


class WindowsFolders(unittest.TestCase):
    def test_sizes(self):
        lines = (HERE / "w64/k32.c").read_text().splitlines()
        body = [next(x for x in lines if x.startswith(start)) for start in (
            "static uint32_t windir(", "K(GetWindowsDirectoryW,", "K(GetWindowsDirectoryA,", "K(GetSystemDirectoryW,", "K(GetSystemDirectoryA,", "K(GetCurrentDirectoryW,")]
        with tempfile.TemporaryDirectory() as t:
            Path(t, "f.c").write_text("""#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#define K(n, r, ...) static r w_KERNEL32_##n(__VA_ARGS__)
static const char *w64_cwdwin(void) { return "C:\\\\Game"; }
K(MultiByteToWideChar, int, uint32_t c, uint32_t f, const uint8_t *s, int n, uint16_t *o, int m) { int k = (int)strlen((const char *)s) + 1; if (!m) return k; if (m < k) return 0; for (int i = 0; i < k; i++) o[i] = s[i]; return k; }
""" + "\n".join(body) + """
int main(void) {
    uint16_t w[32]; char a[32];
    assert(w_KERNEL32_GetSystemDirectoryW(0, 0) == 20 && w_KERNEL32_GetSystemDirectoryA(0, 0) == 20 && w_KERNEL32_GetWindowsDirectoryW(0, 0) == 11 && w_KERNEL32_GetWindowsDirectoryA(0, 0) == 11);
    w[0] = a[0] = 'x';
    assert(w_KERNEL32_GetSystemDirectoryW(w, 19) == 20 && w[0] == 'x' && w_KERNEL32_GetSystemDirectoryA(a, 19) == 20 && a[0] == 'x');
    assert(w_KERNEL32_GetSystemDirectoryW(w, 20) == 19 && w[0] == 'C' && w[18] == '2' && !w[19]);
    assert(w_KERNEL32_GetSystemDirectoryA(a, 32) == 19 && !strcmp(a, "C:\\\\Windows\\\\System32"));
    assert(w_KERNEL32_GetWindowsDirectoryA(a, 11) == 10 && !strcmp(a, "C:\\\\Windows") && w_KERNEL32_GetWindowsDirectoryW(w, 11) == 10 && !w[10]);
    assert(w_KERNEL32_GetCurrentDirectoryW(0, 0) == 8); w[0] = 'x';
    assert(w_KERNEL32_GetCurrentDirectoryW(7, w) == 8 && w[0] == 'x' && w_KERNEL32_GetCurrentDirectoryW(8, w) == 7 && w[6] == 'e' && !w[7]);
    puts("passed");
}
""")
            subprocess.run(["clang", "-w", f"{t}/f.c", "-o", f"{t}/f"], check=True)
            r = subprocess.run([f"{t}/f"], capture_output=True, text=True)
            self.assertIn("passed", r.stdout, r.stderr)


if __name__ == "__main__":
    unittest.main()
