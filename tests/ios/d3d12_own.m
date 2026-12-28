// A shader from the game's files that was converted without knowing the game's root signature gets what it asks for from any (w64/d3d12_own.h).
// probe <shader folder> <folder of compiled shaders> [any|made]: with "any", every shader has to come from dx12.own, with "made" from d3d12_made.h, which
// leaves mesh shaders out.
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; } void w64_memory_now(uint64_t *a, uint64_t *b, uint64_t *c) { if (b) *b = 1ull << 33; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
enum { N = 16, RGBA = 28, R32U = 42 };
static const char *from; static t12 *list, *queue, *heap;
static NSData *file(const char *name) { NSData *d = [[NSData alloc] initWithContentsOfFile:[NSString stringWithFormat:@"%s/%s", from, name]]; assert(d.length); return d; }
static t12 *buffer(uint32_t n, uint32_t flags) { uint8_t d[56] = {0}; uint32_t up[5] = {flags ? 3 : 2}; uint64_t w = n; d[0] = 1; memcpy(d + 16, &w, 8); d[24] = d[28] = d[30] = d[36] = d[44] = 1; t12 *b = 0; assert(!w_ID3D12Device_CreateCommittedResource(0, up, 0, d, 0, 0, 0, &b) && b && b->buf); return b; }
static t12 *root(const char *name) { NSData *d = file(name); t12 *r = 0; assert(!w_ID3D12Device_CreateRootSignature(0, 0, d.bytes, d.length, 0, &r) && r); return r; }
static void words(t12 *b, uint32_t at, uint32_t n, uint32_t v) { for (uint32_t i = 0; i < n; i++) ((uint32_t *)b->buf.contents)[at + i] = v + i; }
static void srv(t12 *b, uint32_t first, uint32_t n, slot *s) { uint32_t d[10] = {0, 1, 0x1688}; uint64_t f = first; memcpy(d + 4, &f, 8); d[6] = n; d[7] = 4; w_ID3D12Device_CreateShaderResourceView(0, b, (void *)d, s); }
static void uav(t12 *b, uint32_t first, uint32_t n, slot *s) { uint32_t d[10] = {0, 1}; uint64_t f = first; memcpy(d + 2, &f, 8); d[4] = n; d[5] = 4; w_ID3D12Device_CreateUnorderedAccessView(0, b, 0, (void *)d, s); }
static void cbv(t12 *b, uint32_t at, slot *s) { struct { uint64_t va; uint32_t n; } d = {b->va + at, 256}; w_ID3D12Device_CreateConstantBufferView(0, (void *)&d, s); }
static t12 *tex(uint32_t w, uint32_t h, uint32_t flags) { uint8_t d[56] = {0}; uint32_t hp[5] = {1}; uint64_t W = w; uint32_t f[] = {RGBA, 1}; d[0] = 3; memcpy(d + 16, &W, 8); memcpy(d + 24, &h, 4); d[28] = d[30] = 1; memcpy(d + 32, f, 8); memcpy(d + 48, &flags, 4); t12 *o = 0; assert(!w_ID3D12Device_CreateCommittedResource(0, hp, 0, d, 0, 0, 0, &o) && o && o->tex); return o; }
static void go(void) { w_ID3D12GraphicsCommandList_Close(list); id<MTLCommandBuffer> c = [list->cb retain]; w_ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &list); [c waitUntilCompleted]; if (c.error) NSLog(@"%@", c.error); assert(c.status == MTLCommandBufferStatusCompleted); [c release]; exhume(); }
static void begin(t12 *p) { t12 *h = heap; w_ID3D12GraphicsCommandList_Reset(list, 0, p); w_ID3D12GraphicsCommandList_SetDescriptorHeaps(list, 1, &h); }
static uint32_t pixel(t12 *t, uint32_t x, uint32_t y) { id<MTLBuffer> b = [[g_dev newBufferWithLength:N * N * 4 options:0] autorelease]; id<MTLCommandBuffer> c = [g12q[0] commandBuffer]; id<MTLBlitCommandEncoder> e = [c blitCommandEncoder]; [e waitForFence:g12f[0]];
    [e copyFromTexture:t->tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(N, N, 1) toBuffer:b destinationOffset:0 destinationBytesPerRow:N * 4 destinationBytesPerImage:N * N * 4]; [e endEncoding]; [c commit]; [c waitUntilCompleted]; return ((uint32_t *)b.contents)[y * N + x]; }

int main(int argc, char **argv) { @autoreleasepool {
    from = argv[2]; int any = argc > 3; init(); if (!g_dev) { puts("no GPU"); return 0; } init12(); g12sc = @(argv[1]); uint32_t qd[4] = {0}, hd[4] = {0, 64, 1}; w_ID3D12Device_CreateCommandQueue(0, qd, 0, &queue); w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &list); w_ID3D12Device_CreateDescriptorHeap(0, hd, 0, &heap);
    /* two textures of one colour each, and the numbers the shaders read */
    t12 *pic = tex(2, 1, 0), *data = buffer(65536, 0), *out = buffer(65536, 0); id<MTLBuffer> two = [g_dev newBufferWithBytes:(uint32_t[2]){0xff000010, 0xff000030} length:8 options:0]; id<MTLCommandBuffer> c = [g12q[0] commandBuffer]; id<MTLBlitCommandEncoder> be = [c blitCommandEncoder]; [be copyFromBuffer:two sourceOffset:0 sourceBytesPerRow:8 sourceBytesPerImage:8 sourceSize:MTLSizeMake(2, 1, 1) toTexture:pic->tex destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)]; [be updateFence:g12f[0]]; [be endEncoding]; [c commit];
    for (int i = 0; i < 8; i++) words(data, 64 * i, 64, 1000 * (i + 1)); uint32_t *in = (uint32_t *)data->buf.contents, *o = (uint32_t *)out->buf.contents; in[3] = 0; in[64 + 3] = 8;
    slot *s = heap->slots; srv(data, 128, 16, s + 5 + 3); w_ID3D12Device_CreateShaderResourceView(0, pic, 0, s + 5 + 4); cbv(data, 4 * 192, s + 5 + 8); uav(out, 0, 512, s + 20);

    /* a compute shader with each kind of root argument, where the tables hold more than the shader reads */
    t12 *rs = root("cs.rts"), *cs = 0; NSData *code = file("cs.dxc"); struct { t12 *rs; const void *c; uint64_t n, x[4]; } cd = {rs, code.bytes, code.length}; assert(!w_ID3D12Device_CreateComputePipelineState(0, (void *)&cd, 0, &cs)); await12(cs); assert(cs->P->ok && !!cs->P->own[0] == any);
    uint32_t k[4] = {71, 72, 73, 74}; begin(cs); w_ID3D12GraphicsCommandList_SetComputeRootSignature(list, rs); w_ID3D12GraphicsCommandList_SetComputeRoot32BitConstants(list, 0, 4, k, 0); w_ID3D12GraphicsCommandList_SetComputeRootConstantBufferView(list, 1, data->va);
    w_ID3D12GraphicsCommandList_SetComputeRootDescriptorTable(list, 2, s + 5); w_ID3D12GraphicsCommandList_SetComputeRootDescriptorTable(list, 3, s + 20); w_ID3D12GraphicsCommandList_SetComputeRootShaderResourceView(list, 4, data->va + 4 * 256); w_ID3D12GraphicsCommandList_Dispatch(list, 1, 1, 1);
    w_ID3D12GraphicsCommandList_SetComputeRootConstantBufferView(list, 1, data->va + 256); w_ID3D12GraphicsCommandList_SetComputeRoot32BitConstant(list, 0, 99, 1); w_ID3D12GraphicsCommandList_Dispatch(list, 1, 1, 1); go();
    uint32_t want[2][8] = {{1001, 72, 3002, 4001, 5003, 0x10, 0x20, 16}, {2001, 99, 3002, 4001, 5003, 0x10, 0x20, 16}}; for (int i = 0; i < 16; i++) if (o[i] != want[i / 8][i % 8]) { printf("compute: %d is %u, not %u\n", i, o[i], want[i / 8][i % 8]); return 1; } puts("compute ok");

    /* commands that each bring their own constant buffer, and how many there are, from a buffer */
    uint32_t sg[2][4] = {{6, 1}, {2}}, *cm = in + 1024; struct { uint32_t stride, n; void *a; uint32_t mask; } sd = {20, 2, sg}; t12 *sig = 0; assert(!w_ID3D12Device_CreateCommandSignature(0, (void *)&sd, rs, 0, &sig)); memset(o, 0, 4096); for (int i = 0; i < 3; i++) { uint64_t va = data->va + 256 * (i ? 24 + i : 1); memcpy(cm + 5 * i, &va, 8); cm[5 * i + 2] = cm[5 * i + 3] = cm[5 * i + 4] = 1; if (i) { words(data, 64 * (24 + i), 4, 9000 * i); in[64 * (24 + i) + 3] = 8 + 8 * i; } } in[1100] = 2;
    begin(cs); w_ID3D12GraphicsCommandList_SetComputeRootSignature(list, rs); w_ID3D12GraphicsCommandList_SetComputeRoot32BitConstants(list, 0, 4, k, 0); w_ID3D12GraphicsCommandList_SetComputeRootDescriptorTable(list, 2, s + 5); w_ID3D12GraphicsCommandList_SetComputeRootDescriptorTable(list, 3, s + 20); w_ID3D12GraphicsCommandList_SetComputeRootShaderResourceView(list, 4, data->va + 4 * 256); w_ID3D12GraphicsCommandList_ExecuteIndirect(list, sig, 3, data, 4096, data, 4400); go();
    assert(!o[0] && o[8] == 2001 && o[9] == 72 && o[16] == 9001 && o[18] == 3002 && !o[24]); puts("indirect ok");

    /* a vertex and a pixel shader that both read t0, each from the table for its stage, and a vertex buffer */
    t12 *gr = root("gs.rts"), *g = 0, *rt = tex(N, N, 1); NSData *vs = file("vs.dxc"), *ps = file("ps.dxc"); uint8_t d[656] = {0}; const void *vp = vs.bytes, *pp = ps.bytes; uint64_t vn = vs.length, pn = ps.length; struct { const char *sem; uint32_t w[6]; } il = {"POSITION", {0, 16, 0, 0, 0, 0}}; void *ip = &il;
    memcpy(d, &gr, 8); memcpy(d + 8, &vp, 8); memcpy(d + 16, &vn, 8); memcpy(d + 24, &pp, 8); memcpy(d + 32, &pn, 8); for (int i = 0; i < 8; i++) d[128 + 40 * i + 36] = 15; uint32_t r[] = {3, 1, 0, 0, 0, 0, 1}, one = 1, w[] = {3, 1, RGBA}; memcpy(d + 452, r, sizeof r); memcpy(d + 552, &ip, 8); memcpy(d + 560, &one, 4); memcpy(d + 572, w, 12); memcpy(d + 616, &one, 4);
    assert(!w_ID3D12Device_CreateGraphicsPipelineState(0, d, 0, &g)); await12(g); assert(g->P->ok && !!g->P->own[0] == any && !!g->P->own[1] == any); in[2048] = 3; in[2049] = 40; in[2050] = 80; float tri[6] = {-1, -1, -1, 1, 1, -1}; memcpy(in + 2100, tri, 24); in[2112] = 7; in[2113] = 11; float fc[] = {1, 0, 0, 0}; memcpy(in + 2176, fc, 16); float fd[] = {0, 1, 0, 0}; memcpy(in + 2240, fd, 16);
    srv(data, 2048, 4, s + 30); srv(data, 2049, 4, s + 31); float vpt[6] = {0, 0, N, N, 0, 1}, black[4] = {0, 0, 0, 1}; int32_t sc[4] = {0, 0, N, N}; slot rtv = {0}, *rp = &rtv; w_ID3D12Device_CreateRenderTargetView(0, rt, 0, &rtv); struct { uint64_t va; uint32_t n, st; } vb = {data->va + 8400, 24, 8};
    #define SET(l) { w_ID3D12GraphicsCommandList_SetGraphicsRootSignature(l, gr); w_ID3D12GraphicsCommandList_RSSetViewports(l, 1, vpt); w_ID3D12GraphicsCommandList_RSSetScissorRects(l, 1, sc); w_ID3D12GraphicsCommandList_IASetPrimitiveTopology(l, 4); w_ID3D12GraphicsCommandList_IASetVertexBuffers(l, 0, 1, (void *)&vb); w_ID3D12GraphicsCommandList_ClearRenderTargetView(l, &rtv, black, 0, 0); w_ID3D12GraphicsCommandList_OMSetRenderTargets(l, 1, &rp, 0, 0); \
        w_ID3D12GraphicsCommandList_SetGraphicsRootDescriptorTable(l, 0, s + 30); w_ID3D12GraphicsCommandList_SetGraphicsRootDescriptorTable(l, 1, s + 31); w_ID3D12GraphicsCommandList_SetGraphicsRootConstantBufferView(l, 2, data->va + 4 * 2176); }
    begin(g); SET(list); w_ID3D12GraphicsCommandList_DrawInstanced(list, 3, 1, 0, 0); go(); uint32_t px = pixel(rt, 2, 12); if (px != 0xff030028 + 0x0100 * 0 + 0x0) printf("%08x\n", px); assert((px & 0xff) == 40 && (px >> 16 & 0xff) == 3 && !(px >> 8 & 0xff)); assert(pixel(rt, 13, 2) == 0xff000000); puts("graphics ok");

    /* an indirect draw that brings a constant buffer for both stages */
    uint32_t sg2[2][4] = {{6, 2}, {0}}; sd.stride = 24; sd.a = sg2; t12 *sig2 = 0; assert(!w_ID3D12Device_CreateCommandSignature(0, (void *)&sd, gr, 0, &sig2)); uint64_t va = data->va + 4 * 2240; memcpy(in + 1200, &va, 8); uint32_t dr[4] = {3, 1, 0, 0}; memcpy(in + 1202, dr, 16);
    begin(g); SET(list); w_ID3D12GraphicsCommandList_ExecuteIndirect(list, sig2, 1, data, 4800, 0, 0); w_ID3D12GraphicsCommandList_DrawInstanced(list, 0, 1, 0, 0); go(); px = pixel(rt, 2, 12); if ((px >> 8 & 0xff) != 40) printf("%08x\n", px); assert((px >> 8 & 0xff) == 40 && !(px & 0xff) && (px >> 16 & 0xff) == 3); puts("indirect draw ok");

    /* a mesh shader */
    if (any && !strcmp(argv[3], "made")) { fprintf(stderr, "%u from the library\n", g12owned); return 0; }
    NSData *ms = file("ms.dxc"); t12 *mp = 0; uint8_t st[160] = {0}, *q = st; const void *mc = ms.bytes; uint64_t mn = ms.length; *(uint32_t *)q = 0; memcpy(q + 8, &gr, 8); q += 16; *(uint32_t *)q = 25; memcpy(q + 8, &mc, 8); memcpy(q + 16, &mn, 8); q += 24; *(uint32_t *)q = 2; memcpy(q + 8, &pp, 8); memcpy(q + 16, &pn, 8); q += 24; *(uint32_t *)q = 15; ((uint32_t *)q)[1] = RGBA; ((uint32_t *)q)[9] = 1; q += 40; uint64_t sdn[2] = {q - st, (uint64_t)st};
    assert(!w_ID3D12Device2_CreatePipelineState(0, sdn, 0, &mp)); await12(mp); assert(mp->P->ok && !!mp->P->own[0] == any); begin(mp); SET(list); w_ID3D12GraphicsCommandList6_DispatchMesh(list, 1, 1, 1); go(); px = pixel(rt, 2, 12); assert((px & 0xff) == 40 && (px >> 16 & 0xff) == 3); puts("mesh ok");
    if (any) fprintf(stderr, "%u from the library\n", g12owned); return 0; } }
