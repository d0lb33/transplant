// Direct3D 12 textures placed in the same part of a heap share its memory once they need more than the heap has (w64/d3d12_heaps.h).
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
enum { HALF4 = 10, R32 = 41, DEPTH = 40, W = 1024, MB = 1 << 20 };
static t12 *list, *queue, *rtvs, *down;
static void held(void) { for (int i = 0; i < 12; i++) @autoreleasepool { w_ID3D12GraphicsCommandList_Reset(list, 0, 0); w_ID3D12GraphicsCommandList_Close(list); w_ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &list); exhume(); usleep(30000); } }
static void describe(uint8_t *d, uint32_t dim, uint64_t w, uint32_t h, uint32_t fmt, uint32_t flags) { memset(d, 0, 56); uint32_t f[] = {fmt, 1}; d[0] = dim; memcpy(d + 16, &w, 8); memcpy(d + 24, &h, 4); d[28] = d[30] = 1; memcpy(d + 32, f, 8); if (dim == 1) d[44] = 1; memcpy(d + 48, &flags, 4); }
static t12 *heap_of(uint64_t n) { uint8_t d[48] = {0}; uint32_t t = 1; memcpy(d, &n, 8); memcpy(d + 8, &t, 4); t12 *h = 0; assert(!w_ID3D12Device_CreateHeap(0, d, 0, &h)); return h; }
static t12 *place(t12 *h, uint64_t off, uint32_t fmt, uint32_t flags) { uint8_t d[56]; describe(d, 3, W, W, fmt, flags); t12 *o = 0; assert(!w_ID3D12Device_CreatePlacedResource(0, h, off, d, 0, 0, 0, &o)); return o; }
static void begin(void) { w_ID3D12GraphicsCommandList_Reset(list, 0, 0); }
static void run(void) { w_ID3D12GraphicsCommandList_Close(list); id<MTLCommandBuffer> c = [list->cb retain]; w_ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &list); [c waitUntilCompleted]; assert(c.status == MTLCommandBufferStatusCompleted); [c release]; }
static void turn(t12 *to) { uint8_t b[32] = {1}; memcpy(b + 16, &to, 8); w_ID3D12GraphicsCommandList_ResourceBarrier(list, 1, b); }
static void paint(t12 *t, float v) { float c[4] = {v, v, v, v}; slot *s = rtvs->slots; if (RD32(t->desc, 48) & 2) { w_ID3D12Device_CreateDepthStencilView(0, t, 0, s); w_ID3D12GraphicsCommandList_ClearDepthStencilView(list, s, 1, v, 0, 0, 0); } else { w_ID3D12Device_CreateRenderTargetView(0, t, 0, s); w_ID3D12GraphicsCommandList_ClearRenderTargetView(list, s, c, 0, 0); } }
static void take(t12 *t, int k) { uint32_t bpp = RD32(t->desc, 32) == HALF4 ? 8 : 4; uint8_t T[48] = {0}, B[48] = {0}; memcpy(T, &t, 8); memcpy(B, &down, 8); B[8] = 1; uint64_t off = k * 65536; uint32_t f[] = {RD32(t->desc, 32), 64, 64, 1, 64 * bpp}, box[] = {500, 500, 0, 564, 564, 1}; memcpy(B + 16, &off, 8); memcpy(B + 24, f, 20); w_ID3D12GraphicsCommandList_CopyTextureRegion(list, B, 0, 0, 0, T, box); }
static int is(int k, uint32_t fmt, float v) { char *p = (char *)down->buf.contents + k * 65536; for (int i = 0; i < 64 * 64; i++) if ((fmt == HALF4 ? (float)((__fp16 *)p)[4 * i] : ((float *)p)[i]) != v) return 0; return 1; }

int main(void) { @autoreleasepool {
    init(); if (!g_dev) { puts("no GPU"); return 0; } init12(); uint32_t qd[4] = {0}, hd[4] = {2, 64, 0}; w_ID3D12Device_CreateCommandQueue(0, qd, 0, &queue); w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &list); w_ID3D12Device_CreateDescriptorHeap(0, hd, 0, &rtvs);
    uint8_t d[56]; uint32_t rb[5] = {3}; describe(d, 1, 64 * 65536, 1, 0, 0); assert(!w_ID3D12Device_CreateCommittedResource(0, rb, 0, d, 0, 0, 0, &down));
    held(); double start = g_dev.currentAllocatedSize / 1048576.;

    /* one after the other, never two in the same place: each keeps its own memory, and nothing else changes */
    t12 *a = heap_of(64 * MB), *p[24]; for (int i = 0; i < 6; i++) { p[i] = place(a, i * 10 * MB, HALF4, 1); assert(!p[i]->mh); } assert(!a->mh);
    /* in the same place, but still less than the heap: the same. A texture that is only read never shares. */
    t12 *b = heap_of(64 * MB); for (int i = 6; i < 12; i++) { p[i] = place(b, 0, HALF4, 1); assert(!p[i]->mh); } t12 *r = place(b, 0, HALF4, 0); assert(!r->mh && !b->mh); puts("apart ok");

    /* more than the heap: from here on they share it */
    for (int i = 12; i < 24; i++) p[i] = place(b, i % 3 * 16 * MB, i % 4 == 1 ? DEPTH : i % 4 == 2 ? R32 : HALF4, i % 4 == 1 ? 2 : i % 4 == 2 ? 5 : 1); int n = 0; for (int i = 6; i < 24; i++) n += p[i]->mh != nil; assert(b->mh && n >= 9 && !r->mh); assert(b->ref == 1 + n);
    begin(); for (int i = 0; i < 24; i++) { if (i > 11) turn(p[i]); paint(p[i], (i + 1) / 32.f); take(p[i], i); } run();
    for (int i = 0; i < 24; i++) assert(is(i, RD32(p[i]->desc, 32), (i + 1) / 32.f)); puts("turns ok");

    /* the last three lie next to each other: all are still there. So are those with their own memory. */
    begin(); for (int i = 21; i < 24; i++) take(p[i], i); for (int i = 0; i < 8; i++) take(p[i], i); run(); for (int i = 21; i < 24; i++) assert(is(i, RD32(p[i]->desc, 32), (i + 1) / 32.f)); for (int i = 0; i < 8; i++) assert(is(i, HALF4, (i + 1) / 32.f)); puts("beside ok");

    /* the program lets go of the heap first */
    t_release(b); begin(); turn(p[21]); paint(p[21], .5f); take(p[21], 21); run(); assert(is(21, RD32(p[21]->desc, 32), .5f)); for (int i = 0; i < 24; i++) t_release(p[i]); t_release(r); t_release(a); assert(!g12turns.n && !g12turns.b && !g12turns.heaps); held(); double none = g_dev.currentAllocatedSize / 1048576.; fprintf(stderr, "%.0f MB before, %.0f MB after all are gone\n", start, none); assert(none < start + 20); puts("destroy ok");

    /* what it is for: 40 textures of 8 MB in a heap of 64 */
    t12 *h = heap_of(64 * MB), *q[40]; for (int i = 0; i < 40; i++) q[i] = place(h, i % 6 * 10 * MB, HALF4, 1); begin(); for (int i = 0; i < 40; i++) { turn(q[i]); paint(q[i], i); take(q[i], i); } run(); for (int i = 0; i < 40; i++) assert(is(i, HALF4, i)); held(); double all = g_dev.currentAllocatedSize / 1048576.; fprintf(stderr, "40 textures of 8 MB took %.0f MB\n", all - none); assert(all - none < 64 + 64 + 10); g12turns.n > 20 ? puts("memory ok") : 0;
    return 0; } }
