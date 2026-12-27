// A job that fails on the GPU says what it was drawing, and the program goes on drawing (w64/d3d11.m, watched).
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
static obj *shader(const char *iface, const char *name, NSArray *srv) { obj *o = mk(K_SH, iface, "ID3D11DeviceChild"); strcpy(o->name, name); o->fn = [lib newFunctionWithName:@(name)]; assert(o->fn);
    o->bi = [@{@"attr": @[], @"cb": @[], @"srv": srv, @"uav": @[], @"samp": @[], @"lens": @-1} retain]; return o; }
static void shows(const char *what, uint32_t want) { NOW_(Draw, 3, 0); obj *s = 0; assert(!mktex(2, N, N, 1, 1, 1, RGBA, 1, 3, 0, 0x20000, 0, 0, &s)); NOW_(CopyResource, s, target); uint64_t m[2]; assert(!NOW_(Map, s, 0, 1, 0, m));
    uint32_t v = *(uint32_t *)((char *)m[0] + N / 2 * (uint32_t)m[1] + 2 * N); c_release(s); if (v != want) bad++, printf("%s: %08x, not %08x\n", what, v, want); }
int main(void) { @autoreleasepool {
    g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; }
    g_q = [g_dev newCommandQueue]; g_vis = [g_dev newBufferWithLength:65536 options:MTLResourceStorageModeShared]; g_pso = [NSMutableDictionary new]; g_defsamp = [g_dev newSamplerStateWithDescriptor:[[MTLSamplerDescriptor new] autorelease]]; pipes_ahead();
    g_device = mk(K_DEV, "ID3D11Device1", "ID3D11Device"); g_ctx = mk(K_CTX, "ID3D11DeviceContext1", "ID3D11DeviceChild ID3D11DeviceContext");
    NSError *e = nil; lib = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; vertex float4 vs_all(uint i [[vertex_id]]) { return float4(i == 2 ? 3 : -1, i == 1 ? 3 : -1, .5, 1); }"
        "fragment float4 ps_reads(device const uint *t [[buffer(0)]]) { return float4(1, t[0] & 1, 0, 1); }" options:nil error:&e]; if (!lib) { NSLog(@"%@", e); return 1; }
    assert(!mktex(2, N, N, 1, 1, 1, RGBA, 1, 0, 0x28, 0, 0, 0, &target)); uint32_t rd[5] = {RGBA, 4}; assert(!w_ID3D11Device_CreateRenderTargetView(0, target, rd, &rtv)); const float all[6] = {0, 0, N, N, 0, 1};
    obj *vs = shader("ID3D11VertexShader", "vs_all", @[]), *ps = shader("ID3D11PixelShader", "ps_reads", @[@[@0, @0, @"buf", @4, @"uint", @NO]]);
    NOW_(OMSetRenderTargets, 1, &rtv, 0); NOW_(RSSetViewports, 1, all); NOW_(IASetPrimitiveTopology, 4); NOW_(VSSetShader, vs, 0, 0); NOW_(PSSetShader, ps, 0, 0);
    shows("before", 0xff0000ff); id<MTLCommandQueue> first = g_q;
    /* a job whose buffer is let go of before it runs: not something that a program can do here, but a failure on the GPU that can be had on order */
    obj *res = mk(K_BUF, "ID3D11Buffer", ""), *view = mk(K_SRV, "ID3D11ShaderResourceView", ""); res->buf = [g_dev newBufferWithLength:64 << 20 options:MTLResourceStorageModeShared]; view->res = res; view->num = 1;
    MTLCommandBufferDescriptor *d = [[MTLCommandBufferDescriptor new] autorelease]; d.retainedReferences = NO; d.errorOptions = MTLCommandBufferErrorOptionEncoderExecutionStatus; g_cb = [[g_q commandBufferWithDescriptor:d] retain];
    C.s[PS].srv[0] = view; NOW_(Draw, 3, 0); end_enc(); C.s[PS].srv[0] = 0; [res->buf release]; res->buf = nil; flush(0); id<MTLCommandBuffer> lost = [g_last retain]; [lost waitUntilCompleted];
    if (lost.status != MTLCommandBufferStatusError) { puts("nothing failed"); return 0; }
    for (int i = 0; i < 200 && !g_failed; i++) usleep(5000); NOW_(Draw, 3, 0); flush(0); if (g_q == first) bad++, puts("still the queue that failed"); shows("after", 0xff0000ff); id<MTLCommandQueue> second = g_q; shows("and later", 0xff0000ff); if (g_q != second) bad++, puts("a new queue without a new failure");
    puts(bad ? "bad" : "ok"); return !!bad; } }
