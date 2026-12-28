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
static void *few(void) { void *p = VA(0, 65 * MB, 0x3000, 4); assert(p); return p; }   /* reaches the next look at what is free */
int main(int argc, char **argv) {
    if (argc > 1) {   /* the list is full and there is no page for a longer one */
        enum { N = 16384 }; static void *p[N]; for (int i = 0; i < N; i++) assert((p[i] = VA(0, 65536, 0x3000, 4)));
        g_novas = 1; assert(!VA(0, 65536, 0x3000, 4) && last() == 8 && !VA(0, 65536, 0x2000, 4)); g_novas = 0;
        void *q = VA(0, 65536, 0x3000, 4); assert(q); assert(VF((uint64_t)q, 0, 0x8000)); for (int i = 0; i < N; i++) assert(VF((uint64_t)p[i], 0, 0x8000)); assert(!g_vatop);
        assert(!VF((uint64_t)q, 0, 0x8000) && last() == 487); puts("ok"); return 0; }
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
