// A 64-bit program when addresses are few (w64/k32.c): the unused end of its reservations is lent, a list that cannot grow refuses a block, uneven sizes leave nothing behind.
#include "../../w64/k32.c"
#undef NDEBUG
#include <assert.h>
#define MB (1ull << 20)
#define VA w_KERNEL32_VirtualAlloc
#define VF w_KERNEL32_VirtualFree
const w64_mod *w64_main; int w64_argc; char **w64_argv; int w64_has_luajit(void) { return 0; } uint64_t a64_stacks_lend(void) { return 0; } uint8_t *w64_teb(void) { static _Thread_local uint8_t t[8192]; return t; }
static uint32_t last(void) { return *(uint32_t *)(w64_teb() + 0x68); }
static int is_free(uint64_t a, uint64_t n) { void *p = mmap((void *)a, n, PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0); assert(p != MAP_FAILED); munmap(p, n); return p == (void *)a; }
static int inside(const void *p, uint64_t n, uint64_t a, uint64_t size) { return (uint64_t)p < a + size && (uint64_t)p + n > a; }
static void *busy(void *seed) {   /* small blocks on many threads: each keeps what was written to it */
    enum { N = 300 }; uint8_t *p[N] = {0}; uint32_t n[N], x = (uint32_t)(uint64_t)seed;
    for (int i = 0; i < 60000; i++) { x = x * 1664525 + 1013904223; int k = (x >> 8) % N; if (p[k]) { assert(p[k][0] == (uint8_t)k && p[k][n[k] - 1] == (uint8_t)k); if (x & 64) { uint32_t m = 1 + (x >> 12) % 9000, keep = m < n[k] ? m : n[k]; p[k] = w64_realloc(p[k], m); assert(p[k] && p[k][0] == (uint8_t)k && p[k][keep - 1] == (uint8_t)k); n[k] = m; memset(p[k], k, m); continue; } free(p[k]); }
        n[k] = 1 + (x >> 12) % 9000; p[k] = w64_elsewhere(n[k]); assert(p[k] && !p[k][0] && !p[k][n[k] - 1] && malloc_size(p[k]) >= n[k]); memset(p[k], k, n[k]); }
    for (int k = 0; k < N; k++) free(p[k]); return 0; }
static void outside(void) {   /* Unreal tells objects that are never deleted by their address, and an ordinary one in what was given back stopped it */
    uint64_t a = (uint64_t)VA(0, 512 * MB, 0x2000, 1); assert(VA(a, MB, 0x1000, 4)); pthread_mutex_lock(&g_vam); va_lend(1); pthread_mutex_unlock(&g_vam); assert(is_free(a + 100 * MB, 400 * MB));
    static void *p[1500]; for (int i = 0; i < 1500; i++) { uint64_t n = i % 3 ? 65536 : MB; p[i] = VA(0, n, i % 5 ? 0x3000 : 0x2000, 4); assert(p[i] && !inside(p[i], n, a, 512 * MB)); }
    void *big = w64_alloc(40 * MB, 1); assert(big && !inside(big, 40 * MB, a, 512 * MB)); free(big);
    char name[] = "/tmp/daisy-view-XXXXXX"; int f = mkstemp(name); unlink(name); ftruncate(f, 32 * MB); mapobj o = {.fd = f, .size = 32 * MB}; void *view = w_KERNEL32_MapViewOfFile(&o, 2, 0, 0, 0); assert(view && !inside(view, 32 * MB, a, 512 * MB)); w_KERNEL32_UnmapViewOfFile(view); close(f);
    assert(is_free(a + 100 * MB, 400 * MB));   /* what the program does not see may use it */ uint8_t *own = mmap((void *)(a + 200 * MB), MB, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0); assert(own == (void *)(a + 200 * MB)); munmap(own, MB);
    for (int i = 0; i < 1500; i++) assert(VF((uint64_t)p[i], 0, 0x8000)); assert(VF(a, 0, 0x8000) && !w64_lent((void *)(a + 200 * MB), 1));
    /* the system's allocator puts its blocks there too: the program gets others, which every free, realloc and malloc_size takes */
    for (uint64_t n = 1; n < 3 * MB; n = n * 3 + 1) { void *was = malloc(n); uint64_t from = hp_lo((uint64_t)was), to = hp_hi((uint64_t)was + n); free(was); assert(w64_lend(from, to));
        for (int i = 0; i < 200; i++) { uint8_t *q = w64_alloc(n, 1); assert(q && !inside(q, n, from, to - from) && malloc_size(q) >= n); for (uint64_t k = 0; k < n; k += 97) assert(!q[k]); memset(q, 7, n); uint8_t *g = w64_realloc(q, n * 2); assert(g && !inside(g, n * 2, from, to - from) && g[0] == 7 && g[n - 1] == 7); free(g); }
        assert(w64_lend(to, to) && !w64_lent(was, n)); }
    pthread_t t[6]; for (uint64_t i = 0; i < 6; i++) pthread_create(&t[i], 0, busy, (void *)(i + 1)); for (int i = 0; i < 6; i++) pthread_join(t[i], 0); }
static void *few(void) { void *p = VA(0, 65 * MB, 0x3000, 4); assert(p); return p; }   /* reaches the next look at what is free */
extern uint64_t w64_nomap; uint64_t w64_spare_size(void);
static void aside(void) {   /* no room for a large block but in what is kept aside, which stays whole */
    uint64_t first = (uint64_t)VA(0, 65536, 0x2000, 1); assert(first && w64_spare_size()); uint64_t all = w64_spare_size(); w64_nomap = 1; assert(!w64_spare_take(all + 65536));
    for (int turn = 0; turn < 20; turn++) {
        uint64_t n = 40 * MB + 0x5000; uint8_t *p = VA(0, n, 0x3000, 4), *q = VA(0, 20 * MB, 0x3000, 4); assert(p && q && w64_spare_in(p) && w64_spare_in(q) && !((uint64_t)p & 0xffff) && !inside(q, 20 * MB, (uint64_t)p, n));
        assert(!p[0] && !p[n - 1] && !q[0]); memset(p, 7, n); memset(q, 8, 20 * MB); assert(p[n - 1] == 7 && !w64_spare_drop());
        uint8_t *h = w64_alloc(18 * MB, 1); assert(h && w64_spare_in(h) && !h[0] && malloc_size(h) >= 18 * MB); memset(h, 9, 18 * MB); assert(q[0] == 8 && p[0] == 7);
        assert(VF((uint64_t)p + MB, MB, 0x4000)); pthread_mutex_lock(&g_vam); va_lend(1); pthread_mutex_unlock(&g_vam); assert(!is_free((uint64_t)p + 39 * MB, MB));   /* a part is dropped: nothing of it is lent */
        assert(!VA(0, 512 * MB, 0x3000, 4) && last() == 8); free(h); assert(VF((uint64_t)p, 0, 0x8000) && VF((uint64_t)q, 0, 0x8000)); assert(!is_free((uint64_t)p, MB)); }
    /* the system asks for its own: what the program never used first, then a part of what is kept aside, never one in use */
    w64_nomap = 0; uint64_t r = (uint64_t)VA(0, 512 * MB, 0x2000, 1); w64_nomap = 1; assert(r && VA(r, MB, 0x1000, 4) && w64_make_room(40 * MB) && is_free(r + 100 * MB, 400 * MB) && w64_spare_size() == all);
    uint8_t *in = VA(0, 20 * MB, 0x3000, 4); assert(in && w64_spare_in(in)); memset(in, 3, 20 * MB); assert(w64_make_room(40 * MB) && w64_spare_size() == all - 42 * MB && !w64_spare_in((void *)((uint64_t)in + all - 42 * MB)));
    assert(!w64_make_room(all) && in[20 * MB - 1] == 3 && VF((uint64_t)in, 0, 0x8000) && VF(r, 0, 0x8000)); all -= 42 * MB;
    void *most = w64_spare_take(all); assert(most && !w64_spare_take(65536) && !w64_unmap(most, all)); w64_nomap = 0;
    assert(w64_spare_drop() == all && !w64_spare_in(most) && is_free((uint64_t)most, all) && !w64_spare_drop()); assert(VF(first, 0, 0x8000)); }
/* a reservation that has no room elsewhere gets a part of what is kept aside, and what the program does not keep of it goes back there. What the
   system got of the end comes back when it is free. */
static void reserved(void) {
    uint64_t first = (uint64_t)VA(0, 65536, 0x2000, 1); assert(first && w64_spare_size() == 512 * MB);
    w64_nomap = 1; g_nofit = 1;   /* no part of the addresses has room on a boundary either */
    uint64_t other = (uint64_t)VA(0, 98 * MB, 0x3000, 4), r = (uint64_t)VA(0, 128 * MB - 4096, 0x2000, 1); assert(other && w64_spare_in((void *)other) && w64_spare_in((void *)r));   /* as Lawn Mowing Simulator 2 asked */
    uint64_t a = (r + 32 * MB - 1) & ~(32 * MB - 1); assert(VF(a, 96 * MB, 0x4000));
    uint8_t *p = VA(a, 96 * MB, 0x1000, 4); assert(p == (void *)a && !p[0] && !p[96 * MB - 1]); memset(p, 5, 96 * MB);
    uint64_t more[8]; int k = 0; for (; k < 8 && (more[k] = (uint64_t)VA(0, 64 * MB - 4096, 0x2000, 1)); k++) { uint64_t b = (more[k] + 32 * MB - 1) & ~(32 * MB - 1); assert(VF(b, 32 * MB, 0x4000)); more[k] = b; assert(VA(b, MB, 0x1000, 4) == (void *)b); memset((void *)b, 6, MB); }
    assert(k >= 7); for (int i = 0; i < k; i++) assert(w64_spare_in((void *)more[i]) && *(uint8_t *)more[i] == 6 && VF(more[i], 0, 0x8000)); assert(p[0] == 5 && p[96 * MB - 1] == 5);
    assert(VF(a, 0, 0x8000) && VF(other, 0, 0x8000)); void *whole = w64_spare_take(512 * MB); assert(whole && !w64_unmap(whole, 512 * MB));
    w64_nomap = 0; g_nofit = 0; assert(w64_spare_lend(100 * MB) && w64_spare_size() == 410 * MB); void *low = w64_spare_take(65536); uint64_t end = (uint64_t)low + 410 * MB; assert(!w64_unmap(low, 65536)); uint8_t *x = mmap((void *)(end + MB), MB, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0); assert(x == (void *)(end + MB)); *x = 9;
    assert(!w64_spare_back(10) && !w64_spare_back(0) && w64_spare_size() == 410 * MB && *x == 9); munmap(x, MB); assert(!w64_spare_back(10) && w64_spare_back(0) == 102 * MB && w64_spare_size() == 512 * MB && !w64_spare_back(0) && !is_free(end, MB)); assert(VF(first, 0, 0x8000)); }
/* small blocks stay in files when no part of what is free is large enough for the usual ones */
static void *turns(void *seed) {
    enum { N = 60 }; uint8_t *p[N] = {0}; uint64_t n[N]; uint32_t x = (uint32_t)(uint64_t)seed;
    for (int i = 0; i < 4000; i++) { x = x * 1664525 + 1013904223; int k = (x >> 8) % N; if (p[k]) { assert(p[k][0] == k + 1 && p[k][n[k] - 1] == k + 1 && VF((uint64_t)p[k], 0, 0x8000)); p[k] = 0; continue; }
        n[k] = (x >> 16) % 9 ? 65536 : 65536 * (1 + (x >> 20) % 200); p[k] = VA(0, n[k], 0x3000, 4); assert(p[k] && !((uint64_t)p[k] & 0xffff) && !p[k][0] && !p[k][n[k] - 1]); p[k][0] = p[k][n[k] - 1] = k + 1; }
    for (int k = 0; k < N; k++) if (p[k]) assert(VF((uint64_t)p[k], 0, 0x8000)); return 0; }
static void gaps(void) {
    static uint8_t *p[4000]; uint64_t all, left, big, most[] = {0, 64 * MB, 32 * MB, 16 * MB}, size[] = {64 * MB, 32 * MB, 16 * MB, 0};
    for (int s = 0; s < 4; s++) {
        w64_nomap = most[s]; uint64_t had, was; w64_disk_use(&had, &was, &big); int n = 0;
        while (n < 1200) { p[n] = VA(0, 65536, 0x3000, 4); if (!p[n]) break; assert(!p[n][0] && !p[n][65535]); memset(p[n], n % 251 + 1, 65536); n++; }
        w64_disk_use(&all, &left, &big); assert(n == 1200); uint64_t need = 1200 * 65536ull - was;   /* what was free is used first */
        assert(all - had == (size[s] ? (need + size[s] - 1) / size[s] * size[s] : 0));
        for (int i = 0; i < n; i++) assert(p[i][0] == i % 251 + 1 && p[i][65535] == i % 251 + 1);
        uint8_t *wide = VA(0, 15 * MB, 0x3000, 4); assert(wide && !wide[0] && !wide[15 * MB - 1]); assert(VF((uint64_t)wide, 0, 0x8000));   /* the largest that is cut */
        pthread_t t[4]; for (uint64_t i = 0; i < 4; i++) pthread_create(&t[i], 0, turns, (void *)(i + 1)); for (int i = 0; i < 4; i++) pthread_join(t[i], 0);
        for (int i = 0; i < n; i++) assert(p[i][0] == i % 251 + 1 && VF((uint64_t)p[i], 0, 0x8000)); w64_disk_use(&all, &left, &big); assert(all == left && all <= 64 * MB); }
    w64_nomap = 0; }
/* what is free is looked at by another thread, one at a time, and no block waits for it */
static _Atomic int g_gate = 1, g_looks, g_here; static _Atomic uint64_t g_says = 4096 * MB; static pthread_t g_first;
static void slowly(vmf_use *u) { if (pthread_equal(pthread_self(), g_first)) g_here++; g_looks++; while (!g_gate) usleep(500); *u = (vmf_use){.free = g_says, .most = 1536 * MB}; }
static void looked(int n) { for (int i = 0; i < 10000 && (g_looks < n || g_looking); i++) usleep(1000); assert(g_looks == n && !g_looking); }
static void quiet(void) { for (int i = 0, n = 0; n < 20; i++) { assert(i < 20000); n = g_looking ? 0 : n + 1; usleep(1000); } }   /* none runs, and none is about to */
static void behind(void) {
    setenv("W64_FEW", "1", 1); g_first = pthread_self(); g_count = slowly;
    uint64_t a = (uint64_t)VA(0, 512 * MB, 0x2000, 1); assert(a && VA(a, MB, 0x1000, 4) && w64_spare_size() == 512 * MB); looked(2); assert(g_here == 1);   /* the first look, before anything runs, is the only one here */
    void *p[40]; g_gate = 0; g_says = 100 * MB; for (int i = 0; i < 20; i++) p[i] = few(); while (g_looks < 3) usleep(500); for (int i = 20; i < 40; i++) p[i] = few();
    assert(g_looks == 3 && g_looking && g_here == 1 && !is_free(a + 511 * MB, 0x4000));   /* all of them came at once */
    w64_nomap = 1; uint8_t *in = VA(0, 40 * MB, 0x3000, 4); assert(in && w64_spare_in(in) && !in[40 * MB - 1]);   /* a block without room does not wait for it */
    void *rest = w64_spare_take(w64_spare_size() - 40 * MB); assert(rest); uint8_t *out = VA(0, 40 * MB, 0x3000, 4); w64_nomap = 0; assert(!out && is_free(a + 100 * MB, 400 * MB) && g_looks == 3);   /* it takes back what is unused itself */
    assert(!w64_unmap(rest, w64_spare_size() - 40 * MB) && VF((uint64_t)in, 0, 0x8000)); g_gate = 1; looked(3); assert(!w64_spare_size());
    uint64_t b = (uint64_t)VA(0, 512 * MB, 0x2000, 1); assert(VA(b, MB, 0x1000, 4)); for (int i = 0; i < 4; i++) VF((uint64_t)few(), 0, 0x8000); quiet(); for (int i = 0; i < 10000 && !is_free(b + 100 * MB, 400 * MB); i++) usleep(1000);
    assert(is_free(b + 100 * MB, 400 * MB) && VA(b + 200 * MB, MB, 0x1000, 4) && g_here == 1);   /* what is lent later comes back when the program gets there */
    pthread_t t[4]; for (uint64_t i = 0; i < 4; i++) pthread_create(&t[i], 0, turns, (void *)(i + 1)); for (int i = 0; i < 4; i++) pthread_join(t[i], 0);
    for (int i = 0; i < 40; i++) assert(VF((uint64_t)p[i], 0, 0x8000)); quiet(); assert(g_here == 1 && VF(a, 0, 0x8000) && VF(b, 0, 0x8000)); }
/* an iPhone's addresses, and in what is left only the part of a reservation that the program will keep has room (Unity's regions) */
#include "../../w64/like_phone.h"
static uint64_t aligned(uint64_t n, uint64_t edge) {   /* as Unity does it */
    uint64_t r = (uint64_t)VA(0, n + edge - 4096, 0x2000, 1); if (!r) return 0; uint64_t a = (r + edge - 1) & ~(edge - 1); assert(VF(a, n, 0x4000)); return a; }
static void phone(void) {
    vmf_use u; vmf_count(&u); assert(u.free > 1ull << 40);
    setenv("W64_PHONE", "1", 1); like_phone_if_asked(); vmf_count(&u); assert(u.free < 8192 * MB && u.free > 5000 * MB && w64_memory_limit() == 3376 * MB);
    for (int i = 0; i < 8; i++) { void *p = mmap(0, 64 * MB, PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0); assert((uint64_t)p < g_phone[0].e || ((uint64_t)p >= g_phone[1].a && (uint64_t)p < PHONE_END)); munmap(p, 64 * MB); }
    /* what is free is taken, but for one part of 300 MB with one boundary of 256 MB in it that has room behind it */
    uint64_t hole = 0x7100000000 - 20 * MB; w64_spare_keep(65536); static vmf_map m; vmf_scan(&m, 0x100000000, 0x4000, 0); static void *was[600]; static uint64_t size[600]; int n = 0; int own = 0;   /* 128 MB lower down stay free for the system's own blocks */
    for (int i = 0; i < m.n; i++) for (uint64_t a = m.r[i].a; a < m.r[i].e;) { uint64_t e = m.r[i].e; if (a >= hole && a < hole + 300 * MB) { a = hole + 300 * MB; continue; } if (a < hole && e > hole) e = hole; if (e - a > 256 * MB) e = a + 256 * MB; if (!own && e - a == 256 * MB) { own = 1; a += 128 * MB; }
        was[n] = mmap((void *)a, e - a, PROT_NONE, MAP_ANON | MAP_PRIVATE | MAP_FIXED, -1, 0); assert(was[n] == (void *)a && n < 599); size[n++] = e - a; a = e; }
    uint64_t next = (uint64_t)hole + 300 * MB; /* behind the hole: blocks of the program */ munmap((void *)next, 16 * MB); uint8_t *mine = VA(next, 16 * MB, 0x3000, 4); assert(mine == (void *)next); mine[5] = 7;
    uint64_t r = (uint64_t)VA(0, 512 * MB - 4096, 0x2000, 1); assert(r == 0x7100000000 && w64_lent((void *)(r + 256 * MB), 1));   /* on the boundary, and what is behind it is lent */
    assert(VA((uint64_t)mine + MB, 65536, 0x1000, 4) && mine[5] == 7);   /* a block that is there already is still the program's */
    assert(VF(r, 256 * MB, 0x4000) && !w64_lent((void *)(r + 256 * MB), 1)); uint8_t *p = VA(r, 256 * MB, 0x1000, 4); assert(p == (void *)r && !p[256 * MB - 1]); memset(p, 3, 256 * MB); assert(mine[5] == 7);
    assert(!aligned(256 * MB, 256 * MB) && last() == 8); assert(VF(r, 0, 0x8000) && is_free(r, 256 * MB));
    assert(aligned(256 * MB, 256 * MB) == r && VF(r, 0, 0x8000) && is_free(hole, 300 * MB));
    /* a program that uses all of it: what is free behind it comes back, and what is in use does not */
    r = (uint64_t)VA(0, 512 * MB - 4096, 0x2000, 1); assert(r == 0x7100000000 && VA(r, 270 * MB, 0x1000, 4) == (void *)r && !VA(r + 400 * MB, 65536, 0x1000, 4) && last() == 8 && VF(r, 0, 0x8000) && is_free(hole, 300 * MB) && !w64_lent((void *)(r + 300 * MB), 1));
    /* 384 MB is 256 on a boundary of 128, or 320 on one of 64: it keeps what it says */
    r = (uint64_t)VA(0, 384 * MB - 4096, 0x2000, 1); assert(r == 0x7100000000 && VF(r, 320 * MB, 0x4000) && VA(r, 256 * MB, 0x1000, 4) && !VA(r + 300 * MB, 65536, 0x1000, 4) && mine[5] == 7 && VF(r, 0, 0x8000) && is_free(hole, 300 * MB));
    assert(!VA(0, 400 * MB, 0x2000, 1) && !VA(0, 512 * MB - 4096, 0x3000, 4));   /* another size, or all of it at once */
    assert(VF((uint64_t)mine, 0, 0x8000)); }
/* a program that always keeps the part of a reservation that is on a boundary, as Unity does: a block goes where the last one of its size was, or between
   two modules, and the large free part stays whole */
static uint8_t *keeps(uint64_t n) {
    uint64_t A = 32 * MB, r = (uint64_t)VA(0, n + A - 4096, 0x2000, 1), b = (r + A - 1) & ~(A - 1); assert(r && VF(b, n, 0x4000)); uint8_t *p = VA(b, n, 0x1000, 4); assert(p == (void *)b && !p[0] && !p[n - 1]); memset(p, 5, 4096); p[n - 1] = 6; return p; }
static void habits(void) {
    uint8_t *all = mmap(0, 400 * MB, PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0); uint64_t at = ((uint64_t)all + 96 * MB - 1) / (96 * MB) * (96 * MB);   /* modules at each 48 MB */
    uint64_t wide = at + 49 * MB, tight = at + MB;   /* only the first has 32 MB on a boundary of 32 */ munmap((void *)wide, 47 * MB); munmap((void *)tight, 47 * MB);
    w64_gap_add(tight, tight + 47 * MB); w64_gap_add(wide, wide + 47 * MB); uint64_t a, e; int n = 0; while (w64_gap(n, &a, &e)) n++; assert(n == 2);
    uint8_t *p[40]; for (int i = 0; i < SURE; i++) { p[i] = keeps(32 * MB); assert(!inside(p[i], 32 * MB, at, 96 * MB)); }
    assert(g_habit.times == SURE && g_habit.A == 32 * MB && g_nhome == 1); p[SURE] = keeps(32 * MB); assert((uint64_t)p[SURE] == at + 64 * MB && !g_nhome);
    uint8_t *old = p[3]; assert(VF((uint64_t)old, 0, 0x8000) && g_nhome == 1); p[3] = keeps(32 * MB); assert(p[3] == old && p[2][0] == 5 && p[4][32 * MB - 1] == 6);
    /* three in a row are one large place, and a small one leaves it alone */
    uint8_t *big = keeps(96 * MB); assert(VF((uint64_t)big, 0, 0x8000) && VF((uint64_t)old, 0, 0x8000)); assert(keeps(32 * MB) == old && keeps(96 * MB) == big);
    /* something else is in the middle of it by now */
    assert(VF((uint64_t)big, 0, 0x8000)); uint8_t *own = mmap(big + 40 * MB, MB, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0); assert(own == big + 40 * MB); *own = 9;
    uint8_t *other = keeps(96 * MB); assert(!inside(other, 96 * MB, (uint64_t)own, MB) && *own == 9 && g_nhome == 2); uint8_t *one = keeps(32 * MB), *two = keeps(32 * MB); assert(one == big && two == big + 64 * MB && !g_nhome && *own == 9);
    /* other blocks that fit go between modules too, but not where 32 MB on a boundary would */
    assert(VF((uint64_t)p[SURE], 0, 0x8000)); uint8_t *some = VA(0, 20 * MB, 0x3000, 4), *more = VA(0, 40 * MB, 0x3000, 4); assert(inside(some, 20 * MB, tight, 47 * MB) && !inside(more, 40 * MB, at, 96 * MB) && !some[0] && !some[20 * MB - 1] && VF((uint64_t)some, 0, 0x8000) && VF((uint64_t)more, 0, 0x8000));
    p[SURE] = keeps(32 * MB); assert((uint64_t)p[SURE] == at + 64 * MB);
    /* a reservation that is used as a whole gets all of it, and nothing is taken for granted any more */
    assert(VF((uint64_t)other, 0, 0x8000)); uint64_t r = (uint64_t)VA(0, 64 * MB - 4096, 0x2000, 1); uint8_t *far = VA(r + 40 * MB, MB, 0x1000, 4); assert(far == (void *)(r + 40 * MB) && !*far); *far = 1; assert(VA(r, MB, 0x1000, 4) && g_habit.times < 0 && VF(r, 0, 0x8000));
    for (int i = 0; i < 2 * SURE; i++) assert(VF((uint64_t)keeps(32 * MB), 0, 0x8000)); assert(g_habit.times < 0); }
int main(int argc, char **argv) {
    if (argc > 1 && !strcmp(argv[1], "habits")) { habits(); puts("ok"); return 0; }
    if (argc > 1 && !strcmp(argv[1], "phone")) { phone(); puts("ok"); return 0; }
    if (argc > 1 && !strcmp(argv[1], "behind")) { behind(); puts("ok"); return 0; }
    if (argc > 1 && !strcmp(argv[1], "reserved")) { reserved(); puts("ok"); return 0; }
    if (argc > 1 && !strcmp(argv[1], "gaps")) { gaps(); puts("ok"); return 0; }
    if (argc > 1 && !strcmp(argv[1], "aside")) { aside(); puts("ok"); return 0; }
    if (argc > 1) {   /* the list is full and there is no page for a longer one */
        enum { N = 16384 }; static void *p[N]; for (int i = 0; i < N; i++) assert((p[i] = VA(0, 65536, 0x3000, 4)));
        g_novas = 1; assert(!VA(0, 65536, 0x3000, 4) && last() == 8 && !VA(0, 65536, 0x2000, 4)); g_novas = 0;
        void *q = VA(0, 65536, 0x3000, 4); assert(q); assert(VF((uint64_t)q, 0, 0x8000)); for (int i = 0; i < N; i++) assert(VF((uint64_t)p[i], 0, 0x8000)); assert(!g_vatop);
        assert(!VF((uint64_t)q, 0, 0x8000) && last() == 487); puts("ok"); return 0; }
    outside();
    /* uneven sizes: nothing stays mapped behind them */
    for (uint64_t n = 4096; n <= 80 * 1024; n += 4096) { uint64_t a = (uint64_t)VA(0, n, 0x2000, 1); assert(a && !(a & 0xffff) && is_free(hp_hi(a + n), 0x4000)); assert(VF(a, 0, 0x8000) && is_free(a, hp_hi(n))); }
    uint64_t a = (uint64_t)VA(0, 512 * MB, 0x2000, 1), small = (uint64_t)VA(0, 100 * MB, 0x2000, 1); assert(a && small && !is_free(a + 511 * MB, 0x4000));   /* new: left alone at first */
    uint8_t *m = VA(a, 80 * MB, 0x1000, 4); assert(m == (void *)a); memset(m, 5, 80 * MB); uint64_t idle = (uint64_t)VA(0, 256 * MB, 0x2000, 1); assert(idle);
    for (int i = 0; i < 8; i++) few(); assert(is_free(a + 160 * MB, 352 * MB) && !is_free(a + 160 * MB - 0x4000, 0x4000) && is_free(idle + 64 * MB, 192 * MB) && !is_free(small + 99 * MB, 0x4000));
    /* it grows into what was lent, and what it had stays */
    assert(VA(a + 80 * MB, 100 * MB, 0x1000, 4) == (void *)(a + 80 * MB)); assert(m[80 * MB - 1] == 5 && !m[80 * MB] && !m[180 * MB - 1]); memset(m + 80 * MB, 6, 100 * MB); assert(m[180 * MB - 1] == 6);
    assert(VA(a + 400 * MB, 65536, 0x1000, 4) == (void *)(a + 400 * MB)); m[400 * MB] = 1;
    /* something else is there by now: the program is told, and the other keeps what it has */
    uint64_t b = (uint64_t)VA(0, 512 * MB, 0x2000, 1); assert(VA(b, MB, 0x1000, 4)); for (int i = 0; i < 8; i++) few(); assert(is_free(b + 100 * MB, 400 * MB));
    assert(!VA(b + 128 * MB, MB, 0x3000, 4) && last() == 487);
    uint8_t *o = mmap((void *)(b + 128 * MB), MB, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0); assert(o == (void *)(b + 128 * MB)); *o = 9; int k = va_slot(); g_va[k] = (struct vae){(uint64_t)o, MB, 0, (uint64_t)o + MB};   /* another block of the program */ assert(!VA(b + 128 * MB, 65536, 0x1000, 4) && last() == 8 && *o == 9); assert(!VA(b + 60 * MB, 100 * MB, 0x1000, 4) && *o == 9);
    assert(VA(b + MB, 10 * MB, 0x1000, 4)); assert(VF((uint64_t)o, 0, 0x8000) && VA(b + 128 * MB, 65536, 0x1000, 4)); assert(!*(uint8_t *)(b + 128 * MB));
    assert(VF(a, 0, 0x8000) && VF(b, 0, 0x8000) && VF(idle, 0, 0x8000) && VF(small, 0, 0x8000) && is_free(a, 200 * MB) && is_free(b, 100 * MB)); puts("ok"); return 0; }
