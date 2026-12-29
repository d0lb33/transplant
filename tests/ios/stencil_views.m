// A shader finds the stencil of a depth buffer in green, as in Direct3D (tview in w64/d3d11.m, stencil_sw in w64/d3d12.h).
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; } void w64_memory_now(uint64_t *a, uint64_t *b, uint64_t *c) { if (b) *b = 1ull << 33; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
#define CTX(n, ...) w_ID3D11DeviceContext_##n(0, __VA_ARGS__)
enum { N = 16 };
static id<MTLComputePipelineState> look[2]; static id<MTLBuffer> seen; static int bad;
/* the four channels a shader reads, whatever sample */
static void check(id<MTLTexture> t, int ms, const uint32_t *want, const char *what) {
    memset(seen.contents, 0xee, 16); id<MTLCommandBuffer> c = [g_q commandBuffer]; id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:look[ms]]; [e setTexture:t atIndex:0]; [e setBuffer:seen offset:0 atIndex:0]; [e dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)]; [e endEncoding]; [c commit]; [c waitUntilCompleted];
    assert(c.status == MTLCommandBufferStatusCompleted); uint32_t *p = seen.contents; if (memcmp(p, want, 16)) bad++, printf("%s: %u %u %u %u\n", what, p[0], p[1], p[2], p[3]); }
int main(void) { @autoreleasepool {
    init(); if (!g_dev) { puts("no GPU"); return 0; } init12(); NSError *er = nil; seen = [g_dev newBufferWithLength:16 options:MTLResourceStorageModeShared];
    id<MTLLibrary> l = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;"
        "kernel void one(texture2d<uint> t [[texture(0)]], device uint4 &o [[buffer(0)]]) { o = t.read(uint2(3, 5)); }"
        "kernel void many(texture2d_ms<uint> t [[texture(0)]], device uint4 &o [[buffer(0)]]) { o = t.read(uint2(3, 5), 2); }" options:nil error:&er]; if (!l) NSLog(@"%@", er); assert(l);
    for (int i = 0; i < 2; i++) { look[i] = [g_dev newComputePipelineStateWithFunction:[l newFunctionWithName:i ? @"many" : @"one"] error:&er]; assert(look[i]); }

    /* the resource, its depth view and its stencil as a shader sees it: 24 and 32 bits of depth, one and four samples */
    static const uint32_t kinds[2][3] = {{44, 45, 47}, {19, 20, 22}}, green[4] = {0, 5, 0, 1};
    for (int k = 0; k < 2; k++) for (int ms = 0; ms < 2; ms++) {
        char what[64]; snprintf(what, sizeof what, "Direct3D 11, format %u, %d samples", kinds[k][2], ms ? 4 : 1); obj *z = 0, *v = 0, *srv = 0;
        assert(!mktex(2, N, N, 1, 1, 1, kinds[k][0], ms ? 4 : 1, 0, 0x48, 0, 0, 0, &z) && z); uint32_t dd[6] = {kinds[k][1], ms ? 5 : 3}, sd[6] = {kinds[k][2], ms ? 6 : 4, 0, 1};
        assert(!w_ID3D11Device_CreateDepthStencilView(0, z, dd, &v) && !w_ID3D11Device_CreateShaderResourceView(0, z, sd, &srv)); CTX(ClearDepthStencilView, v, 3, .5f, 5); obj *n = 0; CTX(OMSetRenderTargets, 0, &n, v); renc(); flush(1);
        check(srv->tex, ms, green, what); }
    if (!bad) puts("11 ok");

    /* Direct3D 12 also lets the program say where each channel comes from */
    int was = bad; static const uint32_t asks[][5] = {{0x1688, 0, 5, 0, 1}, {0x1249, 5, 5, 5, 5}, {0x1000 | 1 | 0 << 3 | 3 << 6 | 1 << 9, 5, 0, 1, 5}, {0x1000 | 4 | 1 << 3 | 5 << 6 | 2 << 9, 0, 5, 1, 0}};
    t12 *z = calloc(1, sizeof *z); pthread_mutex_init(&z->mu, 0); z->views = [NSMutableDictionary new];
    { MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float_Stencil8 width:N height:N mipmapped:NO]; t.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView; t.storageMode = MTLStorageModePrivate; z->tex = [g_dev newTextureWithDescriptor:t];
      MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor]; p.depthAttachment.texture = p.stencilAttachment.texture = z->tex; p.stencilAttachment.loadAction = MTLLoadActionClear; p.stencilAttachment.clearStencil = 5; p.stencilAttachment.storeAction = MTLStoreActionStore; id<MTLCommandBuffer> c = [g_q commandBuffer]; [[c renderCommandEncoderWithDescriptor:p] endEncoding]; [c commit]; [c waitUntilCompleted]; }
    for (size_t i = 0; i < sizeof asks / sizeof *asks; i++) { char what[64]; snprintf(what, sizeof what, "Direct3D 12, channels %x", asks[i][0]); MTLPixelFormat pf = vpf(z, 47); check(view12(z, pf, MTLTextureType2D, 0, 1, 0, 1, stencil_sw(pf, asks[i][0])), 0, asks[i] + 1, what); }
    if (stencil_sw(MTLPixelFormatRGBA8Unorm, 0x1249) != 0x1249) bad++, puts("a color view changed");
    if (bad == was) puts("12 ok");
    return bad != 0; } }
