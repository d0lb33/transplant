/* What took long inside this runtime, for the log (ios/PerfMonitor.m prints it): functions of Windows that a program called, and
   locks that its threads waited for. A stutter of our own making used to show only as a thread that stands still.

   Each thread has a record here. A call costs two readings of the processor's counter, which take a nanosecond or so. Only what
   lasted SLOW_MS is kept. The time that a call spends in the program's own code (a window procedure, a callback) is not its own,
   and calls that are meant to wait are only added up. Only apps with the monitor have any of this (SLOW_LOG).

   One file of each runtime has the functions: w64/a64glue.c and runtime/arm64/glue.c define SLOW_HERE. */
#pragma once
#include <stdint.h>

enum { SLOW_MS = 5 };
enum { SLOW_OWN, SLOW_WAITS, SLOW_SLEEPS, SLOW_FILES, SLOW_SKIPS };       /* what a function does while it takes long */
typedef struct { double at, took; const char *what; uint64_t thread, key; int lock; } slow_event;   /* at: when it ended, in seconds as CACurrentMediaTime has them */
/* a thread that waits for a lock now. holder: who has it, or 0. If that one waits for a lock too, last is who holds up all of them */
typedef struct { uint64_t thread, key, holder, last; const char *call; } slow_wait;                 /* call: the function of ours that last is in, or 0 */
int pe2_slow_events(slow_event *out, int most);        /* those since the last time; one reader */
int pe2_slow_waits(slow_wait *out, int most);          /* those that have lasted SLOW_MS */
void slow_frame(double s[4]);                          /* seconds of this thread since the last time: waiting, sleeping, in files, on a core */

#if defined(DAISY_TOUCH_CONTROLLER) && defined(__arm64__)
#define SLOW_LOG 1
enum { SLOW_HELD = 8 };
typedef struct slow_thread {
    struct slow_thread *next; int used; uint64_t id;
    const char *call;                                  /* the function of ours it is in */
    const void *lock; const char *kind; uint64_t from; /* the lock it waits for */
    uint64_t inside, spent[SLOW_SKIPS], seen[SLOW_SKIPS];       /* ticks: in the program's code within a call; of each kind, and at the last frame */
    const void *held[SLOW_HELD]; uint32_t nheld;       /* slim locks it has: they do not say who has them */
} slow_thread;
extern __thread slow_thread *slow_t;
extern uint64_t slow_long;                             /* SLOW_MS in ticks */
slow_thread *slow_new(void);
void slow_ended(slow_thread *t, const char *name, int kind, uint64_t from, uint64_t inside);
void slow_waited(slow_thread *t);
static inline slow_thread *slow_me(void) { slow_thread *t = slow_t; return __builtin_expect(t != 0, 1) ? t : slow_new(); }
static inline uint64_t slow_ticks(void) { uint64_t v; __asm__ volatile("mrs %0, cntvct_el0" : "=r"(v)); return v; }
#define SLOW_SET(p, v) __atomic_store_n(&(p), v, __ATOMIC_RELAXED)
#define SLOW_GET(p) __atomic_load_n(&(p), __ATOMIC_RELAXED)
/* around a call: the function's name and kind */
#define SLOW_CALL(name_, kind_, ...) do { slow_thread *st_ = slow_me(); const char *sn_ = (name_); int sk_ = (kind_); uint64_t si_ = st_->inside, s0_ = slow_ticks(); SLOW_SET(st_->call, sn_); \
    __VA_ARGS__; SLOW_SET(st_->call, (const char *)0); if (__builtin_expect(sk_ - 1u < SLOW_SKIPS - 1u || slow_ticks() - s0_ >= slow_long, 0)) slow_ended(st_, sn_, sk_, s0_, si_); } while (0)
/* around the program's code that a function of ours calls. SLOW_IN comes after the setjmp that an exception goes back to */
#define SLOW_ENTER() slow_thread *sp_ = slow_me(); const char *sc_ = sp_->call; uint64_t sb_ = sp_->inside, s1_ = slow_ticks()
#define SLOW_IN() SLOW_SET(sp_->call, (const char *)0)
#define SLOW_LEAVE() (SLOW_SET(sp_->call, sc_), sp_->inside = sb_ + (slow_ticks() - s1_))
/* around the wait for a lock that somebody else has */
#define SLOW_LOCK(at_, kind_, ...) do { slow_thread *sl_ = slow_me(); sl_->kind = (kind_); sl_->from = slow_ticks(); __atomic_store_n(&sl_->lock, (const void *)(at_), __ATOMIC_RELEASE); __VA_ARGS__; slow_waited(sl_); } while (0)
static inline void slow_took(const void *l) { slow_thread *t = slow_me(); SLOW_SET(t->held[t->nheld++ % SLOW_HELD], l); }
static inline void slow_gave(const void *l) { slow_thread *t = slow_me(); for (uint32_t k = 1; k <= SLOW_HELD; k++) if (t->held[(t->nheld - k) % SLOW_HELD] == l) { SLOW_SET(t->held[(t->nheld - k) % SLOW_HELD], (const void *)0); if (k == 1) t->nheld--; return; } }

/* by its name, which has the library's or the interface's in front */
#include <string.h>
#include <strings.h>
static inline int slow_kind(const char *n) {
    static const struct { const char *part; int kind; } k[] = {{"EnterCriticalSection", SLOW_SKIPS}, {"SRWLock", SLOW_SKIPS}, {"_Present", SLOW_SKIPS}, {"MessageBox", SLOW_SKIPS}, {"DialogBox", SLOW_SKIPS}, {"GetOpenFileName", SLOW_SKIPS}, {"GetSaveFileName", SLOW_SKIPS},
        {"WaitableTimer", SLOW_OWN}, {"SetThreadpoolWait", SLOW_OWN}, {"CreateThreadpoolWait", SLOW_OWN}, {"CloseThreadpoolWait", SLOW_OWN}, {"UnregisterWait", SLOW_OWN},
        {"Sleep", SLOW_SLEEPS}, {"DelayExecution", SLOW_SLEEPS}, {"SwitchToThread", SLOW_SLEEPS}, {"YieldExecution", SLOW_SLEEPS}, {"DwmFlush", SLOW_SLEEPS},
        {"Wait", SLOW_WAITS}, {"GetMessage", SLOW_WAITS}, {"GetQueuedCompletionStatus", SLOW_WAITS}, {"RemoveIoCompletion", SLOW_WAITS}, {"_join", SLOW_WAITS}, {"_Cnd_", SLOW_WAITS}, {"_Mtx_lock", SLOW_WAITS},
        {"_select", SLOW_WAITS}, {"_accept", SLOW_WAITS}, {"_recv", SLOW_WAITS}, {"WSARecv", SLOW_WAITS}, {"WSAPoll", SLOW_WAITS}, {"InternetReadFile", SLOW_WAITS}, {"WinHttpRe", SLOW_WAITS},
        {"ReadFile", SLOW_FILES}, {"CreateFile", SLOW_FILES}, {"_fread", SLOW_FILES}, {"MapViewOfFile", SLOW_FILES}};
    if (strstr(n, "SleepConditionVariable")) return SLOW_WAITS;
    for (unsigned i = 0; i < sizeof k / sizeof *k; i++) if (strstr(n, k[i].part)) return k[i].kind;
    return strcasestr(n, "wait") ? SLOW_WAITS : SLOW_OWN;
}
#else
#define SLOW_CALL(name_, kind_, ...) do { __VA_ARGS__; } while (0)
#define SLOW_ENTER() ((void)0)
#define SLOW_IN() ((void)0)
#define SLOW_LEAVE() ((void)0)
#define SLOW_LOCK(at_, kind_, ...) do { __VA_ARGS__; } while (0)
#define slow_took(l) ((void)0)
#define slow_gave(l) ((void)0)
#define slow_kind(n) 0
#endif

#if SLOW_LOG && defined(SLOW_HERE)
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdlib.h>
#include <time.h>
__thread slow_thread *slow_t;
uint64_t slow_long = 1;                                /* until a thread has a record */
static double slow_tick;
static uint32_t slow_owner;                            /* where a mutex says which thread has it; 0: nowhere */
static slow_thread *slow_all;
static pthread_key_t slow_key;
static struct { uint64_t turn; slow_event e; } slow_ring[256];
static uint64_t slow_n;
static double slow_now(void) { static mach_timebase_info_data_t tb; if (!tb.denom) mach_timebase_info(&tb); return mach_absolute_time() * 1e-9 * tb.numer / tb.denom; }     /* (the counter itself can have another base) */
static void slow_gone(void *p) {                       /* its thread ends; the next one that starts gets it */
    slow_thread *t = p; slow_t = 0; SLOW_SET(t->id, 0); SLOW_SET(t->lock, (const void *)0); SLOW_SET(t->call, (const char *)0);
    for (int i = 0; i < SLOW_HELD; i++) SLOW_SET(t->held[i], (const void *)0);
    __atomic_store_n(&t->used, 0, __ATOMIC_RELEASE); }
static void slow_start(void) {
    uint64_t hz, me; __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(hz)); slow_tick = 1. / hz; slow_long = hz * SLOW_MS / 1000; pthread_key_create(&slow_key, slow_gone);
    /* the system's mutexes hold their owner, but do not tell. One of our own shows where it is */
    pthread_mutexattr_t a; pthread_mutexattr_init(&a); pthread_mutexattr_settype(&a, PTHREAD_MUTEX_RECURSIVE);
    _Alignas(16) pthread_mutex_t m; pthread_mutex_init(&m, &a); pthread_threadid_np(0, &me); pthread_mutex_lock(&m);
    for (uint32_t i = 8; i + 8 <= sizeof m && !slow_owner; i += 8) { uint64_t v; memcpy(&v, (char *)&m + i, 8); if (v == me) slow_owner = i; }
    pthread_mutex_unlock(&m); pthread_mutex_destroy(&m); pthread_mutexattr_destroy(&a); }
slow_thread *slow_new(void) {
    static pthread_once_t once = PTHREAD_ONCE_INIT; pthread_once(&once, slow_start);
    slow_thread *t = __atomic_load_n(&slow_all, __ATOMIC_ACQUIRE);
    for (int no = 0; t && !__atomic_compare_exchange_n(&t->used, &no, 1, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED); no = 0) t = t->next;
    if (!t) { while (!(t = calloc(1, sizeof *t))) sched_yield(); t->used = 1; t->next = __atomic_load_n(&slow_all, __ATOMIC_RELAXED); while (!__atomic_compare_exchange_n(&slow_all, &t->next, t, 1, __ATOMIC_RELEASE, __ATOMIC_RELAXED)) {} }
    memset(t->spent, 0, sizeof t->spent); memset(t->seen, 0, sizeof t->seen); t->inside = t->nheld = 0;
    uint64_t id; pthread_threadid_np(0, &id); SLOW_SET(t->id, id); pthread_setspecific(slow_key, t); return slow_t = t; }
static void slow_say(slow_thread *t, const char *what, uint64_t from, uint64_t ticks, int lock) {
    uint64_t n = __atomic_fetch_add(&slow_n, 1, __ATOMIC_RELAXED); typeof(&slow_ring[0]) r = &slow_ring[n % 256];
    __atomic_store_n(&r->turn, 0, __ATOMIC_RELAXED); __atomic_thread_fence(__ATOMIC_RELEASE); r->e = (slow_event){slow_now(), ticks * slow_tick, what ? what : "?", t->id, from, lock}; __atomic_store_n(&r->turn, n + 1, __ATOMIC_RELEASE); }
__attribute__((noinline)) void slow_ended(slow_thread *t, const char *name, int kind, uint64_t from, uint64_t inside) {
    uint64_t took = slow_ticks() - from, not = t->inside - inside; took = took > not ? took - not : 0;
    if (kind > SLOW_OWN && kind < SLOW_SKIPS) t->spent[kind] += took;
    if ((kind == SLOW_OWN || kind == SLOW_FILES) && took >= slow_long) slow_say(t, name, from, took, 0); }
__attribute__((noinline)) void slow_waited(slow_thread *t) {
    uint64_t took = slow_ticks() - t->from; t->spent[SLOW_WAITS] += took; __atomic_store_n(&t->lock, (const void *)0, __ATOMIC_RELEASE);
    if (took >= slow_long) slow_say(t, t->kind, t->from, took, 1); }
void slow_frame(double s[4]) {
    slow_thread *t = slow_me(); for (int k = SLOW_WAITS; k < SLOW_SKIPS; k++) { s[k - SLOW_WAITS] = (t->spent[k] - t->seen[k]) * slow_tick; t->seen[k] = t->spent[k]; }
    static __thread uint64_t before; uint64_t now = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID); s[3] = before ? (now - before) / 1e9 : 0; before = now; }
int pe2_slow_events(slow_event *out, int most) {
    static uint64_t read; uint64_t n = __atomic_load_n(&slow_n, __ATOMIC_ACQUIRE); int k = 0; if (n > read + 256) read = n - 256;
    for (; read < n && k < most; read++) { typeof(&slow_ring[0]) r = &slow_ring[read % 256]; uint64_t turn = __atomic_load_n(&r->turn, __ATOMIC_ACQUIRE); if (turn < read + 1) break;   /* it is being written */
        slow_event e = r->e; __atomic_thread_fence(__ATOMIC_ACQUIRE); if (turn == read + 1 && __atomic_load_n(&r->turn, __ATOMIC_RELAXED) == turn) out[k++] = e; }
    return k; }
static slow_thread *slow_holder(const slow_thread *w, const void *l) {
    uint64_t id = 0; if (!l) return 0;
    if (!strcmp(SLOW_GET(w->kind), "a slim lock")) { for (slow_thread *t = slow_all; t; t = t->next) if (t != w) for (int i = 0; i < SLOW_HELD; i++) if (SLOW_GET(t->held[i]) == l) return t; return 0; }
    vm_size_t got = 0; if (!slow_owner || vm_read_overwrite(mach_task_self(), (vm_address_t)l + slow_owner, 8, (vm_address_t)&id, &got) || got != 8 || !id) return 0;     /* it may be gone by now */
    for (slow_thread *t = slow_all; t; t = t->next) if (t != w && SLOW_GET(t->id) == id) return t;
    return 0; }
int pe2_slow_waits(slow_wait *out, int most) {
    int k = 0; uint64_t now = slow_ticks();
    for (slow_thread *t = __atomic_load_n(&slow_all, __ATOMIC_ACQUIRE); t && k < most; t = t->next) {
        const void *l = __atomic_load_n(&t->lock, __ATOMIC_ACQUIRE); uint64_t from = SLOW_GET(t->from); if (!l || now < from || now - from < slow_long) continue;
        slow_thread *h = slow_holder(t, l), *last = h; for (int deep = 0; last && deep < 8; deep++) { slow_thread *more = slow_holder(last, __atomic_load_n(&last->lock, __ATOMIC_ACQUIRE)); if (!more || more == h || more == t) break; last = more; }
        if (__atomic_load_n(&t->lock, __ATOMIC_ACQUIRE) == l && SLOW_GET(t->from) == from) out[k++] = (slow_wait){SLOW_GET(t->id), from, h ? SLOW_GET(h->id) : 0, last ? SLOW_GET(last->id) : 0, last ? SLOW_GET(last->call) : 0}; }
    return k; }
#endif
