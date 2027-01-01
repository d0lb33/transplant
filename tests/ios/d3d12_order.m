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
    for (int i = 0; i < 3; i++) { g12q[i] = [g_dev newCommandQueue]; g12f[i] = [g_dev newFence]; g12v[i] = [g_dev newFence]; g12w[i] = [g_dev newFence]; g12t[i] = [g_dev newFence]; } rs = mk12(T_RS, "ID3D12RootSignature", ""); rs->hash = 1;
    uint32_t qd[4] = {0}; w_ID3D12Device_CreateCommandQueue(0, qd, 0, &queue); w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &list);
    t12 *color[2], *other = tex(RGBA, 1), *up = buffer(2, BIG), *big = buffer(1, BIG), *vb = buffer(1, 4096); for (int i = 0; i < 2; i++) { color[i] = tex(RGBA, 1); w_ID3D12Device_CreateRenderTargetView(0, color[i], 0, &at[i]); }

    /* what a shader binds: nothing, a constant buffer, a raw buffer, a texture, a UAV; one that does not say */
    code k[] = {shader("vs", "a", 0), shader("vs", "b", 2), shader("vs", "c", 4), shader("vs", "d", 3), shader("vs", "e", 7)}; int want[] = {0, 0, 0, 1, 1}; for (int i = 0; i < 5; i++) assert(reads_early(k[i].b, k[i].n) == want[i]);
    assert(reads_early((uint8_t *)"none", 4) && reads_early(k[0].b, 90));
    t12 *plain = pipeline("vs_in", 0), *reads = pipeline("vs_in", 3); assert(!plain->P->early && reads->P->early); puts("shaders ok");

    if (g12overlap) {
        begin(vb); target(0); assert(draw(plain) == W_BUFFERS); target(1); assert(draw(plain) == W_SEEN);      /* a new list: it does not know what came before */
        uint32_t n = list->L->npass; assert(draw(reads) == W_SEEN && list->L->npass == n);   /* but for textures it has waited, so the pass is not split */
        barrier(0, other, 4, 0x80); assert(draw(reads) == W_SEEN);                                   /* a texture for the fragment stage */
        barrier(0, other, 4, 0x80 | 0x40); assert(draw(plain) == W_SEEN);                            /* for all stages, but this one reads none */
        n = list->L->npass; assert(draw(reads) == W_ALL && list->L->npass == n + 1);        /* in the same pass: it is split */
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
    /* the same from a texture, which another list has written and given to the vertex stage */
    t12 *fine = tex(2, 0), *heap = 0, *pulls = pipeline("vs_tex", 3); uint32_t hd[] = {0, 4, 1, 0}; w_ID3D12Device_CreateDescriptorHeap(0, hd, 0, &heap); w_ID3D12Device_CreateShaderResourceView(0, fine, 0, heap->slots); uint32_t qc[] = {0}; t12 *first = 0; w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &first);
    float *q2 = (float *)((char *)up->buf.contents + 65536); for (int i = 0; i < 3; i++) memcpy(q2 + 4 * i, q + 4 * i, 16);
    for (int i = 0; i < 20; i++) @autoreleasepool {
        t12 *keep = list; w_ID3D12GraphicsCommandList_Reset(first, 0, 0); list = first; struct { t12 *r; uint32_t type, sub; uint64_t pad[4]; } D = {fine, 0}, B = {up, 1}, S = {up, 1}; uint32_t foot[] = {2, N, N, 1, 256}; uint64_t o0 = 1 << 20, o1 = 65536;
        memcpy((char *)&B + 16, &o0, 8); memcpy((char *)&B + 24, foot, 20); memcpy((char *)&S + 16, &o1, 8); memcpy((char *)&S + 24, foot, 20);
        w_ID3D12GraphicsCommandList_CopyTextureRegion(first, (void *)&D, 0, 0, 0, (void *)&B, 0); w_ID3D12GraphicsCommandList_CopyBufferRegion(first, big, 0, up, 0, BIG); w_ID3D12GraphicsCommandList_CopyTextureRegion(first, (void *)&D, 0, 0, 0, (void *)&S, 0); w_ID3D12GraphicsCommandList_Close(first);
        t12 *give = 0; w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &give); list = give; barrier(0, fine, 0x400, 0x40); w_ID3D12GraphicsCommandList_Close(give); list = keep;       /* a list with the barrier alone */
        begin(vb); target(0); w_ID3D12GraphicsCommandList_SetDescriptorHeaps(list, 1, &heap); draw(pulls); w_ID3D12GraphicsCommandList_Close(list); t12 *all[] = {first, give, list}; w_ID3D12CommandQueue_ExecuteCommandLists(queue, 3, all);
        id<MTLCommandBuffer> b = [g12q[0] commandBuffer]; id<MTLBlitCommandEncoder> e = [b blitCommandEncoder]; [e waitForFence:g12f[0]]; [e copyFromTexture:color[0]->tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(N, N, 1) toBuffer:back destinationOffset:0 destinationBytesPerRow:N * 4 destinationBytesPerImage:N * N * 4];
        [e updateFence:g12f[0]]; [e endEncoding]; [b commit]; [b waitUntilCompleted]; assert(!b.error); for (int j = 0; j < N * N; j++) if (((uint32_t *)back.contents)[j] != GREEN) { printf("texture too early in run %d\n", i); return 1; } t_release(give); }
    puts("order ok");

    /* the copy queue keeps its work and its signals until somebody can notice, and then all of it goes, in order */
    t12 *copies = 0, *cl[3], *f = 0, *g = 0; uint32_t cq[4] = {3}; w_ID3D12Device_CreateCommandQueue(0, cq, 0, &copies); w_ID3D12Device_CreateFence(0, 0, 0, 0, &f); w_ID3D12Device_CreateFence(0, 0, 0, 0, &g); t12 *to = buffer(3, 65536);
    for (int i = 0; i < 3; i++) w_ID3D12Device_CreateCommandList(0, 0, 3, 0, 0, 0, &cl[i]); uint32_t *u = up->buf.contents;
    for (int way = 0; way < 4; way++) { uint64_t v = 10 * way;
        for (uint32_t i = 0; i < 3; i++) { u[i * 1024] = 100 * way + i + 1; w_ID3D12GraphicsCommandList_Reset(cl[i], 0, 0); w_ID3D12GraphicsCommandList_CopyBufferRegion(cl[i], to, 4 * i, up, 4096 * i, 4); w_ID3D12GraphicsCommandList_Close(cl[i]);
            w_ID3D12CommandQueue_ExecuteCommandLists(copies, 1, &cl[i]); w_ID3D12CommandQueue_Signal(copies, f, v + i + 1); w_ID3D12CommandQueue_Signal(copies, g, v + i + 1); w_ID3D12CommandQueue_Wait(queue, f, v + i + 1); }
        assert(g12held[2].n == 1 && g12row.nsig == 2 && g12held[0].nwait == 1 && g12held[0].wait[0].v == v + 3 && !g12held[0].n);
        if (way == 0) w_ID3D12Fence_SetEventOnCompletion(f, v + 3, 0);                                      /* waits */
        if (way == 1) { double t = CACurrentMediaTime(); while (w_ID3D12Fence_GetCompletedValue(g) < v + 3) assert(CACurrentMediaTime() - t < 5); }     /* asks again and again */
        if (way == 2) { begin(vb); target(0); draw(plain); run(); w_ID3D12CommandQueue_Signal(queue, f, 1000); assert(g12held[0].n == 1); w_ID3D12Fence_SetEventOnCompletion(g, v + 3, 0); w_ID3D12Fence_SetEventOnCompletion(f, 1000, 0); f->val = f->ev.signaledValue = 25; f->asked = 0; }      /* other work */
        if (way == 3) { begin(vb); target(0); draw(plain); run(); w_ID3D12Fence_SetEventOnCompletion(g, v + 3, 0); }
        if (way != 2 && way != 3) { assert(!g12nheld); w_ID3D12Fence_SetEventOnCompletion(g, v + 3, 0); } for (uint32_t i = 0; i < 3; i++) assert(((uint32_t *)to->buf.contents)[i] == 100 * way + i + 1); assert(!g12held[2].n); g12held[0].nwait = 0; }
    /* lists of one copy each, which overlap in any way, with waits, other signals and a list that needs a command buffer of its own between them: as if each ran by itself */
    { enum { WORDS = 64 }; t12 *at[2] = {buffer(3, 4 * WORDS), buffer(3, 4 * WORDS)}, *many[400], *h = 0; uint32_t *was[2] = {at[0]->buf.contents, at[1]->buf.contents}, want[2][WORDS]; w_ID3D12Device_CreateFence(0, 0, 0, 0, &h); unsigned x = 7;
      for (int i = 0; i < WORDS; i++) for (int k = 0; k < 2; k++) was[k][i] = want[k][i] = 1000 * k + i; for (int i = 0; i < 8192; i++) u[i] = 5000 + i;
      for (int i = 0; i < 400; i++) { w_ID3D12Device_CreateCommandList(0, 0, 3, 0, 0, 0, &many[i]); int copies_in = 1 + i % 3; if (i % 50 == 20) assert(real12(many[i]));
          for (int j = 0; j < copies_in; j++) { x = x * 1103515245 + 12345; int d = x >> 8 & 1, n = 1 + (x >> 9 & 15), to_ = (x >> 13 & 63) % (WORDS - n), from_ = (x >> 19 & 63) % (WORDS - n + 1), new = (x >> 25 & 3) == 0; uint32_t w = (x >> 10) % 8000;
              if (j) { if (!new) continue; d = 0; n = 1; to_ = WORDS - 1; }      /* the last word is for these: copies of one list may not overlap */
              if (new) { w_ID3D12GraphicsCommandList_CopyBufferRegion(many[i], at[d], 4 * to_, up, 4 * w, 4 * n); memcpy(want[d] + to_, u + w, 4 * n); }
              else { w_ID3D12GraphicsCommandList_CopyBufferRegion(many[i], at[d], 4 * to_, at[!d], 4 * from_, 4 * n); memcpy(want[d] + to_, want[!d] + from_, 4 * n); } }
          w_ID3D12GraphicsCommandList_Close(many[i]); w_ID3D12CommandQueue_ExecuteCommandLists(copies, 1, &many[i]); w_ID3D12CommandQueue_Signal(copies, h, i + 1); if (i % 70 == 69) { w_ID3D12CommandQueue_Wait(copies, h, i + 1); w_ID3D12CommandQueue_Signal(copies, g, 400 + i / 70); } }
      assert(g12held[2].n < 60); w_ID3D12Fence_SetEventOnCompletion(h, 400, 0); assert(!memcmp(was[0], want[0], sizeof want[0]) && !memcmp(was[1], want[1], sizeof want[1])); for (int i = 0; i < 400; i++) t_release(many[i]); puts("row ok"); }
    /* somebody waits already when the signal comes */
    __block int over = 0; dispatch_semaphore_t sem = dispatch_semaphore_create(0); dispatch_async(dispatch_get_global_queue(0, 0), ^{ w_ID3D12Fence_SetEventOnCompletion(g, 500, 0); dispatch_semaphore_signal(sem); }); usleep(50000); w_ID3D12CommandQueue_Signal(copies, g, 500); assert(!dispatch_semaphore_wait(sem, dispatch_time(0, 5 * NSEC_PER_SEC)));
    /* one queue waits for what another signals later, and somebody sleeps for the first one. Nothing comes after that signal */
    { t12 *one = 0, *two = 0, *l = 0; w_ID3D12Device_CreateFence(0, 0, 0, 0, &one); w_ID3D12Device_CreateFence(0, 0, 0, 0, &two); w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &l); w_ID3D12GraphicsCommandList_Close(l);
      w_ID3D12CommandQueue_Wait(copies, one, 1); w_ID3D12CommandQueue_Signal(copies, two, 1); dispatch_async(dispatch_get_global_queue(0, 0), ^{ w_ID3D12Fence_SetEventOnCompletion(two, 1, 0); dispatch_semaphore_signal(sem); }); usleep(50000);
      w_ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &l); w_ID3D12CommandQueue_Signal(queue, one, 1); assert(!dispatch_semaphore_wait(sem, dispatch_time(0, 5 * NSEC_PER_SEC)));
    /* the root arguments of a list stay until the GPU is done with it, however many pictures that takes and although the list is recorded anew */
      t12 *l2 = 0; uint64_t va = 0, vb = 0; w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &l2); for (int i = 0; i < 3; i++) assert(own_room(l2->L, 65536, &va)); w_ID3D12GraphicsCommandList_Close(l2); int had = g12spares;
      w_ID3D12CommandQueue_Wait(queue, one, 2); w_ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &l2); lreset(l2, 0); for (int i = 0; i < 12; i++) exhume(); assert(g12spares == had); assert(own_room(l2->L, 256, &vb) && vb != va);
      signal_cpu(one, 2); w_ID3D12CommandQueue_Signal(queue, two, 2); w_ID3D12Fence_SetEventOnCompletion(two, 2, 0); for (int i = 0; i < 100 && g12spares < 3; i++) usleep(10000); assert(g12spares >= 3); assert(own_room(l2->L, 65536, &vb)); t_release(l2); t_release(l); puts("later ok"); }
    for (int i = 0; i < 300; i++) w_ID3D12CommandQueue_Signal(i % 2 ? copies : queue, g, 501 + i); assert(g12held[0].n <= HOLDS && g12held[2].n <= HOLDS); w_ID3D12Fence_SetEventOnCompletion(g, 800, 0); puts("queues ok"); return 0; } }
