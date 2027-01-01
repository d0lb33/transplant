/* An iPhone's addresses for a game that runs on a Mac (W64_PHONE=1). A Mac has 128 TB of them, so a game that asks for too many fails only
   on the device. Here every free address is taken before the game starts, but for those that are free for an app on an iPhone (iOS 27, A20
   Pro: addresses end at 0x7180000000, and between 0x140000000 and 0x7000000000 the system keeps nearly all). The sum is about the same: a
   device has 800 MB more free at the low end, where a Mac app has the game's library, and its library and its allocator's blocks in the high part.
   The Mac's allocator looks upward from a place of its choice, high up, and has none if nothing is free there: 1 GB above all those places stays
   free for it, where the game's blocks never go (w64_addresses_end). The memory limit is that device's too, unless W64_MEMORY_MB says another.
   Included by a64glue.c. */
#pragma once
#include <mach/mach_vm.h>
#include <stdlib.h>
#include "disk_memory.h"
#include "vm_free.h"
#define PHONE_END 0x7180000000ull
static const vmf_range g_phone[] = {{0x100000000, 0x140000000}, {0x7000000000, PHONE_END}};
static char g_phonesaid[4600];
static int like_phone(const vmf_range *keep, int n) {   /* 0: something is free still that should not be */
    static vmf_map m; int ok = 1; uint64_t at = keep[0].a;
    for (int again = 0; again < 8; again++) {   /* the list holds so many parts */
        vmf_scan(&m, at, 0x4000, 0); if (!m.n) break;
        for (int i = 0; i < m.n; i++) for (uint64_t a = m.r[i].a, e = m.r[i].e; a < e;) {
            uint64_t stop = e, next = e; for (int k = 0; k < n; k++) if (keep[k].e > a && keep[k].a < stop) stop = keep[k].a > a ? keep[k].a : a, next = keep[k].e < e ? keep[k].e : e;
            mach_vm_address_t p = a; if (stop > a && mach_vm_map(mach_task_self(), &p, stop - a, 0, VM_FLAGS_FIXED | VM_MAKE_TAG(VMF_NOT_OURS), 0, 0, 0, VM_PROT_NONE, VM_PROT_NONE, VM_INHERIT_NONE)) ok = 0;
            a = next; }
        if (m.n < VMF_MAX) break;
        at = m.r[m.n - 1].e; }
    return ok; }
/* The log is not open that early, so what happened is told when the modules are mapped. */
static void like_phone_say(void) { fputs(g_phonesaid, stderr); g_phonesaid[0] = 0; }
static void like_phone_if_asked(void) {
    const char *e = getenv("W64_PHONE"); if (!e || !atoi(e)) return;
    static char t[4096];
    vmf_range keep[] = {g_phone[0], g_phone[1], {0x7fc0000000, 0x8000000000}};
    int ok = like_phone(keep, 3); w64_addresses_end = PHONE_END; snprintf(t, sizeof t, "%#llx", PHONE_END); setenv("W64_ADDRESSES_END", t, 1); setenv("W64_FEW", "1", 0); setenv("W64_MEMORY_MB", "3376", 0);
    static vmf_map m; vmf_scan(&m, g_phone[0].a, 16 << 20, 0); vmf_text(t, sizeof t, &m, "\n");
    snprintf(g_phonesaid, sizeof g_phonesaid, "vm: this Mac gives the game an iPhone's addresses%s and %s MB of memory (W64_PHONE). Free in parts of 16 MB and more:\n%s", ok ? "" : ", but not all others could be taken,", getenv("W64_MEMORY_MB"), t); }
