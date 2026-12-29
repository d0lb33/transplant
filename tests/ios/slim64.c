/* Slim reader/writer locks of a 64-bit program, taken by many threads at once.
   slim64           the checks
   slim64 speed     what a turn costs (used by hand, to compare) */
#include "../../w64/k32.c"
#undef NDEBUG
#include <assert.h>
#include <sys/resource.h>
const w64_mod *w64_main; int w64_argc; char **w64_argv; uint8_t *w64_teb(void) { static _Thread_local uint8_t t[8192]; return t; } int w64_main_service(void) { return 0; } void w64_thread_attach(void) {} cpu_t *a64_cpu(void) { return 0; } void a64_stack_size(uint64_t n, int e) {} void *a64_cb(void *p) { return p; }
typedef void *(*fn)(void *);
#define ADD(x, n) __atomic_add_fetch(&(x), n, __ATOMIC_SEQ_CST)
#define GET(x) __atomic_load_n(&(x), __ATOMIC_SEQ_CST)
#define EX(l) w_KERNEL32_AcquireSRWLockExclusive(l)
#define EX_END(l) w_KERNEL32_ReleaseSRWLockExclusive(l)
#define SH(l) w_KERNEL32_AcquireSRWLockShared(l)
#define SH_END(l) w_KERNEL32_ReleaseSRWLockShared(l)
static pthread_t th[256]; static int nth; static uint64_t ns(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
static void go(fn f, long i) { assert(!pthread_create(&th[nth++], 0, f, (void *)i)); }
static void end(const char *what) { while (nth) pthread_join(th[--nth], 0); printf("%s ok\n", what); fflush(stdout); }
static uint64_t L[4], M; static long turns = 40000, plain[4], writers[4], readers[4], stop, got; static uint32_t cond[2]; static void *cv, *cv2;

static void *writer(void *p) { for (long k = 0; k < turns; k++) { int i = k & 3; EX(&L[i]); assert(ADD(writers[i], 1) == 1 && !GET(readers[i])); plain[i]++; ADD(writers[i], -1); EX_END(&L[i]); } return 0; }
/* readers, writers and those that only try, with a hold that is long now and then so that threads do sleep */
static void *mixed(void *p) { uint32_t s = (uint32_t)(long)p * 7919 + 1; for (long k = 0; k < turns / 2; k++) { s = s * 1103515245 + 12345; int r = s >> 16 & 15; uint64_t *l = &L[0];
    if (r < 4) { EX(l); assert(ADD(writers[0], 1) == 1 && !GET(readers[0])); plain[0]++; if (r == 1 && !(k & 63)) usleep(50); ADD(writers[0], -1); EX_END(l); ADD(got, 1); }
    else if (r == 4) { if (w_KERNEL32_TryAcquireSRWLockExclusive(l)) { assert(ADD(writers[0], 1) == 1 && !GET(readers[0])); plain[0]++; ADD(writers[0], -1); EX_END(l); ADD(got, 1); } }
    else if (r == 5) { if (w_KERNEL32_TryAcquireSRWLockShared(l)) { ADD(readers[0], 1); assert(!GET(writers[0])); ADD(readers[0], -1); SH_END(l); } }
    else { SH(l); ADD(readers[0], 1); long a = plain[0]; assert(!GET(writers[0])); if (r == 6 && !(k & 63)) usleep(50); assert(a == plain[0]); ADD(readers[0], -1); SH_END(l); } } return 0; }
static void *together(void *p) { SH(&M); ADD(got, 1); uint64_t t = ns(); while (GET(got) < 8) assert(ns() - t < 20000000000ull); SH_END(&M); return 0; }
/* takes the lock again as soon as it let go of it */
static void *greedy(void *p) { while (!GET(stop)) { EX(&M); for (int i = 0; i < 200; i++) __asm__ volatile("yield"); EX_END(&M); } return 0; }
static void *modest(void *p) { for (int k = 0; k < 300; k++) { if ((long)p) EX(&M), EX_END(&M); else SH(&M), SH_END(&M); } ADD(got, 1); return 0; }
/* readers that overlap all the time leave a writer no moment when nobody has the lock */
static void *overlap(void *p) { while (!GET(stop)) { SH(&M); usleep(200); SH_END(&M); } return 0; }
/* a queue of one place between two kinds of threads, one of which waits as a reader */
static void *put(void *p) { for (long k = 0; k < turns / 8; k++) { EX(&M); while (cond[0]) w_KERNEL32_SleepConditionVariableSRW(&cv, &M, ~0u, 0); cond[0] = 1; EX_END(&M); w_KERNEL32_WakeAllConditionVariable(&cv2); } return 0; }
static void *take(void *p) { for (long k = 0; k < turns / 8; k++) { SH(&M); while (!GET(cond[0])) w_KERNEL32_SleepConditionVariableSRW(&cv2, &M, ~0u, 1); SH_END(&M); EX(&M); int mine = cond[0]; if (mine) { cond[0] = 0; got++; } else k--; EX_END(&M); if (!mine) continue; w_KERNEL32_WakeAllConditionVariable(&cv); } return 0; }

static long hold, out; static uint64_t shared[8]; static void work(long n, volatile uint64_t *p) { while (n--) p[n & 7] = p[n & 7] * 3 + 1; }
static void *turn(void *p) { uint64_t own[8] = {0}; for (long k = 0; k < turns; k++) { int r = (long)p && k & 7; if (r) SH(&M); else EX(&M); if (r) work(hold, own); else work(hold, shared); if (r) SH_END(&M); else EX_END(&M); work(out, own); } return 0; }

int main(int argc, char **argv) {
    if (argc > 1) { static const long how[][5] = {{1, 50, 500, 100000, 0}, {4, 50, 500, 25000, 0}, {12, 50, 500, 8000, 0}, {12, 50, 5000, 5000, 0}, {17, 200, 2000, 3500, 0}, {17, 2000, 20000, 500, 0}, {12, 50, 500, 8000, 1}};
        for (int i = 0; i < 7; i++) { hold = how[i][1]; out = how[i][2]; turns = how[i][3]; struct rusage u, w; getrusage(RUSAGE_SELF, &u); uint64_t t = ns(); for (int k = 0; k < how[i][0]; k++) go(turn, how[i][4]); while (nth) pthread_join(th[--nth], 0); double us = (ns() - t) / 1e3; getrusage(RUSAGE_SELF, &w);
            printf("%2ld threads, hold %4ld, out %5ld%s: %5.2f us a turn, %4.0f ms of processor time\n", how[i][0], hold, out, how[i][4] ? ", 7 of 8 read" : "", us / (how[i][0] * turns), (w.ru_utime.tv_sec - u.ru_utime.tv_sec + w.ru_stime.tv_sec - u.ru_stime.tv_sec) * 1e3 + (w.ru_utime.tv_usec - u.ru_utime.tv_usec + w.ru_stime.tv_usec - u.ru_stime.tv_usec) / 1e3); }
        return 0; }
    for (long i = 0; i < 16; i++) go(writer, i); end("writers"); for (int i = 0; i < 4; i++) assert(plain[i] == 4 * turns && !L[i]);
    plain[0] = 0; for (long i = 0; i < 16; i++) go(mixed, i); end("mixed"); assert(plain[0] == got && !L[0]);
    got = 0; for (long i = 0; i < 8; i++) go(together, i); end("readers together"); assert(!M);
    got = 0; for (long i = 0; i < 3; i++) go(greedy, i); for (long i = 0; i < 4; i++) go(modest, i & 1); uint64_t t = ns(); while (GET(got) < 4) { usleep(1000); assert(ns() - t < 30000000000ull); } ADD(stop, 1); end("everyone's turn"); assert(!M);
    got = stop = 0; for (long i = 0; i < 6; i++) go(overlap, i); usleep(5000); go(modest, 1); t = ns(); while (!GET(got)) { usleep(1000); assert(ns() - t < 30000000000ull); } ADD(stop, 1); end("a writer among readers"); assert(!M);
    got = 0; for (long i = 0; i < 4; i++) { go(put, i); go(take, i); } end("conditions"); assert(got == turns / 8 * 4 && !M);
    EX(&M); assert(!w_KERNEL32_TryAcquireSRWLockExclusive(&M) && !w_KERNEL32_TryAcquireSRWLockShared(&M)); t = ns(); assert(!w_KERNEL32_SleepConditionVariableSRW(&cv, &M, 30, 0) && *(uint32_t *)(w64_teb() + 0x68) == 1460 && ns() - t >= 30000000); assert(!w_KERNEL32_TryAcquireSRWLockShared(&M)); EX_END(&M);
    SH(&M); assert(w_KERNEL32_TryAcquireSRWLockShared(&M) && !w_KERNEL32_TryAcquireSRWLockExclusive(&M)); SH_END(&M); SH_END(&M); assert(!M && w_KERNEL32_TryAcquireSRWLockExclusive(&M)); EX_END(&M); puts("tries ok"); return 0; }
