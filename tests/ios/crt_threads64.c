// _beginthread, _endthread and the time stamp counter of 64-bit programs (w64/crt.c, runtime/tsc.h).
#include "../../w64/crt.c"
#include "../../runtime/tsc.h"
#undef NDEBUG
#include <assert.h>
#include <time.h>
#include <stdatomic.h>
__thread char *a64_va;    /* of w64/a64glue.c */
int w64_argc;
char **w64_argv;
void w64_setjmp(void) {}
static _Atomic int ran, ended, after; static int fail; static void *given; static uint64_t size;
static uint64_t told; void w64_tend(uint32_t c) { told = c + 1; ended++; }
static WINAPI64 void plain(void *a) { *(int *)a = 7; ran++; }
static WINAPI64 void leaves(void *a) { ran++; w_msvcrt__endthread(); after++; }
static void *go(void *p) { ((WINAPI64 void (*)(void *))((void **)p)[0])(((void **)p)[1]); return 0; }
uint64_t w64_thread(void *f, void *arg, uint32_t *id, uint64_t stk) {
    if (fail) return 0; assert(!id); size = stk; static void *p[2]; p[0] = f; p[1] = arg; pthread_t t; assert(!pthread_create(&t, 0, go, p)); pthread_join(t, 0); return 0x1000; }
int main(void) {
    int x = 0; assert(w_msvcrt__beginthread(plain, 4096, &x) == 0x1000 && x == 7 && ran == 1 && size == 4096);
    assert(w_msvcrt__beginthread(leaves, 0, 0) == 0x1000 && ran == 2 && ended == 1 && told == 1 && !after);
    fail = 1; assert(w_msvcrt__beginthread(plain, 0, &x) == ~0ull);
    uint64_t n0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), c0 = tsc_3ghz(), last = c0; struct timespec ts = {0, 100000000}; nanosleep(&ts, 0);
    uint64_t c1 = tsc_3ghz(), n1 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); double ghz = (double)(c1 - c0) / (n1 - n0);
    if (ghz < 2.9 || ghz > 3.1) { printf("%.3f GHz\n", ghz); return 1; }
    for (int i = 0; i < 1000000; i++) { uint64_t c = tsc_3ghz(); assert(c >= last); last = c; }
    puts("passed"); return 0; }
