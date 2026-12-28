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
/* threads take, fill and give back small pieces: each is zero at first and nobody else's */
static void *pieces(void *a) { unsigned r = (unsigned)(uint64_t)a; uint8_t *p[40] = {0}; uint32_t n[40];
    for (int i = 0; i < 6000; i++) { r = r * 1103515245 + 12345; int k = (r >> 16) % 40; uint8_t tag = (uint8_t)((uint64_t)a * 40 + k + 1);
        if (p[k]) { for (uint32_t j = 0; j < n[k]; j += 4096) assert(p[k][j] == tag); assert(w_KERNEL32_VirtualFree((uint64_t)p[k], 0, 0x8000)); p[k] = 0; continue; }
        n[k] = (r >> 8) % 5 ? 65536 : 4096 + (r >> 20) % 900 * 1024; p[k] = w_KERNEL32_VirtualAlloc(0, n[k], 0x3000, 4); assert(p[k] && !((uint64_t)p[k] & 0xffff) && zeros(p[k], n[k])); for (uint32_t j = 0; j < n[k]; j += 4096) p[k][j] = tag; }
    for (int k = 0; k < 40; k++) if (p[k]) assert(w_KERNEL32_VirtualFree((uint64_t)p[k], 0, 0x8000)); return 0; }
static void small(int off) {
    enum { N = 4000 }; static uint8_t *p[N]; uint64_t before = used(); for (int i = 0; i < N; i++) { p[i] = w_KERNEL32_VirtualAlloc(0, 65536, 0x3000, 4); assert(p[i] && !((uint64_t)p[i] & 0xffff)); memset(p[i], i % 251 + 1, 65536); }
    uint64_t took = used() - before; printf(off ? "small ordinary %d\n" : "small counted %d\n", off ? took >= 240 : took > 20);
    for (int i = 0; i < N; i++) assert(p[i][0] == i % 251 + 1 && p[i][65535] == i % 251 + 1);
    /* a part given back, and taken again in place, then the whole: the next owner finds zeros */
    assert(w_KERNEL32_VirtualFree((uint64_t)p[9] + 16384, 16384, 0x4000) && w_KERNEL32_VirtualAlloc((uint64_t)p[9] + 16384, 16384, 0x1000, 4)); assert(!p[9][16384] && p[9][0] == 10 && p[9][32768] == 10); p[9][16384] = 1;
    for (int i = 0; i < N; i++) assert(w_KERNEL32_VirtualFree((uint64_t)p[i], 0, 0x8000)); uint8_t *q = w_KERNEL32_VirtualAlloc(0, 3 * MB, 0x3000, 4); assert(q && zeros(q, 3 * MB)); assert(w_KERNEL32_VirtualFree((uint64_t)q, 0, 0x8000));
    pthread_t t[6]; for (uint64_t i = 0; i < 6; i++) pthread_create(&t[i], 0, pieces, (void *)i); for (int i = 0; i < 6; i++) pthread_join(t[i], 0); }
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
    small(off); assert(malloc_zone_check(0)); puts("ok"); return 0; }
