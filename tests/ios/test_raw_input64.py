"""Raw input goes to the window a program registers for it, and to the one with the focus if it names none (w64/user32.m)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]


class RawInput(unittest.TestCase):
    def test_pointer_devices_without_a_digitizer(self):
        code = (HERE / "w64/k32.c").read_text().split("W64(user32, GetPointerDevices,", 1)[1].split("\n}", 1)[0]
        with tempfile.TemporaryDirectory() as t:
            Path(t, "devices.c").write_text("""
#include <stdint.h>
#include <assert.h>
#define W64(dll, name, ret, ...) ret name(__VA_ARGS__)
static int last;
static void err(int n) { last = n; }
W64(user32, GetPointerDevices,""" + code + """
}
int main(void) {
    uint32_t n = 1, untouched = 7;
    assert(GetPointerDevices(&n, 0) && n == 0);
    n = 1;
    assert(GetPointerDevices(&n, &untouched) && !n && untouched == 7);
    assert(!GetPointerDevices(0, 0) && last == 87);
}
""")
            subprocess.run(["clang", f"{t}/devices.c", "-o", f"{t}/devices"], check=True)
            subprocess.run([f"{t}/devices"], check=True)

    def test_goes_to_the_registered_window(self):
        user = (HERE / "w64/user32.m").read_text()
        macros = [x for x in user.splitlines() if x.startswith(("#define RAW_TO(", "#define W(h)"))]
        pushes = [x for x in user.splitlines() if x.startswith("static void rawpush(")]
        register = user[user.index("U(RegisterRawInputDevices,"):user.index("U(GetRawInputData,")]
        self.assertEqual((len(macros), len(pushes)), (2, 2))   # iOS and Catalyst, and the Mac window
        with tempfile.TemporaryDirectory() as t:
            for n, push in enumerate(pushes):
                Path(t, "raw.c").write_text("""
#undef NDEBUG
#include <assert.h>
#include <stdint.h>
#include <string.h>
#undef TARGET_OS_IOS
#define TARGET_OS_IOS 0
#define U(n, r, ...) static r n(__VA_ARGS__)
typedef struct { uint32_t magic; } w64win;
static w64win focus = {0x57363457}, sink = {0x57363457}, *g_focus = &focus, *sent; static uint64_t sent_lp;
static w64win *input_window(void) { return g_focus; }
static void *g_rawto[2]; static _Atomic int g_raw; static uint32_t g_rawn; static struct { int32_t dx, dy; uint32_t btn, wheel, vk, scan, up, kind; } g_rawq[256];
static void w64_mouse_moved(int x, int y, int w) {} static void u32err(int e) {}
static void post(w64win *w, uint32_t m, uint64_t wp, int64_t lp) { assert(m == 0xff); sent = w; sent_lp = lp; }
""" + "\n".join(macros) + "\n" + push + "\n" + register + """
int main(void) {
    struct { uint16_t page, usage; uint32_t flags; void *to; } mouse = {1, 2, 0x1000, &sink}, keys = {1, 6, 0, 0};
    assert(sizeof mouse == 16 && RegisterRawInputDevices((void *)&mouse, 1, 16) && RegisterRawInputDevices((void *)&keys, 1, 16));
    rawpush(0, 3, 4, 0, 0, 0, 0, 0); assert(sent == &sink && g_rawq[sent_lp & 255].dx == 3 && g_rawq[sent_lp & 255].dy == 4);
    rawpush(1, 0, 0, 0, 0, 65, 30, 0); assert(sent == &focus);
    sink.magic = 0; rawpush(0, 1, 1, 0, 0, 0, 0, 0); assert(sent == &focus);      /* the window is gone */
    sink.magic = focus.magic; mouse.flags = 1; mouse.to = 0; RegisterRawInputDevices((void *)&mouse, 1, 16); sent = 0; rawpush(0, 1, 1, 0, 0, 0, 0, 0); assert(!sent);
    mouse.flags = 0; RegisterRawInputDevices((void *)&mouse, 1, 16); rawpush(0, 1, 1, 0, 0, 0, 0, 0); assert(sent == &focus); return 0; }
""")
                subprocess.run(["clang", "-w", f"{t}/raw.c", "-o", f"{t}/raw{n}"], check=True)
                subprocess.run([f"{t}/raw{n}"], check=True)


if __name__ == "__main__":
    unittest.main()
