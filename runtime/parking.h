/* How threads of a program sleep until another one wakes them. Each sleeping thread has a semaphore of its own, so a wake
   reaches the threads it is for and no others. An engine with a job system does this tens of thousands of times a
   second: with one condition for all, a quarter of the processor time of Satisfactory went into threads that woke, found
   nothing for them, and slept again. Used by w64/k32.c (events, semaphores, mutexes) and by WaitOnAddress in both runtimes. */
#pragma once
#include <dispatch/dispatch.h>
#include <os/lock.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#ifndef PARK_LOOK
#define PARK_LOOK 100000000u        /* ns. A thread that nobody wakes looks again after this long. Tests make it long, to find a wake that is lost */
#endif
/* woken is under the lock of the list that the sleeper is in. Who sets it posts sem once, after letting go of the lock.
   A sleeper is never freed, only used again: a late post finds it alive. */
typedef struct sleeper { dispatch_semaphore_t sem; struct sleeper *next; int woken; } sleeper;
static os_unfair_lock g_park_l = OS_UNFAIR_LOCK_INIT; static sleeper *g_park;
static sleeper *park_take(void) {
    os_unfair_lock_lock(&g_park_l); sleeper *s = g_park; if (s) g_park = s->next; os_unfair_lock_unlock(&g_park_l);
    if (!s) while (!(s = calloc(1, sizeof *s)) || !(s->sem = dispatch_semaphore_create(0))) { free(s); usleep(1000); }
    s->next = 0; return s; }
/* Not in a list any more, and without its lock. A post that is still on its way is waited for. */
static void park_give(sleeper *s) {
    if (s->woken) { dispatch_semaphore_wait(s->sem, DISPATCH_TIME_FOREVER); s->woken = 0; }
    os_unfair_lock_lock(&g_park_l); s->next = g_park; g_park = s; os_unfair_lock_unlock(&g_park_l); }
static int park_nap(sleeper *s, uint64_t ns) { return !dispatch_semaphore_wait(s->sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)ns)); }    /* 1: posted */
/* With the lock: puts s on the list of those to post. Without it: posts them. */
static void park_pick(sleeper *s, sleeper **hit) { if (!s->woken) { s->woken = 1; s->next = *hit; *hit = s; } }
static void park_post(sleeper *hit) { while (hit) { sleeper *n = hit->next; dispatch_semaphore_signal(hit->sem); hit = n; } }

/* WaitOnAddress. The one who wakes has changed the value before it takes the lock, so a thread that finds the old value
   under the lock is in the list by then. */
typedef struct addr_wait { const void *at; sleeper *who; struct addr_wait *next; } addr_wait;
static struct { os_unfair_lock l; addr_wait *first; } g_addr[256];
static unsigned addr_slot(const void *a) { return (unsigned)(((uint64_t)a >> 2) * 0x9e3779b97f4a7c15ull >> 56); }
static int addr_sleep(const void *a, const void *was, size_t n, uint32_t ms) {      /* 0: the time is over */
    if (memcmp(a, was, n)) return 1;
    if (!ms) return 0;
    uint64_t end = ms == ~0u ? ~0ull : clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + ms * 1000000ull; unsigned i = addr_slot(a);
    addr_wait me = {a, park_take(), 0}; int r = -1; os_unfair_lock_lock(&g_addr[i].l);
    if (memcmp(a, was, n)) r = 1; else { addr_wait **p = &g_addr[i].first; while (*p) p = &(*p)->next; *p = &me; }
    while (r < 0) {
        os_unfair_lock_unlock(&g_addr[i].l);
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), d = end > now ? end - now : 0; if (d > PARK_LOOK) d = PARK_LOOK;
        int woken = d && park_nap(me.who, d);
        os_unfair_lock_lock(&g_addr[i].l);
        if (woken) me.who->woken = 0;
        if (woken || me.who->woken || memcmp(a, was, n)) r = 1; else if (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) >= end) r = 0;
        if (r >= 0) { addr_wait **p = &g_addr[i].first; while (*p != &me) p = &(*p)->next; *p = me.next; } }
    os_unfair_lock_unlock(&g_addr[i].l); park_give(me.who); return r; }
static void addr_wake(const void *a, int all) {
    unsigned i = addr_slot(a); sleeper *hit = 0; os_unfair_lock_lock(&g_addr[i].l);
    for (addr_wait *w = g_addr[i].first; w; w = w->next) if (w->at == a && !w->who->woken) { park_pick(w->who, &hit); if (!all) break; }
    os_unfair_lock_unlock(&g_addr[i].l); park_post(hit); }
