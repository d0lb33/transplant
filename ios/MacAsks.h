#pragma once
/* What a game asks for, from what it says with every frame. No UIKit, so that a test can use it (tests/ios/test_mac_window.py). */
#include <stdint.h>
typedef struct { int now, settled, heard; double since, first; } DaisyAsks;
/* Returns 1 when `full` is news: it held for half a second, since a game that changes its mode takes its window apart for some frames. A game that starts
   in a window and only then takes its full screen has five seconds for that. t: seconds. Before the first call the struct is all zero. */
static inline int daisy_asks(DaisyAsks *a, int full, double t) {
    full = !!full;
    if (!a->heard) { a->heard = 1; a->now = full; a->settled = -1; a->since = a->first = t; return 0; }
    if (a->now != full) { a->now = full; a->since = t; return 0; }
    if (a->settled == full || t - a->since < .5 || (a->settled < 0 && !full && t - a->first < 5)) return 0;
    a->settled = full; return 1;
}
/* Whether the window has to follow. before: what the game asked for when it was last played, or -1. A setting that is the same as then is not news: the person may
   have left full screen with the green button since. */
static inline int daisy_asks_follow(int before, int full) { return before < 0 ? full : before != full; }
/* How wide a window is whose game area, below a title bar, has the shape of the whole screen. */
static inline double daisy_asks_wide(double high, double bar, double w, double h) { return high > bar && w > 0 && h > 0 ? (double)(int64_t)((high - bar) * w / h + .5) : 0; }
