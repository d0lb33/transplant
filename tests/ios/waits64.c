/* Threads of a 64-bit program that wait for each other in every way at once: nothing is lost or taken twice, and a wake reaches who it is for.
   waits64          the checks
   waits64 speed    processor time of an engine's job threads (used by hand, to compare) */
#include "../../w64/k32.c"
#undef NDEBUG
#include <assert.h>
#include <sys/resource.h>
const w64_mod *w64_main; int w64_argc; char **w64_argv; uint8_t *w64_teb(void) { static _Thread_local uint8_t t[8192]; return t; } int w64_main_service(void) { return 0; } void w64_thread_attach(void) {} cpu_t *a64_cpu(void) { return 0; } void a64_stack_size(uint64_t n, int e) {} void *a64_cb(void *p) { return p; }
typedef void *(*fn)(void *);
#define ADD(x, n) __atomic_add_fetch(&(x), n, __ATOMIC_SEQ_CST)
#define GET(x) __atomic_load_n(&(x), __ATOMIC_SEQ_CST)
static pthread_t th[256]; static int nth; static uint64_t ns(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
static void go(fn f, long i) { assert(!pthread_create(&th[nth++], 0, f, (void *)i)); }
static void end(const char *what) { while (nth) pthread_join(th[--nth], 0); printf("%s ok\n", what); fflush(stdout); }
#define WAIT w_KERNEL32_WaitForSingleObject
#define ANY w_KERNEL32_WaitForMultipleObjects
static void *ev(int manual, int on) { return (void *)w_KERNEL32_CreateEventW(0, manual, on, 0); }
static void *sem(int n) { return (void *)w_KERNEL32_CreateSemaphoreW(0, n, 1 << 30, 0); }

static void *a[16], *b[16]; static long turns = 20000;   /* slow checks (sanitizers) make fewer */
static void *ping(void *p) { long i = (long)p; for (long k = 0; k < turns; k++) { w_KERNEL32_SetEvent(a[i]); assert(!WAIT(b[i], ~0u)); } return 0; }
static void *pong(void *p) { long i = (long)p; for (long k = 0; k < turns; k++) { assert(!WAIT(a[i], ~0u)); w_KERNEL32_SetEvent(b[i]); } return 0; }

/* three semaphores: some threads take from one, some from two at once, and one from any, which it gives back */
static void *s3[3]; static long took[3], stop; enum { THINGS = 60000 };
static void *maker(void *p) { long i = (long)p; for (int k = 0; k < THINGS / 4 * 3; k++) assert(w_KERNEL32_ReleaseSemaphore(s3[i], 1, 0)); return 0; }
static void *one(void *p) { long i = (long)p; for (int k = 0; k < THINGS / 4; k++) { assert(!WAIT(s3[i], ~0u)); ADD(took[i], 1); } return 0; }
static void *both(void *p) { void *h[2] = {s3[(long)p], s3[((long)p + 1) % 3]}; for (int k = 0; k < THINGS / 4; k++) { assert(!ANY(2, h, 1, ~0u)); ADD(took[(long)p], 1); ADD(took[((long)p + 1) % 3], 1); } return 0; }
static void *any(void *p) { while (!GET(stop)) { uint32_t r = ANY(3, s3, 0, 5); if (r == 258) continue; assert(r < 3); w_KERNEL32_ReleaseSemaphore(s3[r], 1, 0); } return 0; }

static void *mtx; static long inside, sum;
static void *guard(void *p) { for (int k = 0; k < 5000; k++) { assert(!WAIT(mtx, ~0u)); assert(ADD(inside, 1) == 1); sum++; ADD(inside, -1); assert(w_KERNEL32_ReleaseMutex(mtx)); } return 0; }

/* waits that end just as something arrives: whatever is not taken is still there */
static void *late(void *p) { long n = 0; void *h[2] = {s3[0], s3[1]}; while (!GET(stop)) { uint32_t r = (long)p & 1 ? ANY(2, h, 0, 1) : WAIT(s3[0], 1); if (r == 258) continue; assert(r < 2); ADD(took[r], 1); n++; } return 0; }

static uint32_t cell[64]; static long awake;
static void *asleep(void *p) { uint32_t *c = &cell[(long)p], v = 0; while (GET(*c) == 0) w_KERNEL32_WaitOnAddress(c, &v, 4, ~0u); ADD(awake, 1); return 0; }
/* a lock as engines write it: 0 free, 1 taken, 2 taken and somebody sleeps */
static uint32_t lock; static void *locker(void *p) { for (int k = 0; k < 20000; k++) { uint32_t c = 0; if (!__atomic_compare_exchange_n(&lock, &c, 1, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) { if (c != 2) c = __atomic_exchange_n(&lock, 2, __ATOMIC_ACQUIRE); while (c) { uint32_t two = 2; w_KERNEL32_WaitOnAddress(&lock, &two, 4, ~0u); c = __atomic_exchange_n(&lock, 2, __ATOMIC_ACQUIRE); } }
    assert(ADD(inside, 1) == 1); sum++; ADD(inside, -1); if (__atomic_exchange_n(&lock, 0, __ATOMIC_RELEASE) == 2) w_KERNEL32_WakeByAddressSingle(&lock); } return 0; }

static void *gate; static void *through(void *p) { assert(!WAIT(gate, ~0u)); ADD(awake, 1); return 0; }
static WINAPI64 uint32_t quits(void *p) { usleep(20000); return 7; }

/* 12 job threads that sleep until there is work for them, 24 threads of other parts of the program that wait for something rare */
static void *jobs[12]; static uint32_t work[12]; static void *rare[24];
static void *job(void *p) { long i = (long)p; for (long k = 1; k <= turns; k++) { if (i & 1) { uint32_t v = (uint32_t)k - 1; while (GET(work[i]) == v) w_KERNEL32_WaitOnAddress(&work[i], &v, 4, ~0u); } else assert(!WAIT(jobs[i], ~0u)); ADD(sum, 1); } return 0; }
static void *idle(void *p) { long i = (long)p; void *h[2] = {rare[i], gate}; if (i & 1) { uint32_t v = 0; while (!GET(cell[0])) w_KERNEL32_WaitOnAddress(&cell[0], &v, 4, ~0u); } else ANY(2, h, 0, ~0u); return 0; }

static char title[64]; static WINAPI64 uint32_t says_name(void *p) { pthread_getname_np(pthread_self(), title, 64); return 0; }
int main(int argc, char **argv) {
    if (argc > 1) { gate = ev(1, 0); for (long i = 0; i < 24; i++) { rare[i] = ev(0, 0); go(idle, i); } for (long i = 0; i < 12; i++) { jobs[i] = ev(0, 0); go(job, i); } uint64_t t = ns();
        for (long k = 0; k < turns; k++) { for (int i = 0; i < 12; i++) if (i & 1) { ADD(work[i], 1); w_KERNEL32_WakeByAddressSingle(&work[i]); } else w_KERNEL32_SetEvent(jobs[i]); while (GET(sum) < (k + 1) * 12) __asm__ volatile("yield"); }
        double wall = (ns() - t) / 1e9; struct rusage u; getrusage(RUSAGE_SELF, &u); double cpu = u.ru_utime.tv_sec + u.ru_stime.tv_sec + (u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6;
        cell[0] = 1; w_KERNEL32_WakeByAddressAll(&cell[0]); w_KERNEL32_SetEvent(gate); while (nth) pthread_join(th[--nth], 0); printf("%ld wakes: %.2f s, %.2f s of processor time, %.0f%% in the kernel, %ld switches\n", turns * 12, wall, cpu, 100 * (u.ru_stime.tv_sec + u.ru_stime.tv_usec / 1e6) / cpu, u.ru_nvcsw + u.ru_nivcsw); return 0; }
    for (long i = 0; i < 8; i++) { a[i] = ev(0, 0); b[i] = ev(0, 0); go(ping, i); go(pong, i); } end("events");
    for (int i = 0; i < 3; i++) s3[i] = sem(0); for (long i = 0; i < 3; i++) { go(maker, i); go(one, i); go(both, i); } pthread_t t3; pthread_create(&t3, 0, any, 0); while (GET(took[0]) + GET(took[1]) + GET(took[2]) < THINGS / 4 * 9) usleep(1000); ADD(stop, 1); pthread_join(t3, 0); stop = 0; end("any and all");
    long left = 0; for (int i = 0; i < 3; i++) while (!WAIT(s3[i], 0)) left++; assert(!left && took[0] == THINGS / 4 * 3 && took[1] == took[0] && took[2] == took[0]);
    mtx = (void *)w_KERNEL32_CreateMutexW(0, 0, 0); for (long i = 0; i < 8; i++) go(guard, i); end("mutex"); assert(sum == 40000);
    memset(took, 0, sizeof took); for (long i = 0; i < 8; i++) go(late, i); for (int k = 0; k < 3000; k++) { w_KERNEL32_ReleaseSemaphore(s3[k & 1], 1, 0); usleep(k % 7 * 100); } while (GET(took[0]) + GET(took[1]) < 3000) usleep(1000); ADD(stop, 1); end("late"); assert(took[0] == 1500 && took[1] == 1500 && WAIT(s3[0], 0) == 258 && WAIT(s3[1], 0) == 258);
    for (long i = 0; i < 64; i++) go(asleep, i); usleep(50000); assert(!awake); for (int i = 0; i < 64; i++) { __atomic_store_n(&cell[i], 1, __ATOMIC_SEQ_CST); w_KERNEL32_WakeByAddressSingle(&cell[i]); } end("addresses");
    awake = 0; cell[0] = 0; for (int i = 0; i < 20; i++) go(asleep, 0); usleep(50000); __atomic_store_n(&cell[0], 1, __ATOMIC_SEQ_CST); w_KERNEL32_WakeByAddressAll(&cell[0]); end("one address");
    sum = 0; for (long i = 0; i < 8; i++) go(locker, i); end("lock"); assert(sum == 160000);
    awake = 0; gate = ev(1, 0); for (long i = 0; i < 40; i++) go(through, i); usleep(50000); assert(!awake); w_KERNEL32_SetEvent(gate); end("all at once"); assert(awake == 40);
    /* the end of a thread, alone and with an event */
    void *t = (void *)w64_thread(quits, 0, 0, 0); void *two[2] = {ev(0, 0), t}; assert(ANY(2, two, 0, ~0u) == 1 && !WAIT(t, ~0u)); t = (void *)w64_thread(quits, 0, 0, 0); assert(!WAIT(t, ~0u)); puts("thread ok");
    uint64_t s = ns(); assert(WAIT(two[0], 40) == 258); uint64_t d = ns() - s; assert(d >= 40000000 && d < 400000000); uint32_t v = 5, w = 5; s = ns(); assert(!w_KERNEL32_WaitOnAddress(&v, &w, 4, 40)); d = ns() - s; assert(d >= 40000000 && d < 400000000 && *(uint32_t *)(w64_teb() + 0x68) == 1460); w = 4; assert(w_KERNEL32_WaitOnAddress(&v, &w, 4, 40)); puts("time ok");
    /* the name a program gives a thread, by itself and by another one before it runs */
    static const uint16_t mine[] = {'R', 0xe9, 'n', 0}, theirs[] = {'P', 'o', 'o', 'l', ' ', '1', 0}; char nm[64]; w_KERNEL32_SetThreadDescription(w_KERNEL32_GetCurrentThread(), mine); pthread_getname_np(pthread_self(), nm, 64); assert(!strcmp(nm, "game R\xc3\xa9n"));
    t = (void *)w64_thread_fl(says_name, 0, 0, 0, 4); w_KERNEL32_SetThreadDescription(t, mine); w_KERNEL32_SetThreadDescription(t, theirs); w_KERNEL32_ResumeThread(t); assert(!WAIT(t, ~0u) && !strcmp(title, "game Pool 1")); puts("names ok"); return 0; }
