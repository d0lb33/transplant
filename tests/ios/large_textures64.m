// A very large texture that starts empty gets memory only for what is written (w64/d3d11_tiles.h). argv[1]: it is off.
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
static int used(void) { task_vm_info_data_t v = {0}; mach_msg_type_number_t n = TASK_VM_INFO_COUNT; task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&v, &n); return (int)(v.phys_footprint >> 20); }
static double now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }
#define NOW_(n, ...) w_ID3D11DeviceContext_##n(g_ctx, ##__VA_ARGS__)
static obj *tex(uint32_t w, uint32_t h, uint32_t mips, uint32_t arr, uint32_t fmt, uint32_t usage, uint32_t bind, uint32_t cpu) { obj *o = 0; uint32_t d[11] = {w, h, mips, arr, fmt, 1, 0, usage, bind, cpu, 0}; assert(!w_ID3D11Device_CreateTexture2D(0, d, 0, &o)); return o; }
enum { P = 528, B = P / 4 * 16 };   /* a page of the cache, and the bytes of a row of its blocks */
static uint8_t page_[P / 4 * B]; static void fill(uint32_t k) { for (uint32_t i = 0; i < sizeof page_; i++) page_[i] = (uint8_t)(i * 7 + i / 251 + k * 31); }
static void page_in(obj *t, uint32_t sub, uint32_t x, uint32_t y, uint32_t k) { fill(k); uint32_t b[6] = {x, y, 0, x + P, y + P, 1}; NOW_(UpdateSubresource, t, sub, b, page_, B, 0); }
static int is(obj *t, uint32_t sub, uint32_t x, uint32_t y, int k) { static obj *r; if (!r) r = tex(P, P, 1, 1, 98, 3, 0, 0x20000); uint32_t b[6] = {x, y, 0, x + P, y + P, 1}; NOW_(CopySubresourceRegion, r, 0, 0, 0, 0, t, sub, b); flush(1);
    if (k >= 0) fill(k); else memset(page_, 0, sizeof page_); for (uint32_t i = 0; i < P / 4; i++) if (memcmp((uint8_t *)r->stg.contents + r->stgoff[0] + i * r->stgpitch[0], page_ + i * B, B)) return 0; return 1; }
int main(int argc, char **argv) { int off = argc > 1; @autoreleasepool {
    g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; } if (TILES_OK) { if (![g_dev supportsPlacementSparse]) { puts("no GPU"); return 0; } } else { puts("no GPU"); return 0; }
    g_q = [g_dev newCommandQueue]; g_vis = [g_dev newBufferWithLength:65536 options:MTLResourceStorageModeShared]; g_pso = [NSMutableDictionary new];
    g_device = mk(K_DEV, "ID3D11Device1", "ID3D11Device"); g_ctx = mk(K_CTX, "ID3D11DeviceContext1", "ID3D11DeviceChild ID3D11DeviceContext");
    enum { W = 31 * P, H = 26 * P, S = 3 }; obj *warm = tex(P, P, 1, 1, 98, 0, 8, 0); page_in(warm, 0, 0, 0, 1); assert(is(warm, 0, 0, 0, 1)); int empty = used();
    obj *t = tex(W, H, 2, S, 98, 0, 8, 0), *v = 0; assert(!!t->tiles == !off && !t->moves == !off); assert(!w_ID3D11Device_CreateShaderResourceView(0, t, 0, &v) && v->tex);
    double a = now(); page_in(t, 0, 0, 0, 5); flush(1); fprintf(stderr, "MEASURED first page %.2f ms, %d MB; ", now() - a, used() - empty); printf("one page: %s\n", used() - empty > 400 ? "all of it" : used() - empty < 60 ? "a part" : "too much");
    /* pages that share tiles with their neighbours, in every slice and both levels, some written twice */
    for (uint32_t k = 0; k < 60; k++) { page_in(t, k % S * 2, k % 31 * P, k / 31 * P, k); if (k % 4 == 0) page_in(t, k % S * 2 + 1, k / 4 % 15 * P, 11 * P, 100 + k); } page_in(t, 2, P, 0, 200);
    for (uint32_t k = 0; k < 60; k++) { if (!is(t, k % S * 2, k % 31 * P, k / 31 * P, k == 1 ? 200 : k)) printf("page %u is wrong\n", k); if (k % 4 == 0 && !is(t, k % S * 2 + 1, k / 4 % 15 * P, 11 * P, 100 + k)) printf("page %u of the second level is wrong\n", k); }
    assert(is(t, 0, 20 * P, 20 * P, -1) && is(t, 5, 0, 0, -1));   /* nothing was written there */
    /* copies: from a staging texture and from another texture */
    obj *g = tex(P, P, 1, 1, 98, 3, 0, 0x10000); fill(77); for (uint32_t i = 0; i < P / 4; i++) memcpy((uint8_t *)g->stg.contents + g->stgoff[0] + i * g->stgpitch[0], page_ + i * B, B);
    NOW_(CopySubresourceRegion, t, 4, 30 * P, 25 * P, 0, g, 0, 0); page_in(warm, 0, 0, 0, 78); NOW_(CopySubresourceRegion, t, 4, 7 * P, 13 * P, 0, warm, 0, 0); assert(is(t, 4, 30 * P, 25 * P, 77) && is(t, 4, 7 * P, 13 * P, 78));
    /* a new queue after a GPU error still finds the memory */
    new_queue(); page_in(t, 0, 9 * P, 9 * P, 90); assert(is(t, 0, 9 * P, 9 * P, 90) && is(t, 0, 5 * P, P, 36 % S ? -1 : 36));
    /* everything: no more than the ordinary texture */
    a = now(); for (uint32_t s = 0; s < S; s++) for (uint32_t k = 0; k < 31 * 26; k++) { page_in(t, s * 2, k % 31 * P, k / 31 * P, k); if (k % 50 == 49) flush(1); } flush(1); fprintf(stderr, "all pages %.1f ms, %d MB; ", now() - a, used() - empty); assert(is(t, 4, 30 * P, 25 * P, 805) && is(t, 0, 0, 0, 0) && used() - empty < 1100);
    page_in(t, 0, 0, 0, 3); c_release(v); c_release(t); page_in(warm, 0, 0, 0, 2); }   /* let go of while a job that is not handed over yet writes it */
    @autoreleasepool { flush(1); reap(); page_in(({ static obj *w; w = tex(P, P, 1, 1, 98, 0, 8, 0); w; }), 0, 0, 0, 2); flush(1); } usleep(400000); int left = used(); assert(!g_tileall && !g_tileused && !g_tilegone); if (!off) assert(![(id<MTLResidencySet>)g_tileset allocationCount]);
    fprintf(stderr, "%d MB in the end\n", left); printf("%s", left > 330 ? "memory stays\n" : "");
    /* ordinary ones: smaller, with contents, drawn into */
    @autoreleasepool { obj *s = tex(4096, 4096, 1, 1, 98, 0, 8, 0), *d = tex(8192, 8192, 1, 1, 28, 0, 0x28, 0); assert(!s->tiles && !d->tiles); }
    puts("ok"); return 0; }
