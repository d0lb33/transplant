// A shader that reads constants past the end of its buffer gets zeros, never what lies behind it in memory (w64/d3d11.m, reach).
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
static obj *cbuf(uint32_t size, uint32_t usage) { obj *o = 0; uint32_t d[6] = {size, usage, 4, usage == 2 ? 0x10000 : 0}; assert(!w_ID3D11Device_CreateBuffer(0, d, 0, &o) && o); return o; }
static void fill(obj *b, float v) { uint64_t m[2]; assert(!NOW_(Map, b, 0, 4, 0, m)); for (uint32_t i = 0; i < b->size / 4; i++) ((float *)m[0])[i] = v; NOW_(Unmap, b, 0); }
static void shows(const char *what, uint32_t want) { NOW_(Draw, 3, 0); obj *s = 0; assert(!mktex(2, N, N, 1, 1, 1, RGBA, 1, 3, 0, 0x20000, 0, 0, &s)); NOW_(CopyResource, s, target); uint64_t m[2]; assert(!NOW_(Map, s, 0, 1, 0, m));
    uint32_t v = *(uint32_t *)((char *)m[0] + N / 2 * (uint32_t)m[1] + 2 * N); c_release(s); if (v != want) bad++, printf("%s: %08x, not %08x\n", what, v, want); }
int main(void) { @autoreleasepool {
    g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; }
    g_q = [g_dev newCommandQueue]; g_vis = [g_dev newBufferWithLength:65536 options:MTLResourceStorageModeShared]; g_pso = [NSMutableDictionary new]; g_defsamp = [g_dev newSamplerStateWithDescriptor:[[MTLSamplerDescriptor new] autorelease]]; pipes_ahead();
    g_device = mk(K_DEV, "ID3D11Device1", "ID3D11Device"); g_ctx = mk(K_CTX, "ID3D11DeviceContext1", "ID3D11DeviceChild ID3D11DeviceContext");
    NSError *e = nil; lib = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; vertex float4 vs(uint i [[vertex_id]]) { return float4(i == 2 ? 3 : -1, i == 1 ? 3 : -1, .5, 1); }"
        "fragment float4 ps(constant float4 *c [[buffer(0)]]) { return float4(c[0].x, saturate(abs(c[5].x)), saturate(abs(c[39].x)), 1); }" options:nil error:&e]; if (!lib) { NSLog(@"%@", e); return 1; }
    assert(!mktex(2, N, N, 1, 1, 1, RGBA, 1, 0, 0x28, 0, 0, 0, &target)); uint32_t rd[5] = {RGBA, 4}; assert(!w_ID3D11Device_CreateRenderTargetView(0, target, rd, &rtv)); const float all[6] = {0, 0, N, N, 0, 1};
    obj *vs = shader("ID3D11VertexShader", "vs", @[]), *ps = shader("ID3D11PixelShader", "ps", @[@[@0, @0, @(READS)]]);
    NOW_(OMSetRenderTargets, 1, &rtv, 0); NOW_(RSSetViewports, 1, all); NOW_(IASetPrimitiveTopology, 4); NOW_(VSSetShader, vs, 0, 0); NOW_(PSSetShader, ps, 0, 0);
    obj *full = cbuf(16 * READS, 2), *close = cbuf(256, 2), *small = cbuf(16, 2), *fixed = cbuf(16, 0);
    /* memory of other buffers that comes back: full of ones */
    NOW_(PSSetConstantBuffers, 0, 1, &close); for (int i = 0; i < 40; i++) { fill(close, 1); fill(full, 1); } flush(1);
    NOW_(PSSetConstantBuffers, 0, 1, &full); shows("a buffer that is long enough", 0xffffffff);
    NOW_(PSSetConstantBuffers, 0, 1, &small); for (int i = 0; i < 6; i++) { fill(small, 1); fill(close, 1); fill(full, 1); shows("past the end of a dynamic buffer", 0xff0000ff); }
    float one[4] = {1, 1, 1, 1}; NOW_(UpdateSubresource, fixed, 0, 0, one, 0, 0); NOW_(PSSetConstantBuffers, 0, 1, &fixed); shows("past the end of a default buffer", 0xff0000ff);
    uint32_t at = 16, n = 16; obj *ring = cbuf(512, 2); fill(ring, 1); NOW_(PSSetConstantBuffers1, 0, 1, &ring, &at, &n); shows("past the end from an offset", 0xff00ffff);
    /* an index buffer that had the memory in between does not hide what lay behind it */
    obj *index = 0; uint32_t d[6] = {16, 2, 2, 0x10000}; assert(!w_ID3D11Device_CreateBuffer(0, d, 0, &index)); NOW_(PSSetConstantBuffers, 0, 1, &small);
    for (int i = 0; i < 40; i++) { fill(close, 1); fill(index, 1); fill(small, 1); shows("after an index buffer", 0xff0000ff); }
    NOW_(PSSetConstantBuffers1, 0, 1, &ring, &at, &n);
    /* what a program adds with NO_OVERWRITE after that still arrives */
    uint64_t m[2]; assert(!NOW_(Map, ring, 0, 5, 0, m)); ((float *)m[0])[64] = 0; NOW_(Unmap, ring, 0); shows("added later", 0xff00ff00);
    puts(bad ? "bad" : "ok"); return !!bad; } }
