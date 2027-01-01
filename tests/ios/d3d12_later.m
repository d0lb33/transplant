// Direct3D 12 pipelines are made on other threads; a draw that comes first is left out when that is safe and waits when it is not (w64/d3d12_pipes.h).
#include "../../w64/d3d11.m"
#include "../d3d12/shaders.h"
#undef NDEBUG
#include <assert.h>
#include <objc/runtime.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
enum { N = 16, RGBA = 28, DEPTH = 40, BLACK = 0xff000000, RED = 0xff0000ff, GREEN = 0xff00ff00, BLUE = 0xffff0000 };

/* Metal does not finish a pipeline while its gate is shut */
static pthread_mutex_t gm = PTHREAD_MUTEX_INITIALIZER; static pthread_cond_t gc = PTHREAD_COND_INITIALIZER; static NSMutableSet *shut; static _Atomic int stuck, made;
static void gate(const char *name, int open) { pthread_mutex_lock(&gm); if (open) [shut removeObject:@(name)]; else [shut addObject:@(name)]; pthread_cond_broadcast(&gc); pthread_mutex_unlock(&gm); }
static void pass(id<MTLFunction> f) { if (!f) return; pthread_mutex_lock(&gm); stuck++; while ([shut containsObject:f.name]) pthread_cond_wait(&gc, &gm); stuck--; pthread_mutex_unlock(&gm); }
static id (*real_r)(id, SEL, id, NSError **), (*real_c)(id, SEL, id, NSError **);
static id slow_r(id s, SEL c, MTLRenderPipelineDescriptor *d, NSError **e) { pass(d.fragmentFunction); made++; return real_r(s, c, d, e); }
static id slow_c(id s, SEL c, id<MTLFunction> f, NSError **e) { pass(f); return real_c(s, c, f, e); }
static void swap(SEL s, void *with, void *was) { Method m = class_getInstanceMethod(object_getClass(g_dev), s); assert(m); *(IMP *)was = method_getImplementation(m); class_replaceMethod(object_getClass(g_dev), s, with, method_getTypeEncoding(m)); }

/* a shader as the program has it: a container that names what it binds, converted beforehand to the Metal function of that name */
typedef struct { uint8_t b[208]; uint64_t n; } code;
static t12 *rs; static const char *lib;
static code shader(const char *kind, const char *name, int uav) {
    code c = {.n = 96}; memcpy(c.b, "DXBC", 4); strlcpy((char *)c.b + 4, name, 16); uint32_t w[] = {96, 1, 36, 0, 52}; memcpy(c.b + 24, w, 20); memcpy(c.b + 36, "PSV0", 4);
    uint32_t p[] = {4, 0, uav, 16, 7, 0, 0, 0}; memcpy(c.b + 44, p, sizeof p);
    if (!strcmp(name, "ps_z")) { /* gives out a color and a depth: the list of that is another part */ memset(c.b + 24, 0, 184); uint32_t h[] = {208, 2, 40, 100, 0, 52}, o[] = {2, 8, 56, 0, 64, 3, 0, 15, 66, 0, 0, 3, ~0u, 1}; c.n = 208; memcpy(c.b + 24, h, 24); memcpy(c.b + 40, "PSV0", 4); memcpy(c.b + 48, p, sizeof p); uint32_t z = 100; memcpy(c.b + 100, "OSGN", 4); memcpy(c.b + 104, &z, 4); memcpy(c.b + 108, o, sizeof o); memcpy(c.b + 108 + 56, "SV_Target\0SV_Depth", 19); }
    NSString *at = [g12sc stringByAppendingFormat:@"/%s_%016llx_%016llx", kind, fnv(c.b, c.n), rs->hash];
    [NSFileManager.defaultManager copyItemAtPath:@(lib) toPath:[at stringByAppendingString:@".metallib"] error:nil];
    [[NSString stringWithFormat:@"{\"EntryPoint\": \"%s\", \"state\": {\"tg_size\": [1, 1, 1], \"vertex_inputs\": [{\"name\": \"position0\", \"index\": 0}]}}", name] writeToFile:[at stringByAppendingString:@".json"] atomically:YES encoding:4 error:nil]; return c; }
enum { NODEPTH = 1, ALWAYS = 2, WRITES = 4, INPUT = 8, ADDS = 16, COVERS = 32, NOBUFFER = 64, STENCIL = 128 };
static t12 *pipeline(const char *ps, int how) {
    uint8_t d[656] = {0}; code v = shader("vs", how & INPUT ? "vs_in" : "vs_a", 0), p = shader("ps", ps, how & WRITES); void *vp = v.b, *pp = p.b; struct { const char *sem; uint32_t w[6]; } il = {"POSITION", {0, 2, 0, 0, 0, 0}}; void *ip = &il;
    memcpy(d, &rs, 8); memcpy(d + 8, &vp, 8); memcpy(d + 16, &v.n, 8); memcpy(d + 24, &pp, 8); memcpy(d + 32, &p.n, 8); for (int i = 0; i < 8; i++) d[120 + 8 + 40 * i + 36] = 15;
    if (how & (ADDS | COVERS)) for (int i = 0; i < 8; i++) { uint32_t b[] = {1, 0, 2, how & COVERS ? 1 : 2, 1, 2, 2, 1}; memcpy(d + 128 + 40 * i, b, sizeof b); }     /* source + target, or + target * 0 */
    uint32_t r[] = {3, 1, 0, 0, 0, 0, 1}, z[] = {!(how & NODEPTH), 1, how & ALWAYS ? 8 : 2}, il_n = how & INPUT ? 1 : 0, w[] = {3, 1, RGBA}, dsv = how & NOBUFFER ? 0 : DEPTH, one = 1, st[] = {1, 0xffff, 1, 1, 3, 8, 1, 1, 3, 8};
    memcpy(d + 452, r, sizeof r); memcpy(d + 496, z, sizeof z); if (how & STENCIL) memcpy(d + 508, st, sizeof st); memcpy(d + 552, &ip, 8); memcpy(d + 560, &il_n, 4); memcpy(d + 572, w, 12); memcpy(d + 612, &dsv, 4); memcpy(d + 616, &one, 4);
    double t = CACurrentMediaTime(); t12 *o = 0; assert(!w_ID3D12Device_CreateGraphicsPipelineState(0, d, 0, &o) && o); assert(CACurrentMediaTime() - t < .1); memset(d, 0xee, sizeof d); memset(&v, 0xee, sizeof v); memset(&p, 0xee, sizeof p); return o; }   /* what it was made from is the program's again */
static uint32_t high = N;
static t12 *tex(uint32_t fmt, uint32_t flags) { uint8_t d[56] = {0}; uint32_t heap[5] = {1}; uint64_t w = N; uint32_t h = high, f[] = {fmt, 1}; d[0] = 3; memcpy(d + 16, &w, 8); memcpy(d + 24, &h, 4); d[28] = d[30] = 1; memcpy(d + 32, f, 8); memcpy(d + 48, &flags, 4); t12 *o = 0; assert(!w_ID3D12Device_CreateCommittedResource(0, heap, 0, d, 0, 0, 0, &o) && o && o->tex); return o; }

static t12 *list, *queue, *color, *vb; static slot rtv, dsv; static uint32_t stride; static int counting, keeps; static uint32_t copies = 1; static t12 *indirect, *args; static id<MTLBuffer> seen;
static void targets(void) { color = tex(RGBA, 1); memset(&rtv, 0, sizeof rtv); memset(&dsv, 0, sizeof dsv); w_ID3D12Device_CreateRenderTargetView(0, color, 0, &rtv); w_ID3D12Device_CreateDepthStencilView(0, tex(DEPTH, 2), 0, &dsv); }
static t12 *place(t12 *h, uint64_t off, uint32_t fmt, uint32_t flags) { t12 *like = tex(fmt, flags), *o = 0; assert(!w_ID3D12Device_CreatePlacedResource(0, h, off, like->desc, 0, 0, 0, &o) && o); t_release(like); return o; }
static void placed(t12 *h) { color = place(h, 0, RGBA, 1); memset(&rtv, 0, sizeof rtv); memset(&dsv, 0, sizeof dsv); w_ID3D12Device_CreateRenderTargetView(0, color, 0, &rtv); w_ID3D12Device_CreateDepthStencilView(0, place(h, 1 << 20, DEPTH, 2), 0, &dsv); }
static uint32_t *pixels(void) { static uint32_t out[N * N]; @autoreleasepool { id<MTLBuffer> b = [[g_dev newBufferWithLength:N * N * 4 options:0] autorelease]; id<MTLCommandBuffer> c = [g12q[0] commandBuffer]; id<MTLBlitCommandEncoder> e = [c blitCommandEncoder]; [e waitForFence:g12f[0]];
    [e copyFromTexture:color->tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(N, N, 1) toBuffer:b destinationOffset:0 destinationBytesPerRow:N * 4 destinationBytesPerImage:N * N * 4]; [e endEncoding]; [c commit]; [c waitUntilCompleted]; memcpy(out, b.contents, sizeof out); } return out; }
static uint32_t frame(t12 *p) { @autoreleasepool {
    float black[4] = {0, 0, 0, 1}, vp[6] = {0, 0, N, N, 0, 1}; int32_t sc[4] = {0, 0, N, N}; slot *rt = &rtv, *ds = &dsv; w_ID3D12GraphicsCommandList_Reset(list, 0, p); w_ID3D12GraphicsCommandList_SetGraphicsRootSignature(list, rs);
    w_ID3D12GraphicsCommandList_RSSetViewports(list, 1, vp); w_ID3D12GraphicsCommandList_RSSetScissorRects(list, 1, sc); w_ID3D12GraphicsCommandList_IASetPrimitiveTopology(list, 4);
    if (!keeps) w_ID3D12GraphicsCommandList_ClearRenderTargetView(list, &rtv, black, 0, 0); w_ID3D12GraphicsCommandList_ClearDepthStencilView(list, &dsv, 1, 1, 0, 0, 0); w_ID3D12GraphicsCommandList_OMSetRenderTargets(list, 1, &rt, 0, &ds);
    if (stride) { struct { uint64_t va; uint32_t n, st; } v = {vb->va, 4096, stride}; w_ID3D12GraphicsCommandList_IASetVertexBuffers(list, 0, 1, (void *)&v); }
    if (counting) { list->L->vis = seen; list->L->vismode = MTLVisibilityResultModeCounting; }
    uint32_t draws = g_did.draws, passes = g_did.passes;
    if (indirect) w_ID3D12GraphicsCommandList_ExecuteIndirect(list, indirect, 1, args, 0, 0, 0); else w_ID3D12GraphicsCommandList_DrawInstanced(list, 3, copies, 0, 0); w_ID3D12GraphicsCommandList_Close(list); w_ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &list); g12frame++;
    assert(g_did.draws <= draws + 1 && g_did.passes <= passes + 1);      /* (a draw whose pipeline is not ready is left out) */
    id<MTLBuffer> b = [[g_dev newBufferWithLength:N * N * 4 options:0] autorelease]; id<MTLCommandBuffer> c = [g12q[0] commandBuffer]; id<MTLBlitCommandEncoder> e = [c blitCommandEncoder]; [e waitForFence:g12f[0]];
    [e copyFromTexture:color->tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(N, high, 1) toBuffer:b destinationOffset:0 destinationBytesPerRow:N * 4 destinationBytesPerImage:N * N * 4]; [e endEncoding]; [c commit]; [c waitUntilCompleted]; return ((uint32_t *)b.contents)[N * (high / 2) + N / 2]; } }
static int descriptors(void) {
    int count = 0;
    for (int i = 0; i < 1024; i++) if (fcntl(i, F_GETFD) >= 0) count++;
    return count;
}
static void check_libraries(void) {
    /* Hold every function, just as hundreds of live pipelines do. */
    id<MTLFunction> held[96] = {0};
    int before = descriptors();
    for (int i = 0; i < 96; i++) @autoreleasepool {
        NSString *base = [g12sc stringByAppendingFormat:@"/stage%d", i];
        assert([NSFileManager.defaultManager copyItemAtPath:@(lib) toPath:[base stringByAppendingString:@".metallib"] error:nil]);
        assert([@"{\"EntryPoint\":\"ps_r\"}" writeToFile:[base stringByAppendingString:@".json"] atomically:YES encoding:4 error:nil]);
        assert(load12(base, &held[i]) && held[i]);
    }
    assert(descriptors() <= before + 4);
    for (int i = 0; i < 96; i++) [held[i] release];
}
static void often(t12 *p, uint32_t want) { for (int i = 0; i < 5; i++) assert(frame(p) == want); }
static void soon(t12 *p, uint32_t want) { double t = CACurrentMediaTime(); while (frame(p) != want) { assert(CACurrentMediaTime() - t < 20); usleep(1000); } }
static void waits(const char *ps, int how, uint32_t want) {    /* its pipeline takes a while: the draw is there all the same */
    gate(ps, 0); t12 *p = pipeline(ps, how); double t = CACurrentMediaTime(); dispatch_after(dispatch_time(0, 150 * NSEC_PER_MSEC), dispatch_get_global_queue(0, 0), ^{ gate(ps, 1); }); assert(frame(p) == want); assert(CACurrentMediaTime() - t > .1); t_release(p); }

int main(int c, char **v) { @autoreleasepool {
    assert(!writes12(g_vs, sizeof g_vs) && !writes12(g_ps, sizeof g_ps) && writes12(g_ps, 200) && writes12((uint8_t *)"none", 4));
    g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; } lib = v[1]; g12sc = [@(v[2]) retain]; shut = [NSMutableSet new]; int again = c > 3;
    swap(@selector(newRenderPipelineStateWithDescriptor:error:), slow_r, &real_r); swap(@selector(newComputePipelineStateWithFunction:error:), slow_c, &real_c);
    for (int i = 0; i < 3; i++) { g12q[i] = [g_dev newCommandQueue]; g12f[i] = [g_dev newFence]; g12v[i] = [g_dev newFence]; g12w[i] = [g_dev newFence]; g12t[i] = [g_dev newFence]; } rs = mk12(T_RS, "ID3D12RootSignature", ""); rs->hash = 1;
    uint32_t qd[4] = {0}; w_ID3D12Device_CreateCommandQueue(0, qd, 0, &queue); w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &list); targets();
    uint8_t bd[56] = {0}; uint32_t up[5] = {2}; uint64_t bn = 4096; bd[0] = 1; memcpy(bd + 16, &bn, 8); bd[24] = bd[28] = bd[30] = bd[36] = 1; bd[44] = 1; assert(!w_ID3D12Device_CreateCommittedResource(0, up, 0, bd, 0, 0, 0, &vb) && vb->buf);
    seen = [g_dev newBufferWithLength:4096 options:0];
    for (int i = 0; i < 3; i++) { float q[4] = {i == 2 ? 3 : -1, i == 1 ? 3 : -1, .5, 1}; memcpy((char *)vb->buf.contents + 32 * i, q, 16); }
    if (!again) check_libraries();
    t12 *red = pipeline("ps_r", 0);
    if (again) {     /* the next launch: the stride of the first one is made with the pipeline, before any draw */
        often(red, RED); t12 *p = pipeline("ps_v", INPUT); for (int i = 0; i < 20000 && p->P->st != P12_DONE; i++) usleep(1000); stride = 32; int n = made; g12left = 0; gate("ps_v", 0); assert(frame(p) == GREEN && !g12left && made == n && p->P->stride0[0] == 32); puts("again ok"); return 0; }

    /* nothing is known about targets drawn for the first time: wait */
    waits("ps_a", 0, RED); often(red, RED); assert(g_did.draws && g_did.passes); puts("first ok");

    /* drawn every frame: left out at once, with the clear still done, and there once it is made */
    gate("ps_g", 0); t12 *green = pipeline("ps_g", 0); g12left = 0; often(green, BLACK); assert(g12left == 5); gate("ps_g", 1); soon(green, GREEN); often(green, GREEN); puts("later ok");

    /* a depth test that always passes, none, writes elsewhere, a counted draw, a target not drawn for a while: wait */
    waits("ps_b", ALWAYS, BLUE); waits("ps_c", NODEPTH, RED); waits("ps_d", WRITES, GREEN); counting = 1; waits("ps_e", 0, BLUE); counting = 0; g12frame += 10; waits("ps_f", 0, RED);
    gate("cs", 0); code k = shader("cs", "cs", 0); uint64_t cd[3] = {(uint64_t)rs, (uint64_t)k.b, k.n}; t12 *cs = 0; assert(!w_ID3D12Device_CreateComputePipelineState(0, cd, 0, &cs)); double t = CACurrentMediaTime(); dispatch_after(dispatch_time(0, 150 * NSEC_PER_MSEC), dispatch_get_global_queue(0, 0), ^{ gate("cs", 1); });
    w_ID3D12GraphicsCommandList_Reset(list, 0, cs); w_ID3D12GraphicsCommandList_SetComputeRootSignature(list, rs); w_ID3D12GraphicsCommandList_Dispatch(list, 1, 1, 1); assert(CACurrentMediaTime() - t > .1 && list->L->ndisp == 1); w_ID3D12GraphicsCommandList_Close(list); puts("kept ok");

    /* every maker is busy: a draw that has to wait makes its own pipeline and not after theirs */
    t12 *busy[65]; int many = makers12(0); assert(many >= 3 && many < 64); gate("ps_1", 0); for (int i = 0; i <= many; i++) busy[i] = pipeline("ps_1", 0); while (stuck < many) usleep(1000);
    t12 *mine = pipeline("ps_5", ALWAYS); assert(frame(mine) == RED); for (int i = 0; i <= many; i++) assert(!t_release(busy[i])); gate("ps_1", 1);     /* and one released while it is made is let go after that */
    puts("own ok");

    /* targets that take turns in a heap: a new one like those of the frames before is drawn anew as well, so the draw may be left out */
    { uint8_t hd[48] = {0}; uint64_t size = 4 << 20; uint32_t kind = 1; memcpy(hd, &size, 8); memcpy(hd + 8, &kind, 4); t12 *h = 0; assert(!w_ID3D12Device_CreateHeap(0, hd, 0, &h));
    t12 *late = pipeline("ps_4", 0); gate("ps_4", 0); g12frame += 10; placed(h); waits("ps_a", 0, RED); for (int i = 0; i < 14; i++) assert(frame(red) == RED);
    placed(h); assert(turns12(color)); gate("ps_4", 0); t_release(late); late = pipeline("ps_4", 0); g12left = 0; assert(frame(late) == BLACK && g12left == 1);
    targets(); waits("ps_c", 0, RED);      /* one with memory of its own can keep what is drawn into it */
    g12frame += 10; placed(h); waits("ps_a", 0, RED); gate("ps_4", 1); soon(late, RED); targets(); puts("turns ok"); }

    /* new targets of the shape of the screen are the view itself: the first draws wait, and after half a second of that they are left out. Others still wait */
    { g12screen[0] = 2 * N; g12screen[1] = N; high = N / 2; targets(); waits("ps_a", 0, RED); gate("ps_o", 0); t12 *o = pipeline("ps_o", 0); usleep(600000); g12left = 0; targets(); assert(frame(o) == BLACK && g12left == 1);
      high = N; targets(); waits("ps_c", 0, RED); high = N / 2; g12screen[0] = 8 * N; g12screen[1] = 4 * N; targets(); waits("ps_f", 0, RED);      /* square, as a shadow map; an eighth of the screen's height, as a small picture kept for later */
      g12screen[0] = 2 * N; g12screen[1] = N; g12left = 0; targets(); assert(frame(o) == BLACK && g12left == 1); usleep(2100000); targets(); waits("ps_a", 0, RED);      /* nothing for two seconds: patient again */
      gate("ps_o", 1); soon(o, GREEN); g12screen[0] = g12screen[1] = 0; high = N; targets(); puts("screen ok"); }

    /* a stride other than the packed one is another pipeline */
    often(red, RED); t12 *p = pipeline("ps_v", INPUT); await12(p); stride = 32; gate("ps_v", 0); g12left = 0; often(p, BLACK); assert(g12left == 5); gate("ps_v", 1); soon(p, GREEN); int n = made; often(p, GREEN); assert(made == n); puts("stride ok");

    /* particles and lights: blended over the picture without a depth test. Several of them may be left out */
    stride = 0; often(red, RED); enum { FX = NODEPTH | ADDS }; copies = 4; gate("ps_h", 0); p = pipeline("ps_h", FX); g12left = 0; often(p, BLACK); assert(g12left == 5); gate("ps_h", 1); soon(p, GREEN); often(p, GREEN);
    /* one that replaces what is there, that writes stencil, or that is a menu without a depth buffer may not */
    waits("ps_i", NODEPTH | COVERS, GREEN); assert(pipeline("ps_j", FX)->P->over && !pipeline("ps_j", FX | STENCIL)->P->over && !pipeline("ps_j", FX | NOBUFFER)->P->over && !pipeline("ps_j", ALWAYS | ADDS)->P->over);
    copies = 1; waits("ps_k", FX, GREEN); copies = 4;      /* one triangle: it may cover the picture */
    keeps = 1; often(red, RED); waits("ps_l", FX, RED | GREEN); keeps = 0; often(red, RED);      /* a target that nobody clears collects what is drawn into it */
    /* the GPU knows how many: left out if it reads vertices, because a pass over the screen makes its own */
    { uint32_t arg[4] = {0}, count[4] = {3, 1, 0, 0}; void *at = arg; uint8_t sd[24] = {0}; uint32_t w[2] = {16, 1}; memcpy(sd, w, 8); memcpy(sd + 8, &at, 8); assert(!w_ID3D12Device_CreateCommandSignature(0, sd, 0, 0, &indirect) && indirect);
      assert(!w_ID3D12Device_CreateCommittedResource(0, up, 0, bd, 0, 0, 0, &args) && args->buf); memcpy(args->buf.contents, count, 16);
      waits("ps_m", FX, GREEN); stride = 32; gate("ps_n", 0); p = pipeline("ps_n", FX | INPUT); g12left = 0; assert(frame(p) == BLACK && g12left == 1); gate("ps_n", 1); soon(p, GREEN); indirect = 0; copies = 1; } puts("blended ok");

    /* the next one with that layout is made with that stride at once, and a draw that waits makes only what it needs */
    n = made; p = pipeline("ps_2", INPUT); await12(p); assert(p->P->stride0[0] == 32); often(p, RED); assert(made == n + 1);
    while (g12queued) usleep(1000); gate("ps_1", 0); for (int i = 0; i < many; i++) busy[i] = pipeline("ps_1", 0); while (stuck < many) usleep(1000);
    n = made; stride = 64; p = pipeline("ps_3", INPUT | ALWAYS); frame(p); assert(made == n + 1 && p->P->stride0[0] == 64); stride = 32; gate("ps_1", 1); while (g12queued) usleep(1000); puts("once ok");

    /* a shader that writes depth in a pipeline without a depth target: drawn in a pass without one, among others that write none, and in a pass with one */
    { stride = 0; assert(makes_depth(shader("ps", "ps_z", 0).b, 208) == 1 && !makes_depth(shader("ps", "ps_r", 0).b, 96)); waits("ps_z", NODEPTH | NOBUFFER, GREEN); t12 *z = pipeline("ps_z", NODEPTH | NOBUFFER); await12(z); assert(z->P->deep && z->P->rps);
      slot *rt = &rtv; float vp[6] = {0, 0, N, N, 0, 1}; int32_t sc[4] = {0, 0, N / 2, N}; w_ID3D12GraphicsCommandList_Reset(list, 0, red); w_ID3D12GraphicsCommandList_SetGraphicsRootSignature(list, rs); w_ID3D12GraphicsCommandList_RSSetViewports(list, 1, vp); w_ID3D12GraphicsCommandList_IASetPrimitiveTopology(list, 4); w_ID3D12GraphicsCommandList_OMSetRenderTargets(list, 1, &rt, 0, 0);
      t12 *blue = pipeline("ps_b", NODEPTH | NOBUFFER); await12(blue); sc[2] = N; w_ID3D12GraphicsCommandList_RSSetScissorRects(list, 1, sc); w_ID3D12GraphicsCommandList_SetPipelineState(list, blue); w_ID3D12GraphicsCommandList_DrawInstanced(list, 3, 1, 0, 0); sc[2] = N / 2; w_ID3D12GraphicsCommandList_RSSetScissorRects(list, 1, sc); w_ID3D12GraphicsCommandList_SetPipelineState(list, z); w_ID3D12GraphicsCommandList_DrawInstanced(list, 3, 1, 0, 0);
      assert(list->L->nodepth); w_ID3D12GraphicsCommandList_Close(list); w_ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &list); uint32_t *q = pixels(); assert(q[N * 3 + 2] == GREEN && q[N * 3 + N - 2] == BLUE); puts("deep ok"); }

    /* rectangles of a target are cleared, and the rest stays: colors, whole numbers, depth and stencil */
    { float c1[4] = {1, 0, 0, 1}, c2[4] = {0, 0, 1, 1}, c3[4] = {3, 200, 70000, 9}; int32_t a[8] = {2, 3, 5, 7, 10, 10, 99, 99}, whole[8] = {1, 1, 2, 2, 0, 0, N, N}; w_ID3D12GraphicsCommandList_Reset(list, 0, 0); w_ID3D12GraphicsCommandList_ClearRenderTargetView(list, &rtv, c1, 0, 0); w_ID3D12GraphicsCommandList_ClearRenderTargetView(list, &rtv, c2, 2, a);
      t12 *ints = tex(3, 1), *deep = tex(20, 2); slot iv = {0}, dv = {0}; w_ID3D12Device_CreateRenderTargetView(0, ints, 0, &iv); w_ID3D12Device_CreateDepthStencilView(0, deep, 0, &dv); float zero[4] = {0}; w_ID3D12GraphicsCommandList_ClearRenderTargetView(list, &iv, zero, 0, 0); w_ID3D12GraphicsCommandList_ClearRenderTargetView(list, &iv, c3, 1, a);
      w_ID3D12GraphicsCommandList_ClearDepthStencilView(list, &dv, 3, 1, 5, 0, 0); w_ID3D12GraphicsCommandList_ClearDepthStencilView(list, &dv, 1, .25, 77, 1, a); w_ID3D12GraphicsCommandList_ClearDepthStencilView(list, &dv, 2, .5, 200, 1, a + 4); w_ID3D12GraphicsCommandList_Close(list); w_ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &list);
      uint32_t *q = pixels(); uint32_t iw[N * N][4]; float d[N * N]; uint8_t st[N * N]; { id<MTLCommandBuffer> c = [g12q[0] commandBuffer]; id<MTLBlitCommandEncoder> e = [c blitCommandEncoder]; [e waitForFence:g12f[0]]; id<MTLBuffer> b = [g_dev newBufferWithLength:N * N * 32 options:0]; MTLSize z = MTLSizeMake(N, N, 1); MTLOrigin o = {0};
        [e copyFromTexture:ints->tex sourceSlice:0 sourceLevel:0 sourceOrigin:o sourceSize:z toBuffer:b destinationOffset:0 destinationBytesPerRow:N * 16 destinationBytesPerImage:N * N * 16]; [e copyFromTexture:deep->tex sourceSlice:0 sourceLevel:0 sourceOrigin:o sourceSize:z toBuffer:b destinationOffset:N * N * 16 destinationBytesPerRow:N * 4 destinationBytesPerImage:N * N * 4 options:MTLBlitOptionDepthFromDepthStencil];
        [e copyFromTexture:deep->tex sourceSlice:0 sourceLevel:0 sourceOrigin:o sourceSize:z toBuffer:b destinationOffset:N * N * 20 destinationBytesPerRow:N destinationBytesPerImage:N * N options:MTLBlitOptionStencilFromDepthStencil]; [e endEncoding]; [c commit]; [c waitUntilCompleted]; memcpy(iw, b.contents, sizeof iw); memcpy(d, (char *)b.contents + N * N * 16, sizeof d); memcpy(st, (char *)b.contents + N * N * 20, sizeof st); }
      for (int i = 0; i < N * N; i++) { int x = i % N, y = i / N, one = x >= 2 && x < 5 && y >= 3 && y < 7, two = x >= 10 && y >= 10; assert(q[i] == (one || two ? BLUE : RED)); for (int k = 0; k < 4; k++) assert(iw[i][k] == (one ? (uint32_t)c3[k] : 0)); assert(d[i] == (one ? .25f : 1) && st[i] == (two ? 200 : 5)); }
      assert(part(&rtv, 1, a) && !part(&rtv, 2, whole)); puts("parts ok"); }

    /* a program that loads thousands makes the ones past the limit itself, so they do not pile up */
    stride = 0; g12queued += P12_AHEAD; t12 *full = pipeline("ps_6", 0); assert(full->P->st == P12_DONE); g12queued -= P12_AHEAD; puts("full ok"); return 0; } }
