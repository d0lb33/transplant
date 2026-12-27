// What is set on the context stays usable after the program lets go of it, on any thread, and an empty buffer slot reads zeros (w64/d3d11.m, c_release, bindstage).
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
#define NOW_(n, ...) w_ID3D11DeviceContext_##n(g_ctx, ##__VA_ARGS__)
enum { N = 16, RGBA = 28 };
static id<MTLLibrary> lib; static obj *target, *rtv; static int bad;
static obj *shader(const char *iface, const char *name, NSArray *cb, NSArray *srv) { obj *o = mk(K_SH, iface, "ID3D11DeviceChild"); strcpy(o->name, name); o->fn = [lib newFunctionWithName:@(name)]; assert(o->fn);
    o->bi = [@{@"attr": @[], @"cb": cb, @"srv": srv, @"uav": @[], @"samp": @[], @"lens": @-1} retain]; return o; }
static obj *buffer(uint32_t bind, const void *p, uint32_t n) { uint32_t d[6] = {n, 0, bind, 0, bind == 8 ? 0x40 : 0, bind == 8 ? 4 : 0}; void *init[2] = {(void *)p, 0}; obj *o = 0; assert(!w_ID3D11Device_CreateBuffer(0, d, init, &o)); return o; }
static void shows(const char *what, uint32_t want) { NOW_(Draw, 3, 0); obj *s = 0; assert(!mktex(2, N, N, 1, 1, 1, RGBA, 1, 3, 0, 0x20000, 0, 0, &s)); NOW_(CopyResource, s, target); uint64_t m[2]; assert(!NOW_(Map, s, 0, 1, 0, m));
    uint32_t v = *(uint32_t *)((char *)m[0] + N / 2 * (uint32_t)m[1] + 2 * N); c_release(s); if (v != want) bad++, printf("%s: %08x, not %08x\n", what, v, want); }
static void *let_go(void *o) { c_release(o); return 0; }
static void *create_and_drop(void *stop) { while (!*(volatile int *)stop) { float f[4] = {0, 0, 1, 1}; obj *b = buffer(4, f, 16); c_release(b); usleep(50); } return 0; }
int main(void) { @autoreleasepool {
    g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; }
    g_q = [g_dev newCommandQueue]; g_vis = [g_dev newBufferWithLength:65536 options:MTLResourceStorageModeShared]; g_pso = [NSMutableDictionary new]; g_defsamp = [g_dev newSamplerStateWithDescriptor:[[MTLSamplerDescriptor new] autorelease]]; pipes_ahead();
    g_device = mk(K_DEV, "ID3D11Device1", "ID3D11Device"); g_ctx = mk(K_CTX, "ID3D11DeviceContext1", "ID3D11DeviceChild ID3D11DeviceContext");
    NSError *e = nil; lib = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; vertex float4 vs_all(uint i [[vertex_id]]) { return float4(i == 2 ? 3 : -1, i == 1 ? 3 : -1, .5, 1); }"
        "fragment float4 ps_colour(constant float4 *c [[buffer(0)]]) { return c[0]; } fragment float4 ps_words(device const uint *t [[buffer(0)]]) { return float4(1, t[0] & 1, 0, 1); }" options:nil error:&e]; if (!lib) { NSLog(@"%@", e); return 1; }
    assert(!mktex(2, N, N, 1, 1, 1, RGBA, 1, 0, 0x28, 0, 0, 0, &target)); uint32_t rd[5] = {RGBA, 4}; assert(!w_ID3D11Device_CreateRenderTargetView(0, target, rd, &rtv)); const float all[6] = {0, 0, N, N, 0, 1};
    obj *vs = shader("ID3D11VertexShader", "vs_all", @[], @[]), *ps = shader("ID3D11PixelShader", "ps_colour", @[@[@0, @0, @1]], @[]), *words = shader("ID3D11PixelShader", "ps_words", @[], @[@[@0, @0, @"buf", @4, @"uint", @NO]]);
    NOW_(OMSetRenderTargets, 1, &rtv, 0); NOW_(RSSetViewports, 1, all); NOW_(IASetPrimitiveTopology, 4); NOW_(VSSetShader, vs, 0, 0); NOW_(PSSetShader, ps, 0, 0);
    const float red[4] = {1, 0, 0, 1}, green[4] = {0, 1, 0, 1}; obj *c = buffer(4, red, 16);
    NOW_(PSSetConstantBuffers, 0, 1, &c); c_release(c); shows("constants let go of", 0xff0000ff); flush(1); shows("after a flush", 0xff0000ff);
    c = buffer(4, green, 16); NOW_(PSSetConstantBuffers, 0, 1, &c); pthread_t t; pthread_create(&t, 0, let_go, c); pthread_join(t, 0); shows("let go of by another thread", 0xff00ff00);
    /* what another thread makes and lets go of meanwhile has nothing to do with what is drawn */
    c = buffer(4, red, 16); NOW_(PSSetConstantBuffers, 0, 1, &c); c_release(c); int stop = 0; pthread_t w[3]; for (int i = 0; i < 3; i++) pthread_create(&w[i], 0, create_and_drop, &stop);
    for (int i = 0; i < 300 && !bad; i++) shows("while others make buffers", 0xff0000ff); stop = 1; for (int i = 0; i < 3; i++) pthread_join(w[i], 0);
    /* a Get gives the program a reference of its own again */
    obj *got = 0; NOW_(PSGetConstantBuffers, 0, 1, &got); if (!got) bad++, puts("Get gave nothing"); else { obj *none = 0; NOW_(PSSetConstantBuffers, 0, 1, &none); flush(1); NOW_(PSSetConstantBuffers, 0, 1, &got); shows("got back", 0xff0000ff); NOW_(PSSetConstantBuffers, 0, 1, &none); c_release(got); flush(1); }
    if (g_ngone) bad++, printf("%u objects kept for nothing\n", g_ngone);
    /* a buffer slot with nothing in it reads zeros, not what the draw before it had there */
    uint32_t ones[4] = {1, 1, 1, 1}; obj *b = buffer(8, ones, 16), *v = 0; uint32_t sd[6] = {0, 1, 0, 4}; assert(!w_ID3D11Device_CreateShaderResourceView(0, b, sd, &v)); NOW_(PSSetShader, words, 0, 0); NOW_(PSSetShaderResources, 0, 1, &v); NOW_(Draw, 3, 0);
    obj *none = 0; NOW_(PSSetShaderResources, 0, 1, &none); shows("an empty slot", 0xff0000ff);
    /* a back buffer is replaced as soon as the program has let go of its views, also of one that is still set, and not before */
    obj *sw = mk(K_SWAP, "IDXGISwapChain1", "IDXGISwapChain"), *view = 0, *set = 0; sw->st[0] = sw->st[1] = N; sw->st[4] = RGBA; sw->layer = [CAMetalLayer layer]; sw->layer.device = g_dev; assert(!mktex(2, N, N, 1, 1, 1, RGBA, 1, 0, 0x28, 0, 0, 0, &sw->back));
    assert(!w_ID3D11Device_CreateRenderTargetView(0, sw->back, rd, &view) && !w_ID3D11Device_CreateRenderTargetView(0, sw->back, rd, &set)); NOW_(OMSetRenderTargets, 1, &set, 0); c_release(set);
    if (w_IDXGISwapChain_ResizeBuffers(sw, 2, 32, 24, 0, 0) != 0x887a0001u) bad++, puts("resized while a view was held"); c_release(view);
    if (w_IDXGISwapChain_ResizeBuffers(sw, 2, 32, 24, 0, 0) || sw->back->w != 32 || sw->back->h != 24) bad++, puts("not resized after the views were let go of");
    NOW_(OMSetRenderTargets, 1, &rtv, 0); shows("after a resize", 0xff0000ff);
    puts(bad ? "bad" : "ok"); return !!bad; } }
