// A Direct3D 11 deferred context records in any thread, and its list does on the immediate context what was recorded (w64/d3d11_deferred.h).
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
#define NOWC(n, ...) w_ID3D11DeviceContext_##n(g_ctx, ##__VA_ARGS__)
#define DEF(d, n, ...) ((__typeof__(&d_##n))vfn(d, #n))(d, ##__VA_ARGS__)      /* as a program calls it: through its method table */
#define OWN(d, n, ...) w_ID3D11DeviceContext_##n(d, ##__VA_ARGS__)      /* the ones both kinds share */
enum { N = 64, RGBA = 28 };
static id<MTLLibrary> lib; static int bad;
static void *vfn(obj *d, const char *n) { for (size_t k = 0; k < sizeof vt_all / sizeof *vt_all; k++) if (!strcmp(vt_all[k].iface, "ID3D11DeviceContext1")) for (int j = 0; vt_all[k].m[j]; j++) if (!strcmp(vt_all[k].m[j], n)) return d->vt[j]; abort(); }
static obj *shader(const char *iface, const char *name, int cbs, int reads) { obj *o = mk(K_SH, iface, "ID3D11DeviceChild"); strcpy(o->name, name); o->fn = [lib newFunctionWithName:@(name)]; assert(o->fn);
    o->bi = [@{@"attr": @[], @"cb": cbs ? @[@[@0, @0]] : @[], @"srv": reads ? @[@[@0, @0, @"tex", @3, @"float", @NO]] : @[], @"uav": @[], @"samp": @[], @"lens": @-1} retain]; return o; }
static obj *tex(uint32_t usage, uint32_t bind, uint32_t cpu) { obj *o = 0; assert(!mktex(2, N, N, 1, 1, 1, RGBA, 1, usage, bind, cpu, 0, 0, &o) && o); return o; }
static obj *cbuf(uint32_t usage, const float *v) { obj *o = 0; uint32_t d[6] = {16, usage, 4, usage == 2 ? 0x10000 : 0}; uint64_t i[2] = {(uint64_t)v}; assert(!w_ID3D11Device_CreateBuffer(0, d, v ? i : 0, &o) && o); return o; }
static uint32_t at(obj *t, int x, int y) { obj *s = tex(3, 0, 0x20000); NOWC(CopyResource, s, t); uint64_t m[2]; assert(!NOWC(Map, s, 0, 1, 0, m)); uint32_t v = *(uint32_t *)((char *)m[0] + y * (uint32_t)m[1] + 4 * x); c_release(s); return v; }
static void is(const char *what, uint32_t got, uint32_t want) { if (got != want) bad++, printf("%s: %08x, not %08x\n", what, got, want); }
static obj *vs, *ps, *shows, *view_[4], *target[4]; static const float RED[4] = {1, 0, 0, 1}, GREEN[4] = {0, 1, 0, 1}, BLUE[4] = {0, 0, 1, 1}, NONE[4] = {0};
static const float all[6] = {0, 0, N, N, 0, 1};
static void set(obj *d, obj *rtv, obj *cb) { DEF(d, OMSetRenderTargets, 1, &rtv, 0); DEF(d, RSSetViewports, 1, all); DEF(d, IASetPrimitiveTopology, 4); DEF(d, VSSetShader, vs, 0, 0); DEF(d, PSSetShader, ps, 0, 0); DEF(d, PSSetConstantBuffers, 0, 1, &cb); }
static obj *finish(obj *d, int restore) { obj *l = 0; assert(!DEF(d, FinishCommandList, restore, &l) && l); return l; }
struct job { obj *d, *rtv, *list; };
static void *worker(void *p) { struct job *j = p; @autoreleasepool { obj *cb = cbuf(2, 0); set(j->d, j->rtv, cb); int n = 200;
    /* 200 strips, each a DISCARD of the same buffer: every draw has to see its own */
    for (int i = 0; i < n; i++) { uint64_t m[2]; assert(!DEF(j->d, Map, cb, 0, 4, 0, m)); float c[4] = {(float)(i % N) / 255, 0, 0, 1}; memcpy((void *)m[0], c, 16); DEF(j->d, Unmap, cb, 0); float vp[6] = {i % N, 0, 1, N, 0, 1}; DEF(j->d, RSSetViewports, 1, vp); DEF(j->d, Draw, 3, 0); }
    c_release(cb); j->list = finish(j->d, 0); } return 0; }
int main(void) { @autoreleasepool {
    g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; }
    g_q = [g_dev newCommandQueue]; g_vis = [g_dev newBufferWithLength:65536 options:MTLResourceStorageModeShared]; g_pso = [NSMutableDictionary new]; g_defsamp = [g_dev newSamplerStateWithDescriptor:[[MTLSamplerDescriptor new] autorelease]]; pipes_ahead();
    g_device = mk(K_DEV, "ID3D11Device1", "ID3D11Device"); g_ctx = mk(K_CTX, "ID3D11DeviceContext1", "ID3D11DeviceChild ID3D11DeviceContext");
    NSError *e = nil; lib = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; vertex float4 vs_all(uint i [[vertex_id]]) { return float4(i == 2 ? 3 : -1, i == 1 ? 3 : -1, .5, 1); }"
        "fragment float4 ps_cb(constant float4 &c [[buffer(0)]]) { return c; } fragment float4 ps_tex(float4 p [[position]], texture2d<float> t [[texture(0)]]) { return t.read(uint2(p.xy)); }" options:nil error:&e]; if (!lib) { NSLog(@"%@", e); return 1; }
    vs = shader("ID3D11VertexShader", "vs_all", 0, 0); ps = shader("ID3D11PixelShader", "ps_cb", 1, 0); shows = shader("ID3D11PixelShader", "ps_tex", 0, 1);
    for (int i = 0; i < 4; i++) { target[i] = tex(0, 0x28, 0); uint32_t d[5] = {RGBA, 4}; assert(!w_ID3D11Device_CreateRenderTargetView(0, target[i], d, &view_[i])); }
    obj *d = 0, *green = cbuf(0, GREEN), *blue = cbuf(0, BLUE), *got = 0; assert(!w_ID3D11Device_CreateDeferredContext(g_device, 0, &d) && d); is("its type", OWN(d, GetType), 1); is("the immediate type", NOWC(GetType), 0);

    /* nothing happens before the list runs, and the immediate context has its own state afterwards */
    NOWC(ClearRenderTargetView, view_[0], RED); NOWC(PSSetConstantBuffers, 0, 1, &blue); NOWC(PSSetShader, ps, 0, 0); NOWC(VSSetShader, vs, 0, 0); NOWC(IASetPrimitiveTopology, 4); NOWC(OMSetRenderTargets, 1, &view_[1], 0); NOWC(RSSetViewports, 1, all);
    set(d, view_[0], green); DEF(d, Draw, 3, 0); OWN(d, PSGetConstantBuffers, 0, 1, &got); is("what a deferred context has set", got == green, 1); c_release(got); NOWC(PSGetConstantBuffers, 0, 1, &got); is("what the immediate one has set", got == blue, 1); c_release(got);
    int held = green->ref; obj *l = finish(d, 0); is("before the list", at(target[0], 5, 5), 0xff0000ff); OWN(d, PSGetConstantBuffers, 0, 1, &got); is("a finished context has nothing set", !got, 1);
    NOWC(ExecuteCommandList, l, 1); is("the list draws", at(target[0], 5, 5), 0xff00ff00); NOWC(Draw, 3, 0); is("the immediate state is back", at(target[1], 5, 5), 0xffff0000);
    NOWC(ExecuteCommandList, l, 0); NOWC(PSGetConstantBuffers, 0, 1, &got); is("without restoring nothing is set", !got, 1); is("a list holds its objects", held > 1, 1); c_release(l); is("until it is released", green->ref, 1);

    /* an object that the program lets go of right after recording it */
    obj *once = cbuf(0, BLUE); set(d, view_[2], once); DEF(d, Draw, 3, 0); c_release(once); l = finish(d, 1); NOWC(ExecuteCommandList, l, 0); is("an object released early", at(target[2], 9, 9), 0xffff0000); c_release(l);
    /* a context that keeps its state draws with it in the next list */
    DEF(d, ClearRenderTargetView, view_[2], NONE); DEF(d, Draw, 3, 0); l = finish(d, 0); NOWC(ExecuteCommandList, l, 0); is("kept state", at(target[2], 9, 9), 0xffff0000); c_release(l);

    /* updates and maps keep their place among the draws, and their data is copied when they are recorded */
    float v[4]; obj *u = cbuf(0, RED), *dy = cbuf(2, 0); uint64_t m[2], again_[2]; float half[6] = {0, 0, N / 2, N, 0, 1}, rest[6] = {N / 2, 0, N / 2, N, 0, 1};
    set(d, view_[0], u); memcpy(v, GREEN, 16); DEF(d, UpdateSubresource, u, 0, 0, v, 0, 0); DEF(d, RSSetViewports, 1, half); DEF(d, Draw, 3, 0); memcpy(v, BLUE, 16); DEF(d, UpdateSubresource, u, 0, 0, v, 0, 0); memset(v, 0, 16); DEF(d, RSSetViewports, 1, rest); DEF(d, Draw, 3, 0);
    is("NO_OVERWRITE first", DEF(d, Map, dy, 0, 5, 0, m), E_INVALIDARG); is("reading", DEF(d, Map, dy, 0, 1, 0, m), E_INVALIDARG);
    assert(!DEF(d, Map, dy, 0, 4, 0, m)); assert(!DEF(d, Map, dy, 0, 5, 0, again_)); is("NO_OVERWRITE gives the same memory", m[0] == again_[0], 1); memcpy((void *)m[0], GREEN, 16);
    DEF(d, OMSetRenderTargets, 1, &view_[1], 0); DEF(d, RSSetViewports, 1, all); DEF(d, PSSetConstantBuffers, 0, 1, &dy); DEF(d, Draw, 3, 0);
    l = finish(d, 0); NOWC(ExecuteCommandList, l, 0); is("the first update", at(target[0], 1, 1), 0xff00ff00); is("the second update", at(target[0], N - 1, 1), 0xffff0000); is("mapped", at(target[1], 1, 1), 0xff00ff00); c_release(l);

    /* a part of a buffer. Where the driver has no command lists of its own, Windows reads the data of a part that far behind the address it was given, and a program that knows
       takes the distance off first (as the reference of UpdateSubresource shows). What CheckFeatureSupport says has to fit what an update does, or every part gets the data of the first */
    uint32_t threads[2] = {9, 9}, two[6] = {32, 0, 0, 0, 0, 0}, part[6] = {16, 0, 0, 32, 1, 1}; float pool[8] = {1, 0, 0, 1, 0, 1, 0, 1}; obj *parts = 0; assert(!w_ID3D11Device_CreateBuffer(0, two, 0, &parts)); assert(!w_ID3D11Device_CheckFeatureSupport(g_device, 0, threads, 8));
    const char *from = (const char *)(pool + 4); if (!threads[1]) from -= part[0]; DEF(d, UpdateSubresource, parts, 0, part, from, 0, 0); l = finish(d, 0); NOWC(ExecuteCommandList, l, 0); c_release(l);
    uint32_t three[6] = {32, 3, 0, 0x20000, 0, 0}; obj *back = 0; assert(!w_ID3D11Device_CreateBuffer(0, three, 0, &back)); NOWC(CopyResource, back, parts); assert(!NOWC(Map, back, 0, 1, 0, m)); is("a part of a buffer", !memcmp((char *)m[0] + 16, GREEN, 16), 1);

    /* textures: a part of one, with rows further apart than they are long, and a mapped one */
    uint32_t px[8 * 4]; for (int i = 0; i < 32; i++) px[i] = i % 8 < 4 ? 0xff000000u | i : 0xdeadbeef; uint32_t box[6] = {10, 20, 0, 14, 24, 1}; obj *dt = tex(2, 8, 0x10000);
    DEF(d, UpdateSubresource, target[3], 0, box, px, 32, 0); memset(px, 0, sizeof px); assert(!DEF(d, Map, dt, 0, 4, 0, m)); for (int y = 0; y < N; y++) for (int x = 0; x < N; x++) ((uint32_t *)((char *)m[0] + y * (uint32_t)m[1]))[x] = 0xff000000u | y << 8 | x; DEF(d, Unmap, dt, 0);
    l = finish(d, 0); NOWC(ExecuteCommandList, l, 0); is("a box of a texture", at(target[3], 13, 22), 0xff000000u | 19); is("a mapped texture", at(dt, 33, 7), 0xff000721); c_release(l);

    /* a list in a list, and two threads that record at once */
    obj *d2 = 0; assert(!w_ID3D11Device_CreateDeferredContext(g_device, 0, &d2)); set(d2, view_[2], green); DEF(d2, Draw, 3, 0); obj *in = finish(d2, 0); DEF(d, ClearRenderTargetView, view_[2], RED); DEF(d, ExecuteCommandList, in, 0); c_release(in); l = finish(d, 0); NOWC(ExecuteCommandList, l, 0); is("a list in a list", at(target[2], 3, 3), 0xff00ff00); c_release(l);
    struct job j[2] = {{d, view_[0]}, {d2, view_[1]}}; pthread_t t[2]; for (int i = 0; i < 2; i++) pthread_create(&t[i], 0, worker, &j[i]); for (int i = 0; i < 2; i++) pthread_join(t[i], 0);
    for (int i = 0; i < 2; i++) NOWC(ExecuteCommandList, j[i].list, 0), c_release(j[i].list); for (int i = 0; i < 2; i++) for (int x = 0; x < N; x += 7) is(i ? "the second thread" : "the first thread", at(target[i], x, 9), 0xff000000u | x);
    is("a finish on the immediate context", NOWC(FinishCommandList, 0, &l), 0x887a0001u); is("a list of nothing", !(l = finish(d, 0)), 0); NOWC(ExecuteCommandList, l, 1); c_release(l); c_release(d); c_release(d2);
    if (!bad) puts("ok"); return bad != 0; } }
