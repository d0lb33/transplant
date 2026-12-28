// The 64-bit dispatcher finds every block of a program and every function of ours, on first use and again, from several threads.
#define GUEST64 1
#define DAISY_EXTERNAL_W64_IMAGES 1   /* the made-up modules have no image to map */
#include "../../w64/a64glue.c"
#undef NDEBUG
#include <assert.h>
enum { BASE = 0x10000000, SIZE = 0x300000 };
static __thread uint64_t got; static __thread int ours;
static A64_BLOCK void block(A64_PARAMS) { A64_LOCALS A64_SYNC got = c->eip; A64_RET((uint64_t)(uintptr_t)a64_end); }
static void fn_a(void) {} static void fn_b(void) {} static void th_a(cpu_t *c) { ours = 1; } static void th_b(cpu_t *c) { ours = 2; }
__attribute__((used, section("__DATA,a64thk"))) static const a64_thunk thunks[] = {{fn_b, th_b, "b"}, {fn_a, th_a, "a"}};
static a64_entry64 map[2][100000]; static a64_mod64 code[2] = {{BASE, 0, 0, map[0]}, {BASE + 2 * SIZE, 0, 0, map[1]}};
uint32_t w64_tlsgen[1088];
static w64_mod mod[2]; const a64_reg app_a64[3] = {{&mod[0], &code[0]}, {&mod[1], &code[1]}};
static void *look(void *arg) {
    cpu_t *c = calloc(1, sizeof *c); uint64_t stack[64]; uint32_t x = (uint32_t)(uintptr_t)arg;
    for (int i = 0; i < 400000; i++) {
        x = x * 1664525 + 1013904223; int m = x >> 31; const a64_entry64 *e = &map[m][(x >> 8) % code[m].count];
        c->eip = e->orig; a64_go(c); assert(got == e->orig);
        if (i % 16 == 0) { int w = x >> 9 & 1; stack[20] = e->orig; c->r[4] = (uintptr_t)&stack[20]; got = 0; ours = 0; c->eip = (uintptr_t)(w ? fn_a : fn_b); a64_go(c); assert(ours == 2 - w && got == e->orig && c->r[4] == (uintptr_t)&stack[21]); }
    }
    return 0; }
int main(void) {
    for (int m = 0; m < 2; m++) { mod[m].base = code[m].base; mod[m].size = SIZE; uint64_t a = code[m].base; uint32_t n = 0, x = 7 + m;
        while (n < 100000) { x = x * 1664525 + 1013904223; a += x >> 28 ? 1 + (x >> 28) : 1 + (x >> 12 & 2047); if (a >= code[m].base + SIZE) break; map[m][n++] = (a64_entry64){a, block}; }
        code[m].count = n; }
    g_near = calloc(2, sizeof *g_near);   /* w64_map_images makes it */
    /* every address of a module, blocks and not */
    for (int m = 0; m < 2; m++) { uint32_t i = 0; for (uint64_t a = code[m].base; a < code[m].base + SIZE; a++) { int is = i < code[m].count && map[m][i].orig == a; assert(!block_at(a) == !is); i += is; } }
    assert(!block_at(BASE - 1) && !block_at(BASE + SIZE) && !block_at(0) && !thunk_at(4));
    pthread_t t[4]; for (long i = 0; i < 4; i++) pthread_create(&t[i], 0, look, (void *)(i + 1)); for (int i = 0; i < 4; i++) pthread_join(t[i], 0);
    puts("passed"); return 0; }
