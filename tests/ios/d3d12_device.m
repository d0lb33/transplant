// Exercise the PE32+ resource methods on real Metal textures without a game or shaders.
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
#include <sys/mman.h>

id<MTLFence> pe2_present_fence;
uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }

#define WRITE w_ID3D12Resource_WriteToSubresource
#define READ w_ID3D12Resource_ReadFromSubresource

static void check_texture(uint32_t depth) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                               width:8 height:8 mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    if (depth > 1) { d.textureType = MTLTextureType3D; d.depth = depth; }
    t12 r = {0};
    r.tex = [g_dev newTextureWithDescriptor:d];
    assert(r.tex);
    uint32_t rgba = 28;
    memcpy(r.desc + 32, &rgba, sizeof rgba);

    // A 3x2 box inside an 8x8 texture. Both the row and slice strides change on readback.
    uint32_t box[] = {2, 3, 0, 5, 5, depth};
    uint8_t src[2*80], dst[2*96], expected[sizeof dst];
    memset(src, 0xcc, sizeof src);
    memset(dst, 0xa5, sizeof dst);
    memset(expected, 0xa5, sizeof expected);
    for (unsigned z = 0; z < depth; z++)
        for (unsigned y = 0; y < 2; y++)
            for (unsigned x = 0; x < 12; x++)
                expected[z*96 + y*40 + x] = src[z*80 + y*32 + x] = 24*z + 12*y + x;
    assert(!WRITE(&r, 0, box, src, 32, 80));
    assert(!READ(&r, dst, 40, 96, 0, box));
    assert(!memcmp(expected, dst, sizeof dst));

    // The final row may end at the last byte of an allocation, with no trailing padding.
    size_t page = getpagesize();
    uint8_t *mem = mmap(NULL, 2*page, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    assert(mem != MAP_FAILED && !mprotect(mem + page, page, PROT_NONE));
    size_t len = 80*(depth-1) + 32 + 12;
    uint8_t *end = mem + page - len;
    memcpy(end, src, len);
    assert(!WRITE(&r, 0, box, end, 32, 80));
    memset(end, 0xcc, len);
    assert(!READ(&r, end, 32, 80, 0, box));
    assert(!memcmp(src, end, len));
    munmap(mem, 2*page);

    assert(WRITE(&r, 0, box, src, 11, 80) == E_INVALIDARG);
    if (depth > 1) {
        assert(READ(&r, dst, 40, 51, 0, box) == E_INVALIDARG);
        assert(WRITE(&r, 1, box, src, 32, 80) == E_INVALIDARG);
    }
    box[3] = box[0];
    assert(!WRITE(&r, 0, box, src, 0, 0));
    assert(!READ(&r, dst, 0, 0, 0, box));
    assert(!memcmp(expected, dst, sizeof dst));
    [r.tex release];
}
// Both a single-channel row and a row of compression blocks can be smaller than the guest pitch.
/* only a texture without a format of its own may be viewed in another one: Metal does not compress it. With and without sRGB count as one */
static void check_views(void) {
    static const struct { uint32_t format, flags; int any; MTLPixelFormat as; } k[] = {{27, 1, 1, MTLPixelFormatRGBA8Uint}, {39, 1, 1, MTLPixelFormatR32Uint}, {44, 2, 1, MTLPixelFormatX32_Stencil8}, {42, 4, 1, MTLPixelFormatR32Float}, {28, 1, 0, 0}, {90, 1, 0, MTLPixelFormatBGRA8Unorm_sRGB}, {10, 5, 0, 0}, {40, 2, 0, 0}, {26, 1, 0, 0}};
    for (int i = 0; i < 9; i++) { uint8_t d[56] = {0}; uint64_t w = 8; uint32_t h = 8, f[] = {k[i].format, 1}; d[0] = 3; memcpy(d + 16, &w, 8); memcpy(d + 24, &h, 4); d[28] = d[30] = 1; memcpy(d + 32, f, 8); memcpy(d + 48, &k[i].flags, 4);
        MTLTextureDescriptor *t = tdesc(d); assert(t && !(t.usage & MTLTextureUsagePixelFormatView) == !k[i].any); if (!k[i].any && !k[i].as) continue;
        id<MTLTexture> made = [g_dev newTextureWithDescriptor:t], v = [made newTextureViewWithPixelFormat:k[i].as]; assert(v); [v release]; [made release]; } }
static void check_format(MTLPixelFormat metal, uint32_t dxgi, unsigned width, unsigned height, unsigned bytes) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:metal
                                                                               width:width height:height mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    t12 r = {0};
    r.tex = [g_dev newTextureWithDescriptor:d];
    assert(r.tex);
    memcpy(r.desc + 32, &dxgi, sizeof dxgi);
    uint8_t pixels[64], out[64] = {0};
    for (unsigned i = 0; i < sizeof pixels; i++) pixels[i] = i + 1;
    assert(!WRITE(&r, 0, NULL, pixels, 32, 0));
    assert(!READ(&r, out, 32, 0, 0, NULL));
    for (unsigned i = 0; i < sizeof out; i++)
        assert(out[i] == (i % 32 < bytes ? pixels[i] : 0));
    [r.tex release];
}

// A caller probing the API at startup may use a different version of a feature struct.
static void check_features(void) {
    uint32_t data[16], before[16];
    memset(before, 0xa5, sizeof before);
    memcpy(data, before, sizeof data);
    #define QUERY(f, p, n) w_ID3D12Device_CheckFeatureSupport(NULL, f, p, n)
    /* FORMAT_INFO: depth with stencil has two planes, and a program copies each by itself */
    for (uint32_t f = 1; f < 100; f++) { uint32_t info[2] = {f, 0}; int two = (f >= 19 && f <= 22) || (f >= 44 && f <= 47); if (!QUERY(5, info, 8) && info[1] & 255) assert((info[1] & 255) == (two ? 2 : 1)); else assert(!two); }
    assert(QUERY(8, data, 4) == E_INVALIDARG);  // OPTIONS1 needs 24 bytes
    assert(QUERY(7, data, 8) == E_INVALIDARG);  // SHADER_MODEL needs 4
    assert(QUERY(37, NULL, 24) == E_INVALIDARG);
    assert(QUERY(48, NULL, 40) == E_INVALIDARG);
    assert(QUERY(48, data, 36) == E_INVALIDARG);
    assert(QUERY(48, data, 44) == E_INVALIDARG);
    assert(QUERY(9, data, 16) == E_INVALIDARG); // unassigned ID
    assert(!memcmp(data, before, sizeof data));
    // OPTIONS19 returns sampler limits without and with static samplers, then the view limit.
    assert(!QUERY(48, data, 40));
    assert(data[6] == 2048 && data[7] == 2048 && data[8] == 1000000);
    assert(!memcmp(data, (uint32_t[6]){0}, 24) && !data[9] && data[10] == before[10]);
    for (uint32_t type = 0; type < 2; type++) {
        uint32_t count = type ? data[7] : data[8];
        uint32_t heap_desc[] = {type, count, 1, 0}; // shader visible
        t12 *heap = NULL;
        assert(!w_ID3D12Device_CreateDescriptorHeap(NULL, heap_desc, NULL, &heap));
        assert(heap && heap->nslots == count && heap->buf.length >= 24 * count);
        assert(place_slot(heap->slots + count - 1) == (uint64_t *)heap->buf.contents + 3 * (count - 1) && heap->slots[count - 1].gva == heap->buf.gpuAddress + 24 * (count - 1));
        assert(place_slot(heap->slots) == heap->buf.contents && !heap->slots[1].gpu); // each only once it is used
        assert(!t_release(heap));
    }
    memcpy(data, before, sizeof data);
    assert(!QUERY(8, data, 24) && data[0] == 1 && data[6] == before[6]);
    data[0] = 0x67;
    assert(!QUERY(7, data, 4) && data[0] == 0x66);
    struct { uint32_t count; const uint32_t *levels; uint32_t best; } request = {1, NULL, 0};
    assert(QUERY(2, (uint32_t *)&request, sizeof request) == E_INVALIDARG);
    uint32_t levels[] = {0xb000, 0xc200, 0xc100};
    request.levels = levels;
    request.count = 3;
    assert(!QUERY(2, (uint32_t *)&request, sizeof request) && request.best == 0xc100);
    assert(request.levels == levels && request.count == 3);
    memset(data, 0xa5, sizeof data);
    assert(!QUERY(51, data, 32) && !memcmp(data, before, 28) && !data[7] && data[8] == before[8]);
    uint32_t bc4[] = {80, ~0u, ~0u};
    assert(!QUERY(3, bc4, sizeof bc4) && !!bc4[1] == g_dev.supportsBCTextureCompression);
    id<MTLDevice> device = g_dev;
    g_dev = nil;  // no BC support, as on Simulator
    assert(!QUERY(3, bc4, sizeof bc4) && bc4[0] == 80 && !bc4[1] && !bc4[2]);
    uint32_t desc[14] = {[0] = 3, [4] = 4, [6] = 4, [7] = 0x10001, [8] = 80, [9] = 1};
    uint64_t size, alignment;
    allocinfo((const uint8_t *)desc, &size, &alignment);
    assert(size == UINT64_MAX && alignment == 65536);
    g_dev = device;
    #undef QUERY
}
static const void *reader_iid(const char *name) {
    for (size_t i = 0; i < sizeof iids / sizeof *iids; i++)
        if (!strcmp(iids[i].name, name)) return iids[i].g;
    abort();
}

static void check_roots(void) {
    // 1.1 descriptor table with two ranges, root constants, root CBV, static sampler.
    uint32_t ranges[] = {0, 3, 2, 1, 4, 0, 1, 1, 0, 3, 2, ~0u};
    rs_param params[] = {{.type=0, .table={2, ranges}, .visibility=5},
                         {.type=1, .words={0, 0, 4}}, {.type=2, .words={2, 3, 8}}};
    uint32_t sampler[13] = {0, 3, 3, 3, 0, 1, 1, 0, 0, 0, 7, 8, 5};
    rs_versioned input = {2, {3, params, 1, sampler, 1}};
    t12 *blob = NULL;
    assert(!w_d3d12_D3D12SerializeVersionedRootSignature((const uint8_t *)&input, &blob, NULL));
    // Two different DXBC containers can supply the very same root signature.
    uint8_t other[blob->blobn];
    memcpy(other, blob->blob, sizeof other);
    other[4] ^= 1;
    assert(rs_same(other, sizeof other, blob->blob, blob->blobn));
    assert(!rs_same(other, sizeof other-1, blob->blob, blob->blobn));
    other[44+20] ^= 1;  // flags inside RTS0
    assert(!rs_same(other, sizeof other, blob->blob, blob->blobn));
    const void *ordinary = reader_iid("ID3D12RootSignatureDeserializer");
    const void *versioned = reader_iid("ID3D12VersionedRootSignatureDeserializer");
    void *a = NULL, *b = NULL;
    for (unsigned i = 0; i < blob->blobn; ++i) {
        assert(w_d3d12_D3D12CreateRootSignatureDeserializer(blob->blob, i, ordinary, &a) == E_INVALIDARG && !a);
    }
    assert(w_d3d12_D3D12CreateRootSignatureDeserializer(blob->blob, blob->blobn, versioned, &a) == E_NOINTERFACE && !a);
    assert(!w_d3d12_D3D12CreateRootSignatureDeserializer(blob->blob, blob->blobn, ordinary, &a));
    assert(!w_d3d12_D3D12CreateVersionedRootSignatureDeserializer(blob->blob, blob->blobn, versioned, &b));
    // Reject a bad offset even if it wraps around when added to its size.
    uint32_t *raw = blob->blob;
    raw[11+6+2] = 0xfffffffc;
    void *bad = a;
    assert(w_d3d12_D3D12CreateRootSignatureDeserializer(blob->blob, blob->blobn, ordinary, &bad) == E_INVALIDARG && !bad);
    t_release(blob);
    const rs_desc *d = w_ID3D12RootSignatureDeserializer_GetRootSignatureDesc(a);
    assert(d->count == 3 && d->flags == 1 && d->sampler_count == 1 && !memcmp(d->samplers, sampler, 52));
    assert(d->parameters[0].visibility == 5 && d->parameters[0].table.count == 2);
    assert(d->parameters[0].table.ranges[9] == ~0u && d->parameters[0].table.ranges[5] == 1);
    assert(d->parameters[1].words[2] == 4 && d->parameters[2].words[1] == 3);
    const rs_versioned *v = w_ID3D12VersionedRootSignatureDeserializer_GetUnconvertedRootSignatureDesc(b);
    assert(v->version == 2 && !memcmp(v->desc.parameters[0].table.ranges, ranges, sizeof ranges));
    assert(v->desc.parameters[2].words[2] == 8);
    assert(!w_ID3D12VersionedRootSignatureDeserializer_GetRootSignatureDescAtVersion(b, 1, &v));
    assert(v->version == 1 && !memcmp(v->desc.parameters[0].table.ranges, d->parameters[0].table.ranges, 40));
    assert(w_ID3D12VersionedRootSignatureDeserializer_GetRootSignatureDescAtVersion(b, 0, &v) == E_INVALIDARG && !v);
    assert(!w_d3d12_D3D12SerializeRootSignature((const uint8_t *)d, 1, &blob, NULL));
    assert(!t_release(a) && !t_release(b));
    assert(!w_d3d12_D3D12CreateVersionedRootSignatureDeserializer(blob->blob, blob->blobn, versioned, &b));
    assert(!w_ID3D12VersionedRootSignatureDeserializer_GetRootSignatureDescAtVersion(b, 2, &v));
    assert(v->desc.parameters[0].table.ranges[4] == 3 && v->desc.parameters[2].words[2] == 2);
    t_release(blob);
    t_release(b);
}
/* Present a small bright cursor, then move it on a reused buffer without
   repainting the background. Check both the display copy and the source. */
static void check_reuse(uint32_t effect, int discard) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                               width:16 height:16 mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget;
    d.hazardTrackingMode = MTLHazardTrackingModeUntracked;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> tex = [g_dev newTextureWithDescriptor:d];
    id<MTLFence> fence = [g_dev newFence];
    uint32_t pixels[256] = {0}, cursor = 0xff00aaff;
    [tex replaceRegion:MTLRegionMake2D(0,0,16,16) mipmapLevel:0 withBytes:pixels bytesPerRow:64];
    for (unsigned i = 0; i < 2; i++) {
        [tex replaceRegion:MTLRegionMake2D(2+i,0,1,1) mipmapLevel:0 withBytes:&cursor bytesPerRow:4];
        id<MTLCommandBuffer> cb = [g12q[0] commandBuffer];
        id<MTLBuffer> display = [g_dev newBufferWithLength:1024 options:MTLResourceStorageModeShared];
        id<MTLBlitCommandEncoder> copy = [cb blitCommandEncoder];
        [copy copyFromTexture:tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                   sourceSize:MTLSizeMake(16,16,1) toBuffer:display destinationOffset:0
        destinationBytesPerRow:64 destinationBytesPerImage:1024];
        [copy updateFence:fence];
        [copy endEncoding];
        discard_presented12(cb, tex, fence, effect);
        [cb commit];
        [cb waitUntilCompleted];
        assert(cb.status == MTLCommandBufferStatusCompleted);
        uint32_t *shown = display.contents;
        assert(shown[2+i] == cursor);
        if (i) assert(shown[2] == (discard ? 0 : cursor));
        [display release];
    }
    [tex release];
    [fence release];
}
// A Direct3D 11 device beside the Direct3D 12 one, as Unity asks for it
static void check_11_beside_12(void) {
    static const uint8_t dxgi[16] = {0xfa,0x77,0xec,0x54,0x77,0x13,0xe6,0x44,0x8c,0x32,0x88,0xfd,0x5f,0x44,0xc8,0x4c};
    #define MAKE(d, q, n) w_d3d11_D3D11On12CreateDevice(d, 0, levels, 1, q, n, 0, &dev, &ctx, &got)
    uint32_t levels[] = {0xb000}, got = 0;
    obj *dev = (obj *)1, *ctx = (obj *)1, *same = NULL, *plain = NULL;
    t12 *d12 = NULL, *queue = NULL;
    assert(!w_d3d12_D3D12CreateDevice(NULL, 0xb000, NULL, &d12) && d12);
    assert(!w_ID3D12Device_CreateCommandQueue(d12, (uint32_t[4]){0}, NULL, &queue) && queue);
    assert(MAKE(NULL, &queue, 1) == E_INVALIDARG && !dev && !ctx);
    assert(MAKE(queue, &queue, 1) == E_INVALIDARG && MAKE(d12, &d12, 1) == E_INVALIDARG);
    assert(MAKE(d12, NULL, 0) == E_INVALIDARG);
    assert(!MAKE(d12, &queue, 1) && dev && ctx && got == 0xb000);
    assert(!w_d3d11_D3D11CreateDevice(NULL, 1, NULL, 0, NULL, 0, 7, &plain, NULL, NULL) && plain == dev);
    assert(!c_qi(dev, dxgi, &same) && same && same->kind == K_DXGIDEV);
    #undef MAKE
}
int main(void) { @autoreleasepool {
    check_roots();
    check_11_beside_12();  // first: it needs the whole start of Direct3D, which the rest does without
    g_dev = MTLCreateSystemDefaultDevice();
    assert(g_dev);
    g12q[0] = [g_dev newCommandQueue];
    check_reuse(0, 1);
    check_reuse(4, 1);
    check_reuse(1, 0);
    check_reuse(3, 0);
    check_features();
    check_texture(1);
    check_texture(2);
    check_format(MTLPixelFormatR8Unorm, 61, 7, 2, 7);
    if (g_dev.supportsBCTextureCompression) check_format(MTLPixelFormatBC1_RGBA, 71, 8, 8, 16);
    check_views();
    puts("device checks ok");
    return 0;
} }
