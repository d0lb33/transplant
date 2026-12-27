// Vertices past the end of a Direct3D 11 buffer, or from a slot with nothing in it, are zeros, never what lies behind in memory or what the draw before had there (w64/d3d11.m, reach_vertices).
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
#define NOW_(n, ...) w_ID3D11DeviceContext_##n(g_ctx, ##__VA_ARGS__)
enum { N = 16, RGBA = 28, READS = 40 };
static id<MTLLibrary> lib; static obj *target, *rtv; static int bad;
static obj *shader(const char *iface, const char *name, NSArray *cb) { obj *o = mk(K_SH, iface, "ID3D11DeviceChild"); strcpy(o->name, name); o->fn = [lib newFunctionWithName:@(name)]; assert(o->fn);
    o->bi = [@{@"attr": @[], @"cb": cb, @"srv": @[], @"uav": @[], @"samp": @[], @"lens": @-1} retain]; return o; }
enum { V = 256, SHOWN = 200 };   /* the triangle's vertices are 200 to 202 */
static obj *vbuf(uint32_t size, uint32_t usage, const void *data) { obj *o = 0; uint32_t d[6] = {size, usage, 1, usage == 2 ? 0x10000 : 0}; const void *in[2] = {data, 0}; assert(!w_ID3D11Device_CreateBuffer(0, d, data ? (void **)in : 0, &o) && o); return o; }
static void fill(obj *b) { uint64_t m[2]; assert(!NOW_(Map, b, 0, 4, 0, m)); memset((void *)m[0], 255, b->size); NOW_(Unmap, b, 0); }
static void shows(const char *what, int how, uint32_t want) { if (how == 0) NOW_(Draw, 3, SHOWN); else if (how == 1) NOW_(DrawIndexed, 3, 0, 0); else NOW_(DrawInstanced, 3, 200, SHOWN, 0); obj *s = 0; assert(!mktex(2, N, N, 1, 1, 1, RGBA, 1, 3, 0, 0x20000, 0, 0, &s)); NOW_(CopyResource, s, target); uint64_t m[2]; assert(!NOW_(Map, s, 0, 1, 0, m));
    uint32_t v = *(uint32_t *)((char *)m[0] + N / 2 * (uint32_t)m[1] + 2 * N); c_release(s); if (v != want) bad++, printf("%s: %08x, not %08x\n", what, v, want); }
int main(void) { @autoreleasepool {
    g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; }
    g_q = [g_dev newCommandQueue]; g_vis = [g_dev newBufferWithLength:65536 options:MTLResourceStorageModeShared]; g_pso = [NSMutableDictionary new]; g_defsamp = [g_dev newSamplerStateWithDescriptor:[[MTLSamplerDescriptor new] autorelease]]; pipes_ahead();
    g_device = mk(K_DEV, "ID3D11Device1", "ID3D11Device"); g_ctx = mk(K_CTX, "ID3D11DeviceContext1", "ID3D11DeviceChild ID3D11DeviceContext");
    NSError *e = nil; lib = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; struct I { float2 p [[attribute(0)]]; float4 c [[attribute(1)]]; }; struct O { float4 p [[position]]; float4 c; };"
        "vertex O vs(I i [[stage_in]]) { return {float4(i.p, .5, 1), i.c}; } fragment float4 ps(O i [[stage_in]]) { return float4(i.c.xyz, 1); }" options:nil error:&e]; if (!lib) { NSLog(@"%@", e); return 1; }
    assert(!mktex(2, N, N, 1, 1, 1, RGBA, 1, 0, 0x28, 0, 0, 0, &target)); uint32_t rd[5] = {RGBA, 4}; assert(!w_ID3D11Device_CreateRenderTargetView(0, target, rd, &rtv)); const float all[6] = {0, 0, N, N, 0, 1};
    obj *vs = shader("ID3D11VertexShader", "vs", @[]), *ps = shader("ID3D11PixelShader", "ps", @[]); [vs->bi release]; vs->bi = [@{@"attr": @[@[@"POSITION", @0, @0, @"float"], @[@"COLOR", @0, @1, @"float"]], @"cb": @[], @"srv": @[], @"uav": @[], @"samp": @[], @"lens": @-1} retain];
    struct { const char *sem; uint32_t idx, fmt, slot, off, cls, step; } el[2] = {{"POSITION", 0, 16, 0, 0, 0, 0}, {"COLOR", 0, 28, 1, 0, 0, 0}}; obj *il, *each; assert(!w_ID3D11Device_CreateInputLayout(0, (void *)el, 2, 0, 0, &il)); el[1].cls = el[1].step = 1; assert(!w_ID3D11Device_CreateInputLayout(0, (void *)el, 2, 0, 0, &each));
    static float at[V][2]; for (int i = 0; i < 3; i++) at[SHOWN + i][0] = i == 2 ? 3 : -1, at[SHOWN + i][1] = i == 1 ? 3 : -1; static uint32_t ones[V]; memset(ones, 255, sizeof ones);
    obj *mesh = vbuf(sizeof at, 1, at), *full = vbuf(sizeof ones, 1, ones), *fixed, *moving; uint16_t names[3] = {SHOWN, SHOWN + 1, SHOWN + 2}; obj *ib = 0; uint32_t id[6] = {6, 1, 2}; const void *in[2] = {names, 0}; assert(!w_ID3D11Device_CreateBuffer(0, id, (void **)in, &ib));
    /* the memory behind both small buffers is full of ones */
    enum { AROUND = 200 }; for (int i = 0; i < AROUND; i++) { obj *o = vbuf(256, i == AROUND / 2 ? 0 : 2, ones); if (i == AROUND / 2) fixed = o; if (i == AROUND / 2 + 20) moving = o; }
    NOW_(OMSetRenderTargets, 1, &rtv, 0); NOW_(RSSetViewports, 1, all); NOW_(IASetPrimitiveTopology, 4); NOW_(VSSetShader, vs, 0, 0); NOW_(PSSetShader, ps, 0, 0); NOW_(IASetInputLayout, il); NOW_(IASetIndexBuffer, ib, 57, 0);
    obj *b[2] = {mesh, full}; uint32_t st[2] = {8, 4}, off[2] = {0, 0}, zero[2] = {8, 0};
#define WITH(x) b[1] = x, NOW_(IASetVertexBuffers, 0, 2, b, st, off)
    for (int how = 0; how < 2; how++) { WITH(full); shows("a buffer that is long enough", how, 0xffffffff); WITH(fixed); shows("past the end of a fixed buffer", how, 0xff000000);
        for (int i = 0; i < 5; i++) { fill(moving); WITH(moving); shows("past the end of a changing buffer", how, 0xff000000); }
        /* two draws in one pass: the second has nothing in its slot */
        WITH(full); NOW_(Draw, 3, SHOWN); b[1] = 0; NOW_(IASetVertexBuffers, 0, 2, b, zero, off); shows("a slot with nothing in it", how, 0xff000000); }
    NOW_(IASetInputLayout, each); obj *few = 0; for (int i = 0; i < 40; i++) { obj *o = vbuf(256, 0, ones); if (i == 20) few = o; } WITH(few); shows("past the last instance", 2, 0xff000000); WITH(full); shows("enough instances", 2, 0xffffffff);
    puts(bad ? "bad" : "ok"); return !!bad; } }
