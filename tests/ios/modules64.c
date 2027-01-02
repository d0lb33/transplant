/* modules64 <file of images> [damaged]: the app that holds many games maps the images of 400 modules from the file beside a game's
   library (w64/a64glue.c). Each is at its address, the ones behind the 256th too although the app holds those addresses until then;
   what the program writes stays out of the file. */
#define GUEST64 1
#define DAISY_EXTERNAL_W64_IMAGES 1
#include "../../w64/a64glue.c"
#undef NDEBUG
#include <assert.h>
const w64_mod *w64_main;   // of the loader
int w64_few(void) { return 0; }   // of k32.c
enum { N = 400, STEP = 1 << 20, SIZE = 0x5000 };     /* not whole pages of 16 KB */
#define AT 0x7160000000ull
uint32_t w64_tlsgen[1088];
const void *daisy64_code[2]; void (*daisy64_drop_lock)(const void *cpu); int w64_images_from(const char *path);
static w64_mod mod[N]; static a64_mod64 code[N]; static a64_reg reg[N + 1]; static uint64_t where[N];
const a64_reg (*daisy64_a64_at)[] = (void *)reg;
static A64_BLOCK void block(A64_PARAMS) { A64_LOCALS A64_SYNC A64_RET(0); }
int main(int argc, char **argv) {
    if (g_nheld < 2) { puts("skipped: the addresses are not free"); return 0; }
    static a64_entry64 map[N];
    for (int i = 0; i < N; i++) { where[i] = 0x8000ull * i; mod[i].base = AT + (uint64_t)i * STEP; mod[i].size = SIZE; map[i] = (a64_entry64){mod[i].base + 0x1234, block};
        code[i] = (a64_mod64){mod[i].base, 1, 0, &map[i]}; reg[i] = (a64_reg){&mod[i], &code[i], (const uint8_t *)&where[i]}; }
    char err[4096] = {0}; assert(!w64_images_from("/nonexistent") && w64_images_from(argv[1]));
    w64_places_ready(); assert(!g_nheld && !g_window.e && g_taken[0] && g_taken[N - 1]);   /* before the first thread */
    int bad = w64_map_images(err, sizeof err); if (argc > 2) { puts(bad && strstr(err, "damaged") ? "refused" : "taken"); return 0; }
    if (bad) { puts(err); return 1; }
    for (int i = 0; i < N; i++) { assert(g_taken[i]); uint32_t *p = (uint32_t *)(uintptr_t)mod[i].base; assert(p[0] == (uint32_t)i && p[SIZE / 4 - 1] == ~(uint32_t)i && !p[SIZE / 4]); p[0] = 77;
        assert(block_at(mod[i].base + 0x1234) == block && !block_at(mod[i].base + 0x1235) && g_near[i]); }
    uint32_t v = 1; assert(pread(g_images, &v, 4, 0) == 4 && v == 0);
    puts("passed"); return 0; }
