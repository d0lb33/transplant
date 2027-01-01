/* A thread that gives its turn away again and again waits for another one: an engine's job system does it until the last
   job is done. Windows counts on that being cheap. Here each turn is a call into the system, and the core stays at full
   speed for nothing, which on a phone is power that the thread it waits for does not get.

   The first YIELD_LONG of such a wait are as before, so a short one ends as soon as it did. After that the thread rests
   for YIELD_REST between two looks. Work of YIELD_GAP between two turns means that it does something else, and the wait
   begins anew. A system that wakes the thread late three times running gets no rests for two seconds, as in
   arm64/spin.h. PE2_SPIN_REST=0 turns this off too. Used by SwitchToThread and Sleep(0) in both runtimes. */
#pragma once
#include <TargetConditionals.h>
#include <mach/mach_time.h>
#include <sched.h>
#include <stdint.h>
#include <stdlib.h>
#ifndef YIELD_RESTS
#define YIELD_RESTS TARGET_OS_IPHONE
#endif
enum { YIELD_LONG = 50000, YIELD_REST = 50000, YIELD_GAP = 20000, YIELD_LATE = 1000000 };   /* ns */
static int yield_turn(void) {                                       /* 1: it rested */
    static _Atomic int rests = -1; static mach_timebase_info_data_t tb;
    static __thread uint64_t began, last, none_before; static __thread int strikes;
    if (rests < 0) { const char *e = getenv("PE2_SPIN_REST"); mach_timebase_info(&tb); rests = e ? atoi(e) != 0 : YIELD_RESTS; }
    if (!rests) { sched_yield(); return 0; }
#define YIELD_NS() (mach_absolute_time() * tb.numer / tb.denom)
    uint64_t now = YIELD_NS();
    if (now - last > YIELD_GAP) began = now;
    if (now - began < YIELD_LONG || now < none_before) { sched_yield(); last = YIELD_NS(); return 0; }
    mach_wait_until(mach_absolute_time() + (uint64_t)YIELD_REST * tb.denom / tb.numer);
    last = YIELD_NS();
    if (last - now < YIELD_REST + YIELD_LATE) strikes = 0; else if (++strikes == 3) { strikes = 0; none_before = last + 2000000000ull; }
    return 1;
#undef YIELD_NS
}
