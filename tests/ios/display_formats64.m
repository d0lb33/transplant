// Which formats Direct3D 11 says can be on a screen (CheckFormatSupport): Unreal takes the first that can, and stops without one.
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {} void *a64_cb(void *f) { return f; }
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
int main(void) { @autoreleasepool {
    WINAPI64 uint32_t (*support)(obj *, uint32_t, uint32_t *) = (void *)r_ID3D11Device_CheckFormatSupport.fn; uint32_t o;
    static const uint32_t yes[] = {10, 24, 28, 29, 87, 91}, no[] = {2, 11, 40, 61, 71, 98};
    init();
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
