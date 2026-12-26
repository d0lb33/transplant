/* Loaded into the app in a simulator before anything of the app runs: takes every address but as many as an iPhone app has
   (6 GB from a multiple of 4 GB), at the place w64/a64glue.c uses in a simulator, and what is free of 0x140000000-0x180000000,
   where a program that cannot move has to be. FEW_LESS=<MB>: the app's own room is that much
   smaller. library.sh with FEW=1 uses it. */
#include "../../w64/vm_free.h"
#include <stdlib.h>
#include <mach/mach.h>
__attribute__((constructor)) static void few(void) {
    (void)vmf_both;
    uint64_t lo = 0x10000000000ull, hi = 0x10180000000ull; static vmf_map m;
    for (int again = 0; again < 60; again++) {
        int took = 0; vmf_scan(&m, 0x100000000ull, 16 << 20, 0);
        for (int i = 0; i < m.n; i++) for (uint64_t a = m.r[i].a; a < m.r[i].e; ) {
            uint64_t e = m.r[i].e; if (a >= lo && a < hi) { a = hi; continue; } if (a >= 0x140000000 && a < 0x180000000) { a = 0x180000000; continue; } if (a < 0x140000000 && e > 0x140000000) e = 0x140000000; if (a < lo && e > lo) e = lo;
            if (e - a > 1ull << 40) e = a + (1ull << 40);
            vm_address_t at = a; if (vm_allocate(mach_task_self(), &at, e - a, VM_FLAGS_FIXED) == KERN_SUCCESS) took = 1; a = e;
        }
        if (!took) break;
    }
    if (getenv("FEW_LESS")) { vm_address_t at = 0x100a4000000ull; vm_allocate(mach_task_self(), &at, (vm_size_t)strtoull(getenv("FEW_LESS"), 0, 0) << 20, VM_FLAGS_FIXED); }
    static char t[4096]; vmf_scan(&m, 0x100000000ull, 16 << 20, 0); vmf_text(t, sizeof t, &m, " "); fprintf(stderr, "few: free %s\n", t);
}
