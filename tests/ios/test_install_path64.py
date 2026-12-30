"""Exercise both directions of the install mapping with an architecture subfolder."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class InstallPath(unittest.TestCase):
    def test_names_returned_by_search_and_file_handles(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp).resolve()
            root = folder / "data"
            (root / "Engine/Binaries/Win64").mkdir(parents=True)
            (root / "Content").mkdir()
            (root / "Content/雪.pak").write_bytes(b"sample")
            (folder / "data-old").mkdir()
            alias = folder / "alias"
            alias.symlink_to(root)
            probe = folder / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-undefined", "dynamic_lookup",
                            *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            Path(__file__).with_name("install_path64.c"), "-o", probe], check=True)
            for mode, install in (("search", root), ("handle", root), ("flat", root), ("handle", alias)):
                with self.subTest(mode=mode, install=install.name):
                    run = subprocess.run([probe, install, mode], cwd=root, capture_output=True, text=True, timeout=10)
                    self.assertEqual(run.returncode, 0, run.stderr)
            for logging in ("0", "1"):
                run = subprocess.run([probe, root, "command"], cwd=root, capture_output=True, text=True,
                                     env=dict(os.environ, W64_MODULE_LOG=logging), timeout=10)
                self.assertEqual(run.returncode, 0, run.stderr)
                self.assertEqual("MixedCase.exe" in run.stderr, logging == "1")
                self.assertNotIn("private-argument", run.stderr)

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
#include <limits.h>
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
