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
/* the heap of a runtime with a garbage collector: blocks side by side in one file, parts dropped and taken up again, also across two blocks */
static void heap(int off) {
    uint64_t ps = (uint64_t)getpagesize(), before = used(); uint8_t *p = w64_heap_take(40 * MB); if (off) { assert(!p); return; }
    uint8_t *q = w64_heap_take(20 * MB), *r = w64_heap_take(100 * MB), *s = w64_heap_take(8 * MB); assert(p && q && r && s && !w64_heap_take(100) && w64_heap_use() == 168 * MB); assert(zeros(p, 40 * MB) && zeros(q, 20 * MB) && zeros(r, 100 * MB) && zeros(s, 8 * MB));
    memset(p, 1, 40 * MB); memset(q, 2, 20 * MB); memset(r, 3, 100 * MB); memset(s, 4, 8 * MB); printf("heap counted %d\n", used() - before > 20);
    uint8_t *b[] = {p, q, r, s}; uint64_t n[] = {40 * MB, 20 * MB, 100 * MB, 8 * MB};
    for (int i = 0; i < 4; i++) { assert(mmap(b[i] + ps, 2 * MB, PROT_NONE, MAP_ANON | MAP_PRIVATE | MAP_FIXED, -1, 0) == b[i] + ps && w64_heap_again(b[i] + ps, 2 * MB)); memset(b[i] + ps, 9, 2 * MB); }
    for (int i = 0; i < 4; i++) for (uint64_t k = 0; k < n[i]; k += 4096) assert(b[i][k] == (k >= ps && k < ps + 2 * MB ? 9 : i + 1));
    assert(used() - before < 20);
    /* ordinary memory between and behind them */
    uint8_t *w = mmap(0, 12 * MB, PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0); assert(w64_heap_again(w, 12 * MB)); memset(w, 5, 12 * MB); munmap(w, 12 * MB); }
#define VA w_KERNEL32_VirtualAlloc
#define VF w_KERNEL32_VirtualFree
/* A region that is reserved first and committed in parts, as Unity's own heap is: what every page holds is compared with a copy of what it
   should. Pages of 4 KB as on Windows, so a host page can be shared by two parts; what is dropped is only sure to be zero in whole ones. */
static void *parts(void *a) {
    enum { SIZE = 8 << 20, N = SIZE / 4096 }; unsigned r = (unsigned)(uint64_t)a * 7919 + 1; static _Thread_local uint8_t want[N], in[N]; memset(want, 0, N); memset(in, 0, N);
    uint8_t *p = VA(0, SIZE, 0x2000, 1); assert(p); int big = getpagesize() / 4096;
    for (int t = 0; t < 3000; t++) { r = r * 1103515245 + 12345; int n = 1 + (r >> 16) % ((r >> 8) % 7 ? 40 : 600), at = (r >> 12) % N; if (t % 3) { at &= ~(big - 1); n = (n + big - 1) & ~(big - 1); } if (at + n > N) n = N - at;
        if (r >> 30) { assert(VA((uint64_t)p + at * 4096, n * 4096, 0x1000, 4) == p + at * 4096); for (int i = at; i < at + n; i++) { assert(p[i * 4096ull] == want[i] && p[i * 4096ull + 4095] == want[i]); if (!in[i] || (r & 32)) { want[i] = (uint8_t)(r >> 20 | 1); memset(p + i * 4096ull, want[i], 4096); } in[i] = 1; } }
        else { assert(VF((uint64_t)p + at * 4096, n * 4096, 0x4000)); int s = (at + big - 1) / big * big, e = (at + n) / big * big; for (int i = s; i < e; i++) want[i] = in[i] = 0; }
        if (!(t % 100)) for (int i = 0; i < N; i++) if (in[i]) assert(p[i * 4096ull] == want[i] && p[i * 4096ull + 4095] == want[i]); }
    assert(VF((uint64_t)p, 0, 0x8000)); return 0; }
static void reserved(int off) {
    uint64_t before = used(), all, left; uint8_t *p = VA(0, 512 * MB, 0x2000, 1); assert(p);
    /* Unity asks for twice what it wants and says which part it is by giving that part back */
    uint8_t *q = (uint8_t *)(((uint64_t)p + 256 * MB - 1) & ~(256 * MB - 1)); assert(VF((uint64_t)p, 0, 0x8000)); p = VA(0, 512 * MB - 4096, 0x2000, 1); assert(p); q = (uint8_t *)(((uint64_t)p + 256 * MB - 1) & ~(256 * MB - 1)); assert(VF((uint64_t)q, 256 * MB, 0x4000));
    for (uint64_t at = 0; at < 256 * MB; at += 256 * 1024) { assert(VA((uint64_t)q + at, 256 * 1024, 0x1000, 4) == q + at && zeros(q + at, 256 * 1024)); memset(q + at, 7, 256 * 1024); }
    uint64_t took = used() - before; printf(off ? "reserved ordinary %d\n" : "reserved counted %d\n", off ? took >= 240 : took > 20);
    w64_sheet_use(&all, &left); assert(off ? !all : all - left == 256 * MB);
    /* committed again it stays, given back and committed again it is zero, and the rest is as it was */
    assert(VA((uint64_t)q, 256 * MB, 0x1000, 4) == q && q[0] == 7 && q[256 * MB - 1] == 7); assert(VF((uint64_t)q + 32768, 64 * MB, 0x4000)); assert(VA((uint64_t)q, 128 * MB, 0x1000, 4) == q);
    assert(q[32767] == 7 && q[32768 + 64 * MB] == 7 && zeros(q + 32768, 64 * MB));
    /* a part that may only be read, and one that is committed so */
    assert(VF((uint64_t)q, 65536, 0x4000) && VA((uint64_t)q, 65536, 0x1000, 2) == q && !q[0]); assert(VA((uint64_t)q, 65536, 0x1000, 4)); q[0] = 1;
    assert(VF((uint64_t)q, 0, 0x8000)); w64_sheet_use(&all, &left); assert(all == left && all <= 64 * MB);
    /* one that was committed at once and has a hole is not touched beside the hole */
    p = VA(0, 20 * MB, 0x3000, 4); memset(p, 5, 20 * MB); assert(VF((uint64_t)p + 65536, 16384, 0x4000) && VA((uint64_t)p + 65536, 16384, 0x1000, 4)); assert(!p[65536] && p[65536 + 16384] == 5 && p[65535] == 5); assert(VF((uint64_t)p, 0, 0x8000));
    pthread_t t[6]; for (uint64_t i = 0; i < 6; i++) pthread_create(&t[i], 0, parts, (void *)i); for (int i = 0; i < 6; i++) pthread_join(t[i], 0);
    w64_sheet_use(&all, &left); assert(all == left && all <= 64 * MB && !g_vatop); }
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
    /* a block that the system had written out is zero when it is taken again, also where only a part of it was */
    for (int k = 0; !off && k < 3; k++) { uint8_t *w = w64_pages_take(8 * MB); assert(w); memset(w, 5, 8 * MB); msync(w, k ? 8 * MB : 3 * MB, MS_SYNC); msync(w, k ? 8 * MB : 3 * MB, MS_INVALIDATE | MS_SYNC); assert(w64_pages_give(w, 8 * MB)); uint8_t *v = w64_pages_take(k == 2 ? 5 * MB : 8 * MB); assert(v == w && zeros(v, k == 2 ? 5 * MB : 8 * MB)); w64_pages_give(v, k == 2 ? 5 * MB : 8 * MB); }
    small(off); reserved(off); heap(off); assert(malloc_zone_check(0)); puts("ok"); return 0; }
