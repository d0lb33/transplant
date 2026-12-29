"""User and machine environment keys exist before a game writes any values."""
import sandbox  # noqa: F401
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Environment(unittest.TestCase):
    def test_guest_environment(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp, "probe")
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-DDAISY_MANAGED", "-I", str(ROOT / "w64"),
                            "-x", "c", "-", "-o", probe], input=r'''
#include "reg.c"
#include <assert.h>
int w64_hpath(const char *w, char *o, int n) { return 0; }
int main(int argc, char **argv) {
    void *user, *machine, *missing;
    assert(!w_advapi32_RegOpenKeyA((void *)0x80000001, "environment", &user));
    assert(!w_advapi32_RegOpenKeyA((void *)0xffffffff80000002ULL,
        "SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment", &machine));
    assert(w_advapi32_RegOpenKeyA(user, "missing", &missing) == 2);
    uint32_t n = 32;
    unsigned char path[32];
    assert(w_advapi32_RegQueryValueExA(machine, "PATH", 0, 0, path, &n) == 2);
    if (argc == 1) {
        assert(w_advapi32_RegQueryValueExA(user, "PATH", 0, 0, path, &n) == 2);
        assert(access(".daisy-registry", F_OK) != 0);
        assert(!w_advapi32_RegSetValueExA(user, "Path", 0, 1, (const uint8_t *)"guest", 6));
    } else {
        assert(!w_advapi32_RegQueryValueExA(user, "PATH", 0, 0, path, &n));
        assert(n == 6 && !strcmp((char *)path, "guest"));
    }
    return 0;
}
''', text=True, check=True)
            subprocess.run([probe], cwd=tmp, check=True)
            subprocess.run([probe, "reload"], cwd=tmp, check=True)


if __name__ == "__main__":
    unittest.main()
