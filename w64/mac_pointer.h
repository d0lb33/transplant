/* The pointer of a 64-bit program in a Mac Catalyst app (w64/user32.m). macOS does not lock it for an app in a window, so
   the app holds it itself, as ios/CatalystMouse.inc does for 32-bit programs: still, over the game (mac_place.h), and apart
   from the mouse, whose movement AppKit's events have. Control+Command frees it, and a click on the game gives it back.
   Everything here is on the main thread. */
#import <objc/message.h>
#include "mac_place.h"
static BOOL g_held, g_freed;
static id mac_app(void) { return [NSClassFromString(@"NSApplication") valueForKey:@"sharedApplication"]; }
static int pointer_locked(void) { return g_held; }
static int pointer_freed(void) { return g_freed; }      /* Control+Command: the mouse is the person's, and the game's camera stands still */
static BOOL mac_ours(void) { return !g_freed && [[mac_app() valueForKey:@"isActive"] boolValue] && w64_ios_host_view().window.isKeyWindow; }
/* the Mac's pointer goes where the program has its own */
static void mac_back(void) {
    views_forget();
    if (!mac_ours() || daisy_covered() || sheet_up()) return;
    CGPoint p; UIView *v = game_view(&p); if (v) mac_put(v, p); }
/* SetCursorPos, from any thread. While the mouse is held the place counts once it is let go. */
static void mac_set(double x, double y) {
    static _Atomic int last; int n = ++last;
    dispatch_async(dispatch_get_main_queue(), ^{ if (n != last || g_held) return; g_mx = x; g_my = y; mac_back(); }); }
static void mac_hold(void) {
    if (!g_mouse_lock) g_freed = NO;      /* the program let go of it too */
    BOOL want = w64_ios_wants_lock() && mac_ours();
    if (want == g_held) return;
    if (want && !mac_take(game_view(NULL))) return;
    if (!want) mac_back();                /* while it is still hidden */
    if (CGAssociateMouseAndMouseCursorPosition(!want) != kCGErrorSuccess && want) return;
    g_held = want;
    if (getenv("PE2_TRACE_MOUSE")) fprintf(stderr, "mouse: held=%d raw=%d hidden=%d freed=%d\n", g_held, g_raw & 1, g_hide || g_nocurs, g_freed);
    ((void (*)(id, SEL))objc_msgSend)(NSClassFromString(@"NSCursor"), NSSelectorFromString(want ? @"hide" : @"unhide"));   /* AppKit counts these, so one for one */
    if (!want) buttons_up(7); }
/* A button that the program was told is down, while the Mac says it is not, is let go. AppKit keeps some releases to itself: a click on the
   title bar that brings the app back is tracked until its end without the monitor, and the game went on firing. Two looks in a row, so that
   a release that is on its way comes by its own path, with its place. */
static void mac_watch(void) {
    static BOOL looks; static int up; if (looks || (!g_gcdown && !views_pressed(0))) return; looks = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ looks = NO;
        int now = [[(id)NSClassFromString(@"NSEvent") valueForKey:@"pressedMouseButtons"] intValue], gone = ~now & 7, sure = gone & up; up = gone;
        buttons_up(sure); if (sure == 7) views_pressed(1); if (g_gcdown || views_pressed(0)) mac_watch(); else up = 0; }); }
static void mac_free(BOOL on) { if (g_freed == on || (on && !g_held)) return; g_freed = on; pointer_apply(); if (on) [NSNotificationCenter.defaultCenter postNotificationName:@"DaisyMouseFreed" object:nil]; }
/* Control and Command together, let go with no other key between */
static void mac_chord(BOOL both, BOOL other) { static BOOL held, alone; if (other) { alone = NO; return; } if (both) { if (!held) held = alone = YES; return; } BOOL now = alone; held = alone = NO; if (now) mac_free(!g_freed); }
static id mac_event(id e) {
    int t = [[e valueForKey:@"type"] intValue];
    if (t == 10 || t == 12) { unsigned long k = [[e valueForKey:@"modifierFlags"] unsignedLongValue]; BOOL ctl = k >> 18 & 1, cmd = k >> 20 & 1;
        if (t == 12) { mac_chord(ctl && cmd, NO); return e; }
        mac_chord(NO, YES);
        if (!cmd || ctl || (k >> 17 & 1) || (k >> 19 & 1) || ![[e valueForKey:@"charactersIgnoringModifiers"] isEqual:@","]) return e;
        if (![[e valueForKey:@"isARepeat"] boolValue]) [NSNotificationCenter.defaultCenter postNotificationName:@"DaisyOpenSettings" object:nil];
        return nil; }
    BOOL moved = t == 5 || t == 6 || t == 7 || t == 27, first = moved && mac_first([[e valueForKey:@"timestamp"] doubleValue]);
    if (!g_held) return e;
    int b = t == 1 || t == 2 ? 0 : t == 3 || t == 4 ? 1 : (t == 25 || t == 26) && [[e valueForKey:@"buttonNumber"] intValue] == 2 ? 2 : -1, down = t == 1 || t == 3 || t == 25;
    if (b >= 0) { w64win *w = input_window(); if (w && down != (g_gcdown >> b & 1)) { g_gcdown ^= 1 << b; pointer_button(w, b, down, 0); } mac_watch(); return e; }
    if (moved && !first) pointer_turn([[e valueForKey:@"deltaX"] doubleValue], [[e valueForKey:@"deltaY"] doubleValue]);
    return e; }
static void mac_start(void) {
    static int once; if (once++) return;
    unsigned long long what = 1ull << 1 | 1ull << 2 | 1ull << 3 | 1ull << 4 | 1ull << 5 | 1ull << 6 | 1ull << 7 | 1ull << 10 | 1ull << 12 | 1ull << 25 | 1ull << 26 | 1ull << 27;
    ((id (*)(id, SEL, unsigned long long, id))objc_msgSend)(NSClassFromString(@"NSEvent"), NSSelectorFromString(@"addLocalMonitorForEventsMatchingMask:handler:"), what, ^id(id e) { return mac_event(e); });
    for (NSString *n in @[@"DaisyCovered", @"NSApplicationDidBecomeActiveNotification", @"NSApplicationDidResignActiveNotification", UIWindowDidBecomeKeyNotification, UIWindowDidResignKeyNotification])
        [NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *x) { mac_hold(); }]; }
