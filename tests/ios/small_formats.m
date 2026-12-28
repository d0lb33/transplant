// Shaders that the device makes itself (runtime/small_formats.h, used by w64/d3d11.m): what they store in small and in 32-bit formats.
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
#define CTX(n, ...) w_ID3D11DeviceContext_##n(0, __VA_ARGS__)
static NSString *text(const char *dir, const char *name) { return [NSString stringWithContentsOfFile:[NSString stringWithFormat:@"%s/%s.metal", dir, name] encoding:4 error:nil]; }
static id<MTLTexture> target(MTLPixelFormat f) { MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:1 height:1 mipmapped:NO]; d.usage = 7; return [[g_dev newTextureWithDescriptor:d] autorelease]; }
/* always read from 32-bit numbers: a Mac stores small ones right by itself, which would hide what the shader does */
static void say(const char *what, id<MTLTexture> t) { float v[4]; [t getBytes:v bytesPerRow:16 fromRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0]; printf("%s %g %g %g %g\n", what, v[0], v[1], v[2], v[3]); }
static void draw(const char *what, id<MTLFunction> vs, id<MTLFunction> ps) {
    MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor new] autorelease]; d.vertexFunction = vs; d.fragmentFunction = ps; d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float; d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    NSError *e = nil; id<MTLRenderPipelineState> p = [[g_dev newRenderPipelineStateWithDescriptor:d error:&e] autorelease]; if (!p) NSLog(@"%@", e); assert(p);
    id<MTLTexture> t = target(MTLPixelFormatRGBA32Float); MTLRenderPassDescriptor *r = [MTLRenderPassDescriptor renderPassDescriptor]; r.colorAttachments[0].texture = t; r.colorAttachments[0].loadAction = MTLLoadActionClear; r.colorAttachments[0].storeAction = MTLStoreActionStore;
    MTLTextureDescriptor *z = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:1 height:1 mipmapped:NO]; z.usage = 4; z.storageMode = MTLStorageModePrivate; r.depthAttachment.texture = [[g_dev newTextureWithDescriptor:z] autorelease];
    id<MTLCommandBuffer> c = [g_q commandBuffer]; id<MTLRenderCommandEncoder> en = [c renderCommandEncoderWithDescriptor:r]; [en setRenderPipelineState:p];
    id<MTLBuffer> zero = [[g_dev newBufferWithLength:4096 options:0] autorelease]; for (int i = 0; i < 8; i++) [en setFragmentBuffer:zero offset:0 atIndex:i];
    [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [en endEncoding]; [c commit]; [c waitUntilCompleted]; say(what, t); }
static void run(const char *what, id<MTLComputePipelineState> p) { id<MTLTexture> t = target(MTLPixelFormatRGBA32Float); id<MTLCommandBuffer> c = [g_q commandBuffer]; id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:p]; [e setTexture:t atIndex:0]; [e dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)]; [e endEncoding]; [c commit]; [c waitUntilCompleted]; say(what, t); }
int main(int c, char **a) { @autoreleasepool {
    g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; } g_q = [g_dev newCommandQueue]; NSError *e = nil;
    id<MTLFunction> vs = [[g_dev newLibraryWithSource:@"vertex float4 v(uint i [[vertex_id]]) { return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); }" options:nil error:&e] newFunctionWithName:@"v"];
    id<MTLFunction> ps = from_source("ps_big", text(a[1], "ps_big")), cs = from_source("cs_big", text(a[1], "cs_big")); assert(ps && cs);
    /* the pipeline takes the one for its targets */
    pipe11 k; memset(&k, 0, sizeof k); k.smp = 1; k.tc = 3; k.f[0] = MTLPixelFormatRGBA32Float; assert(pipe_descriptor(&k, vs, ps, @[]).fragmentFunction == ps); draw("whole", vs, ps);
    k.f[0] = MTLPixelFormatRGBA16Float; id<MTLFunction> half = pipe_descriptor(&k, vs, ps, @[]).fragmentFunction; assert(half != ps && half == pipe_descriptor(&k, vs, ps, @[]).fragmentFunction); draw("half", vs, half);
    k.f[0] = MTLPixelFormatRG11B10Float; draw("rg11b10", vs, pipe_descriptor(&k, vs, ps, @[]).fragmentFunction); k.f[0] = MTLPixelFormatRGBA32Float; k.f[1] = MTLPixelFormatR16Float; draw("other", vs, pipe_descriptor(&k, vs, ps, @[]).fragmentFunction);
    id<MTLComputePipelineState> plain = [g_dev newComputePipelineStateWithFunction:cs error:&e], small = small_compute(plain, cs, 1 << 2); assert(plain && small != plain && small == small_compute(plain, cs, 1 << 2) && small_compute(plain, cs, 0) == plain); run("cs whole", plain); run("cs half", small);
    /* Direct3D 9 */
    id<MTLLibrary> l = [g_dev newLibraryWithSource:small_source(text(a[1], a[2])) options:nil error:&e]; if (!l) NSLog(@"%@", e); id<MTLFunction> nine = small_first(l, @(a[2])); assert(nine); draw("9 whole", vs, nine); draw("9 half", vs, small_for(nine, 1));
    /* one that came with the app stays as it is, and so does a source without a target */
    assert(small_for(vs, 1) == vs && [small_source(@"kernel void k() {}") isEqual:@"kernel void k() {}"]);
    /* every kind of storage texture still compiles */
    int n = 0; for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:@(a[1]) error:nil]) if ([f hasPrefix:@"store_"]) { NSString *s = text(a[1], f.stringByDeletingPathExtension.UTF8String), *t = small_source(s); e = nil; id<MTLLibrary> m = [g_dev newLibraryWithSource:t options:nil error:&e]; if (!m) NSLog(@"%@ %@", f, e); assert(m); n += t != s; [m release]; }
    printf("%d capped\n", n); return 0; } }
