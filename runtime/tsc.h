/* The processor's time stamp counter (rdtsc) of 64-bit programs: 3 GHz. Programs wait a set number of ticks (Unreal's worker
   threads do before they sleep) and expect 2 to 5 GHz of it. With the bare 24 MHz of Apple's counter such a wait lasts over
   100 times too long, on every idle thread. */
#pragma once
#include <mach/mach_time.h>
#include <stdint.h>
static inline uint64_t tsc_3ghz(void) {
    static mach_timebase_info_data_t tb; mach_timebase_info_data_t b = tb; if (!b.denom) { mach_timebase_info(&b); tb = b; }
    return (uint64_t)((unsigned __int128)mach_absolute_time() * 3 * b.numer / b.denom); }
