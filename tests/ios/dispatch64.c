// The 64-bit dispatcher finds every block of a program and every function of ours, on first use and again, from several threads.
#define GUEST64 1
#define DAISY_EXTERNAL_W64_IMAGES 1   /* the made-up modules have no image to map */
#include "../../w64/a64glue.c"
#undef NDEBUG
#include <assert.h>
const w64_mod *w64_main;   // of the loader
enum { BASE = 0x10000000, SIZE = 0x300000 };
static __thread uint64_t got; static __thread int ours;
static A64_BLOCK void block(A64_PARAMS) { A64_LOCALS A64_SYNC got = c->eip; A64_RET((uint64_t)(uintptr_t)a64_end); }
static void fn_a(void) {} static void fn_b(void) {} static void th_a(cpu_t *c) { ours = 1; } static void th_b(cpu_t *c) { ours = 2; }
__attribute__((used, section("__DATA,a64thk"))) static const a64_thunk thunks[] = {{fn_b, th_b, "b"}, {fn_a, th_a, "a"}};
static a64_entry64 map[2][100000]; static a64_mod64 code[2] = {{BASE, 0, 0, map[0]}, {BASE + 2 * SIZE, 0, 0, map[1]}};
uint32_t w64_tlsgen[1088];
#if SLOW_LOG
/* the log's times of our functions: only their own, not those of the program they call, also when it leaves by an exception */
static void busy(int ms) { uint64_t end = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + ms * 1000000ull; while (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < end) {} }
static A64_BLOCK void slow_block(A64_PARAMS) { A64_LOCALS A64_SYNC busy(12); A64_RELOAD A64_RET((uint64_t)(uintptr_t)a64_end); }
static __thread int leaves; static A64_BLOCK void leaving_block(A64_PARAMS) { A64_LOCALS A64_SYNC busy(6); if (!leaves++) { c->eip = LD64(0, c->r[4]); _longjmp(t_lv->jb, 1); } A64_RELOAD A64_RET((uint64_t)(uintptr_t)a64_end); }
static uint64_t slow_at, leaving_at;
static void fn_s(void) {} static void fn_c(void) {} static void fn_w(void) {} static void fn_l(void) {}
static void th_s(cpu_t *c) { assert(!strcmp(slow_t->call, "w_KERNEL32_Slow")); busy(7); } static void th_c(cpu_t *c) { run(slow_at, 0, 0, a64_end); assert(!strcmp(slow_t->call, "w_USER32_CallsBack")); } static void th_w(cpu_t *c) { busy(7); } static void th_l(cpu_t *c) { run(leaving_at, 0, 0, a64_end); }
__attribute__((used, section("__DATA,a64thk"))) static const a64_thunk slow_thunks[] = {{fn_s, th_s, "w_KERNEL32_Slow"}, {fn_c, th_c, "w_USER32_CallsBack"}, {fn_w, th_w, "w_KERNEL32_WaitForSingleObject"}, {fn_l, th_l, "w_USER32_Leaves"}};
static void native(void *f) { cpu_t *c = t_cpu; c->r[4] -= 8; ST64(0, c->r[4], (uint64_t)(uintptr_t)a64_end); c->eip = (uintptr_t)f; a64_go(c); }
static void check_times(const a64_entry64 *a, const a64_entry64 *b) {
    static uint8_t teb[8192]; static uint64_t stack[8192]; t_cpu = calloc(1, sizeof *t_cpu); t_cpu->fsbase = (uintptr_t)teb; t_cpu->r[4] = (uintptr_t)&stack[8000];
    slow_at = a->orig; leaving_at = b->orig; slow_event e[8]; double s[4]; slow_frame(s);
    for (int again = 0; again < 2; again++) { native(fn_s); native(fn_c); native(fn_w); leaves = 0; native(fn_l); int n = pe2_slow_events(e, 8); assert(n == 1 && !strcmp(e[0].what, "w_KERNEL32_Slow") && e[0].took > .0069 && !slow_t->call); slow_frame(s); assert(s[0] > .0069); }
}
#endif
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
#if SLOW_LOG
    a64_entry64 *a = &map[0][500], *b = &map[0][900]; a->fn = slow_block; b->fn = leaving_block; for (int i = 0; i < A64_NWAY; i++) a64_ways[i].a = ~0ull; check_times(a, b);
#endif
    puts("passed"); return 0; }
