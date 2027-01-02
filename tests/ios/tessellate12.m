// Tessellated Direct3D 12 draws (tools/tessellate.hlsl, w64/d3d12.h mesh11): a target full of patches whose sides have all kinds of factors.
// They are bent, so that a point that only one of two neighbors has leaves a gap. Each pixel has to be drawn exactly once.
// probe <shader folder> <folder of vs, hs, ds, ps and root signature>
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; } void w64_memory_now(uint64_t *a, uint64_t *b, uint64_t *c) { if (b) *b = 1ull << 33; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
enum { N = 1024, CELLS = 16 };
#define L(n, ...) w_ID3D12GraphicsCommandList_##n(list, ##__VA_ARGS__)
static const char *from;
static NSData *file(const char *name) { NSData *d = [[NSData alloc] initWithContentsOfFile:[NSString stringWithFormat:@"%s/%s", from, name]]; assert(d.length); return d; }
static t12 *buffer(uint32_t n) { uint8_t d[56] = {0}; uint32_t up[5] = {2}; uint64_t w = n; d[0] = 1; memcpy(d + 16, &w, 8); d[24] = d[28] = d[30] = d[36] = d[44] = 1; t12 *b = 0; assert(!w_ID3D12Device_CreateCommittedResource(0, up, 0, d, 0, 0, 0, &b) && b && b->buf); return b; }
int main(int argc, char **argv) { @autoreleasepool {
    from = argv[2]; init(); if (!g_dev) { puts("no GPU"); return 0; } init12(); g12sc = @(argv[1]); int quad = atoi(file("sides").bytes) == 4;
    t12 *list = 0, *queue = 0, *heap = 0; uint32_t qd[4] = {0}, hd[4] = {0, 64, 1}; w_ID3D12Device_CreateCommandQueue(0, qd, 0, &queue); w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &list); w_ID3D12Device_CreateDescriptorHeap(0, hd, 0, &heap);
    uint8_t td[56] = {0}; uint32_t hp[5] = {1}, one = 1, flags = 1, f[] = {41, 1}, h = N; uint64_t W = N; td[0] = 3; memcpy(td + 16, &W, 8); memcpy(td + 24, &h, 4); td[28] = td[30] = 1; memcpy(td + 32, f, 8); memcpy(td + 48, &flags, 4); t12 *rt = 0; assert(!w_ID3D12Device_CreateCommittedResource(0, hp, 0, td, 0, 0, 0, &rt) && rt->tex); slot rtv = {0}; w_ID3D12Device_CreateRenderTargetView(0, rt, 0, &rtv);
    NSData *rc = file("root.rts"), *code[5] = {file("vs.dxc"), file("ps.dxc"), file("ds.dxc"), file("hs.dxc")}; t12 *root = 0, *g = 0; assert(!w_ID3D12Device_CreateRootSignature(0, 0, rc.bytes, rc.length, 0, &root) && root);
    uint8_t d[656] = {0}; memcpy(d, &root, 8); for (int i = 0; i < 4; i++) { const void *p = code[i].bytes; uint64_t n = code[i].length; memcpy(d + 8 + 16 * i, &p, 8); memcpy(d + 16 + 16 * i, &n, 8); }
    uint32_t add[10] = {1, 0, 2, 2, 1, 2, 2, 1, 0, 15}, r[] = {3, 3, 0, 0, 0, 0, 1}, rw[] = {4, 1, 41}; for (int j = 0; j < 8; j++) memcpy(d + 128 + 40 * j, add, 40);     /* add what is drawn, and leave out what shows its back */
    memcpy(d + 452, r, sizeof r); memcpy(d + 572, rw, 12); memcpy(d + 616, &one, 4); assert(!w_ID3D12Device_CreateGraphicsPipelineState(0, d, 0, &g)); await12(g);
    printf("made %d, mesh %d\n", g->P->ok, g->P->gsm); if (!g->P->ok || !g->P->gsm || !g->P->as) return 1;
    t12 *args = buffer(4096); int bad = 0; uint32_t each = quad ? 4 : 3, count = CELLS * CELLS * (quad ? 1 : 2);
    id<MTLBuffer> to = [g_dev newBufferWithLength:N * N * 4 options:0];
    for (int how = 0; how < 24; how++) { float vpt[6] = {0, 0, N, N, 0, 1}, none[4] = {0}, big = how < 8 ? 6 : how < 16 ? 20 : 64; int32_t sc[4] = {0, 0, N, N}; slot *rp = &rtv; t12 *hq = heap; uint32_t k[4] = {how, 0, CELLS}; memcpy(k + 1, &big, 4);
        L(Reset, 0, g); L(SetDescriptorHeaps, 1, &hq); L(SetGraphicsRootSignature, root); L(RSSetViewports, 1, vpt); L(RSSetScissorRects, 1, sc); L(IASetPrimitiveTopology, 32 + each); L(ClearRenderTargetView, &rtv, none, 0, 0); L(OMSetRenderTargets, 1, (void *)&rp, 1, 0);
        for (int i = 0; i < 3; i++) L(SetGraphicsRoot32BitConstant, 0, k[i], i);
        if (how & 1) { uint32_t sg[4] = {0}, *a = args->buf.contents, dr[4] = {each * count, 1, 0, 0}; struct { uint32_t stride, n; void *a; uint32_t mask; } sd = {16, 1, sg}; t12 *sig = 0; memcpy(a, dr, 16); assert(!w_ID3D12Device_CreateCommandSignature(0, (void *)&sd, root, 0, &sig)); L(ExecuteIndirect, sig, 1, args, 0, 0, 0); }
        else L(DrawInstanced, each * count, 1, 0, 0);
        L(Close); id<MTLCommandBuffer> c = [list->cb retain]; w_ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &list); [c waitUntilCompleted]; if (c.error) NSLog(@"%@", c.error); assert(c.status == MTLCommandBufferStatusCompleted); [c release]; exhume();
        c = [g12q[0] commandBuffer]; id<MTLBlitCommandEncoder> e = [c blitCommandEncoder]; [e waitForFence:g12f[0]]; [e copyFromTexture:rt->tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(N, N, 1) toBuffer:to destinationOffset:0 destinationBytesPerRow:N * 4 destinationBytesPerImage:N * N * 4]; [e endEncoding]; [c commit]; [c waitUntilCompleted];
        const float *q = to.contents; int gaps = 0, twice = 0, at = -1; for (int i = 0; i < N * N; i++) { gaps += q[i] < 1; twice += q[i] > 1; if (q[i] != 1 && at < 0) at = i; }
        if (gaps || twice) { printf("draw %d, factors to %.0f: %d pixels missing, %d drawn more than once, the first at %d, %d: %.0f\n", how, big, gaps, twice, at % N, at / N, q[at]); bad = 1; } }
    assert(!t_release(g));      /* NSZombieEnabled stops at anything that is let go of twice */
    if (!bad) puts("every pixel once"); return bad; } }
