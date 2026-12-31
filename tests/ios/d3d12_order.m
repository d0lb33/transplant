// Which Direct3D 12 passes may overlap on the GPU, and that one still waits for what its vertices need (w64/d3d12_order.h).
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
enum { N = 16, RGBA = 28, DEPTH = 40, BIG = 128 << 20, BLACK = 0xff000000, GREEN = 0xff00ff00 };

/* a shader as the program has it: a container that names what it binds, converted beforehand to the Metal function of that name */
typedef struct { uint8_t b[96]; uint64_t n; } code;
static t12 *rs; static const char *lib;
static code shader(const char *kind, const char *name, int binds) {
    code c = {.n = 96}; memcpy(c.b, "DXBC", 4); strlcpy((char *)c.b + 4, name, 16); uint32_t w[] = {96, 1, 36, 0, 52}; memcpy(c.b + 24, w, 20); memcpy(c.b + 36, "PSV0", 4);
    uint32_t p[] = {4, 0, binds != 0, 16, binds, 0, 0, 0}; memcpy(c.b + 44, p, sizeof p); NSString *at = [g12sc stringByAppendingFormat:@"/%s_%016llx_%016llx", kind, fnv(c.b, c.n), rs->hash];
    [NSFileManager.defaultManager copyItemAtPath:@(lib) toPath:[at stringByAppendingString:@".metallib"] error:nil];
    [[NSString stringWithFormat:@"{\"EntryPoint\": \"%s\", \"state\": {\"tg_size\": [1, 1, 1], \"vertex_inputs\": [{\"name\": \"position0\", \"index\": 0}]}}", name] writeToFile:[at stringByAppendingString:@".json"] atomically:YES encoding:4 error:nil]; return c; }
static t12 *tex(uint32_t fmt, uint32_t flags) { uint8_t d[56] = {0}; uint32_t heap[5] = {1}; uint64_t w = N; uint32_t h = N, f[] = {fmt, 1}; d[0] = 3; memcpy(d + 16, &w, 8); memcpy(d + 24, &h, 4); d[28] = d[30] = 1; memcpy(d + 32, f, 8); memcpy(d + 48, &flags, 4); t12 *o = 0; assert(!w_ID3D12Device_CreateCommittedResource(0, heap, 0, d, 0, 0, 0, &o) && o && o->tex); return o; }
static t12 *pipeline(const char *vs, int binds) {
    uint8_t d[656] = {0}; code v = shader("vs", vs, binds), p = shader("ps", "ps", 0); void *vp = v.b, *pp = p.b; struct { const char *sem; uint32_t w[6]; } il = {"POSITION", {0, 2, 0, 0, 0, 0}}; void *ip = &il;
    memcpy(d, &rs, 8); memcpy(d + 8, &vp, 8); memcpy(d + 16, &v.n, 8); memcpy(d + 24, &pp, 8); memcpy(d + 32, &p.n, 8); for (int i = 0; i < 8; i++) d[120 + 8 + 40 * i + 36] = 15;
    uint32_t r[] = {3, 1, 0, 0, 0, 0, 1}, il_n = 1, w[] = {3, 1, RGBA}, one = 1; memcpy(d + 452, r, sizeof r); memcpy(d + 552, &ip, 8); memcpy(d + 560, &il_n, 4); memcpy(d + 572, w, 12); memcpy(d + 616, &one, 4);
    t12 *o = 0; assert(!w_ID3D12Device_CreateGraphicsPipelineState(0, d, 0, &o) && o); await12(o); assert(o->P->ok); return o; }
static t12 *buffer(uint32_t heap, uint64_t n) { uint8_t d[56] = {0}; uint32_t h[5] = {heap}; t12 *o = 0; d[0] = 1; memcpy(d + 16, &n, 8); d[24] = d[28] = d[30] = d[36] = d[44] = 1; assert(!w_ID3D12Device_CreateCommittedResource(0, h, 0, d, 0, 0, 0, &o) && o->buf); return o; }

static t12 *list, *queue; static slot at[2];
static void target(int i) { slot *t = &at[i]; w_ID3D12GraphicsCommandList_OMSetRenderTargets(list, 1, &t, 0, 0); }
static void barrier(uint32_t type, t12 *r, uint32_t before, uint32_t after) { uint8_t b[32] = {0}; memcpy(b, &type, 4); memcpy(b + 8, &r, 8); memcpy(b + 20, &before, 4); memcpy(b + 24, &after, 4); w_ID3D12GraphicsCommandList_ResourceBarrier(list, 1, b); }
/* draws once more, and says what its pass waited for */
static int draw(t12 *p) { w_ID3D12GraphicsCommandList_SetPipelineState(list, p); w_ID3D12GraphicsCommandList_DrawInstanced(list, 3, 1, 0, 0); assert(list->re); return list->L->waited; }
static void begin(t12 *vb) {
    float vp[6] = {0, 0, N, N, 0, 1}, black[4] = {0, 0, 0, 1}; int32_t sc[4] = {0, 0, N, N}; struct { uint64_t va; uint32_t n, st; } v = {vb->va, 4096, 16};
    w_ID3D12GraphicsCommandList_Reset(list, 0, 0); w_ID3D12GraphicsCommandList_SetGraphicsRootSignature(list, rs); w_ID3D12GraphicsCommandList_RSSetViewports(list, 1, vp); w_ID3D12GraphicsCommandList_RSSetScissorRects(list, 1, sc);
    w_ID3D12GraphicsCommandList_IASetPrimitiveTopology(list, 4); w_ID3D12GraphicsCommandList_IASetVertexBuffers(list, 0, 1, (void *)&v); for (int i = 0; i < 2; i++) w_ID3D12GraphicsCommandList_ClearRenderTargetView(list, &at[i], black, 0, 0); }
static void run(void) { w_ID3D12GraphicsCommandList_Close(list); w_ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &list); }

int main(int c, char **v) { @autoreleasepool {
    g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; } lib = v[1]; g12sc = [@(v[2]) retain]; if (c > 3) g12overlap = atoi(v[3]);
    for (int i = 0; i < 3; i++) { g12q[i] = [g_dev newCommandQueue]; g12f[i] = [g_dev newFence]; g12v[i] = [g_dev newFence]; g12w[i] = [g_dev newFence]; } rs = mk12(T_RS, "ID3D12RootSignature", ""); rs->hash = 1;
    uint32_t qd[4] = {0}; w_ID3D12Device_CreateCommandQueue(0, qd, 0, &queue); w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &list);
    t12 *color[2], *other = tex(RGBA, 1), *up = buffer(2, BIG), *big = buffer(1, BIG), *vb = buffer(1, 4096); for (int i = 0; i < 2; i++) { color[i] = tex(RGBA, 1); w_ID3D12Device_CreateRenderTargetView(0, color[i], 0, &at[i]); }

    /* what a shader binds: nothing, a constant buffer, a raw buffer, a texture, a UAV; one that does not say */
    code k[] = {shader("vs", "a", 0), shader("vs", "b", 2), shader("vs", "c", 4), shader("vs", "d", 3), shader("vs", "e", 7)}; int want[] = {0, 0, 0, 1, 1}; for (int i = 0; i < 5; i++) assert(reads_early(k[i].b, k[i].n) == want[i]);
    assert(reads_early((uint8_t *)"none", 4) && reads_early(k[0].b, 90));
    t12 *plain = pipeline("vs_in", 0), *reads = pipeline("vs_in", 3); assert(!plain->P->early && reads->P->early); puts("shaders ok");

    if (g12overlap) {
        begin(vb); target(0); assert(draw(plain) == W_BUFFERS); target(1); assert(draw(plain) == W_SEEN);      /* a new list: it does not know what came before */
        target(0); assert(draw(reads) == W_ALL); target(1); assert(draw(reads) == W_SEEN);
        barrier(0, other, 4, 0x80); assert(draw(reads) == W_SEEN);                                   /* a texture for the fragment stage */
        barrier(0, other, 4, 0x80 | 0x40); assert(draw(plain) == W_SEEN);                            /* for all stages, but this one reads none */
        uint32_t n = list->L->npass; assert(draw(reads) == W_ALL && list->L->npass == n + 1);        /* in the same pass: it is split */
        assert(draw(plain) == W_ALL && list->L->npass == n + 1); target(0); assert(draw(reads) == W_SEEN);
        barrier(0, vb, 1, 0x400); assert(draw(plain) == W_SEEN); barrier(0, vb, 0x400, 1); assert(draw(plain) == W_BUFFERS);         /* a buffer that is copied to, and then read */
        barrier(0, vb, 8, 0x200); assert(draw(plain) == W_BUFFERS); barrier(0, vb, 8, 0x40); assert(draw(plain) == W_BUFFERS); barrier(0, vb, 8, 0); assert(draw(plain) == W_BUFFERS);
        barrier(1, 0, 0, 0); assert(draw(plain) == W_SEEN); target(0); assert(draw(reads) == W_ALL); target(1); barrier(2, 0, 0, 0); assert(draw(plain) == W_SEEN); target(0); assert(draw(reads) == W_ALL);
        run(); puts("rule ok"); }

    /* the triangle comes from a buffer that is written after a long copy: without the wait it would not be there */
    float *q = up->buf.contents; for (int i = 0; i < 3; i++) { float p[4] = {i == 2 ? 3 : -1, i == 1 ? 3 : -1, .5, 1}; memcpy(q + 4 * i, p, 16); }
    id<MTLBuffer> back = [g_dev newBufferWithLength:N * N * 4 options:0];
    for (int i = 0; i < 20; i++) @autoreleasepool {
        t12 *fresh = buffer(1, 4096); begin(fresh); target(1); draw(plain);
        w_ID3D12GraphicsCommandList_CopyBufferRegion(list, big, 0, up, 0, BIG); w_ID3D12GraphicsCommandList_CopyBufferRegion(list, fresh, 0, up, 0, 48); barrier(0, fresh, 0x400, 1); target(0); draw(plain); run();
        id<MTLCommandBuffer> b = [g12q[0] commandBuffer]; id<MTLBlitCommandEncoder> e = [b blitCommandEncoder]; [e waitForFence:g12f[0]]; [e copyFromTexture:color[0]->tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(N, N, 1) toBuffer:back destinationOffset:0 destinationBytesPerRow:N * 4 destinationBytesPerImage:N * N * 4];
        [e updateFence:g12f[0]]; [e endEncoding]; [b commit]; [b waitUntilCompleted]; assert(!b.error); for (int j = 0; j < N * N; j++) if (((uint32_t *)back.contents)[j] != GREEN) { printf("vertices too early in run %d\n", i); return 1; } t_release(fresh); }
    puts("order ok"); return 0; } }
