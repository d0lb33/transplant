// Records frames of a scene with one draw whose constants are wrong in one frame (w64/d3d11_record.h). argv[1]: the home folder to write in.
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
#define NOW_(n, ...) w_ID3D11DeviceContext_##n(g_ctx, ##__VA_ARGS__)
enum { N = 64, RGBA = 28 };
static id<MTLLibrary> lib;
static obj *shader(const char *iface, const char *name, NSArray *cb) { obj *o = mk(K_SH, iface, "ID3D11DeviceChild"); strcpy(o->name, name); o->fn = [lib newFunctionWithName:@(name)]; assert(o->fn);
    o->bi = [@{@"attr": @[], @"cb": cb, @"srv": @[], @"uav": @[], @"samp": @[], @"lens": @-1} retain]; return o; }
int main(int argc, char **argv) { @autoreleasepool {
    g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; } g_recdir = [@(argv[1]) retain];
    g_q = [g_dev newCommandQueue]; g_vis = [g_dev newBufferWithLength:65536 options:MTLResourceStorageModeShared]; g_pso = [NSMutableDictionary new]; g_defsamp = [g_dev newSamplerStateWithDescriptor:[[MTLSamplerDescriptor new] autorelease]]; pipes_ahead();
    g_device = mk(K_DEV, "ID3D11Device1", "ID3D11Device"); g_ctx = mk(K_CTX, "ID3D11DeviceContext1", "ID3D11DeviceChild ID3D11DeviceContext");
    lib = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; vertex float4 vs_all(uint i [[vertex_id]]) { return float4(i == 2 ? 3 : -1, i == 1 ? 3 : -1, .5, 1); }"
        "fragment float4 ps_colour(constant float4 *c [[buffer(0)]]) { return c[0]; }" options:nil error:nil];
    obj *t[2], *v[2]; uint32_t rd[5] = {RGBA, 4}; for (int i = 0; i < 2; i++) assert(!mktex(2, N, N, 1, 1, 1, RGBA, 1, 0, 0x28, 0, 0, 0, &t[i]) && !w_ID3D11Device_CreateRenderTargetView(0, t[i], rd, &v[i]));
    obj *vs = shader("ID3D11VertexShader", "vs_all", @[]), *ps = shader("ID3D11PixelShader", "ps_colour", @[@[@0, @0, @1]]), *c = 0; uint32_t d[6] = {16, 2, 4, 0x10000}; assert(!w_ID3D11Device_CreateBuffer(0, d, 0, &c)); const float all[6] = {0, 0, N, N, 0, 1};
    NOW_(RSSetViewports, 1, all); NOW_(IASetPrimitiveTopology, 4); NOW_(VSSetShader, vs, 0, 0); NOW_(PSSetShader, ps, 0, 0); NOW_(PSSetConstantBuffers, 0, 1, &c);
    for (int f = 0; f < 40; f++) { for (int i = 0; i < 2; i++) { uint64_t m[2]; assert(!NOW_(Map, c, 0, 4, 0, m)); float x[4] = {.2, g_rec && g_recn == 5 && i ? 1 : .3, .4, 1}; memcpy((void *)m[0], x, 16); NOW_(Unmap, c, 0); NOW_(OMSetRenderTargets, 1, &v[i], 0); NOW_(Draw, 3, 0); }
        if (g_rec && g_recn == 7) ((float *)c->buf.contents)[2] = .9;   /* the program changes it when the draw is already on its way */
        end_enc(); rec_present(t[1]->tex); flush(0); }
    return 0; } }
