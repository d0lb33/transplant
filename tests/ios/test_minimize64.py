"""On the Mac a 64-bit program can minimize a window with no frame, and is told when it is minimized and when it is back."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]


class Minimize(unittest.TestCase):
    def test_a_window_without_a_frame(self):
        text = (HERE / "w64/user32.m").read_text()
        told = text[text.index("- (void)windowDidMiniaturize:"):text.index("- (void)windowDidMove:")]
        ask = re.search(r"^static void minimize\(.*$", (HERE / "w64/win.h").read_text(), re.M).group(0)
        with tempfile.TemporaryDirectory() as t:
            Path(t, "m.m").write_text("""#import <AppKit/AppKit.h>
typedef struct { NSWindow *win; } w64win;
static int n; static uint64_t wp[8]; static int64_t lp[8];
static void post(w64win *w, uint32_t m, uint64_t a, int64_t b) { if (m == 5 && n < 8) { wp[n] = a; lp[n++] = b; } }
static CGFloat w64_backing_scale(void) { return 1; }
""" + ask + """
@interface D : NSObject <NSWindowDelegate> { @public w64win *w; } @end
@implementation D
""" + told + """@end
static void until(int k) { for (int i = 0; i < 100 && n < k; i++) @autoreleasepool {
    NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:.05] inMode:NSDefaultRunLoopMode dequeue:YES]; if (e) [NSApp sendEvent:e]; } }
int main(void) { @autoreleasepool {
    [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular]; [NSApp finishLaunching];
    static w64win w; D *d = [D new]; d->w = &w;
    w.win = [[NSWindow alloc] initWithContentRect:NSMakeRect(80, 80, 200, 120) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    w.win.delegate = d; [w.win orderFront:nil];
    minimize(w.win); until(1);
    if (n != 1 || wp[0] != 1 || !w.win.miniaturized) { printf("not minimized: %d messages\\n", n); return 1; }
    [w.win deminiaturize:nil]; until(2);
    if (n != 2 || wp[1] != 0 || lp[1] != (120 << 16 | 200)) { printf("not told it is back: %d\\n", n); return 1; }
    puts("passed"); } return 0; }
""")
            subprocess.run(["clang", "-w", "-framework", "AppKit", f"{t}/m.m", "-o", f"{t}/m"], check=True)
            r = subprocess.run([f"{t}/m"], capture_output=True, text=True, timeout=30)
            self.assertIn("passed", r.stdout, r.stderr)

    def test_a_new_size_does_not_restore_it(self):
        """SDL gives its window another size as it is minimized. WM_SIZE must go on saying minimized, or the real return is missed."""
        text = (HERE / "w64/win.h").read_text()
        iconic = re.search(r"^static int iconic\(w64win \*w\) \{ return !w->parent.*$", text, re.M).group(0)
        client = re.search(r"^U\(GetClientRect,.*$", text, re.M).group(0)
        changed = re.findall(r"^    case 0x47: \{ int32_t f = I32.*$", text, re.M)[1]
        with tempfile.TemporaryDirectory() as t:
            Path(t, "s.m").write_text("""#import <Foundation/Foundation.h>
@interface Win : NSObject @property BOOL miniaturized; @end @implementation Win @end
typedef struct w64win { struct w64win *parent; Win *win; int rx, ry, rw, rh, lcw, lch, lcset; } w64win; typedef struct { int w, h; } fwin; static int g_desk;
#define U(n, r, ...) static r n(__VA_ARGS__)
#define I32(p, o) (*(int32_t *)((char *)(p) + (o)))
static fwin *FWL(void *h) { return 0; } static w64win *W(void *h) { return h; } static NSSize w64_screen(void) { return NSMakeSize(1800, 1169); }
static void csize(w64win *w, int *cw, int *ch) { *cw = w->rw; *ch = w->rh; }
static uint64_t kind; static int64_t size; static void wsend(w64win *w, uint32_t m, uint64_t a, int64_t b) { if (m == 5) kind = a, size = b; }
""" + iconic + "\n" + client + """
static int64_t def(w64win *w, uint32_t m, int64_t lp) { switch (m) {
""" + changed + """
    } return 0; }
int main(void) {
    w64win w = {.win = [Win new], .rw = 1280, .rh = 720}; char pos[40] = {0}; int32_t r[4];
    w.win.miniaturized = YES; def(&w, 0x47, (int64_t)pos); GetClientRect(&w, r);
    if (kind != 1 || size || r[2] || r[3]) { printf("minimized: WM_SIZE %llu, client %dx%d\\n", kind, r[2], r[3]); return 1; }
    w.win.miniaturized = NO; def(&w, 0x47, (int64_t)pos); GetClientRect(&w, r);
    if (kind || size != (720ll << 16 | 1280) || r[2] != 1280 || r[3] != 720) { printf("back: WM_SIZE %llu, client %dx%d\\n", kind, r[2], r[3]); return 1; }
    puts("passed"); return 0; }
""")
            subprocess.run(["clang", "-w", "-framework", "Foundation", f"{t}/s.m", "-o", f"{t}/s"], check=True)
            r = subprocess.run([f"{t}/s"], capture_output=True, text=True, timeout=30)
            self.assertIn("passed", r.stdout, r.stderr)


if __name__ == "__main__":
    unittest.main()
