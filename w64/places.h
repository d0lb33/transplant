/* The addresses of 64-bit games in the app that holds many. It learns which game it runs long after it has started, so until
   then it holds every address that a build puts modules at (tools/build_ios.py bases64), and that a program which cannot move
   has. Held addresses cost no memory. On an iPhone that is nearly all that is free, so a game's own library (its translated
   code, 90 MB and more) is loaded and signed in a part that is given back for it: places_open, then places_close. */
#pragma once
#include "vm_free.h"
#include <pthread.h>
#define PLACES_PAGE(n) (((uint64_t)(n) + 0x3fff) & ~0x3fffull)
static vmf_range g_held[2 * VMF_MAX]; static int g_nheld;
static vmf_range g_window;   /* a 32-bit game's, below */
static int g_lent;           /* the window is free while a library is loaded */
static vmf_range g_open; static pthread_mutex_t g_places = PTHREAD_MUTEX_INITIALIZER;

/* What is already allocated is held from now on. Neighbours become one: a module has to lie in a single one. */
static void places_hold(vmf_range r) {
    for (int k = 0; k < g_nheld; ) {
        if (g_held[k].e == r.a) r.a = g_held[k].a; else if (g_held[k].a == r.e) r.e = g_held[k].e; else { k++; continue; }
        g_held[k] = g_held[--g_nheld]; k = 0;
    }
    g_held[g_nheld++] = r;
}
/* A 32-bit game needs the first `least` bytes behind a multiple of 4 GB, and the rest of those 4 GB only if it is free. An
   iPhone has one such place. With the other addresses held, the app's own memory went there, and the longer the app was open,
   or the larger a game it had added, the surer the next 32-bit game found none ("cannot map the 4 GB guest window"). So it is
   taken first of all. The game gets it as it is (runtime/arm64/glue.c); for a 64-bit game it goes with the rest. Not all 4 GB:
   the app needs that room, and without it iOS ended the app while it started. */
static void places_window(uint64_t least) {
    for (uint64_t at = 1ull << 32; at <= 512ull << 32 && !g_window.e; at += 1ull << 32) {
        vm_address_t a = (vm_address_t)at;
        if (vm_allocate(mach_task_self(), &a, (vm_size_t)least, VM_FLAGS_FIXED) == KERN_SUCCESS) g_window = (vmf_range){at, at + least};
    }
}
/* Takes what is free in [a, e). */
static void places_take(uint64_t a, uint64_t e, uint64_t least) {
    static vmf_map now; vmf_scan(&now, a, least, 0);
    for (int i = 0; i < now.n && now.r[i].a < e; i++) {
        vmf_range r = {now.r[i].a, now.r[i].e < e ? now.r[i].e : e}; vm_address_t at = (vm_address_t)r.a;
        if (g_nheld >= 2 * VMF_MAX - 1 || vm_allocate(mach_task_self(), &at, (vm_size_t)(r.e - r.a), VM_FLAGS_FIXED) != KERN_SUCCESS) continue;
        places_hold(r);
    }
}
/* Gives [a, e) back for good, as far as it is held. */
static void places_leave(uint64_t a, uint64_t e) {
    pthread_mutex_lock(&g_places);
    for (int k = 0; k < g_nheld; k++) {
        vmf_range r = g_held[k]; uint64_t from = r.a > a ? r.a : a, to = r.e < e ? r.e : e;
        if (from >= to || g_nheld >= 2 * VMF_MAX - 1 || vm_deallocate(mach_task_self(), (vm_address_t)from, (vm_size_t)(to - from)) != KERN_SUCCESS) continue;
        g_held[k--] = g_held[--g_nheld];
        if (from > r.a) g_held[g_nheld++] = (vmf_range){r.a, from};
        if (to < r.e) g_held[g_nheld++] = (vmf_range){to, r.e};
    }
    pthread_mutex_unlock(&g_places);
}
/* Gives back room for `bytes`, at `best` if that is held: above the only 4 GB window a 32-bit game can have on an iPhone, and
   below the modules, which lie at the top. Without it, at the start of the largest part. 0: no part has as much. */
static int places_open(uint64_t bytes, uint64_t best) {
    pthread_mutex_lock(&g_places);
    uint64_t n = PLACES_PAGE(bytes), at = 0; int from = -1;
    for (int k = 0; k < g_nheld && !g_open.e; k++) {
        if (best >= g_held[k].a && best < g_held[k].e && g_held[k].e - best >= n) { from = k; at = best; break; }
        if (g_held[k].e - g_held[k].a >= n && (from < 0 || g_held[k].e - g_held[k].a > g_held[from].e - g_held[from].a)) from = k, at = g_held[k].a;
    }
    if (from >= 0 && vm_deallocate(mach_task_self(), (vm_address_t)at, (vm_size_t)n) == KERN_SUCCESS) {
        vmf_range r = g_held[from]; g_held[from] = g_held[--g_nheld]; g_open = (vmf_range){at, at + n};
        if (at > r.a) g_held[g_nheld++] = (vmf_range){r.a, at};
        if (at + n < r.e) g_held[g_nheld++] = (vmf_range){at + n, r.e};
    }
    int ok = g_open.e || !g_nheld;
    pthread_mutex_unlock(&g_places); return ok;
}
/* For a library of `size` bytes: the system maps the file as a whole, and then its parts where they stay. Mostly both fit in one
   part. The code of a very large game does not (Satisfactory's is 1.4 GB), so the file gets the window of a 32-bit game, which
   is not needed: a 32-bit game has no such code. */
static void places_room(uint64_t size, uint64_t best) {
    if (places_open(2 * size + (64 << 20), best)) return;
    int ok = places_open(size + (32 << 20), best);
    pthread_mutex_lock(&g_places);
    if (g_window.e && !g_lent) g_lent = vm_deallocate(mach_task_self(), (vm_address_t)g_window.a, (vm_size_t)(g_window.e - g_window.a)) == KERN_SUCCESS;
    if (!ok) fprintf(stderr, "vm: no %llu MB to give back for a library\n", (unsigned long long)size >> 20);
    pthread_mutex_unlock(&g_places);
}
/* Holds again what is left of it. */
static void places_close(void) {
    pthread_mutex_lock(&g_places);
    if (g_open.e) places_take(g_open.a, g_open.e, 0x4000);
    g_open = (vmf_range){0, 0};
    if (g_lent) {
        vm_address_t a = (vm_address_t)g_window.a;
        if (vm_allocate(mach_task_self(), &a, (vm_size_t)(g_window.e - g_window.a), VM_FLAGS_FIXED) != KERN_SUCCESS) {   /* something stayed in it */
            places_take(g_window.a, g_window.e, 0x4000); g_window = (vmf_range){0, 0}; }
        g_lent = 0;
    }
    pthread_mutex_unlock(&g_places);
}
