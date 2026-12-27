// A vertex layout, or a shader, made where a released one was is not drawn with what was remembered of that one (w64/d3d11.m, pso).
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
#define NOW_(n, ...) w_ID3D11DeviceContext_##n(g_ctx, ##__VA_ARGS__)
enum { N = 16, RGBA = 28 };
static id<MTLLibrary> lib;
static obj *shader(const char *iface, const char *name, NSArray *attr) { obj *o = mk(K_SH, iface, "ID3D11DeviceChild"); strcpy(o->name, name); o->fn = [lib newFunctionWithName:@(name)]; assert(o->fn);
    o->bi = [@{@"attr": attr, @"cb": @[], @"srv": @[], @"uav": @[], @"samp": @[], @"lens": @-1} retain]; return o; }
static obj *layout(uint32_t offset) { struct { const char *sem; uint32_t v[6]; } d = {"POSITION", {0, 16, 0, offset, 0, 0}}; obj *o = 0; assert(!w_ID3D11Device_CreateInputLayout(0, (void *)&d, 1, 0, 0, &o) && o); return o; }
static uint32_t middle(obj *t) { obj *s = 0; assert(!mktex(2, N, N, 1, 1, 1, RGBA, 1, 3, 0, 0x20000, 0, 0, &s)); NOW_(CopyResource, s, t); uint64_t m[2]; assert(!NOW_(Map, s, 0, 1, 0, m)); uint32_t v = *(uint32_t *)((char *)m[0] + N / 2 * (uint32_t)m[1] + 2 * N); c_release(s); return v; }
/* one made at the address of a released one, or 0 if the allocator never gives it out again */
#define AGAIN(p, make, was) do { obj *lost[4096]; int n = 0; p = 0; while (n < 4096 && (p = make) != (obj *)was) lost[n++] = p, p = 0; while (n) c_release(lost[--n]); } while (0)
int main(void) { @autoreleasepool {
    g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; }
    g_q = [g_dev newCommandQueue]; g_vis = [g_dev newBufferWithLength:65536 options:MTLResourceStorageModeShared]; g_pso = [NSMutableDictionary new]; g_defsamp = [g_dev newSamplerStateWithDescriptor:[[MTLSamplerDescriptor new] autorelease]]; pipes_ahead();
    g_device = mk(K_DEV, "ID3D11Device1", "ID3D11Device"); g_ctx = mk(K_CTX, "ID3D11DeviceContext1", "ID3D11DeviceChild ID3D11DeviceContext");
    NSError *e = nil; lib = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; struct In { float2 p [[attribute(0)]]; }; vertex float4 vs(In i [[stage_in]]) { return float4(i.p, .5, 1); }"
        "fragment float4 red() { return float4(1, 0, 0, 1); } fragment float4 green() { return float4(0, 1, 0, 1); }" options:nil error:&e]; if (!lib) { NSLog(@"%@", e); return 1; }
    obj *t = 0, *v = 0, *vb = 0; assert(!mktex(2, N, N, 1, 1, 1, RGBA, 1, 0, 0x28, 0, 0, 0, &t)); uint32_t rd[5] = {RGBA, 4}; assert(!w_ID3D11Device_CreateRenderTargetView(0, t, rd, &v));
    /* each corner twice: first where nothing is seen of it, then where the triangle fills the picture */
    static const float at[12] = {5, 5, -1, -1, 5, 5, -1, 3, 5, 5, 3, -1}; uint32_t bd[6] = {sizeof at, 0, 1}, stride = 16, zero = 0; uint64_t init[2] = {(uint64_t)at}; assert(!w_ID3D11Device_CreateBuffer(0, bd, init, &vb));
    obj *vs = shader("ID3D11VertexShader", "vs", @[@[@"POSITION", @0, @0, @"float"]]), *ps = shader("ID3D11PixelShader", "red", @[]), *il = layout(0); const float all[6] = {0, 0, N, N, 0, 1}, none[4] = {0};
    NOW_(OMSetRenderTargets, 1, &v, 0); NOW_(RSSetViewports, 1, all); NOW_(IASetPrimitiveTopology, 4); NOW_(VSSetShader, vs, 0, 0); NOW_(PSSetShader, ps, 0, 0); NOW_(IASetVertexBuffers, 0, 1, &vb, &stride, &zero); NOW_(IASetInputLayout, il);
    NOW_(ClearRenderTargetView, v, none); NOW_(Draw, 3, 0); assert(middle(t) == 0);
    void *was = il; NOW_(IASetInputLayout, 0); c_release(il); flush(1); AGAIN(il, layout(8), was); if (!il) { puts("no address was used again"); return 2; }
    NOW_(IASetInputLayout, il); NOW_(Draw, 3, 0); if (middle(t) != 0xff0000ff) { printf("the old layout was used: %08x\n", middle(t)); return 1; }
    was = ps; NOW_(PSSetShader, 0, 0, 0); c_release(ps); flush(1); AGAIN(ps, shader("ID3D11PixelShader", "green", @[]), was); if (!ps) { puts("no address was used again"); return 2; }
    NOW_(PSSetShader, ps, 0, 0); NOW_(Draw, 3, 0); if (middle(t) != 0xff00ff00) { printf("the old shader was used: %08x\n", middle(t)); return 1; }
    puts("ok"); return 0; } }
