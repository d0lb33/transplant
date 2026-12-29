// What a game asks for with every frame, and when the Mac's window follows (ios/MacAsks.h).
#undef NDEBUG
#include <assert.h>
#include <stdio.h>
#include "../../ios/MacAsks.h"
/* 60 frames a second from t for `s` seconds: how often it was news */
static int play(DaisyAsks *a, int full, double *t, double s) { int n = 0; for (double e = *t + s; *t < e; *t += 1. / 60) n += daisy_asks(a, full, *t); return n; }
int main(void) {
    double t = 100; DaisyAsks a = {0};
    assert(play(&a, 1, &t, 2) == 1 && a.settled == 1);                                  // full screen from the start: once
    assert(play(&a, 0, &t, .3) == 0 && play(&a, 1, &t, 2) == 0 && a.settled == 1);      // some frames without it, while it changes its mode
    assert(play(&a, 0, &t, 2) == 1 && play(&a, 1, &t, 2) == 1 && play(&a, 1, &t, 60) == 0);
    DaisyAsks b = {0}; t = 0;                                                           // a window first, and its full screen after three seconds
    assert(play(&b, 0, &t, 3) == 0 && play(&b, 1, &t, 1) == 1 && b.settled == 1);
    DaisyAsks c = {0}; t = 0; assert(play(&c, 0, &t, 4) == 0 && play(&c, 0, &t, 2) == 1 && c.settled == 0);
    assert(daisy_asks_follow(-1, 1) && !daisy_asks_follow(-1, 0));                      // never played before
    assert(!daisy_asks_follow(1, 1) && !daisy_asks_follow(0, 0));                       // the same as last time: what the person did since stands
    assert(daisy_asks_follow(0, 1) && daisy_asks_follow(1, 0));
    assert(daisy_asks_wide(750, 32, 1800, 1130) == 1144 && daisy_asks_wide(20, 32, 1800, 1130) == 0 && daisy_asks_wide(750, 32, 0, 0) == 0);
    puts("ok"); return 0; }
