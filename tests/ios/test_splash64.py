"""A program's splash window: its picture is drawn, and it stays small in the app's view (it was white and as large as the screen)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]


class Splash(unittest.TestCase):
    def run_c(self, t, *args):
        subprocess.run(["clang", "-arch", "arm64", "-w", *args, "-o", f"{t}/m"], check=True, cwd=HERE)
        return subprocess.run([f"{t}/m"], capture_output=True, text=True, timeout=30)

    def test_the_picture(self):
        with tempfile.TemporaryDirectory() as t:
            r = self.run_c(t, "-Iw64", "-Iruntime", "-Iruntime/arm64", "-undefined", "dynamic_lookup", "-framework", "Cocoa", "-framework", "CoreText", "-framework", "QuartzCore", "tests/ios/splash64.m")
            self.assertEqual((r.returncode, r.stdout), (0, "ok\n"), r.stderr[-1500:])

    def test_which_windows_stay_small(self):
        apart = re.search(r"^static int apart\(.*$", (HERE / "w64/user32.m").read_text(), re.M).group(0)
        with tempfile.TemporaryDirectory() as t:
            Path(t, "m.m").write_text("""#import <Foundation/Foundation.h>
typedef struct w64win { struct w64win *owner; uint32_t style, ex; int rw, rh; } w64win; static CGSize w64_ios_guest(void) { return CGSizeMake(960, 720); }
""" + apart + """
int main(void) { w64win main_ = {0, 0x80000000, 0, 960, 720}, small = {0, 0x80000000, 0, 640, 480}, framed = {0, 0xcf0000, 0x80, 640, 480}, splash = {0, 0x80800000, 0x80080, 600, 200}, full = {0, 0x80000000, 0x80, 960, 720}, box = {&main_, 0xc00000, 0, 300, 200};
    printf("%d%d%d%d%d%d", apart(&main_), apart(&small), apart(&framed), apart(&splash), apart(&full), apart(&box)); return 0; }
""")
            self.assertEqual(self.run_c(t, "-framework", "Foundation", f"{t}/m.m").stdout, "000101")


if __name__ == "__main__":
    unittest.main()
