"""Exercise both directions of the install mapping with an architecture subfolder."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class InstallPath(unittest.TestCase):
    def test_executable_current_directory_and_saved_paths(self):
        src = (ROOT / "w64/k32.c").read_text()
        cwd = src[src.index("const char *w64_exedir(void)"):src.index("static void nar(")]
        host = src[src.index("static int hpath(const char *w, char *o, int n) {"):src.index("int w64_hpath(")]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            (root / "bin").mkdir()
            probe = root / "check"
            probe.with_suffix(".c").write_text(r"""
#include <assert.h>
#include <ctype.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include "install_path.h"
static void err(int e) { abort(); }
""" + cwd + host + r"""
int main(int argc, char **argv) {
    assert(!setenv("W64_ROOT", argv[1], 1));
    assert(!setenv("W64_SUB", "bin", 1));
    char path[1024], expected[1024], full[1024];
    assert(!chdir("bin"));
    assert(!strcmp(w64_exedir(), w64_cwdwin()));
    assert(!strcmp(w64_exedir(), W64_INSTALL "\\bin"));
    w64_fullpath("..\\assets.bin", full, sizeof full);
    assert(!strcmp(full, W64_INSTALL "\\assets.bin"));
    assert(!strcmp(w64_install_relative(full), "assets.bin"));
    snprintf(expected, sizeof expected, "%s/assets.bin", argv[1]);
    assert(hpath(full, path, sizeof path) && !strcmp(path, expected));
    assert(hpath("C:/GAMES\\Transplant/assets.bin", path, sizeof path) && !strcmp(path, expected));
    assert(hpath("c:\\DAISY\\assets.bin", path, sizeof path) && !strcmp(path, expected));
    assert(hpath("C:/daisy", path, sizeof path) && !strcmp(path, argv[1]));
    assert(!w64_install_relative("C:/Games/Transplanted"));
    assert(!w64_install_relative("D:/Games/Transplant"));
    unsetenv("W64_SUB");
    assert(!strcmp(w64_install_dir(), "C:\\daisy"));
}
""")
            subprocess.run(["clang", "-I", ROOT / "w64", probe.with_suffix(".c"), "-o", probe], check=True)
            subprocess.run([probe, root], cwd=root, check=True)


if __name__ == "__main__":
    unittest.main()
