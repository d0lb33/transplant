"""Every key does the same in Mac games (macios/kit), 32-bit (ios/user32_uikit.m) and 64-bit Windows games (w64/user32.m)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


def between(text, start, end):
    at = text.index(start)
    return text[at:text.index(end, at)]


class Keyboard(unittest.TestCase):
    def run_it(self, code, *more):
        with tempfile.TemporaryDirectory() as t:
            Path(t, "k.m").write_text("#undef NDEBUG\n#include <assert.h>\n" + code)
            subprocess.run(["xcrun", "clang", "-fobjc-arc", "-w", f"-I{ROOT}", Path(t, "k.m"), *more, "-o", f"{t}/k"], check=True)
            run = subprocess.run([f"{t}/k"], capture_output=True, text=True, timeout=30)
            self.assertEqual((run.returncode, run.stdout), (0, "ok\n"), run.stdout + run.stderr[-2000:])

    def test_the_layout_is_that_of_a_mac(self):
        # SDL and other engines ask UCKeyTranslate which key is which: 0x7f for Backspace made it Delete
        self.run_it("""
#import <Carbon/Carbon.h>
#import <Foundation/Foundation.h>
#import "macios/kit/Keys.h"
int main(void) { @autoreleasepool {
    NSArray *l = CFBridgingRelease(TISCreateInputSourceList((__bridge CFDictionaryRef)@{(__bridge id)kTISPropertyInputSourceID: @"com.apple.keylayout.US"}, true));
    assert(kit_layout(51, NO) == 8 && kit_layout(117, NO) == 0x7f && [kit_text(51, @"") isEqual:@"\\x7f"]);
    const UCKeyboardLayout *d = l.count ? (const void *)CFDataGetBytePtr(TISGetInputSourceProperty((__bridge TISInputSourceRef)l[0], kTISPropertyUnicodeKeyLayoutData)) : 0;
    int bad = 0;
    for (int k = 0; d && k < 128; k++) for (int shift = 0; shift < 2; shift++) {
        UInt32 dead = 0; UniCharCount n = 0; UniChar s[8] = {0};
        UCKeyTranslate(d, k, kUCKeyActionDown, shift ? 2 : 0, 40, kUCKeyTranslateNoDeadKeysMask, &dead, 8, &n, s);
        if (kit_layout(k, shift) != (n ? s[0] : 0)) { bad++; printf("key %d shift %d: %x, a Mac %x\\n", k, shift, kit_layout(k, shift), n ? s[0] : 0); }
    }
    BOOL shift; assert(kit_key_of(@"é", &shift) == 10 && !shift && kit_key_of(@"A", &shift) == 0 && shift);
    if (!bad) puts("ok");
} }
""", ROOT / "macios/kit/Keys.m", "-framework", "Carbon", "-framework", "Foundation")

    def test_every_key_on_all_paths(self):
        w32, w64, deck = ((ROOT / f).read_text() for f in ("ios/user32_uikit.m", "w64/user32.m", "ios/TouchDeck.m"))
        code = between(w32, "static bool hidToWin(", "static uint32_t sendKey(") + between(w32, "static uint32_t typedWith(", "/* A key that stays down")
        code += between(w64, "static const uint16_t km[128][2]", "\n") + "\n" + between(w64, "static int hid_to_mac(", '#include "../runtime/key_repeat.h"')
        keys = [int(x, 0) if x[0] != "'" else ord(x[1]) for x in re.findall(r"\{\"[^{}]*?,((?:0x[0-9a-f]+)|\d+|'.')\}", between(deck, "static const Key keys[]", "\n};"))]
        self.assertGreater(len(keys), 95)
        sdk = subprocess.run(["xcrun", "--show-sdk-path"], capture_output=True, text=True, check=True).stdout.strip()
        self.run_it("""
#import <UIKit/UIKit.h>
#import "macios/kit/Keys.h"
""" + code + "static const int deck[] = {" + ",".join(map(str, keys)) + """};
int main(void) { @autoreleasepool {
    int bad = 0;
    for (int hid = 4; hid <= 0xe6; hid++) {
        if ((hid > 0x65 && hid < 0xe0) || hid == 0xe3) continue;       // Command is the system's in a Windows game
        uint8_t vk = 0, scan = 0; BOOL w32 = hidToWin(hid, &vk, &scan); int m = hid_to_mac(hid), kit = kit_key(hid);
        int v64 = m < 0 ? 0 : km[m][0], s64 = m < 0 ? 0 : (km[m][1] & 0xff) | (km[m][1] > 0xff ? 0x80 : 0);
        if (v64 >= 0xa0 && v64 <= 0xa5) v64 = 0x10 + (v64 - 0xa0) / 2;      // Shift and its like: 32-bit keeps the side in the scan code
        if (hid == 0x48) s64 |= 0x80;                                       // Pause, which DirectInput tells from Num Lock
        if (!w32 || m < 0 || m != kit || v64 != vk || s64 != scan) { bad++; printf("usage %x: 32-bit %x %x, 64-bit %x %x, Mac key %d and %d\\n", hid, vk, scan, v64, s64, m, kit); }
    }
    for (int i = 0; i < sizeof deck / sizeof *deck; i++) {
        int vk = deck[i], in64 = vk == 0x10d, in32 = vk == 0x10d || vk == 0x5b || (vk >= 0xa0 && vk <= 0xa5);
        for (int k = 0; k < 128; k++) in64 |= km[k][0] == vk;
        for (int hid = 4; hid <= 0xe6; hid++) { uint8_t v = 0, s = 0; in32 |= hidToWin(hid, &v, &s) && v == vk; }
        if (!in64 || !in32 || kit_key_windows(vk) < 0) { bad++; printf("on-screen key %x: 32-bit %d, 64-bit %d, Mac %d\\n", vk, in32, in64, kit_key_windows(vk)); }
    }
    // the character that comes with a real key in a 32-bit game
    assert(typedWith(8, @"\\b", 0) == 8 && typedWith(13, @"\\r", 0) == 13 && typedWith(9, @"\\t", 0) == 9 && typedWith(27, @"UIKeyInputEscape", 0) == 27);
    assert(typedWith('A', @"a", 0) == 'a' && typedWith('E', @"é", 0) == 0xe9 && typedWith('C', @"c", 1) == 3 && typedWith(0x65, @"5", 0) == '5');
    assert(!typedWith(0x25, @"UIKeyInputLeftArrow", 0) && !typedWith(0x2e, @"\\x7f", 0) && !typedWith(0x70, @"\\uf704", 0) && !typedWith(0x10, @"", 0));
    if (!bad) puts("ok");
} }
""", ROOT / "macios/kit/Keys.m", "-target", "arm64-apple-ios17.0-macabi", "-isysroot", sdk, "-iframework", f"{sdk}/System/iOSSupport/System/Library/Frameworks",
                    "-framework", "UIKit", "-framework", "Foundation")

    def test_a_held_key_comes_again(self):
        self.run_it("""
#import <Foundation/Foundation.h>
#include "runtime/key_repeat.h"
static int a, b, down;
static void run(double s) { CFRunLoopRunInMode(kCFRunLoopDefaultMode, s, false); }
int main(void) {
    int (^A)(void) = ^{ a++; return down; }, (^B)(void) = ^{ b++; return down; };
    down = 1; key_repeats(1, 1, 0, A); run(.2); assert(!a);                    // a tap types once
    key_repeats(1, 0, 0, 0); run(.5); assert(!a);
    key_repeats(1, 1, 0, A); run(.8); assert(a > 3 && a < 14);
    key_repeats(9, 1, 1, B); run(.2); assert(!b); int n = a; run(.2); assert(a > n);    // Shift does not come again, nor stop it
    key_repeats(2, 1, 0, B); n = a; run(.8); assert(a == n && b > 3);          // the last key pressed
    key_repeats(1, 0, 0, 0); n = b; run(.2); assert(b > n);                    // another key goes up
    down = 0; run(.1); n = b; run(.2); assert(b == n);                         // its key is up: no more
    puts("ok"); }
""", "-framework", "Foundation")


if __name__ == "__main__":
    unittest.main()
