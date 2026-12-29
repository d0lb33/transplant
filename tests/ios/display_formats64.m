// Which formats Direct3D 11 says can be on a screen (CheckFormatSupport): Unreal takes the first that can, and stops without one.
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static uint32_t o_srgb;
static void unused(void) {} void *a64_cb(void *f) { return f; }
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
// Draw into the right half of layer 1. Both indices come from the vertex stage.
static void check_layers(void) {
    WINAPI64 uint32_t (*feature)(obj *, uint32_t, void *, uint32_t) = (void *)r_ID3D11Device_CheckFeatureSupport.fn;
    uint32_t flag = 42;
    assert(feature(0, 15, &flag, 2) == E_INVALIDARG && flag == 42);
    assert(feature(0, 15, NULL, 4) == E_INVALIDARG);
    assert(!feature(0, 15, &flag, 4) && flag == 1);
    NSString *source = @"#include <metal_stdlib>\nusing namespace metal;\n"
        "struct V {float4 p [[position]]; uint layer [[render_target_array_index]]; uint vp [[viewport_array_index]];};"
        "vertex V v(uint i [[vertex_id]]) {return {float4(i==1?3.0:-1.0,i==2?3.0:-1.0,0,1),1u,1u};}"
        "fragment float4 f() {return float4(1);}";
    NSError *error = nil;
    id<MTLLibrary> lib = [g_dev newLibraryWithSource:source options:nil error:&error];
    if (!lib) NSLog(@"%@", error);
    assert(lib);
    MTLRenderPipelineDescriptor *desc = [MTLRenderPipelineDescriptor new];
    desc.vertexFunction = [lib newFunctionWithName:@"v"];
    desc.fragmentFunction = [lib newFunctionWithName:@"f"];
    desc.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
    desc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    id<MTLRenderPipelineState> state = [g_dev newRenderPipelineStateWithDescriptor:desc error:&error];
    if (!state) NSLog(@"%@", error);
    assert(state);
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:4 height:2 mipmapped:NO];
    td.textureType = MTLTextureType2DArray;
    td.arrayLength = 2;
    td.usage = MTLTextureUsageRenderTarget;
    td.storageMode = MTLStorageModeShared;
    id<MTLTexture> tex = [g_dev newTextureWithDescriptor:td];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.renderTargetArrayLength = 2;
    pass.colorAttachments[0].texture = tex;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> cb = [g_q commandBuffer];
    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass];
    [enc setRenderPipelineState:state];
    MTLViewport vp[] = {{0,0,2,2,0,1},{2,0,2,2,0,1}};
    [enc setViewports:vp count:2];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [enc endEncoding]; [cb commit]; [cb waitUntilCompleted];
    assert(cb.status == MTLCommandBufferStatusCompleted);
    for (int layer = 0; layer < 2; layer++) {
        uint8_t pixels[32];
        [tex getBytes:pixels bytesPerRow:16 bytesPerImage:32 fromRegion:MTLRegionMake2D(0,0,4,2) mipmapLevel:0 slice:layer];
        for (int i = 0; i < 8; i++) assert(pixels[4*i] == (layer && i%4 >= 2 ? 255 : 0));
    }
}
// Every format that a shader is said to be able to write: write one texel with a compute shader and read it back.
static void check_writes(WINAPI64 uint32_t (*support)(obj *, uint32_t, uint32_t *)) {
    static const uint32_t formats[] = {2, 3, 4, 10, 11, 12, 13, 14, 16, 17, 18, 24, 25, 26, 28, 30, 31, 32, 34, 35, 36, 37, 38,
        41, 42, 43, 49, 50, 51, 52, 54, 56, 57, 58, 59, 61, 62, 63, 64};
    static const uint32_t whole[] = {3, 12, 17, 25, 30, 36, 42, 50, 57, 62}, sign[] = {4, 14, 18, 32, 38, 43, 52, 59, 64};
    id<MTLComputePipelineState> state[3]; NSArray *types = @[@"float", @"uint", @"int"];
    for (int i = 0; i < 3; i++) {
        NSError *error = nil;
        NSString *source = [NSString stringWithFormat:@"#include <metal_stdlib>\nusing namespace metal;\n"
            "kernel void k(texture2d<%@, access::write> t [[texture(0)]]) { t.write(vec<%@, 4>(1), uint2(1, 1)); }", types[i], types[i]];
        id<MTLLibrary> lib = [g_dev newLibraryWithSource:source options:nil error:&error]; assert(lib);
        state[i] = [g_dev newComputePipelineStateWithFunction:[lib newFunctionWithName:@"k"] error:&error]; assert(state[i]);
    }
    for (size_t i = 0; i < sizeof formats / sizeof *formats; i++) {
        uint32_t f = formats[i], o, kind = 0;
        for (size_t j = 0; j < sizeof whole / sizeof *whole; j++) if (whole[j] == f) kind = 1;
        for (size_t j = 0; j < sizeof sign / sizeof *sign; j++) if (sign[j] == f) kind = 2;
        assert(!support(0, f, &o) && (o & 0x02000000));
        fmtinfo q = fi(f, 0);
        MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:q.pf width:4 height:4 mipmapped:NO];
        desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite; desc.storageMode = MTLStorageModeShared;
        id<MTLTexture> texture = [g_dev newTextureWithDescriptor:desc]; assert(texture);
        uint8_t zero[256] = {0}, got[16] = {0}; [texture replaceRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0 withBytes:zero bytesPerRow:4 * q.bpp];
        id<MTLCommandBuffer> cb = [g_q commandBuffer]; id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
        [enc setComputePipelineState:state[kind]]; [enc setTexture:texture atIndex:0];
        [enc dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
        [enc endEncoding]; [cb commit]; [cb waitUntilCompleted]; assert(cb.status == MTLCommandBufferStatusCompleted);
        [texture getBytes:got bytesPerRow:4 * q.bpp fromRegion:MTLRegionMake2D(1, 1, 1, 1) mipmapLevel:0];
        int set = 0; for (int j = 0; j < q.bpp; j++) set |= got[j];
        if (!set) fprintf(stderr, "format %u\n", f);
        assert(set); [texture release];
    }
    assert(!support(0, 29, &o_srgb) && !(o_srgb & 0x02000000));   // sRGB is not one of them
}
int main(void) { @autoreleasepool {
    WINAPI64 uint32_t (*support)(obj *, uint32_t, uint32_t *) = (void *)r_ID3D11Device_CheckFormatSupport.fn; uint32_t o;
    static const uint32_t yes[] = {10, 24, 28, 29, 87, 91}, no[] = {2, 11, 40, 61, 71, 98};
    init();
    check_layers();
    for (int i = 0; i < 6; i++) { assert(!support(0, yes[i], &o) && (o & 0x80000) && (o & 0x4000)); }    // on a screen, and drawn into
    for (int i = 0; i < 6; i++) { support(0, no[i], &o); assert(!(o & 0x80000)); }
    check_writes(support);
    static const uint32_t write[] = {2, 16, 26, 34, 35, 62};
    for (size_t i = 0; i < sizeof write / sizeof *write; i++) {
        assert(!support(0, write[i], &o) && (o & 0x02000000) && !(o & 0x80000));
        MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fi(write[i], 0).pf
            width:32 height:32 mipmapped:NO];
        desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        id<MTLTexture> texture = [g_dev newTextureWithDescriptor:desc];
        assert(texture);
        [texture release];
    }
    puts("ok"); return 0; } }
