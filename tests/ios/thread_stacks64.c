// The stacks of a 64-bit program's threads: their size, and that they go when the thread does (w64/a64glue.c, w64/k32.c, w64/loader.c).
#include "../../w64/w64.h"
#include "../../w64/a64.h"
#include "../../w64/vm_free.h"
#undef NDEBUG
#include <assert.h>
#include <errno.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
void w64_init(void); uint8_t *w64_teb(void); void w64_tend(uint32_t);
uint64_t w64_thread_fl(void *f, void *arg, uint32_t *id, uint64_t stk, uint32_t fl); uint32_t w64_wait1(void *, uint32_t);
#define RESERVE 0x10000
long w64_plugin_mode; void w64_main_service(void) {}      // of the window code
static uint64_t lo, hi; static int leaves; static _Atomic int ran;
void a64_track_roots(void *(*)(void *(*)(void *), void *));
void a64_push_roots(void (*)(void *, void *));
static pthread_mutex_t roots = PTHREAD_MUTEX_INITIALIZER;
static void *locked(void *(*fn)(void *), void *arg) {
    pthread_mutex_lock(&roots); void *p = fn(arg); pthread_mutex_unlock(&roots); return p;
}
static int ranges;
static void range(void *begin, void *end) {
    if (!ranges++) assert(begin == a64_cpu() && end == a64_cpu() + 1);
    else assert((uintptr_t)begin == a64_cpu()->r[4] && (uintptr_t)end == hi);
}
static void *count(void *p) { ranges = 0; a64_push_roots(range); assert(ranges == (intptr_t)p); return 0; }
static WINAPI64 uint32_t body(void *p) {
    uint8_t *t = w64_teb(); hi = *(uint64_t *)(t + 8); lo = *(uint64_t *)(t + 16);
    uint64_t sp = a64_cpu()->r[4]; assert(sp > lo && sp <= hi);
    if (leaves || !ran) {
        a64_track_roots(locked); a64_track_roots(locked);
        locked(count, (void *)2);
    }
    memset((void *)lo, 1, hi - lo);                                 // all of it can be used
    vm_address_t a = lo - 1; vm_size_t n; vm_region_basic_info_data_64_t i; mach_msg_type_number_t c = VM_REGION_BASIC_INFO_COUNT_64; mach_port_t o;
    a = lo - 0x4000; assert(!vm_region_64(mach_task_self(), &a, &n, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&i, &c, &o) && a <= lo - 0x4000 && !i.protection);
    ran++; if (leaves) { w64_tend(3); pthread_exit(0); }
    return 5;
}
static uint64_t start(uint64_t bytes, uint32_t flags) {
    uint32_t id = 0; uint64_t h = w64_thread_fl((void *)body, 0, &id, bytes, flags); assert(h && !w64_wait1((void *)h, 20000)); return hi - lo;
}
static int gone(uint64_t at) {                                      // the thread is still ending when a wait for it returns
    for (int k = 0; k < 2000; k++) { char v; if (mincore((void *)at, 0x4000, &v)) return 1; vm_address_t a = at; vm_size_t n; vm_region_basic_info_data_64_t i; mach_msg_type_number_t c = VM_REGION_BASIC_INFO_COUNT_64; mach_port_t o;
        if (vm_region_64(mach_task_self(), &a, &n, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&i, &c, &o) || a > at) return 1; usleep(1000); }
    return 0;
}
/* when addresses are few: what a thread has not used of its stack goes, and comes back when the thread gets there */
static _Atomic int step; static uint64_t low1, size1;
static void turn(int to) { while (step < to) usleep(200); }
static WINAPI64 uint32_t deep(void *p) {
    uint8_t *t = w64_teb(); uint64_t top = *(uint64_t *)(t + 8), low = *(uint64_t *)(t + 16); memset((void *)(top - (3 << 19)), 7, 3 << 19);   /* 1.5 MB */
    step = 1; turn(2);
    low1 = *(uint64_t *)(t + 16); size1 = top - low1;
    for (uint64_t a = top; a > top - (3 << 19); a -= 4096) assert(*(uint8_t *)(a - 1) == 7);
    if (p) { step = 3; turn(4); }
    if (p != (void *)2) { memset((void *)low, 9, top - low - (3 << 19)); assert(*(uint64_t *)(t + 16) == low && *(uint8_t *)low == 9 && *(uint8_t *)(top - 1) == 7); }
    return 5; }
static uint64_t begin(void *p) { uint32_t id; step = 0; uint64_t h = w64_thread_fl((void *)deep, p, &id, 0, 0); turn(1); return h; }
static void lend(uint64_t usual) {
    uint64_t h = begin(0), n = a64_stacks_lend(); step = 2; assert(!w64_wait1((void *)h, 20000));
    assert(size1 >= 3 << 20 && size1 <= 4 << 20 && n == usual - size1 && !a64_stacks_lend());
    h = begin((void *)1); assert(a64_stacks_lend()); step = 2; turn(3); assert(!a64_stacks_lend());   /* not a second time */
    step = 4; assert(!w64_wait1((void *)h, 20000) && gone(low1));
    /* something else is there by then: it stays whole, and the thread ends without taking it along */
    h = begin((void *)2); assert(a64_stacks_lend()); step = 2; turn(3); vm_address_t at = low1 - 0x4000 - 0x10000;
    assert(!vm_allocate(mach_task_self(), &at, 0x10000, VM_FLAGS_FIXED)); *(int *)at = 77; step = 4; assert(!w64_wait1((void *)h, 20000) && gone(low1) && *(int *)at == 77); }
static _Atomic int held, free_now; static uint64_t at[3];
static WINAPI64 uint32_t stay(void *p) { uint8_t *t = w64_teb(); uint64_t low = *(uint64_t *)(t + 16); memset((void *)low, 3, *(uint64_t *)(t + 8) - low); at[(intptr_t)p] = low; held++; while (!free_now) usleep(200); return 5; }
/* whole stacks go into the gaps between modules, and elsewhere when these are full. A gap that is emptied takes the next one. */
static void gaps(void) {
    w64_init(); a64_cpu(); uint8_t *all = mmap(0, 300 << 20, PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0); assert(all != MAP_FAILED);
    uint64_t a = (uint64_t)all + (20 << 20), b = (uint64_t)all + (100 << 20), c = (uint64_t)all + (150 << 20);   /* room for two, for none, and too large */
    munmap((void *)a, 17 << 20); munmap((void *)b, 8 << 20); munmap((void *)c, 100 << 20); w64_find_gaps();
    munmap(all + (4 << 20), 4 << 20);   /* the system takes the first place that fits: here one for small stacks, below the gaps */
    uint64_t h[3]; for (int i = 0; i < 3; i++) { uint32_t id; h[i] = w64_thread_fl((void *)stay, (void *)(intptr_t)i, &id, 0, 0); while (held <= i) usleep(200); }
    for (int i = 0; i < 2; i++) assert(at[i] >= a && at[i] + (8 << 20) <= a + (17 << 20)); assert(at[0] != at[1] && !(at[2] >= a && at[2] < a + (17 << 20)) && !(at[2] >= b && at[2] < b + (8 << 20)));
    free_now = 1; for (int i = 0; i < 3; i++) assert(!w64_wait1((void *)h[i], 20000)); assert(gone(at[0]) && gone(at[1]));
    uint64_t again = start(0, 0); assert(again == 8 << 20 && lo >= a && lo < a + (17 << 20) && gone(lo));
    start(1 << 20, RESERVE); assert(!(lo >= a && lo < a + (17 << 20))); }
/* a thread that names no size gets what the program's header says, and a little more */
uint64_t a64_stack_of(const uint8_t *h, uint64_t size);
static uint64_t says(uint64_t reserve, int magic) {
    static uint8_t h[4096]; memset(h, 0, sizeof h); h[0] = 'M'; h[1] = 'Z'; *(uint32_t *)(h + 0x3c) = 0x80; memcpy(h + 0x80, "PE\0\0", 4);
    *(uint16_t *)(h + 0x80 + 24) = magic; memcpy(h + 0x80 + 24 + 72, &reserve, 8); return a64_stack_of(h, sizeof h); }
static void sizes(void) {
    assert(says(1 << 20, 0x20b) == 2 << 20 && says(64 << 10, 0x20b) == 2 << 20 && says(4 << 20, 0x20b) == 5 << 20 && says(4000000, 0x20b) % 65536 == 0);
    assert(says(12 << 20, 0x20b) == 8 << 20 && says(0, 0x20b) == 8 << 20 && says(~0ull, 0x20b) == 8 << 20 && says(1 << 20, 0x10b) == 8 << 20);   /* never more than the usual */
    static uint8_t none[4096]; assert(a64_stack_of(none, 4096) == 8 << 20 && a64_stack_of(none, 64) == 8 << 20); }
/* no room anywhere: a stack comes out of what is kept aside for large blocks, and goes back there */
int w64_spare_in(const void *); uint64_t w64_spare_keep(uint64_t);
#undef mmap   /* the files below this test call mmap_or_full */
void *mmap(void *, size_t, int, int, int, off_t);
static int full; void *mmap_or_full(void *at, size_t n, int prot, int how, int fd, off_t off) { if (full && !(how & MAP_FIXED)) { errno = ENOMEM; return MAP_FAILED; } return mmap(at, n, prot, how, fd, off); }
static void aside(void) {
    assert(w64_spare_keep(64ull << 20)); full = 1; uint64_t n = start(0, 0); assert(n == 8 << 20 && w64_spare_in((void *)lo));
    for (int k = 0; k < 40; k++) {   /* five would fill it */
        for (int i = 0;; i++) { vm_address_t a = lo; vm_size_t size; vm_region_basic_info_data_64_t v; mach_msg_type_number_t c = VM_REGION_BASIC_INFO_COUNT_64; mach_port_t o;
            assert(i < 2000 && !vm_region_64(mach_task_self(), &a, &size, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&v, &c, &o)); if (!v.protection) break; usleep(1000); }
        start(0, 0); assert(w64_spare_in((void *)lo)); }
    full = 0; }
int main(int argc, char **argv) {
    if (argc > 1) { gaps(); sizes(); aside(); puts("passed"); return 0; }
    w64_init(); a64_cpu();                                          // the first thread's own stack stays
    uint64_t usual = start(0, 0); assert(gone(lo)); assert(usual >= 8 << 20);
    assert(start(128 << 10, 0) == usual && gone(lo));               // only the first part of a stack: the whole keeps its size
    assert(start(usual + (4 << 20), 0) >= usual + (4 << 20) && gone(lo));
    uint64_t small = start(128 << 10, RESERVE); assert(small >= 128 << 10 && small <= 1 << 20 && gone(lo));
    uint64_t two = start(2 << 20, RESERVE); assert(two >= 2 << 20 && two <= 3 << 20 && gone(lo));
    leaves = 1; start(1 << 20, RESERVE); assert(gone(lo)); leaves = 0;
    vmf_use a, b; start(0, 0); usleep(100000); vmf_count(&a); for (int k = 0; k < 300; k++) start(0, 0); usleep(200000); vmf_count(&b);
    assert(ran == 307); if (a.free > b.free + (256ull << 20)) { printf("%llu MB of addresses stayed taken\n", (a.free - b.free) >> 20); return 1; }
    lend(usual);
    locked(count, 0);
    char t[1000]; size_t n = vmf_use_text(t, sizeof t, &b); assert(n == strlen(t) && !strncmp(t, "addresses: ", 11) && strstr(t, "used in"));
    for (int k = 0; k < 6; k++) w64_refused("a test", 8 << 20);     // says it four times at most
    puts("passed"); return 0;
}
