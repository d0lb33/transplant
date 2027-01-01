// What a Direct3D 11 object costs, that a texture with many levels keeps its places, and how much graphics memory a game is told (w64/d3d11.m, w64/d3d12.h).
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
#include <malloc/malloc.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 6000ull << 20; }
static uint64_t spare = 64ull << 30; void w64_memory_now(uint64_t *total, uint64_t *left, uint64_t *mine) { if (left) *left = spare; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
#define NOW_(n, ...) w_ID3D11DeviceContext_##n(g_ctx, ##__VA_ARGS__)
int main(void) { @autoreleasepool {
    g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; } g_q = [g_dev newCommandQueue]; g_vis = [g_dev newBufferWithLength:65536 options:MTLResourceStorageModeShared]; g_pso = [NSMutableDictionary new];
    g_device = mk(K_DEV, "ID3D11Device1", "ID3D11Device"); g_ctx = mk(K_CTX, "ID3D11DeviceContext1", "ID3D11DeviceChild ID3D11DeviceContext");
    int kinds[] = {K_BUF, K_TEX, K_SRV, K_RTV, K_UAV, K_QUERY}; for (int i = 0; i < 6; i++) { obj *o = mk(kinds[i], "ID3D11Buffer", ""); if (sizeof *o > 512 || malloc_size(o) > 640) printf("kind %d takes %zu bytes\n", kinds[i], malloc_size(o)); }
    /* what lies behind an object is all there, and nothing else is written */
    obj *l = mk(K_IL, "ID3D11InputLayout", ""), *h = mk(K_SH, "ID3D11VertexShader", ""), *q = mk(K_QUERY, "ID3D11Query", ""); memset(l->el, 1, 32 * sizeof *l->el); memset(h->name, 1, 64); for (int i = 0; i < 8; i++) h->var[i] = h, h->vgs[i] = 7; for (int i = 0; i < 16; i++) q->qoff[i] = 9;
    uint32_t blend[66]; memset(blend, 3, sizeof blend); obj *b = 0; assert(!w_ID3D11Device_CreateBlendState(0, blend, &b) && !memcmp(b->st, blend, sizeof blend));
    /* 90 slices of 7 levels are more than the 512 places a texture had room for */
    uint32_t td[11] = {64, 64, 7, 90, 28, 1, 0, 3, 0, 0x30000, 0}; obj *t = 0; assert(!w_ID3D11Device_CreateTexture2D(0, td, 0, &t)); uint64_t m[2]; uint8_t *first = 0, *before = 0;
    for (uint32_t s = 0; s < 90 * 7; s++) { assert(!w_ID3D11DeviceContext_Map(0, t, s, 3, 0, m)); uint8_t *p = (uint8_t *)m[0]; if (!s) first = p; if (s && p <= before) { printf("level %u lies on another\n", s); break; } assert(p >= first && p < first + t->stg.length); before = p; }
    c_release(t); c_release(l); c_release(h); c_release(q); c_release(b); reap();
    uint64_t v[4], d[40]; assert(!w_IDXGIAdapter3_QueryVideoMemoryInfo(0, 0, 0, v)); a_desc(0, (uint8_t *)d); assert(v[0] == d[34]); if (v[0] > 3000ull << 20) printf("a game that may use 6000 MB is told of %llu MB for graphics\n", v[0] >> 20);
    /* the budget falls when others leave less. An answer is kept for 0.1 s */
    usleep(120000); spare = 1000ull << 20; assert(!w_IDXGIAdapter3_QueryVideoMemoryInfo(0, 0, 0, v)); assert(v[0] < d[34] && v[0] == v[1] + spare);
    /* what Direct3D 12 resources take is counted by kind while they live */
    struct { uint32_t heap, dim, w, h, fmt, flags; int kind; } r[] = {{1, 1, 1 << 20, 1, 0, 0, 0}, {2, 1, 1 << 20, 1, 0, 0, 1}, {3, 1, 1 << 20, 1, 0, 0, 2}, {1, 3, 512, 512, 28, 1, 3}, {1, 3, 512, 512, 28, 0, 4}, {1, 3, 4, 4, 28, 0, 4}};
    t12 *made[6]; for (int i = 0; i < 6; i++) { uint8_t e[56] = {0}; uint64_t w = r[i].w; e[0] = r[i].dim; memcpy(e + 16, &w, 8); memcpy(e + 24, &r[i].h, 4); e[28] = e[30] = e[36] = 1; e[32] = r[i].fmt; e[44] = r[i].dim == 1; e[48] = r[i].flags;
        int64_t n = g12mem[r[i].kind].n, b = g12mem[r[i].kind].b; assert(!mkres(r[i].heap, 0, e, &made[i])); assert(g12mem[r[i].kind].n == n + 1 && g12mem[r[i].kind].b - b == made[i]->mem && made[i]->mem >= (i == 5 ? 64 : 1 << 20)); }
    assert(g12mem[5].n == 1); memlog12(); for (int i = 0; i < 6; i++) t_release(made[i]); for (int i = 0; i < 6; i++) assert(!g12mem[i].n && !g12mem[i].b);
    puts("ok"); return 0; } }
