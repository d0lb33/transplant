// What a Direct3D 11 object costs, that a texture with many levels keeps its places, and how much graphics memory a game is told (w64/d3d11.m, w64/d3d12.h).
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
#include <malloc/malloc.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 6000ull << 20; }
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
    puts("ok"); return 0; } }
