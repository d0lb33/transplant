/* A key that is held comes again, as Windows and macOS send it: after a wait, then about 30 times a second, and only the one pressed
 * last. UIKit tells of a press once. For ios/user32_uikit.m, w64/user32.m and macios/kit/App.m; main thread. */
#pragma once
#include <dispatch/dispatch.h>
enum { REPEAT_WAIT = 450, REPEAT_EVERY = 33 };                  /* milliseconds */
static unsigned repeat_run; static int repeat_code = -1;
static void repeat_after(int ms, unsigned run, int (^again)(void)) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)ms * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (run == repeat_run && again()) repeat_after(REPEAT_EVERY, run, again); });
}
/* side: Shift and its like. They do not come again, and do not stop another key. again: 0 when the key is no longer down. */
static void key_repeats(int code, int down, int side, int (^again)(void)) {
    if (down ? side : code != repeat_code) return;
    repeat_run++; repeat_code = down ? code : -1;
    if (down) repeat_after(REPEAT_WAIT, repeat_run, again);
}
