// Direct3D 12 draws with a geometry shader that a build made for any vertex layout and root signature (tools/geometry.py, w64/d3d12.h merged12).
// With hs.dxc and ds.dxc in place of gs.dxc, the same of tessellation.
// probe <shader folder> <folder of compiled shaders> <file for the pictures> any|exact. test_geometry.py compares the pictures of both.
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; } void w64_memory_now(uint64_t *a, uint64_t *b, uint64_t *c) { if (b) *b = 1ull << 33; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
enum { N = 32, F4 = 2 };
#define L(n, ...) w_ID3D12GraphicsCommandList_##n(list, ##__VA_ARGS__)
static const char *from; static t12 *list, *queue, *heap;
static NSData *file(const char *name) { NSData *d = [[NSData alloc] initWithContentsOfFile:[NSString stringWithFormat:@"%s/%s", from, name]]; assert(d.length); return d; }
static t12 *buffer(uint32_t n) { uint8_t d[56] = {0}; uint32_t up[5] = {2}; uint64_t w = n; d[0] = 1; memcpy(d + 16, &w, 8); d[24] = d[28] = d[30] = d[36] = d[44] = 1; t12 *b = 0; assert(!w_ID3D12Device_CreateCommittedResource(0, up, 0, d, 0, 0, 0, &b) && b && b->buf); return b; }
static void srv(t12 *b, uint32_t first, slot *s) { uint32_t d[10] = {0, 1, 0x1688}; uint64_t f = first; memcpy(d + 4, &f, 8); d[6] = 4; d[7] = 4; w_ID3D12Device_CreateShaderResourceView(0, b, (void *)d, s); }
int main(int argc, char **argv) { @autoreleasepool {
    from = argv[2]; int any = !strcmp(argv[4], "any"); init(); if (!g_dev) { puts("no GPU"); return 0; } init12(); g12sc = @(argv[1]); FILE *out = fopen(argv[3], "wb");
    uint32_t qd[4] = {0}, hd[4] = {0, 64, 1}; w_ID3D12Device_CreateCommandQueue(0, qd, 0, &queue); w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &list); w_ID3D12Device_CreateDescriptorHeap(0, hd, 0, &heap);
    uint8_t td[56] = {0}; uint32_t hp[5] = {1}, one = 1, flags = 1, f[] = {F4, 1}, h = N; uint64_t W = N; td[0] = 3; memcpy(td + 16, &W, 8); memcpy(td + 24, &h, 4); td[28] = td[30] = 1; memcpy(td + 32, f, 8); memcpy(td + 48, &flags, 4); t12 *rt = 0; assert(!w_ID3D12Device_CreateCommittedResource(0, hp, 0, td, 0, 0, 0, &rt) && rt->tex); slot rtv = {0}; w_ID3D12Device_CreateRenderTargetView(0, rt, 0, &rtv);
    /* slot 0: a place and a value of any format, in steps of 36 bytes. Slot 1: a shift for every second instance. */
    t12 *data = buffer(65536); uint8_t *b = data->buf.contents; uint32_t *w = (void *)b; for (int i = 0; i < 4000; i++) b[i] = (uint8_t)(i * 73 + (i >> 3) * 11 + 5); 
    for (int i = 0; i < 40; i++) { float p[2] = {(i % 6) / 3.f - 1, (i / 6) / 3.f - 1}; memcpy(b + 3 + 1 + 36 * i, p, 8); }      /* the buffer is bound at 4, POSITION is at 0 */
    float *shift = (void *)(b + 8192); for (int i = 0; i < 8; i++) shift[2 * i] = i * .05f, shift[2 * i + 1] = i * .11f; uint16_t *x16 = (void *)(b + 9002); uint32_t *x32 = (void *)(b + 10004); for (int i = 0; i < 40; i++) x16[i] = x32[i] = (i * 7) % 36;
    w[3000] = 3; w[3010] = 40; float cv[4] = {.25f, .5f, 2, 1}; memcpy(b + 12288, cv, 16); float cg[4] = {.3f, .26f, 0, 0}; memcpy(b + 12544, cg, 16);
    slot *s = heap->slots; srv(data, 3000, s + 8 + 2); srv(data, 3010, s + 20);
    NSData *rc = file("root.rts"), *ps = file("ps.dxc"); int patch = ![NSFileManager.defaultManager fileExistsAtPath:[@(from) stringByAppendingString:@"/gs.dxc"]]; NSData *gs = patch ? nil : file("gs.dxc"), *hs = patch ? file("hs.dxc") : nil, *ds = patch ? file("ds.dxc") : nil; t12 *root = 0; assert(!w_ID3D12Device_CreateRootSignature(0, 0, rc.bytes, rc.length, 0, &root) && root);
    static const uint8_t F[] = {2, 6, 16, 41, 10, 11, 13, 34, 35, 37, 54, 56, 58, 28, 31, 87, 49, 51, 61, 63, 24, 0, 3, 7, 17, 42, 12, 36, 57, 30, 50, 62, 25, 0, 14, 38, 59, 32, 52, 64, 0}; const char *kinds[3] = {"vsf.dxc", "vsu.dxc", "vsi.dxc"}; int kind = 0, n = 0;
    for (size_t i = 0; i < sizeof F; i++) { if (!F[i]) { kind++; continue; } NSData *vs = file(kinds[kind]); uint32_t at = 8 + (fsize(F[i]) >= 4 ? 4 * (i % 3) : 1 + i % 5);
        struct { const char *sem; uint32_t w[6]; } il[4] = {{"position", {0, 16, 0, 0, 0, 0}}, {"VALUE", {0, F[i], 0, at, 0, 0}}, {"SHIFT", {1, 16, 5, 0, 1, 2}}, {"UNUSED", {0, 2, 0, 0, 0, 0}}}; void *ip = il; uint8_t d[656] = {0}; const void *vp = vs.bytes, *pp = ps.bytes, *gp = gs.bytes; uint64_t vn = vs.length, pn = ps.length, gn = gs.length;
        memcpy(d, &root, 8); memcpy(d + 8, &vp, 8); memcpy(d + 16, &vn, 8); memcpy(d + 24, &pp, 8); memcpy(d + 32, &pn, 8); memcpy(d + 72, &gp, 8); memcpy(d + 80, &gn, 8); const void *dp = ds.bytes, *hq_ = hs.bytes; uint64_t dn = ds.length, hn = hs.length; memcpy(d + 40, &dp, 8); memcpy(d + 48, &dn, 8); memcpy(d + 56, &hq_, 8); memcpy(d + 64, &hn, 8); for (int j = 0; j < 8; j++) d[128 + 40 * j + 36] = 15; uint32_t r[] = {3, 1, 0, 0, 0, 0, 1}, nel = 4, rw[] = {patch ? 4 : 1, 1, F4}; memcpy(d + 452, r, sizeof r); memcpy(d + 552, &ip, 8); memcpy(d + 560, &nel, 4); memcpy(d + 572, rw, 12); memcpy(d + 616, &one, 4);
        t12 *g = 0; assert(!w_ID3D12Device_CreateGraphicsPipelineState(0, d, 0, &g)); await12(g); if (!g->P->ok || !g->P->vx || g->P->any != any || !!g->P->own[OWN_VS] != any) { printf("format %d: ok %d, merged %d, any %d, own %d\n", F[i], g->P->ok, g->P->vx, g->P->any, !!g->P->own[OWN_VS]); return 1; }
        slot *hh = 0; (void)hh; struct { uint64_t va; uint32_t n, st; } vb[6] = {{data->va + 4, 4000, 36}}; vb[5].va = data->va + 8192; vb[5].n = 64; vb[5].st = 8;
        for (int how = 0; how < 5; how++) { float vpt[6] = {0, 0, N, N, 0, 1}, none[4] = {9, 9, 9, 9}; int32_t sc[4] = {0, 0, N, N}; slot *rp = &rtv; if (how && i % 9) continue;      /* every way to draw with some of the formats */
            t12 *hq = heap; L(Reset, 0, g); L(SetDescriptorHeaps, 1, &hq); L(SetGraphicsRootSignature, root); L(RSSetViewports, 1, vpt); L(RSSetScissorRects, 1, sc); L(IASetPrimitiveTopology, patch ? 35 : 1); L(IASetVertexBuffers, 0, 6, (void *)vb); L(ClearRenderTargetView, &rtv, none, 0, 0); L(OMSetRenderTargets, 1, (void *)&rp, 1, 0);
            L(SetGraphicsRootConstantBufferView, 0, data->va + 12288); L(SetGraphicsRootConstantBufferView, 1, data->va + 12544); L(SetGraphicsRootDescriptorTable, 2, s + 8); L(SetGraphicsRootDescriptorTable, 3, s + 20); L(SetGraphicsRoot32BitConstant, 4, 7, 0);
            struct { uint64_t va; uint32_t n, f; } ix = {data->va + (how == 2 ? 10004 : 9002), 400, how == 2 ? 42 : 57}; L(IASetIndexBuffer, (void *)&ix);
            if (how == 0) L(DrawInstanced, 30, 3, 2, 1); else if (how < 3) L(DrawIndexedInstanced, 20, 2, 3, 2, 0);
            else { uint32_t sg[2][4] = {{6, 0}, {how == 3 ? 0 : 1}}, *a = w + 3500; uint64_t va = data->va + 12288; struct { uint32_t stride, n; void *a; uint32_t mask; } sd = {how == 3 ? 24 : 28, 2, sg}; t12 *sig = 0; memcpy(a, &va, 8); uint32_t dr[2][5] = {{30, 3, 2, 1}, {20, 2, 3, 2, 0}}; memcpy(a + 2, dr[how - 3], 20); assert(!w_ID3D12Device_CreateCommandSignature(0, (void *)&sd, root, 0, &sig)); L(ExecuteIndirect, sig, 1, data, 14000, 0, 0); }
            L(Close); id<MTLCommandBuffer> c = [list->cb retain]; w_ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &list); [c waitUntilCompleted]; if (c.error) NSLog(@"%@", c.error); assert(c.status == MTLCommandBufferStatusCompleted); [c release]; exhume();
            id<MTLBuffer> to = [[g_dev newBufferWithLength:N * N * 16 options:0] autorelease]; c = [g12q[0] commandBuffer]; id<MTLBlitCommandEncoder> e = [c blitCommandEncoder]; [e waitForFence:g12f[0]]; [e copyFromTexture:rt->tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(N, N, 1) toBuffer:to destinationOffset:0 destinationBytesPerRow:N * 16 destinationBytesPerImage:N * N * 16]; [e endEncoding]; [c commit]; [c waitUntilCompleted];
            uint32_t tag[2] = {F[i], how}; fwrite(tag, 8, 1, out); fwrite(to.contents, 16, N * N, out); n++; }
        assert(!t_release(g)); exhume(); }      /* a game frees its pipelines when a scene ends. NSZombieEnabled stops at anything that is let go of twice. */
    fclose(out); printf("%d pictures\n", n); return 0; } }
