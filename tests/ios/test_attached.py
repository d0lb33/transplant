"""What a 64-bit game on a Mac finds attached: a mouse and a keyboard, named as Windows names them (w64/raw_devices.h).
Whether player one has a gamepad is checked with the controls on the screen (tests/ios/touch_ui.m)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Attached(unittest.TestCase):
    def test_mouse_and_keyboard(self):
        with tempfile.TemporaryDirectory() as t:
            Path(t, "devices.c").write_text(r"""
#undef NDEBUG
#include <assert.h>
#include "raw_devices.h"
struct entry { uint64_t handle; uint32_t type, pad; };
int main(void) {
    uint32_t n = 9, e = 0; struct entry d[3] = {{0}}; char name[200]; uint16_t wide[200]; uint32_t info[8];
    assert(sizeof *d == 16);
    assert(raw_devices(0, &n, 16, 1, &e) == 0 && n == 2 && !e);                         // how many
    n = 1; assert(raw_devices((void *)d, &n, 16, 1, &e) == ~0u && n == 2 && e == 122 && !d[0].handle);
    n = 3; e = 0; assert(raw_devices((void *)d, &n, 16, 1, &e) == 2 && !e && !d[2].handle);
    assert(d[0].handle == RAW_MOUSE && d[0].type == 0 && d[1].handle == RAW_KEYS && d[1].type == 1);
    assert(raw_devices((void *)d, 0, 16, 1, &e) == ~0u && e == 87);
    e = 0; assert(raw_devices((void *)d, &n, 8, 1, &e) == ~0u && e == 87);
    n = 9; e = 0; assert(raw_devices(0, &n, 16, 0, &e) == 0 && !n && !e);               // an iPhone or iPad
    for (int i = 0; i < 2; i++) {
        e = 0; assert(raw_device(d[i].handle, 0x20000007, 0, &n, 0, &e) == 0 && n > 20 && !e);
        uint32_t need = n; n = need - 1; assert(raw_device(d[i].handle, 0x20000007, name, &n, 0, &e) == ~0u && n == need && e == 122);
        e = 0; assert(raw_device(d[i].handle, 0x20000007, name, &n, 0, &e) == need && strlen(name) == need - 1 && !e);
        assert(raw_device(d[i].handle, 0x20000007, wide, &n, 1, &e) == need && !wide[need - 1]);
        for (uint32_t k = 0; k < need; k++) assert(wide[k] == name[k]);
        assert(!strncmp(name, "\\\\?\\HID#", 8));                                       // not the mouse of a remote desktop
        assert(raw_device(d[i].handle, 0x2000000b, 0, &n, 0, &e) == 0 && n == 32);
        assert(raw_device(d[i].handle, 0x2000000b, info, &n, 0, &e) == 32 && info[0] == 32 && info[1] == (uint32_t)i);
        assert(raw_device(d[i].handle, 0x20000005, 0, &n, 0, &e) == 0 && !n && !e);
    }
    n = 200; assert(raw_device(7, 0x20000007, name, &n, 0, &e) == ~0u && e == 6);
    assert(raw_device(RAW_MOUSE, 1, name, &n, 0, &e) == ~0u && e == 87);
    return 0;
}
""")
            subprocess.run(["clang", "-Wall", "-Werror", "-fsanitize=address,undefined", f"-I{ROOT / 'w64'}", f"{t}/devices.c", "-o", f"{t}/devices"], check=True)
            subprocess.run([f"{t}/devices"], check=True)

    def test_a_gamepad_that_comes_later(self):
        """Both runtimes tell the game's windows (WM_DEVICECHANGE) when the controls say that player one came or went."""
        for name in ("w64/user32.m", "ios/user32_uikit.m"):
            told = (ROOT / name).read_text().split('@"DaisyPlayerOne"')
            self.assertEqual(len(told), 2, name)
            self.assertIn("0x219", told[1][:500], name)

    def test_one_answer(self):
        """Every form of the question is answered in one place, and movements carry the handles of the list."""
        for call in ("List", "InfoA", "InfoW"):
            found = [f.name for f in (ROOT / "w64").glob("*.[mhc]") if f"GetRawInputDevice{call}," in f.read_text(errors="replace")]
            self.assertEqual(found, ["user32.m"], call)
        self.assertIn("o[8] = k ? RAW_KEYS : RAW_MOUSE", (ROOT / "w64/user32.m").read_text())


if __name__ == "__main__":
    unittest.main()
