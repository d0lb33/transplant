"""A 64-bit program that lists devices gets an empty list, not an error (Unity stops looking for controllers after an error)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]


class Devices(unittest.TestCase):
    def test_no_devices_is_an_empty_list(self):
        sys_, gap = (HERE / "w64/sys.m").read_text(), (HERE / "w64/gap.c").read_text()
        body = re.findall(r"^W64\(setupapi, SetupDi.*$", sys_, re.M)
        wide = re.findall(r"RET\(setupapi, SetupDiGetClassDevs\w+, \w+\)", gap)
        self.assertEqual((len(body), len(wide)), (4, 2))
        with tempfile.TemporaryDirectory() as t:
            Path(t, "d.c").write_text("""#include <assert.h>
#include <stdint.h>
#include <stdio.h>
static uint8_t teb[256]; static uint8_t *w64_teb(void) { return teb; }
#define W64(D, n, r, ...) static r n(__VA_ARGS__)
#define RET(D, n, v) W64(D, n, uint64_t, void) { return v; }
""" + "\n".join(body + wide) + """
int main(void) {
    void *s = SetupDiGetClassDevsA(0, 0, 0, 0x12);
    assert(s && s != (void *)-1 && (uint64_t)s == SetupDiGetClassDevsW() && (uint64_t)s == SetupDiGetClassDevsExW());
    assert(!SetupDiEnumDeviceInterfaces(s, 0, 0, 0, 0) && *(uint32_t *)(teb + 0x68) == 259);
    *(uint32_t *)(teb + 0x68) = 0;
    assert(!SetupDiEnumDeviceInfo(s, 0, 0) && *(uint32_t *)(teb + 0x68) == 259 && SetupDiDestroyDeviceInfoList(s));
    puts("passed");
}
""")
            subprocess.run(["clang", "-w", f"{t}/d.c", "-o", f"{t}/d"], check=True)
            self.assertIn("passed", subprocess.run([f"{t}/d"], capture_output=True, text=True, check=True).stdout)


if __name__ == "__main__":
    unittest.main()
