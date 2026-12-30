/* Slim reader/writer locks (SRWLOCK). The program's 8 bytes are 0 while the lock is free, as in Windows, and nothing is
   allocated. A thread that runs may take a free lock although others sleep for it. The C library's lock goes to the
   next sleeper instead, and all stand still until that one has woken up: 17 threads of Satisfactory that update one
   factory spent more than half of each frame that way. A sleeper that came too late a few times is given the lock. */
#pragma once
#include "../runtime/parking.h"
#include "../runtime/slow.h"

enum { SLIM_W = 1, SLIM_Q = 2, SLIM_K = 4, SLIM_R = 8 };    /* a writer has it; threads sleep for it; one of those is on its way; each reader counts SLIM_R */
#define SLIM_HELD(v) ((v) & ~(uint64_t)(SLIM_Q | SLIM_K))
#ifndef SLIM_LOOKS
#define SLIM_LOOKS 40       /* how often a thread looks before it sleeps */
#endif
#define SLIM_LATE 3         /* how often it may come too late */
/* Q is set, and taken away, only under the lock of the list. While the lock is free and Q is set, K is too, so somebody
   who sleeps for it is on the way. A sleeper is out of the list before it is woken. */
typedef struct slim_wait { uint64_t *at; sleeper *who; struct slim_wait *next; int ex, late, given; } slim_wait;
static struct { os_unfair_lock l; slim_wait *first; } g_slim[256];
static unsigned slim_slot(const void *a) { return (unsigned)(((uint64_t)a >> 3) * 0x9e3779b97f4a7c15ull >> 56); }

/* woken: this thread was on its way, so K goes, and a reader does not stand behind those that sleep */
static int slim_try(uint64_t *l, int ex, int woken) {
    uint64_t v = __atomic_load_n(l, __ATOMIC_RELAXED);
    while (!(ex ? SLIM_HELD(v) : v & SLIM_W || (v & SLIM_Q && !woken))) {
        uint64_t n = (ex ? v | SLIM_W : v + SLIM_R) & ~(uint64_t)(woken ? SLIM_K : 0);
        if (__atomic_compare_exchange_n(l, &v, n, 1, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) return 1; }
    return 0; }
static __attribute__((noinline)) void slim_wait_for(uint64_t *l, int ex) {
    slim_wait me = {l, 0, 0, ex, 0, 0}; int woken = 0; unsigned i = slim_slot(l);
    for (;;) {
        for (int k = 0; k < SLIM_LOOKS; k++) { if (slim_try(l, ex, woken)) goto have; for (int n = k < 5 ? 1 << k : 32; n; n--) __asm__ volatile("yield"); }
        if (!me.who) me.who = park_take();
        os_unfair_lock_lock(&g_slim[i].l);
        for (uint64_t v = __atomic_load_n(l, __ATOMIC_RELAXED);;) {
            if (slim_try(l, ex, woken)) { os_unfair_lock_unlock(&g_slim[i].l); goto have; }
            v = __atomic_load_n(l, __ATOMIC_RELAXED);
            if (ex ? !SLIM_HELD(v) : !(v & SLIM_W) && (woken || !(v & SLIM_Q))) continue;       /* it came free just now */
            if (__atomic_compare_exchange_n(l, &v, (v | SLIM_Q) & ~(uint64_t)(woken ? SLIM_K : 0), 0, __ATOMIC_RELAXED, __ATOMIC_RELAXED)) break; }
        slim_wait **p = &g_slim[i].first; if (!woken) while (*p) p = &(*p)->next;      /* who was woken for nothing is the next again */
        me.next = *p; *p = &me;
        os_unfair_lock_unlock(&g_slim[i].l);
        dispatch_semaphore_wait(me.who->sem, DISPATCH_TIME_FOREVER); me.who->woken = 0;
        if (me.given) goto have;
        woken = 1; me.late++; }
have:
    if (me.who) park_give(me.who); }
static void slim_lock(uint64_t *l, int ex) { if (!slim_try(l, ex, 0)) SLOW_LOCK(l, "a slim lock", slim_wait_for(l, ex)); slow_took(l); }
static int slim_take(uint64_t *l, int ex) { if (!slim_try(l, ex, 0)) return 0; slow_took(l); return 1; }

/* Lets go of a lock that threads sleep for: wakes the first, or all readers that stand together at the front */
static __attribute__((noinline)) void slim_wake(uint64_t *l, uint64_t mine) {
    unsigned i = slim_slot(l); sleeper *hit = 0; os_unfair_lock_lock(&g_slim[i].l);
    slim_wait *first = 0; uint64_t readers = 0; int more = 0, writer = 0;
    for (slim_wait *w = g_slim[i].first; w; w = w->next) if (w->at == l) { if (!first) { first = w; writer = w->ex; readers = !w->ex; } else if (writer || w->ex || more) more = 1; else readers++; }
    int wake, give = first && first->late >= SLIM_LATE; uint64_t v = __atomic_load_n(l, __ATOMIC_RELAXED), n;
    do { n = v - mine; wake = first && !SLIM_HELD(n) && !(n & SLIM_K);
        if (wake) { if (!more) n &= ~(uint64_t)SLIM_Q; n |= !give ? SLIM_K : writer ? SLIM_W : readers * SLIM_R; } }
    while (!__atomic_compare_exchange_n(l, &v, n, 0, __ATOMIC_ACQ_REL, __ATOMIC_RELAXED));
    if (wake) for (slim_wait **p = &g_slim[i].first; *p;) { slim_wait *w = *p;
        if (w->at != l) { p = &w->next; continue; }
        if (!writer && w->ex) break;
        *p = w->next; w->given = give; park_pick(w->who, &hit); if (writer) break; }
    os_unfair_lock_unlock(&g_slim[i].l); park_post(hit); }
static void slim_unlock(uint64_t *l, int ex) {
    slow_gave(l);
    uint64_t mine = ex ? SLIM_W : SLIM_R, v = __atomic_load_n(l, __ATOMIC_RELAXED);
    do if (!SLIM_HELD(v - mine) && (v & (SLIM_Q | SLIM_K)) == SLIM_Q) { slim_wake(l, mine); return; }
    while (!__atomic_compare_exchange_n(l, &v, v - mine, 1, __ATOMIC_RELEASE, __ATOMIC_RELAXED)); }
