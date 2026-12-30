"""Fingers, the pointer's place and typed characters in the 64-bit runtime, without UIKit or a game."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import os
import re
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]
SOURCE = Path(os.environ.get("DAISY_TEST_SOURCE", HERE))      # another checkout, to see the faults these tests are for


def build(tmp, text):
    Path(tmp, "p.c").write_text(text)
    subprocess.run(["clang", "-w", f"{tmp}/p.c", "-o", f"{tmp}/p"], check=True)
    return subprocess.run([f"{tmp}/p"], capture_output=True, text=True)


class Pointer(unittest.TestCase):
    def test_fingers_and_cursor_calls(self):
        with tempfile.TemporaryDirectory() as tmp:
            subprocess.run(["clang", "-std=gnu11", "-Wall", "-Werror", Path(__file__).with_name("pointer.c"), "-o", f"{tmp}/p"], check=True)
            self.assertIn("passed", subprocess.run([f"{tmp}/p"], capture_output=True, text=True, check=True).stdout)

    def test_position_is_on_the_screen(self):
        """GetCursorPos and GetMessagePos answer in screen coordinates; ScreenToClient takes the window's place off again."""
        user, menu = (SOURCE / "w64/user32.m").read_text(), (SOURCE / "w64/menu.h").read_text()
        cursor = re.search(r"^U\(GetCursorPos.*$", user, re.M)[0]
        message = re.search(r"^U\(GetMessagePos.*$", menu, re.M)[0]
        with tempfile.TemporaryDirectory() as tmp:
            r = build(tmp, """#include <stdint.h>
#include <stdio.h>
#define U(n, r, ...) static r n(__VA_ARGS__)
static int g_tcur_on, g_tcur[2]; static double g_mx = 500, g_my = 300; static int g_ox = 60, g_oy = 71;   /* a window at 60,71 */
""" + cursor + "\n" + message + """
int main(void) { int32_t p[2]; GetCursorPos(p); uint32_t m = GetMessagePos();
    printf("%d,%d %d,%d", p[0] - 60, p[1] - 71, (int)(m & 0xffff) - 60, (int)(m >> 16) - 71); }
""")
            self.assertEqual(r.stdout, "500,300 500,300")

    def test_a_picture_that_keeps_its_size(self):
        """In a window of another shape the pointer is where the picture shows it (w64/picture.h)."""
        with tempfile.TemporaryDirectory() as tmp:
            r = build(tmp, f'#include <stdio.h>\n#include "{SOURCE}/w64/picture.h"\n' + """
static void at(double bw, double bh, double x, double y) { PictureRect r = picture_fit(bw, bh, 960, 720); picture_point(r, 960, 720, &x, &y);
    printf("%.0f,%.0f %.0fx%.0f %.1f,%.1f; ", r.x, r.y, r.w, r.h, x, y); }
int main(void) { at(1024, 768, 512, 384); at(1376, 960, 688, 480); at(1376, 960, 48, 0); at(1376, 960, 1375, 959); at(800, 1000, 400, 200); at(1000, 748, 500, 374);
    PictureRect r = picture_fit(1376, 960, 0, 0); printf("%.0fx%.0f", r.w, r.h); }
""")
            self.assertEqual(r.stdout, "0,0 1024x768 480.0,360.0; 48,0 1280x960 480.0,360.0; 48,0 1280x960 0.0,0.0; 48,0 1280x960 959.0,719.0; "
                                       "0,200 800x600 480.0,0.0; 0,0 1000x748 480.0,360.0; 1376x960")

    def test_a_movement_goes_every_way(self):
        """The trackpad, and a finger that turns the camera, in a picture that keeps its size: up and left were lost."""
        user = (SOURCE / "w64/user32.m").read_text()
        with tempfile.TemporaryDirectory() as tmp:
            r = build(tmp, f'#include <stdio.h>\n#include "{SOURCE}/w64/picture.h"\n' + """
static void by(PictureRect r, double x, double y) { picture_move(r, 960, 720, &x, &y); printf("%.1f,%.1f; ", x, y); }
int main(void) { PictureRect r = picture_fit(1376, 960, 960, 720); by(r, 8, 4); by(r, -8, -4); by(r, 8, -4); by((PictureRect){0, 0, 480, 720}, -8, -4); by((PictureRect){0}, -8, -4); }
""")
            self.assertEqual(r.stdout, "6.0,3.0; -6.0,-3.0; 6.0,-3.0; -16.0,-4.0; -8.0,-4.0; ")
        turns = [line for line in user.splitlines() if re.search(r"pointer_turn\(p\.", line)]
        self.assertEqual(len(turns), 2)
        for line in turns:
            self.assertIn("mapMove:", line)

    def test_typed_characters_come_once(self):
        """The keyboard posts a key's character itself, so TranslateMessage adds none; Return and Ctrl+C still get theirs."""
        user = (SOURCE / "w64/user32.m").read_text()
        translate = re.search(r"^static uint16_t typed_with.*\nU\(TranslateMessage, int.*$", user, re.M)[0]
        with tempfile.TemporaryDirectory() as tmp:
            r = build(tmp, """#include <stdint.h>
#include <stdio.h>
#define U(n, r, ...) static r n(__VA_ARGS__)
typedef struct { void *h; uint32_t m; uint64_t w; int64_t l; } msg64;
static uint8_t g_key[256], g_code[256]; static uint16_t g_typed[128];
static void post(void *w, uint32_t m, uint64_t c, int64_t l) { printf("%d ", (int)c); }
""" + translate + """
static void key(int vk, int typed) { g_code[vk] = 5; g_typed[5] = typed; msg64 m = {0, 0x100, vk, 1}; TranslateMessage(&m); printf("; "); }
int main(void) { key('A', 0xffff); key('A', 'q'); key(13, 0); key(8, 0); g_key[0x11] = 0x80; key('C', 0); }
""")
            self.assertEqual(r.stdout, "; 113 ; 13 ; 8 ; 3 ; ")


if __name__ == "__main__":
    unittest.main()
