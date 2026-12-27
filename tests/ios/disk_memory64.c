// Large blocks of a 64-bit program do not count against the app's memory limit, and behave as other memory (w64/disk_memory.c, w64/k32.c, w64/natives.c).
#include "../../w64/k32.c"
#include "../../w64/disk_memory.h"
#undef NDEBUG
#include <assert.h>
#include <mach/mach.h>
#include <malloc/malloc.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#define MB (1ull << 20)
const w64_mod *w64_main; int w64_argc; char **w64_argv; int w64_has_luajit(void) { return 0; } uint8_t *w64_teb(void) { static _Thread_local uint8_t t[8192]; return t; }
static uint64_t used(void) { task_vm_info_data_t v = {0}; mach_msg_type_number_t n = TASK_VM_INFO_COUNT; task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&v, &n); return v.phys_footprint / MB; }
static int zeros(const uint8_t *p, uint64_t n) { for (uint64_t i = 0; i < n; i += 4096) if (p[i]) return 0; return 1; }
static void *busy(void *a) { for (int i = 0; i < 40; i++) { uint64_t n = 16 * MB + (uint64_t)i * 4096; uint8_t *p = w64_alloc(n, 1); assert(p && !p[0] && !p[n - 1]); p[0] = p[n - 1] = 1; void *s = malloc(100); free(p); free(s); } return 0; }
int main(int argc, char **argv) {
    int off = argc > 1; uint64_t before = used();
    uint8_t *p = w_KERNEL32_VirtualAlloc(0, 512 * MB, 0x103000, 4); assert(p && !((uint64_t)p & 0xffff) && zeros(p, 512 * MB)); memset(p, 7, 256 * MB);
    uint8_t *h = w_KERNEL32_HeapAlloc(0, 8, 64 * MB); assert(h && zeros(h, 64 * MB)); memset(h, 9, 64 * MB); assert(malloc_size(h) >= 64 * MB);
    uint64_t took = used() - before; printf(off ? "ordinary %d\n" : "counted %d\n", off ? took >= 300 : took > 20);
    /* a part that is given back and taken again is zero, and the rest stays */
    assert(w_KERNEL32_VirtualFree((uint64_t)p + 64 * MB, 64 * MB, 0x4000)); assert(w_KERNEL32_VirtualAlloc((uint64_t)p + 64 * MB, 64 * MB, 0x1000, 4)); assert(zeros(p + 64 * MB, 64 * MB) && p[64 * MB - 1] == 7 && p[128 * MB] == 7);
    assert(w_KERNEL32_VirtualFree((uint64_t)p, 0, 0x8000));
    h = realloc(h, 80 * MB); assert(h && h[0] == 9 && h[64 * MB - 1] == 9); h = realloc(h, 100); assert(h && h[99] == 9 && malloc_size(h) < MB); free(h);
    pthread_t t[6]; for (int i = 0; i < 6; i++) pthread_create(&t[i], 0, busy, 0); for (int i = 0; i < 6; i++) pthread_join(t[i], 0);
    assert(malloc_zone_check(0)); puts("ok"); return 0; }
