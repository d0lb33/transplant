// Large Direct3D 12 buffers have memory of their own, which goes with them or to a file while nothing uses them (w64/d3d12_lots.h, w64/d3d12_park.h).
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
static uint64_t limit; id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return limit; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
enum { KB = 1 << 10, MB = 1 << 20, N = 240 };
static t12 *list, *queue, *copies, *copier, *up, *down, *heap, *cpu, *ready; static uint64_t ready_at; static id<MTLComputePipelineState> peek, typed; static id<MTLBuffer> seen;
static double held(void) { task_vm_info_data_t v = {0}; mach_msg_type_number_t n = TASK_VM_INFO_COUNT; task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&v, &n); return v.phys_footprint / 1048576.; }
static t12 *buffer(uint32_t kind, uint64_t n) { uint8_t d[56] = {0}; uint32_t h[5] = {kind}; d[0] = 1; memcpy(d + 16, &n, 8); d[24] = d[28] = d[30] = d[36] = d[44] = 1; t12 *o = 0; assert(!w_ID3D12Device_CreateCommittedResource(0, h, 0, d, 0, 0, 0, &o)); return o; }
static uint32_t word(uint32_t seed, uint64_t i) { uint32_t x = seed * 2654435761u + (uint32_t)i * 2246822519u; return x ^ x >> 15; }
static void begin(void) { w_ID3D12GraphicsCommandList_Reset(list, 0, 0); }
static void run(void) { w_ID3D12GraphicsCommandList_Close(list); id<MTLCommandBuffer> c = [list->cb retain]; w_ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &list); hand_over12(); [c waitUntilCompleted]; assert(c.status == MTLCommandBufferStatusCompleted); [c release]; }
static void fill(t12 *b, uint32_t seed) { uint64_t n = RD64(b->desc, 16); uint32_t *p = up->buf.contents; for (uint64_t i = 0; i < n / 4; i++) p[i] = word(seed, i); begin(); w_ID3D12GraphicsCommandList_CopyBufferRegion(list, b, 0, up, 0, n); run(); }
static int right(t12 *b, uint32_t seed) { uint64_t n = RD64(b->desc, 16); uint32_t *p = down->buf.contents; memset(p, 0, n); begin(); w_ID3D12GraphicsCommandList_CopyBufferRegion(list, down, 0, b, 0, n); run(); for (uint64_t i = 0; i < n / 4; i++) if (p[i] != word(seed, i)) return 0; return 1; }
/* what the GPU finds at an address, in the list that is open: in place of the program's own shader */
static void look(uint64_t a) { if (list->be || list->re || list->ce) endl(list); id<MTLComputeCommandEncoder> e = [list->cb computeCommandEncoder]; [e waitForFence:g12f[0]]; [e setComputePipelineState:peek]; [e setBytes:&a length:8 atIndex:0]; [e setBuffer:seen offset:0 atIndex:1]; [e dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)]; [e updateFence:g12f[0]]; [e endEncoding]; }
static uint32_t saw(void) { return *(uint32_t *)seen.contents; }
static void picture(void) { @autoreleasepool { exhume(); park12(); sweep_parts(); id<MTLCommandBuffer> c = [g12q[0] commandBuffer]; id<MTLBlitCommandEncoder> e = [c blitCommandEncoder]; [e waitForFence:g12f[0]]; lot_clean(c, e); [e updateFence:g12f[0]]; [e endEncoding]; [c commit]; [c waitUntilCompleted]; usleep(1000); } }
static void frames(double s) { double t = CACurrentMediaTime(); while (CACurrentMediaTime() - t < s) { picture(); usleep(3000); } }
static int state(t12 *b) { assert(b->pk); return pk(b->pk)->st; }
/* without the wait for the clock, which the first time has (unused) */
static int quick; static void wait_away(t12 **b, int n) { for (int i = 0; i < n && quick; i++) { assert(!pk(b[i]->pk)->used); pk(b[i]->pk)->seen = g_sec - 9; } for (int k = 0; k < 2000; k++) { int all = 1; for (int i = 0; i < n; i++) all &= state(b[i]) == AWAY; if (all) return; picture(); usleep(3000); } assert(!"they do not leave"); }
static uint64_t sizes(int i) { static const uint64_t s[] = {64 * KB, 65 * KB, 200000, 1 * MB, 3 * MB + 4}; return s[i % 5]; }

int main(void) { @autoreleasepool {
    init(); if (!g_dev) { puts("no GPU"); return 0; } setenv("W64_PARK_TEXTURES", "1", 1); setenv("W64_PARK_AFTER", "1", 1); init12(); NSError *er = nil;
    uint32_t qd[4] = {0}, qc[4] = {3}, hd[4] = {0, 64, 1}, cd[4] = {0, 64, 0}; w_ID3D12Device_CreateCommandQueue(0, qd, 0, &queue); w_ID3D12Device_CreateCommandQueue(0, qc, 0, &copier); w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &list); w_ID3D12Device_CreateCommandList(0, 0, 3, 0, 0, 0, &copies); w_ID3D12Device_CreateDescriptorHeap(0, hd, 0, &heap); w_ID3D12Device_CreateDescriptorHeap(0, cd, 0, &cpu); w_ID3D12Device_CreateFence(0, 0, 0, 0, &ready);
    up = buffer(2, 8 * MB); down = buffer(3, 8 * MB); seen = [g_dev newBufferWithLength:16 options:0];
    id<MTLLibrary> l = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; kernel void peek(constant ulong &a [[buffer(0)]], device uint &o [[buffer(1)]]) { o = *(device uint *)a; }\n"
        "struct S { ulong a; texture_buffer<uint> t; ulong c; }; kernel void typed(device S &s [[buffer(0)]], device uint &o [[buffer(1)]]) { o = s.t.read(uint(9)).x; }" options:nil error:&er]; if (!l) NSLog(@"%@", er); peek = [g_dev newComputePipelineStateWithFunction:[l newFunctionWithName:@"peek"] error:&er]; typed = [g_dev newComputePipelineStateWithFunction:[l newFunctionWithName:@"typed"] error:&er];
    /* no addresses for files from here on, and nobody counts them again */
    for (int busy = 1; busy; usleep(1000)) { pthread_mutex_lock(&g12lotmu); if (!(busy = g12lotmaking)) g12lotmaking = 1; pthread_mutex_unlock(&g12lotmu); } g12lotroom = 0;
    t12 *small = buffer(1, 1000); assert(!small->pages && !small->pk); t12 *first = buffer(1, LARGE); if (!first->pages) { puts("no pages"); return 0; } assert(large_at(first->va) == first->pk && large_at(first->va + LARGE - 1) == first->pk && !large_at(first->va - 1) && !large_at(first->va + LARGE) && !large_at(small->va));

    /* they are zero, as is what lies in front and behind, and one that goes gives its memory back although its neighbors stay */
    static t12 *b[N]; uint64_t want = 0; double none = held(); for (int i = 0; i < N; i++) { b[i] = buffer(1, sizes(i)); assert(b[i]->pages && b[i]->size >= sizes(i)); want += b[i]->size; } assert(g12largen.b == (int64_t)(want + first->size) && g12largen.n == N + 1);
    for (int i = 0; i < N; i++) fill(b[i], i); double all = held(), had = g_dev.currentAllocatedSize; assert(all - none > want / MB * .9); for (int i = 0; i < N; i++) assert(right(b[i], i));
    for (int i = 0; i < 10; i++) { begin(); look(b[i]->va - 4); run(); assert(!saw()); begin(); look(b[i]->va + b[i]->size); run(); assert(!saw()); }
    for (int i = 0; i < N; i += 2) t_release(b[i]); for (int i = 0; i < 4; i++) picture(); assert(g12largen.n == N + 1); for (int i = 0; i < 6; i++) picture(); assert(g12largen.n == N / 2 + 1); double half = held();
    fprintf(stderr, "%d buffers, %llu MB: %.0f MB, %.0f without every other one\n", N, want / MB, all - none, half - none); assert(had - g_dev.currentAllocatedSize > want * .45);     /* what the system counts is exact only later */
    for (int i = 0; i < N; i += 2) { b[i] = buffer(1, sizes(i)); uint32_t *p = down->buf.contents; memset(p, 1, b[i]->size); begin(); [blit12(list) copyFromBuffer:b[i]->buf sourceOffset:b[i]->at toBuffer:down->buf destinationOffset:0 size:b[i]->size]; run(); for (uint64_t k = 0; k < b[i]->size / 4; k++) assert(!p[k]); fill(b[i], i); }
    for (int i = 0; i < N; i++) assert(right(b[i], i)); puts("memory ok");

    /* unused, they leave, and have the same contents when they are back */
    all = held(); had = g_dev.currentAllocatedSize; wait_away(b, N); frames(.1); double gone = held(); assert(had - g_dev.currentAllocatedSize > want * .95); fprintf(stderr, "all of them in files: %.0f MB less, %llu MB in files\n", all - gone, g_parked / MB); assert(all - gone > want / MB * .5);
    for (int i = 0; i < N; i++) { assert(right(b[i], i) && state(b[i]) == HERE); } puts("leave ok"); quick = 1;

    wait_away(b, N); { begin(); double t = CACurrentMediaTime(); for (int i = 0; i < N; i++) w_ID3D12GraphicsCommandList_SetComputeRootShaderResourceView(list, 0, b[i]->va); double u = CACurrentMediaTime(); run(); fprintf(stderr, "%d of them, %llu MB, back in one list: %.1f ms to name them, %.1f ms until the GPU has them\n", N, want / MB, (u - t) * 1e3, (CACurrentMediaTime() - u) * 1e3); }

    /* every way to name one brings it back before the GPU reads it, and keeps it while the list is open. W: a number of its contents */
    #define W 777
    void (^how[])(t12 *) = {
        ^(t12 *t) { w_ID3D12GraphicsCommandList_SetComputeRootShaderResourceView(list, 0, t->va + 64); }, ^(t12 *t) { w_ID3D12GraphicsCommandList_SetGraphicsRootConstantBufferView(list, 0, t->va); }, ^(t12 *t) { w_ID3D12GraphicsCommandList_SetComputeRootUnorderedAccessView(list, 0, t->va); },
        ^(t12 *t) { struct { uint64_t va; uint32_t n, st; } v[2] = {{0}, {t->va + 4096, 65536, 16}}; w_ID3D12GraphicsCommandList_IASetVertexBuffers(list, 2, 2, (void *)v); }, ^(t12 *t) { struct { uint64_t va; uint32_t n, f; } v = {t->va + 6, 600, 57}; w_ID3D12GraphicsCommandList_IASetIndexBuffer(list, (void *)&v); },
        ^(t12 *t) { uint32_t a[4] = {2}; struct { uint32_t st, n; void *p; } __attribute__((packed)) d = {12, 1, a}; t12 *s = 0; w_ID3D12Device_CreateCommandSignature(0, (void *)&d, 0, 0, &s); w_ID3D12GraphicsCommandList_ExecuteIndirect(list, s, 1, t, 0, 0, 0); t_release(s); }, ^(t12 *t) { uint32_t a[4] = {2}; struct { uint32_t st, n; void *p; } __attribute__((packed)) d = {12, 1, a}; t12 *s = 0; w_ID3D12Device_CreateCommandSignature(0, (void *)&d, 0, 0, &s); w_ID3D12GraphicsCommandList_ExecuteIndirect(list, s, 1, up, 0, t, 0); t_release(s); },
        ^(t12 *t) { uint64_t p[2] = {t->va + 16, word(t == b[7] ? 7 : 0, 4)}; w_ID3D12GraphicsCommandList2_WriteBufferImmediate(list, 1, p, 0); }, ^(t12 *t) { w_ID3D12GraphicsCommandList_CopyBufferRegion(list, t, 32, t, 32, 0); w_ID3D12GraphicsCommandList_CopyBufferRegion(list, down, 0, t, 0, 64); } };
    int ways = sizeof how / sizeof *how; for (int i = 0; i < ways; i++) { t12 *t = b[7]; wait_away(&t, 1); begin(); how[i](t); if (state(t) != HERE || pk(t->pk)->used != 1) { fprintf(stderr, "way %d\n", i); abort(); } look(t->va + 4 * W); double u = CACurrentMediaTime(); if (!i) { while (CACurrentMediaTime() - u < 2.2) picture(); assert(state(t) == HERE); } run(); if (saw() != word(7, W)) { fprintf(stderr, "way %d: wrong contents\n", i); abort(); } usleep(2000); assert(!pk(t->pk)->used && right(t, 7)); }
    puts("ways ok");

    /* tables. Those that only the processor sees do not count */
    { t12 *t = b[8]; struct { uint32_t f, dim, map, pad; uint64_t first; uint32_t n, st, fl; } raw = {39, 1, 0x1688, 0, 4, 1000, 0, 1}, ty = {42, 1, 0x1688, 0, W - 9, 1000, 0, 0}; uint64_t cb[2] = {t->va + 256, 256}; w_ID3D12Device_CreateShaderResourceView(0, t, (void *)&raw, cpu->slots); w_ID3D12Device_CreateShaderResourceView(0, t, (void *)&ty, cpu->slots + 1); w_ID3D12Device_CreateConstantBufferView(0, cb, cpu->slots + 2);
        uint64_t uav[5] = {42 | 1ull << 32, 8, 100}; w_ID3D12Device_CreateUnorderedAccessView(0, t, 0, (void *)uav, cpu->slots + 3); assert(!pk(t->pk)->used);
        for (int i = 0; i < 4; i++) { wait_away(&t, 1); w_ID3D12Device_CopyDescriptorsSimple(0, 1, heap->slots + 5, cpu->slots + i, 0); assert(state(t) == HERE && pk(t->pk)->used == 1); begin();
            if (i == 1) { id<MTLComputeCommandEncoder> e = [list->cb computeCommandEncoder]; [e setComputePipelineState:typed]; [e setBuffer:heap->buf offset:24 * 5 atIndex:0]; [e setBuffer:seen offset:0 atIndex:1]; [e dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)]; [e endEncoding]; } else look(t->va + 4 * W); run(); assert(saw() == word(8, W));
            frames(i == 1 ? 2.2 : .05); assert(state(t) == HERE); slot no = {0}; setslot(heap->slots + 5, &no); assert(!pk(t->pk)->used); }
        /* a view with a counter names two: both stay */
        t12 *c = b[9], *d = buffer(1, LARGE); uint64_t app[5] = {0 | 1ull << 32, 0, 100 | 16ull << 32, 0, 0}; w_ID3D12Device_CreateUnorderedAccessView(0, d, c, (void *)app, heap->slots + 6); assert(pk(d->pk)->used == 1 && pk(c->pk)->used == 1); frames(2.2); assert(state(d) == HERE && state(c) == HERE); uint32_t n = d->pk; t_release(d); assert(!pk(n)->used); slot no = {0}; setslot(heap->slots + 6, &no); assert(!pk(c->pk)->used); } puts("tables ok");

    /* a list of the copy queue, which only notes its copies; and a write into one that is away leaves the rest as it was */
    { t12 *t = b[11]; wait_away(&t, 1); uint32_t *p = up->buf.contents; for (int i = 0; i < 1000; i++) p[i] = word(11, 5000 + i); w_ID3D12GraphicsCommandList_Reset(copies, 0, 0); w_ID3D12GraphicsCommandList_CopyBufferRegion(copies, t, 20000, up, 0, 4000); assert(pk(t->pk)->used == 1 && copies->L->noting); w_ID3D12GraphicsCommandList_Close(copies); w_ID3D12CommandQueue_ExecuteCommandLists(copier, 1, &copies); w_ID3D12CommandQueue_Signal(copier, ready, ++ready_at); w_ID3D12Fence_SetEventOnCompletion(ready, ready_at, 0); assert(right(t, 11)); usleep(2000); assert(!pk(t->pk)->used);
        wait_away(&t, 1); begin(); w_ID3D12GraphicsCommandList_CopyBufferRegion(list, t, 0, up, 0, 0); w_ID3D12GraphicsCommandList_SetComputeRootShaderResourceView(list, 0, t->va); assert(pk(t->pk)->used == 1); begin(); assert(!pk(t->pk)->used); run(); wait_away(&t, 1); assert(right(t, 11)); } puts("lists ok");

    /* they may go at any time: while away, on their way out, and while a table or a list still names them */
    { wait_away(b + 20, 20); for (int i = 20; i < 30; i++) t_release(b[i]); for (int i = 30; i < 40; i++) assert(right(b[i], i)); for (int k = 0; k < 400; k++) { int out = 0; picture(); for (int i = 30; i < 40; i++) out |= state(b[i]) == LEAVING; if (out) break; usleep(3000); } for (int i = 30; i < 40; i++) t_release(b[i]); for (int i = 0; i < 8; i++) picture();
        for (int i = 20; i < 40; i++) { b[i] = buffer(1, sizes(i)); fill(b[i], i); } for (int i = 20; i < 40; i++) assert(right(b[i], i));
        t12 *t = buffer(1, MB); fill(t, 5); uint32_t n = t->pk; struct { uint32_t f, dim, map, pad; uint64_t first; uint32_t n, st, fl; } ty = {42, 1, 0x1688, 0, 0, 1000, 0, 0}; w_ID3D12Device_CreateShaderResourceView(0, t, (void *)&ty, heap->slots + 9); begin(); w_ID3D12GraphicsCommandList_SetComputeRootShaderResourceView(list, 0, t->va); look(t->va + 4 * W); uint64_t a = t->va; t_release(t); run(); assert(saw() == word(5, W) && !large_at(a) && pk(n)->used == 1); slot no = {0}; setslot(heap->slots + 9, &no); assert(!pk(n)->used); for (int i = 0; i < 8; i++) picture(); } puts("destroy ok");

    /* many threads make, name and drop them while others leave */
    { dispatch_semaphore_t done = dispatch_semaphore_create(0); dispatch_async(dispatch_get_global_queue(0, 0), ^{ dispatch_apply(8, dispatch_get_global_queue(0, 0), ^(size_t k) { @autoreleasepool { t12 *m = 0; w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &m); for (int r = 0; r < 300; r++) { t12 *x = buffer(1, sizes((int)k + r)), *y = b[(k * 31 + r * 7) % N]; w_ID3D12GraphicsCommandList_Reset(m, 0, 0); w_ID3D12GraphicsCommandList_SetComputeRootShaderResourceView(m, 0, x->va); w_ID3D12GraphicsCommandList_SetComputeRootShaderResourceView(m, 0, y->va); assert(state(y) == HERE); uint64_t cb[2] = {y->va, 256}; w_ID3D12Device_CreateConstantBufferView(0, cb, heap->slots + 10 + k); w_ID3D12GraphicsCommandList_Reset(m, 0, 0); t_release(x); if (r % 40 == 0) usleep(30000); } slot no = {0}; setslot(heap->slots + 10 + k, &no); w_ID3D12GraphicsCommandList_Reset(m, 0, 0); t_release(m); } }); dispatch_semaphore_signal(done); });
        while (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2000000))) picture(); dispatch_release(done); for (int i = 0; i < N; i++) { assert(!pk(b[i]->pk)->used); assert(right(b[i], i)); } for (int i = 0; i < 8; i++) picture(); int n = state(first) != AWAY; for (int i = 0; i < N; i++) n += state(b[i]) != AWAY; assert(g12largen.n == n); } puts("threads ok");

    /* a game that loads without a picture: above three quarters of the limit they leave a moment after the last copy */
    { static t12 *m[200]; double was = g_dev.currentAllocatedSize / (double)MB, most = 0; uint32_t out = 0; limit = (uint64_t)((was + 300) / .75) * MB; for (int i = 0; i < 200; i++) { m[i] = buffer(1, 4 * MB); fill(m[i], i); usleep(2000); double now = g_dev.currentAllocatedSize / (double)MB; g_foot = (uint64_t)now * MB; most = MAX(most, now); }
      for (int i = 0; i < 200; i++) out += state(m[i]) == AWAY; fprintf(stderr, "800 MB filled, and three quarters of the limit were 300 more than before: %.0f MB at most, %u of 200 left\n", most - was, out); assert(out > 80 && most - was < 600);
      limit = 0; g_foot = 0; for (int i = 0; i < 200; i += 9) assert(right(m[i], i)); for (int i = 0; i < 200; i++) t_release(m[i]); for (int i = 0; i < 8; i++) picture(); } puts("load ok");

    /* commands that hold addresses: nothing leaves from now on, and what was away is back */
    { wait_away(b, N); uint32_t a[8] = {3, 0, 0, 0, 1}; struct { uint32_t st, n; void *p; } __attribute__((packed)) d = {32, 2, a}; t12 *s = 0; w_ID3D12Device_CreateCommandSignature(0, (void *)&d, 0, 0, &s); for (int i = 0; i < N; i++) assert(state(b[i]) == HERE); frames(2.2); t12 *x = buffer(1, MB); fill(x, 3); frames(2.2); for (int i = 0; i < N; i++) assert(state(b[i]) == HERE && right(b[i], i)); assert(!x->pk || state(x) == HERE); } puts("addresses ok");

    for (int i = 0; i < N; i++) t_release(b[i]); for (int i = 0; i < 8; i++) picture(); double t = CACurrentMediaTime(); for (int i = 0; i < 2000; i++) b[i % N] = buffer(1, LARGE), t_release(b[i % N]); fprintf(stderr, "a large buffer: %.2f us\n", (CACurrentMediaTime() - t) * 1e6 / 2000); return 0; } }
