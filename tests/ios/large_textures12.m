// Very large Direct3D 12 textures get memory for the parts that are written (w64/d3d11_tiles.h, written12). argv[1]: it is off.
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
static int used(void) { task_vm_info_data_t v = {0}; mach_msg_type_number_t n = TASK_VM_INFO_COUNT; task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&v, &n); return (int)(v.phys_footprint >> 20); }
enum { P = 528, RB = (P / 4 * 16 + 255) & ~255, ALL = RB * (P / 4), W = 31 * P, H = 26 * P, SLICES = 3 };
static t12 *list[3], *queue[3], *up, *down;
static t12 *res(uint32_t heap, uint32_t dim, uint64_t w, uint32_t h, uint32_t arr, uint32_t mips, uint32_t fmt, uint32_t flags) { uint8_t d[56] = {0}; uint32_t k[5] = {heap}; t12 *o = 0; memcpy(d, &dim, 4); memcpy(d + 16, &w, 8); memcpy(d + 24, &h, 4);
    *(uint16_t *)(d + 28) = arr; *(uint16_t *)(d + 30) = mips; memcpy(d + 32, &fmt, 4); d[36] = 1; d[44] = dim == 1; memcpy(d + 48, &flags, 4); assert(!w_ID3D12Device_CreateCommittedResource(0, k, 0, d, 0, 0, 0, &o) && o); return o; }
static void begin(int k) { w_ID3D12GraphicsCommandList_Reset(list[k], 0, 0); }
static void close_(int k) { w_ID3D12GraphicsCommandList_Close(list[k]); }
static void wait_(int k) { hand_over12(); id<MTLCommandBuffer> c = [g12q[k] commandBuffer]; [c commit]; [c waitUntilCompleted]; assert(!c.error); }
static void run(int k) { close_(k); w_ID3D12CommandQueue_ExecuteCommandLists(queue[k], 1, &list[k]); wait_(k); }
static void spot(uint8_t *l, t12 *r, uint32_t sub, uint32_t fmt, uint64_t off) { memset(l, 0, 48); memcpy(l, &r, 8); uint32_t buf = r->buf != nil; memcpy(l + 8, &buf, 4); if (!buf) { memcpy(l + 16, &sub, 4); return; } uint32_t f[5] = {fmt, fmt == 98 ? P : P / 4, fmt == 98 ? P : P / 4, 1, RB}; memcpy(l + 16, &off, 8); memcpy(l + 24, f, 20); }
static void paste(int k, t12 *to, uint32_t sub, uint32_t x, uint32_t y, t12 *from, uint32_t fsub, const uint32_t *box, uint32_t fmt) { uint8_t d[48], s[48]; spot(d, to, sub, fmt, 0); spot(s, from, fsub, fmt, 0); w_ID3D12GraphicsCommandList_CopyTextureRegion(list[k], d, x, y, 0, s, box); }
static void fill(uint32_t k) { uint8_t *p = up->buf.contents; for (uint32_t i = 0; i < ALL; i++) p[i] = (uint8_t)(i * 7 + i / 251 + k * 31); }
static void page_in(int q, t12 *t, uint32_t sub, uint32_t x, uint32_t y, uint32_t k) { fill(k); begin(q); paste(q, t, sub, x, y, up, 0, 0, 98); run(q); }
static int is(int q, t12 *t, uint32_t sub, uint32_t x, uint32_t y, int k) { uint32_t b[6] = {x, y, 0, x + P, y + P, 1}; begin(q); paste(q, down, 0, 0, 0, t, sub, b, 98); run(q); const uint8_t *g = down->buf.contents; if (k >= 0) fill(k);
    for (uint32_t r = 0; r < P / 4; r++) for (uint32_t i = 0; i < P / 4 * 16; i++) if (g[r * RB + i] != (k < 0 ? 0 : ((uint8_t *)up->buf.contents)[r * RB + i])) return 0; return 1; }
int main(int argc, char **argv) { int off = argc > 1; @autoreleasepool { @autoreleasepool {
    init(); if (!g_dev) { puts("no GPU"); return 0; } if (TILES_OK) { if (![g_dev supportsPlacementSparse]) { puts("no GPU"); return 0; } } else { puts("no GPU"); return 0; } init12();
    static const uint32_t type[3] = {0, 2, 3}; for (int k = 0; k < 3; k++) { uint32_t qd[4] = {type[k]}; w_ID3D12Device_CreateCommandQueue(0, qd, 0, &queue[k]); w_ID3D12Device_CreateCommandList(0, 0, type[k], 0, 0, 0, &list[k]); close_(k); }
    up = res(2, 1, ALL, 1, 1, 1, 0, 0); down = res(3, 1, ALL, 1, 1, 1, 0, 0); t12 *warm = res(1, 3, P, P, 1, 1, 98, 0); page_in(0, warm, 0, 0, 0, 1); assert(is(0, warm, 0, 0, 0, 1)); int empty = used();
    t12 *t = res(1, 3, W, H, SLICES, 2, 98, 0); assert(!t->tiles == off && !t->pk == !off); page_in(0, t, 0, 0, 0, 5); int got = used() - empty; printf("one page: %s\n", got > 400 ? "all of it" : got < 80 ? "a part" : "too much"); fprintf(stderr, "first page %d MB; ", got);
    /* pages that share tiles with their neighbours, in every slice and both levels, written and read on all queues */
    for (uint32_t k = 0; k < 60; k++) { page_in(k % 3, t, k % SLICES * 2, k % 31 * P, k / 31 * P, k); if (k % 4 == 0) page_in((k + 1) % 3, t, k % SLICES * 2 + 1, k / 4 % 15 * P, 11 * P, 100 + k); } page_in(1, t, 2, P, 0, 200);
    for (uint32_t k = 0; k < 60; k++) { if (!is((k + 1) % 3, t, k % SLICES * 2, k % 31 * P, k / 31 * P, k == 1 ? 200 : k)) printf("page %u is wrong\n", k); if (k % 4 == 0 && !is(k % 3, t, k % SLICES * 2 + 1, k / 4 % 15 * P, 11 * P, 100 + k)) printf("page %u of the second level is wrong\n", k); }
    assert(is(0, t, 0, 20 * P, 20 * P, -1) && is(2, t, 5, 0, 0, -1));   /* nothing was written there */
    /* blocks that a shader made lie in a texture whose every texel is a block */
    t12 *blocks = res(1, 3, P / 4, P / 4, 1, 1, 3, 4); fill(77); begin(0); paste(0, blocks, 0, 0, 0, up, 0, 0, 3); paste(0, t, 4, 30 * P, 25 * P, blocks, 0, 0, 0); page_in(1, warm, 0, 0, 0, 78); paste(0, t, 4, 7 * P, 13 * P, warm, 0, 0, 0); fill(77); run(0);
    assert(is(0, t, 4, 30 * P, 25 * P, 77) && is(1, t, 4, 7 * P, 13 * P, 78));
    /* read as a game reads it: by its number in a table, with nothing that tells Metal what the work uses. Solid blocks of BC7 make it easy to compare */
    { uint8_t *b = up->buf.contents; static const uint8_t white[16] = {0x40, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff}; for (uint32_t i = 0; i < ALL / 16; i++) memcpy(b + 16 * i, white, 16); begin(0); paste(0, t, 2, 20 * P, 3 * P, up, 0, 0, 98); run(0);
      id<MTLLibrary> lib = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; struct table { texture2d_array<float> t; }; kernel void k(constant table &a [[buffer(0)]], device float4 *o [[buffer(1)]], uint i [[thread_position_in_grid]]) { o[i] = a.t.read(uint2(i ? 24 : 20, 3) * 528 + 7, 1); }" options:nil error:nil]; id<MTLComputePipelineState> ps = [g_dev newComputePipelineStateWithFunction:[lib newFunctionWithName:@"k"] error:nil]; assert(ps);
      MTLResourceID id_ = [t->tex newTextureViewWithPixelFormat:t->tex.pixelFormat textureType:MTLTextureType2DArray levels:NSMakeRange(0, 2) slices:NSMakeRange(0, SLICES)].gpuResourceID; id<MTLBuffer> table = [g_dev newBufferWithBytes:&id_ length:8 options:0], o = [g_dev newBufferWithLength:32 options:0];
      setcommit(); id<MTLCommandBuffer> c = [g12q[0] commandBuffer]; id<MTLComputeCommandEncoder> e = [c computeCommandEncoder]; [e setComputePipelineState:ps]; [e setBuffer:table offset:0 atIndex:0]; [e setBuffer:o offset:0 atIndex:1]; [e dispatchThreads:MTLSizeMake(2, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)]; [e endEncoding]; [c commit]; [c waitUntilCompleted];
      const float *f = o.contents; fprintf(stderr, "read through a table: %.2f %.2f %.2f %.2f, empty %.2f %.2f; ", f[0], f[1], f[2], f[3], f[4], f[7]); assert(!c.error && f[0] > .9 && f[1] > .9 && f[2] > .9 && f[3] > .9 && !f[4] && !f[7]); }
    /* recorded by many threads, and run afterwards in another order */
    enum { N = 24 }; static t12 *l[N], *src[N]; for (int i = 0; i < N; i++) { w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &l[i]); src[i] = res(1, 3, P, P, 1, 1, 98, 0); page_in(0, src[i], 0, 0, 0, 150 + i); }
    dispatch_apply(N, dispatch_get_global_queue(0, 0), ^(size_t i) { @autoreleasepool { uint8_t d[48], s[48]; spot(d, t, 2, 98, 0); spot(s, src[i], 0, 98, 0); w_ID3D12GraphicsCommandList_CopyTextureRegion(l[i], d, (uint32_t)i * P, 17 * P, 0, s, 0); w_ID3D12GraphicsCommandList_Close(l[i]); } });
    for (int i = N; i--;) w_ID3D12CommandQueue_ExecuteCommandLists(queue[0], 1, &l[i]); wait_(0); for (int i = 0; i < N; i++) assert(is(0, t, 2, i * P, 17 * P, 150 + i)); for (int i = 0; i < N; i++) t_release(l[i]), t_release(src[i]);
    /* a copy of all of it */
    t12 *u = res(1, 3, W, H, 1, 1, 98, 0), *v = res(1, 3, W, H, 1, 1, 98, 0); assert(!u->tiles == off); page_in(0, u, 0, 5 * P, 6 * P, 9); begin(0); w_ID3D12GraphicsCommandList_CopyResource(list[0], v, u); run(0); assert(is(0, v, 0, 5 * P, 6 * P, 9) && is(0, v, 0, 9 * P, 6 * P, -1)); t_release(u); t_release(v);
    t12 *s = res(1, 3, 4096, 4096, 1, 1, 98, 0), *d = res(1, 3, 8192, 8192, 1, 1, 28, 1); assert(!s->tiles && !d->tiles); t_release(s); t_release(d);   /* ordinary ones: small, drawn into */
    t_release(t); }
    for (int i = 0; i < 7; i++) @autoreleasepool { exhume(); id<MTLCommandBuffer> c = [g12q[0] commandBuffer]; tiles_free(c); [c commit]; [c waitUntilCompleted]; } usleep(200000); assert(!g_tileall && !g_tileused && !g_tilegone); if (!off) assert(![(id)g_tileset allocationCount]);
    puts("ok"); return 0; } }
