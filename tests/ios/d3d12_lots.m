// Direct3D 12 buffers that only the GPU writes are cut from large ones (w64/d3d12_lots.h).
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
enum { MB = 1 << 20, N = 1500 };
static t12 *list, *queue, *up, *down;
static t12 *buffer(uint32_t heap, uint64_t n) { uint8_t d[56] = {0}; uint32_t h[5] = {heap}; t12 *o = 0; d[0] = 1; memcpy(d + 16, &n, 8); d[24] = d[28] = d[30] = d[36] = d[44] = 1; assert(!w_ID3D12Device_CreateCommittedResource(0, h, 0, d, 0, 0, 0, &o) && o->buf); return o; }
static void begin(void) { w_ID3D12GraphicsCommandList_Reset(list, 0, 0); }
static void run(void) { w_ID3D12GraphicsCommandList_Close(list); w_ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &list); hand_over12(); id<MTLCommandBuffer> c = [g12q[0] commandBuffer]; id<MTLBlitCommandEncoder> e = [c blitCommandEncoder]; [e waitForFence:g12f[0]]; [e updateFence:g12f[0]]; [e endEncoding]; [c commit]; [c waitUntilCompleted]; assert(c.status == MTLCommandBufferStatusCompleted); }
/* what a picture does with the memory of what went */
static void picture(void) { @autoreleasepool { exhume(); id<MTLCommandBuffer> c = [g12q[0] commandBuffer]; id<MTLBlitCommandEncoder> e = [c blitCommandEncoder]; [e waitForFence:g12f[0]]; lot_clean(c, e); [e updateFence:g12f[0]]; [e endEncoding]; [c commit]; [c waitUntilCompleted]; usleep(1000); g12frame++; } }
static uint64_t sizes(int i) { static const uint64_t s[] = {16, 1000, 60000, 61440, 61441, 65536, 200000, 1 * MB, 3 * MB + 4}; return s[i % 9]; }
static int zero(const char *p, uint64_t n) { for (uint64_t i = 0; i < n; i++) if (p[i]) return 0; return 1; }

int main(void) { @autoreleasepool {
    init(); if (!g_dev) { puts("no GPU"); return 0; } init12(); uint32_t qd[4] = {0}; w_ID3D12Device_CreateCommandQueue(0, qd, 0, &queue); w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &list); up = buffer(2, 4 * MB); down = buffer(3, 4 * MB); assert(!up->lot && !down->lot);
    static t12 *b[N]; uint64_t want = 0; for (int i = 0; i < N; i++) { b[i] = buffer(1, sizes(i)); want += (sizes(i) + LOT_GAP + 4095) & ~4095ull; }
    for (int i = 0; i < N; i++) { t12 *o = b[i]; uint64_t off; assert(o->lot && !(o->at & 4095) && o->size >= sizes(i) && o->va == o->buf.gpuAddress + o->at && vafind(o->va + 15, &off) == o->buf && off == o->at + 15); void *p = 0; assert(w_ID3D12Resource_Map(o, 0, 0, &p) && !p); for (int k = 0; k < i; k++) assert(b[k]->buf != o->buf || b[k]->at + b[k]->size + LOT_GAP <= o->at || o->at + o->size + LOT_GAP <= b[k]->at); }
    fprintf(stderr, "%d buffers: %llu MB in %u lots of %llu MB\n", N, g12lotn.used >> 20, g12lotn.n, g12lotn.all >> 20); assert(g12lotn.used == want && g12lotn.all < want + want / 8 + LOT); puts("places ok");

    /* full to the last byte: the next one still begins with zeros, and has zeros in front of it, as on Windows */
    memset(up->buf.contents, 0xee, 4 * MB); begin(); for (int i = 0; i < N; i += 2) w_ID3D12GraphicsCommandList_CopyBufferRegion(list, b[i], 0, up, 0, sizes(i)); run();
    for (int i = 0; i < N; i += i < 30 ? 1 : 97) { t12 *o = b[i]; begin(); [blit12(list) copyFromBuffer:o->buf sourceOffset:o->at - 4096 toBuffer:down->buf destinationOffset:0 size:4096 + (sizes(i) & ~3ull)]; run(); char *p = down->buf.contents; assert(zero(p, 4096)); if (i & 1) assert(zero(p + 4096, sizes(i) & ~3ull)); else for (uint64_t k = 0; k < (sizes(i) & ~3ull); k++) assert((uint8_t)p[4096 + k] == 0xee); }
    begin(); w_ID3D12GraphicsCommandList_CopyBufferRegion(list, b[9], 8, b[18 * 2], 0, 8); w_ID3D12GraphicsCommandList_CopyBufferRegion(list, down, 0, b[9], 0, 16); w_ID3D12GraphicsCommandList_CopyResource(list, b[1], b[28 - 18]); run(); char *p = down->buf.contents; assert(zero(p, 8) && (uint8_t)p[8] == 0xee && (uint8_t)p[15] == 0xee);
    begin(); w_ID3D12GraphicsCommandList_CopyBufferRegion(list, down, 0, b[1], 0, 1000); run(); assert((uint8_t)p[0] == 0xee && (uint8_t)p[999] == 0xee); puts("gaps ok");

    /* one that goes keeps its place for four pictures, and the next one there is zero */
    uint32_t lots = g12lotn.n; uint64_t used = g12lotn.used; for (int i = 0; i < N; i += 2) t_release(b[i]); for (int i = 0; i < 4; i++) { picture(); assert(g12lotn.used == used); } picture(); assert(g12lotn.used < used);
    for (int i = 0; i < N; i += 2) b[i] = buffer(1, sizes(i)); assert(g12lotn.used == used && g12lotn.n <= lots);      /* no new lot: they are where others were */
    for (int i = 0; i < N; i += 50) { begin(); w_ID3D12GraphicsCommandList_CopyBufferRegion(list, down, 0, b[i], 0, sizes(i)); run(); assert(zero(p, sizes(i))); } puts("again ok");

    /* a large one has a lot of its own, which goes with it */
    t12 *big = buffer(1, 100 * MB); assert(big->size >= 100 * MB && g12lotn.n == lots + 1); begin(); w_ID3D12GraphicsCommandList_CopyBufferRegion(list, big, 100 * MB - 64, up, 0, 64); w_ID3D12GraphicsCommandList_CopyBufferRegion(list, down, 0, big, 100 * MB - 64, 64); run(); assert((uint8_t)p[63] == 0xee); uint64_t va = big->va, off; t_release(big); for (int i = 0; i < 5; i++) picture(); assert(g12lotn.n == lots && !vafind(va, &off)); puts("large ok");

    /* many threads at once, as a game loads */
    dispatch_apply(8, dispatch_get_global_queue(0, 0), ^(size_t t) { @autoreleasepool { for (int r = 0; r < 40; r++) { t12 *m[60]; for (int i = 0; i < 60; i++) m[i] = buffer(1, sizes((int)t + i + r)); for (int i = 0; i < 60; i++) for (int k = 0; k < i; k++) assert(m[i]->buf != m[k]->buf || m[i]->at != m[k]->at); for (int i = 0; i < 60; i++) t_release(m[i]); } } });
    for (int i = 0; i < 6; i++) picture(); assert(g12lotn.used == used); puts("threads ok");

    /* large ones, when addresses for one and a half are left: the first takes some, the others none. Nobody counts again meanwhile. When there are enough again, files are used again */
    for (int busy = 1; busy; usleep(1000)) { pthread_mutex_lock(&g12lotmu); if (!(busy = g12lotmaking)) g12lotmaking = 1; pthread_mutex_unlock(&g12lotmu); } g12lotroom = 48 << 20;
    { t12 *m[4]; for (int i = 0; i < 4; i++) { if (i == 3) g12lotroom = 1 << 30; m[i] = buffer(1, 32 << 20); assert(m[i]->buf.storageMode == (i % 3 ? MTLStorageModePrivate : MTLStorageModeShared)); } for (int i = 0; i < 4; i++) t_release(m[i]); }
    { uint64_t n = (16 << 20) + 5; uint8_t *z = w64_disk_filled(n); assert(z && !z[0] && !z[n - 1] && !memcmp(z, z + 1, n - 1)); memset(z, 1, n); munmap(z, n); }
    g12lotmaking = 0; for (int i = 0; i < 6; i++) picture(); assert(g12lotn.used == used); puts("few ok");

    for (int i = 0; i < N; i++) t_release(b[i]); for (int i = 0; i < 6; i++) picture(); assert(g12lotn.n == 1 && !g12lotn.used && g12lotn.all == LOT + 16384); puts("gone ok");
    double t = CACurrentMediaTime(); for (int i = 0; i < 2000; i++) b[i % N] = buffer(1, 4096), t_release(b[i % N]); fprintf(stderr, "a small buffer: %.2f us\n", (CACurrentMediaTime() - t) * 1e6 / 2000); return 0; } }
