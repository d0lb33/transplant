// Which formats Direct3D 11 says can be on a screen (CheckFormatSupport): Unreal takes the first that can, and stops without one.
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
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
int main(void) { @autoreleasepool {
    WINAPI64 uint32_t (*support)(obj *, uint32_t, uint32_t *) = (void *)r_ID3D11Device_CheckFormatSupport.fn; uint32_t o;
    static const uint32_t yes[] = {10, 24, 28, 29, 87, 91}, no[] = {2, 11, 40, 61, 71, 98};
    init();
    check_layers();
    for (int i = 0; i < 6; i++) { assert(!support(0, yes[i], &o) && (o & 0x80000) && (o & 0x4000)); }    // on a screen, and drawn into
    for (int i = 0; i < 6; i++) { support(0, no[i], &o); assert(!(o & 0x80000)); }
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
