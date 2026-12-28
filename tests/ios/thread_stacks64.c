// The stacks of a 64-bit program's threads: their size, and that they go when the thread does (w64/a64glue.c, w64/k32.c, w64/loader.c).
#include "../../w64/w64.h"
#include "../../w64/a64.h"
#include "../../w64/vm_free.h"
#undef NDEBUG
#include <assert.h>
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
static WINAPI64 uint32_t body(void *p) {
    uint8_t *t = w64_teb(); hi = *(uint64_t *)(t + 8); lo = *(uint64_t *)(t + 16);
    uint64_t sp = a64_cpu()->r[4]; assert(sp > lo && sp <= hi);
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
int main(void) {
    w64_init();
    uint64_t usual = start(0, 0); assert(gone(lo)); assert(usual >= 8 << 20);
    assert(start(128 << 10, 0) == usual && gone(lo));               // only the first part of a stack: the whole keeps its size
    assert(start(usual + (4 << 20), 0) >= usual + (4 << 20) && gone(lo));
    uint64_t small = start(128 << 10, RESERVE); assert(small >= 128 << 10 && small <= 1 << 20 && gone(lo));
    uint64_t two = start(2 << 20, RESERVE); assert(two >= 2 << 20 && two <= 3 << 20 && gone(lo));
    leaves = 1; start(1 << 20, RESERVE); assert(gone(lo)); leaves = 0;
    vmf_use a, b; start(0, 0); usleep(100000); vmf_count(&a); for (int k = 0; k < 300; k++) start(0, 0); usleep(200000); vmf_count(&b);
    assert(ran == 307); if (a.free > b.free + (256ull << 20)) { printf("%llu MB of addresses stayed taken\n", (a.free - b.free) >> 20); return 1; }
    char t[1000]; size_t n = vmf_use_text(t, sizeof t, &b); assert(n == strlen(t) && !strncmp(t, "addresses: ", 11) && strstr(t, "used in"));
    for (int k = 0; k < 6; k++) w64_refused("a test", 8 << 20);     // says it four times at most
    puts("passed"); return 0;
}
