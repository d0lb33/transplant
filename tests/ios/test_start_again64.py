"""A 64-bit program on a Mac can start itself again, as games do after a change of display settings, and no other program (w64/k32.c)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]


class StartAgain(unittest.TestCase):
    def test_itself_only(self):
        text = (HERE / "w64/k32.c").read_text()
        start = text.index("#if !TARGET_OS_IOS || TARGET_OS_MACCATALYST\n#include <mach-o/dyld.h>")
        body = text[start:text.index("K(CreateProcessW,", start)]
        with tempfile.TemporaryDirectory() as t:
            Path(t, "s.c").write_text("""#include <TargetConditionals.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <sys/wait.h>
#define WINAPI64
typedef struct { const char *name; } w64_mod; static const w64_mod m = {"Game.exe"}; static const w64_mod *w64_main = &m;
static void *event(void *a, int b, int c, const char *d) { return &w64_main; }
void *w64_native_fn(const char *a, const char *b) { return event; }
""" + body + """
int main(int n, char **v) {
    if (n > 1) { for (int i = 1; i < n; i++) printf("[%s]", v[i]); puts(""); return 0; }
    struct { void *h[2]; uint32_t id[2]; } pi = {0};
    if (w64_start_again(0, "C:\\\\Games\\\\Other.exe -restart", 0) || w64_start_again("C:\\\\x\\\\Other.exe", "Game.exe", 0) || w64_start_again(0, 0, 0)) return 1;
    if (!w64_start_again(0, "\\"C:\\\\My Games\\\\x64\\\\game.exe\\" -restart  -name \\"two words\\"", &pi) || !pi.h[0] || !pi.h[1] || !pi.id[0]) return 2;
    int st; waitpid(pi.id[0], &st, 0);
    if (!w64_start_again("C:/x/Game.EXE", "Game.EXE -again", &pi)) return 3;
    waitpid(pi.id[0], &st, 0); return 0;
}
""")
            subprocess.run(["clang", "-w", f"{t}/s.c", "-o", f"{t}/s"], check=True)
            r = subprocess.run([f"{t}/s"], capture_output=True, text=True, timeout=30)
            self.assertEqual((r.returncode, r.stdout.split("\n")[:2]), (0, ["[-restart][-name][two words]", "[-again]"]), r.stderr)


if __name__ == "__main__":
    unittest.main()
