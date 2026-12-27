/* Metal on a Mac has a few calls and one storage mode that iOS lacks. Nothing here changes a game's own code: it is about
 * what the objects that Metal hands to it answer. */
#import "Kit.h"
#import <objc/message.h>
#import "Shaders.h"
#import "Blocks.h"
#import <Metal/Metal.h>
#import <objc/runtime.h>

/* Memory of its own for the CPU and the GPU, kept the same by hand. iOS has one memory, so both sides see it at once. */
enum { MANAGED = 1, MANAGED_OPTION = MANAGED << 4 };
static NSUInteger options(NSUInteger o) { return (o & 0xF0) == MANAGED_OPTION ? o & ~(NSUInteger)0xF0 : o; }

static void add(Class c, SEL s, IMP f, const char *types) { if (!class_getInstanceMethod(c, s)) class_addMethod(c, s, f, types); }
static void nothing0(id me, SEL s) { }
static void nothing1(id me, SEL s, id a) { }
static void nothingRange(id me, SEL s, NSRange r) { }
static void nothingSlice(id me, SEL s, id t, NSUInteger a, NSUInteger b) { }
static void nothingBarrier(id me, SEL s, NSUInteger a, NSUInteger b, NSUInteger c) { }
static void nothingBarriers(id me, SEL s, const id *r, NSUInteger n, NSUInteger a, NSUInteger b) { }
static BOOL no(id me, SEL s) { return NO; }
static BOOL synced(id me, SEL s) { return YES; }
static void setSync(id me, SEL s, BOOL on) { }
static NSUInteger zero(id me, SEL s) { return 0; }

/* Calls whose answer the caller owns */
typedef id (*Made0)(id, SEL, NSUInteger, NSUInteger) __attribute__((ns_returns_retained));
typedef id (*Made1)(id, SEL, const void *, NSUInteger, NSUInteger) __attribute__((ns_returns_retained));
typedef id (*Made2)(id, SEL, void *, NSUInteger, NSUInteger, id) __attribute__((ns_returns_retained));
typedef id (*Made3)(id, SEL) __attribute__((ns_returns_retained));
typedef id (*Made4)(id, SEL, NSUInteger) __attribute__((ns_returns_retained));

typedef id (*View1)(id, SEL, NSUInteger) __attribute__((ns_returns_retained));
typedef id (*View2)(id, SEL, NSUInteger, NSUInteger, NSRange, NSRange) __attribute__((ns_returns_retained));
typedef id (*View3)(id, SEL, NSUInteger, NSUInteger, NSRange, NSRange, MTLTextureSwizzleChannels) __attribute__((ns_returns_retained));
typedef id (*MadeTexture)(id, SEL, id) __attribute__((ns_returns_retained));
typedef id (*MadeTextureAt)(id, SEL, id, NSUInteger) __attribute__((ns_returns_retained));
typedef id (*MadeHeap)(id, SEL, id) __attribute__((ns_returns_retained));
typedef id (*MadeLibrary)(id, SEL, dispatch_data_t, NSError **) __attribute__((ns_returns_retained));

/* Runs once for each class of object, the first time one is seen: iOS's own classes for them are private. */
static void once(id object, void (^with)(Class c)) {
    static NSMutableSet *seen; static dispatch_once_t token;
    dispatch_once(&token, ^{ seen = [NSMutableSet new]; });
    if (!object) return;
    Class c = object_getClass(object);
    @synchronized (seen) { if ([seen containsObject:(id)c]) return; [seen addObject:(id)c]; }
    with(c);
}
#define SEE(name, body) static id name(id object) { once(object, ^(Class c) body); return object; }

// ---- formats that only a Mac's GPU has -----------------------------------------------------------------------------

static BOOL blocks;                                 // the GPU has no BC textures, so they are decoded (Blocks.c)
static int kind(NSUInteger f) {
    switch (f) { case 130: case 131: return 1; case 132: case 133: return 2; case 134: case 135: return 3; case 140: return 4; case 141: return 14; case 142: return 5; case 143: return 15; case 152: case 153: return 7; default: return 0; }
}
static NSUInteger plain(NSUInteger f) {
    if (f == 255) return MTLPixelFormatDepth32Float_Stencil8;
    if (!blocks) return f;
    switch (f) {
        case 130: case 132: case 134: case 152: return MTLPixelFormatRGBA8Unorm;
        case 131: case 133: case 135: case 153: return MTLPixelFormatRGBA8Unorm_sRGB;
        case 140: return MTLPixelFormatR8Unorm; case 141: return MTLPixelFormatR8Snorm; case 142: return MTLPixelFormatRG8Unorm; case 143: return MTLPixelFormatRG8Snorm;
        case 150: case 151: kit_once(@"BC6H textures are not decoded on this device, so some light may be missing"); return MTLPixelFormatRGBA16Float;
        default: return f;
    }
}
static char madeAs;                                 // on a texture: the format that the game asked for
static _Thread_local BOOL decoded;                // this copy is of plain pixels already
static int kindOf(id t) { return blocks && !decoded ? kind([objc_getAssociatedObject(t, &madeAs) unsignedIntegerValue]) : 0; }
static MTLTextureDescriptor *fitting(MTLTextureDescriptor *d) {
    NSUInteger f = plain(d.pixelFormat);
    if (f == d.pixelFormat) return d;
    d = [d copy];
    d.pixelFormat = f;
    return d;
}
static id texture(id t, NSUInteger asked);
typedef void (*Replace)(id, SEL, MTLRegion, NSUInteger, NSUInteger, const void *, NSUInteger, NSUInteger);
static void replace(id<MTLTexture> t, IMP old, MTLRegion g, NSUInteger level, NSUInteger slice, const void *from, NSUInteger row, NSUInteger image) {
    SEL s = @selector(replaceRegion:mipmapLevel:slice:withBytes:bytesPerRow:bytesPerImage:);
    int k = kindOf(t);
    if (!k) { ((Replace)old)(t, s, g, level, slice, from, row, image); return; }
    NSUInteger w = MIN(g.size.width, MAX(t.width >> level, 1) - g.origin.x), h = MIN(g.size.height, MAX(t.height >> level, 1) - g.origin.y), wide = w * blocks_out(k);
    if (!row) row = (w + 3) / 4 * blocks_in(k);
    if (!image) image = (h + 3) / 4 * row;
    uint8_t *out = malloc(wide * h);
    if (!out) return;
    for (NSUInteger z = 0; z < g.size.depth; z++) {
        blocks_decode(k, (const uint8_t *)from + z * image, row, out, wide, (int)w, (int)h);
        ((Replace)old)(t, s, MTLRegionMake3D(g.origin.x, g.origin.y, g.origin.z + z, w, h, 1), level, slice, out, wide, wide * h);
    }
    free(out);
}
SEE(textured, {
    kit_swap(c, @selector(replaceRegion:mipmapLevel:slice:withBytes:bytesPerRow:bytesPerImage:), ^IMP(IMP old) {
        // The short call is made through the long one, which is the one with the decoder
        kit_swap(c, @selector(replaceRegion:mipmapLevel:withBytes:bytesPerRow:), ^IMP(IMP shorter) { return imp_implementationWithBlock(^(id me, MTLRegion g, NSUInteger level, const void *from, NSUInteger row) {
            if (kindOf(me)) replace(me, old, g, level, 0, from, row, 0);
            else ((void (*)(id, SEL, MTLRegion, NSUInteger, const void *, NSUInteger))shorter)(me, @selector(replaceRegion:mipmapLevel:withBytes:bytesPerRow:), g, level, from, row); }); });
        return imp_implementationWithBlock(^(id me, MTLRegion g, NSUInteger level, NSUInteger slice, const void *from, NSUInteger row, NSUInteger image) { replace(me, old, g, level, slice, from, row, image); }); });
    kit_swap(c, @selector(newTextureViewWithPixelFormat:), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me, NSUInteger f) __attribute__((ns_returns_retained)) {
        return texture(((View1)old)(me, @selector(newTextureViewWithPixelFormat:), plain(f)), f); }); });
    kit_swap(c, @selector(newTextureViewWithPixelFormat:textureType:levels:slices:), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me, NSUInteger f, NSUInteger type, NSRange l, NSRange s) __attribute__((ns_returns_retained)) {
        return texture(((View2)old)(me, @selector(newTextureViewWithPixelFormat:textureType:levels:slices:), plain(f), type, l, s), f); }); });
    kit_swap(c, @selector(newTextureViewWithPixelFormat:textureType:levels:slices:swizzle:), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me, NSUInteger f, NSUInteger type, NSRange l, NSRange s, MTLTextureSwizzleChannels z) __attribute__((ns_returns_retained)) {
        return texture(((View3)old)(me, @selector(newTextureViewWithPixelFormat:textureType:levels:slices:swizzle:), plain(f), type, l, s, z), f); }); });
})
static id texture(id t, NSUInteger asked) {
    if (t && blocks) { textured(t); if (kind(asked)) objc_setAssociatedObject(t, &madeAs, @(asked), OBJC_ASSOCIATION_RETAIN); }
    return t;
}
/* Blocks that the GPU made itself, or that only it can read, are decoded by it. That takes a pass of another kind, which
 * comes when the game ends its own. */
static NSString *const decoder = @"#include <metal_stdlib>\n" R"(using namespace metal;
struct Job { uint from, row, to_row, kind, width, height; };
static float4 color(ulong b, uint i, bool three) {
    uint2 c = uint2(b & 0xFFFF, b >> 16 & 0xFFFF);
    float3 p = float3(c.x >> 11, c.x >> 5 & 63, c.x & 31) / float3(31, 63, 31), q = float3(c.y >> 11, c.y >> 5 & 63, c.y & 31) / float3(31, 63, 31);
    uint k = uint(b >> (32 + 2 * i)) & 3;
    if (k < 2) return float4(k ? q : p, 1);
    if (c.x > c.y || !three) return float4(mix(p, q, k == 2 ? 1.0 / 3 : 2.0 / 3), 1);
    return k == 2 ? float4((p + q) / 2, 1) : float4(0);
}
static float ramp(ulong b, uint i) {
    float a = float(b & 255), c = float(b >> 8 & 255);
    uint k = uint(b >> (16 + 3 * i)) & 7;
    if (k < 2) return (k ? c : a) / 255;
    if (a > c) return mix(a, c, float(k - 1) / 7) / 255;
    return k == 6 ? 0 : k == 7 ? 1 : mix(a, c, float(k - 1) / 5) / 255;
}
kernel void decode(device const uint *from [[buffer(0)]], device uchar *to [[buffer(1)]], constant Job &j [[buffer(2)]], uint2 at [[thread_position_in_grid]]) {
    uint size = j.kind == 1 || j.kind == 4 ? 2 : 4, n = j.from / 4 + at.y * (j.row / 4) + at.x * size;
    ulong b = ulong(from[n]) | ulong(from[n + 1]) << 32, c = size == 4 ? ulong(from[n + 2]) | ulong(from[n + 3]) << 32 : 0;
    for (uint i = 0; i < 16; i++) {
        uint2 p = at * 4 + uint2(i & 3, i / 4);
        if (p.x >= j.width || p.y >= j.height) continue;
        float4 v = j.kind == 1 ? color(b, i, true) : j.kind == 2 ? float4(color(c, i, false).rgb, float(b >> (4 * i) & 15) / 15) : j.kind == 3 ? float4(color(c, i, false).rgb, ramp(b, i))
            : j.kind == 4 ? float4(ramp(b, i)) : float4(ramp(b, i), ramp(c, i), 0, 1);
        uint wide = j.kind == 4 ? 1 : j.kind == 5 ? 2 : 4;
        device uchar *o = to + p.y * j.to_row + p.x * wide;
        for (uint k = 0; k < wide; k++) o[k] = uchar(v[k] * 255 + 0.5);
    }
})";
static char waiting, owner;                         // on an encoder: what is to do after it, and its command buffer
static void after(id encoder, void (^work)(id<MTLCommandBuffer>)) {
    NSMutableArray *all = objc_getAssociatedObject(encoder, &waiting);
    if (!all) objc_setAssociatedObject(encoder, &waiting, all = [NSMutableArray new], OBJC_ASSOCIATION_RETAIN);
    [all addObject:work];
}
static id<MTLComputePipelineState> decoding(id<MTLDevice> d) {
    static id<MTLComputePipelineState> p; static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSError *e = nil;
        id<MTLLibrary> l = [d newLibraryWithSource:decoder options:nil error:&e];
        p = l ? [d newComputePipelineStateWithFunction:[l newFunctionWithName:@"decode"] error:&e] : nil;
        if (!p) SAY(@"the texture decoder failed: %@", e);
    });
    return p;
}
static void later(id me, int k, id<MTLBuffer> from, NSUInteger offset, NSUInteger row, MTLSize size, id<MTLTexture> to, NSUInteger slice, NSUInteger level, MTLOrigin at) {
    if (k > 5) { kit_once(@"a compressed texture that only the GPU can read was left empty"); return; }
    after(me, ^(id<MTLCommandBuffer> line) {
        id<MTLComputePipelineState> p = decoding(line.device);
        struct { uint32_t from, row, to_row, kind, width, height; } j = {(uint32_t)offset, (uint32_t)row, (uint32_t)((size.width * blocks_out(k) + 255) & ~255ul), k, (uint32_t)size.width, (uint32_t)size.height};
        id<MTLBuffer> out = [line.device newBufferWithLength:j.to_row * size.height options:MTLResourceStorageModePrivate];
        if (!p || !out) return;
        id<MTLComputeCommandEncoder> c = [line computeCommandEncoder];
        [c setComputePipelineState:p];
        [c setBuffer:from offset:0 atIndex:0]; [c setBuffer:out offset:0 atIndex:1]; [c setBytes:&j length:sizeof j atIndex:2];
        [c dispatchThreadgroups:MTLSizeMake(((size.width + 3) / 4 + 7) / 8, ((size.height + 3) / 4 + 7) / 8, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [c endEncoding];
        id<MTLBlitCommandEncoder> b = [line blitCommandEncoder];
        decoded = YES;
        [b copyFromBuffer:out sourceOffset:0 sourceBytesPerRow:j.to_row sourceBytesPerImage:j.to_row * size.height sourceSize:size toTexture:to destinationSlice:slice destinationLevel:level destinationOrigin:at];
        decoded = NO;
        [b endEncoding];
    });
}
/* A texture of whole numbers whose pixels are blocks, as a game's own compressor makes it. */
static BOOL from_pixels(id<MTLBlitCommandEncoder> me, id<MTLTexture> from, NSUInteger slice, NSUInteger level, MTLOrigin at, MTLSize size, id<MTLTexture> to, NSUInteger to_slice, NSUInteger to_level, MTLOrigin to_at) {
    int k = kindOf(to);
    if (!k || kindOf(from)) return NO;
    NSUInteger one = blocks_in(k), row = (size.width * one + 255) & ~255ul;
    id<MTLBuffer> b = [from.device newBufferWithLength:row * size.height options:MTLResourceStorageModePrivate];
    if (!b) return YES;
    [me copyFromTexture:from sourceSlice:slice sourceLevel:level sourceOrigin:at sourceSize:size toBuffer:b destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:row * size.height];
    MTLSize all = MTLSizeMake(MIN(size.width * 4, MAX(to.width >> to_level, 1) - to_at.x), MIN(size.height * 4, MAX(to.height >> to_level, 1) - to_at.y), 1);
    later(me, k, b, 0, row, all, to, to_slice, to_level, to_at);
    return YES;
}
/* A copy from a buffer into such a texture. The GPU decodes, since it may also be what writes the buffer. BC7 is decoded
 * here: only a game's files have it, and those are in the buffer by now. */
typedef void (*FromBuffer)(id, SEL, id, NSUInteger, NSUInteger, NSUInteger, MTLSize, id, NSUInteger, NSUInteger, MTLOrigin, NSUInteger);
static void copy(id me, SEL sel, IMP old, id<MTLBuffer> from, NSUInteger offset, NSUInteger row, NSUInteger image, MTLSize size, id<MTLTexture> to, NSUInteger slice, NSUInteger level, MTLOrigin at, NSUInteger o) {
    int k = kindOf(to);
    #define COPY(b, off, r, i, z) if (sel == @selector(copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:)) \
        ((void (*)(id, SEL, id, NSUInteger, NSUInteger, NSUInteger, MTLSize, id, NSUInteger, NSUInteger, MTLOrigin))old)(me, sel, b, off, r, i, z, to, slice, level, at); \
        else ((FromBuffer)old)(me, sel, b, off, r, i, z, to, slice, level, at, o)
    if (!k) { COPY(from, offset, row, image, size); return; }
    const uint8_t *bytes = from.storageMode == MTLStorageModePrivate ? NULL : from.contents;
    size.width = MIN(size.width, MAX(to.width >> level, 1) - at.x);
    size.height = MIN(size.height, MAX(to.height >> level, 1) - at.y);
    NSUInteger wide = (size.width * blocks_out(k) + 255) & ~255ul, all = wide * size.height;
    if (!row) row = (size.width + 3) / 4 * blocks_in(k);
    if (!image) image = (size.height + 3) / 4 * row;
    if (!bytes || k <= 5) { for (NSUInteger z = 0; z < size.depth; z++) later(me, k, from, offset + z * image, row, MTLSizeMake(size.width, size.height, 1), to, slice, level, MTLOriginMake(at.x, at.y, at.z + z)); return; }
    id<MTLBuffer> made = [from.device newBufferWithLength:all * size.depth options:0];
    if (!made) return;
    for (NSUInteger z = 0; z < size.depth; z++) blocks_decode(k, bytes + offset + z * image, row, (uint8_t *)made.contents + z * all, wide, (int)size.width, (int)size.height);
    COPY(made, 0, wide, all, size);
}

SEE(buffer, { add(c, @selector(didModifyRange:), (IMP)nothingRange, "v@:{_NSRange=QQ}"); })
SEE(blit, {
    if (blocks) {
        SEL a = @selector(copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:);
        SEL b = @selector(copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:options:);
        kit_swap(c, a, ^IMP(IMP old) { return imp_implementationWithBlock(^(id me, id f, NSUInteger o, NSUInteger r, NSUInteger i, MTLSize z, id t, NSUInteger s, NSUInteger l, MTLOrigin at) { copy(me, a, old, f, o, r, i, z, t, s, l, at, 0); }); });
        kit_swap(c, b, ^IMP(IMP old) { return imp_implementationWithBlock(^(id me, id f, NSUInteger o, NSUInteger r, NSUInteger i, MTLSize z, id t, NSUInteger s, NSUInteger l, MTLOrigin at, NSUInteger x) { copy(me, b, old, f, o, r, i, z, t, s, l, at, x); }); });
    }
    if (blocks) {
        SEL a = @selector(copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:);
        kit_swap(c, a, ^IMP(IMP old) { return imp_implementationWithBlock(^(id me, id f, NSUInteger s, NSUInteger l, MTLOrigin at, MTLSize z, id t, NSUInteger ts, NSUInteger tl, MTLOrigin ta) {
            if (!from_pixels(me, f, s, l, at, z, t, ts, tl, ta)) ((void (*)(id, SEL, id, NSUInteger, NSUInteger, MTLOrigin, MTLSize, id, NSUInteger, NSUInteger, MTLOrigin))old)(me, a, f, s, l, at, z, t, ts, tl, ta); }); });
        kit_swap(c, @selector(endEncoding), ^IMP(IMP old) { return imp_implementationWithBlock(^(id me) {
            NSArray *all = objc_getAssociatedObject(me, &waiting);
            id line = objc_getAssociatedObject(me, &owner);
            ((void (*)(id, SEL))old)(me, @selector(endEncoding));
            if (!all) return;
            objc_setAssociatedObject(me, &waiting, nil, OBJC_ASSOCIATION_RETAIN);
            for (void (^work)(id) in all) work(line); }); });
    }
    add(c, @selector(synchronizeResource:), (IMP)nothing1, "v@:@"); add(c, @selector(synchronizeTexture:slice:level:), (IMP)nothingSlice, "v@:@QQ"); })
SEE(render, {
    add(c, @selector(textureBarrier), (IMP)nothing0, "v@:");
    add(c, @selector(memoryBarrierWithScope:afterStages:beforeStages:), (IMP)nothingBarrier, "v@:QQQ");
    add(c, @selector(memoryBarrierWithResources:count:afterStages:beforeStages:), (IMP)nothingBarriers, "v@:^@QQQ");
})
static id blit_of(id line, id encoder) {
    blit(encoder);
    if (encoder && blocks) objc_setAssociatedObject(encoder, &owner, line, OBJC_ASSOCIATION_ASSIGN);
    return encoder;
}
SEE(commands, {
    kit_swap(c, @selector(blitCommandEncoder), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me) { return blit_of(me, ((id (*)(id, SEL))old)(me, @selector(blitCommandEncoder))); }); });
    kit_swap(c, @selector(blitCommandEncoderWithDescriptor:), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me, id d) { return blit_of(me, ((id (*)(id, SEL, id))old)(me, @selector(blitCommandEncoderWithDescriptor:), d)); }); });
    kit_swap(c, @selector(renderCommandEncoderWithDescriptor:), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me, id d) { return render(((id (*)(id, SEL, id))old)(me, @selector(renderCommandEncoderWithDescriptor:), d)); }); });
})
static id begun(id work) { commands(work); if (work) kit_commands(work); return work; }
SEE(line, {
    kit_swap(c, @selector(commandBuffer), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me) { return begun(((id (*)(id, SEL))old)(me, @selector(commandBuffer))); }); });
    kit_swap(c, @selector(commandBufferWithUnretainedReferences), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me) { return begun(((id (*)(id, SEL))old)(me, @selector(commandBufferWithUnretainedReferences))); }); });
    kit_swap(c, @selector(commandBufferWithDescriptor:), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me, id d) { return begun(((id (*)(id, SEL, id))old)(me, @selector(commandBufferWithDescriptor:), d)); }); });
})
/* A Mac's GPU families. A game that is sure to run on a Mac may ask for nothing else. */
static BOOL family(id me, NSInteger f, IMP old) {
    BOOL has = ((BOOL (*)(id, SEL, NSInteger))old)(me, @selector(supportsFamily:), f);
    if (!has && (f == 2001 || f == 2002)) { kit_once([NSString stringWithFormat:@"Metal: said yes to Mac family %ld", (long)f - 2000]); return YES; }
    return has;
}
/* Compiled shaders that were made for a Mac (Shaders.c). Others go through as they are. */
static NSData *fit(NSData *d) {
    if (!shaders_of_mac(d.bytes, d.length)) return d;
    NSMutableData *m = [d mutableCopy];
#if TARGET_OS_SIMULATOR
    int n = shaders_for_ios(m.mutableBytes, m.length, true);
#else
    int n = shaders_for_ios(m.mutableBytes, m.length, false);
#endif
    if (n < 0) { kit_once(@"some of the game's compiled shaders could not be changed for iOS"); return d; }
    return m;
}
static id library(id me, NSData *d, NSError **e) __attribute__((ns_returns_retained));
static id library(id me, NSData *d, NSError **e) {
    d = fit(d);
    return d ? [(id<MTLDevice>)me newLibraryWithData:dispatch_data_create(d.bytes, d.length, nil, DISPATCH_DATA_DESTRUCTOR_DEFAULT) error:e] : nil;
}
static NSData *read_shaders(NSURL *u, NSError **e) { return u ? [NSData dataWithContentsOfURL:u options:NSDataReadingMappedIfSafe error:e] : nil; }

SEE(heap, {
    if ([c instancesRespondToSelector:@selector(newTextureWithDescriptor:offset:)]) kit_swap(c, @selector(newTextureWithDescriptor:offset:), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me, MTLTextureDescriptor *d, NSUInteger at) __attribute__((ns_returns_retained)) { return texture(((MadeTextureAt)old)(me, @selector(newTextureWithDescriptor:offset:), fitting(d), at), d.pixelFormat); }); });
    kit_swap(c, @selector(newTextureWithDescriptor:), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me, MTLTextureDescriptor *d) __attribute__((ns_returns_retained)) { return texture(((MadeTexture)old)(me, @selector(newTextureWithDescriptor:), fitting(d)), d.pixelFormat); }); });
})
/* A Mac answers for every format, also for those without a size. iOS need not. */
static void alignment(Class c, SEL s) {
    kit_swap(c, s, ^IMP(IMP old) { return imp_implementationWithBlock(^NSUInteger(id me, NSUInteger f) {
        return f == 0 || plain(f) != f || kind(f) ? 16 : ((NSUInteger (*)(id, SEL, NSUInteger))old)(me, s, f); }); });
}
SEE(device, {
    // A game that asks is told the truth and takes other textures. The rest have theirs decoded
    if ([c instancesRespondToSelector:@selector(supportsBCTextureCompression)]) blocks = !((BOOL (*)(id, SEL))objc_msgSend)(object, @selector(supportsBCTextureCompression));
    else { blocks = YES; add(c, @selector(supportsBCTextureCompression), (IMP)no, "B@:"); }
    if (blocks) kit_say(@"Metal: compressed textures of a Mac are decoded, and take up to eight times the memory");
    alignment(c, @selector(minimumTextureBufferAlignmentForPixelFormat:));
    alignment(c, @selector(minimumLinearTextureAlignmentForPixelFormat:));
    kit_swap(c, @selector(newTextureWithDescriptor:), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me, MTLTextureDescriptor *d) __attribute__((ns_returns_retained)) { return texture(((MadeTexture)old)(me, @selector(newTextureWithDescriptor:), fitting(d)), d.pixelFormat); }); });
    kit_swap(c, @selector(heapTextureSizeAndAlignWithDescriptor:), ^IMP(IMP old) { return imp_implementationWithBlock(^MTLSizeAndAlign(id me, MTLTextureDescriptor *d) { return ((MTLSizeAndAlign (*)(id, SEL, id))old)(me, @selector(heapTextureSizeAndAlignWithDescriptor:), fitting(d)); }); });
    kit_swap(c, @selector(newHeapWithDescriptor:), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me, id d) __attribute__((ns_returns_retained)) { return heap(((MadeHeap)old)(me, @selector(newHeapWithDescriptor:), d)); }); });
    kit_swap(c, @selector(newLibraryWithData:error:), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me, dispatch_data_t d, NSError **e) __attribute__((ns_returns_retained)) {
        NSData *all = (NSData *)d;
        if (d && shaders_of_mac(all.bytes, all.length)) { all = fit(all); d = dispatch_data_create(all.bytes, all.length, nil, DISPATCH_DATA_DESTRUCTOR_DEFAULT); }
        return ((MadeLibrary)old)(me, @selector(newLibraryWithData:error:), d, e); }); });
    kit_swap(c, @selector(newLibraryWithURL:error:), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me, NSURL *u, NSError **e) __attribute__((ns_returns_retained)) { return library(me, read_shaders(u, e), e); }); });
    kit_swap(c, @selector(newLibraryWithFile:error:), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me, NSString *f, NSError **e) __attribute__((ns_returns_retained)) { return library(me, read_shaders(f ? [NSURL fileURLWithPath:f] : nil, e), e); }); });
    kit_swap(c, @selector(newDefaultLibraryWithBundle:error:), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me, NSBundle *b, NSError **e) __attribute__((ns_returns_retained)) { return library(me, read_shaders([b URLForResource:@"default" withExtension:@"metallib"], e), e); }); });
    kit_swap(c, @selector(newDefaultLibrary), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me) __attribute__((ns_returns_retained)) { return library(me, read_shaders([[NSBundle bundleWithURL:kit_app] URLForResource:@"default" withExtension:@"metallib"], nil), nil); }); });
    for (NSString *n in @[@"isLowPower", @"isHeadless", @"isRemovable", @"isDepth24Stencil8PixelFormatSupported"]) add(c, NSSelectorFromString(n), (IMP)no, "B@:");
    for (NSString *n in @[@"location", @"locationNumber", @"maxTransferRate", @"peerGroupID", @"peerIndex", @"peerCount"]) add(c, NSSelectorFromString(n), (IMP)zero, "Q@:");
    kit_swap(c, @selector(supportsFamily:), ^IMP(IMP old) { return imp_implementationWithBlock(^BOOL(id me, NSInteger f) { return family(me, f, old); }); });
    kit_swap(c, @selector(supportsFeatureSet:), ^IMP(IMP old) { return imp_implementationWithBlock(^BOOL(id me, NSUInteger f) { return f >= 10000 ? f <= 10005 : ((BOOL (*)(id, SEL, NSUInteger))old)(me, @selector(supportsFeatureSet:), f); }); });
    kit_swap(c, @selector(newBufferWithLength:options:), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me, NSUInteger n, NSUInteger o) __attribute__((ns_returns_retained)) {
        return buffer(((Made0)old)(me, @selector(newBufferWithLength:options:), n, options(o))); }); });
    kit_swap(c, @selector(newBufferWithBytes:length:options:), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me, const void *p, NSUInteger n, NSUInteger o) __attribute__((ns_returns_retained)) {
        return buffer(((Made1)old)(me, @selector(newBufferWithBytes:length:options:), p, n, options(o))); }); });
    kit_swap(c, @selector(newBufferWithBytesNoCopy:length:options:deallocator:), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me, void *p, NSUInteger n, NSUInteger o, id d) __attribute__((ns_returns_retained)) {
        return buffer(((Made2)old)(me, @selector(newBufferWithBytesNoCopy:length:options:deallocator:), p, n, options(o), d)); }); });
    kit_swap(c, @selector(heapBufferSizeAndAlignWithLength:options:), ^IMP(IMP old) { return imp_implementationWithBlock(^MTLSizeAndAlign(id me, NSUInteger n, NSUInteger o) { return ((MTLSizeAndAlign (*)(id, SEL, NSUInteger, NSUInteger))old)(me, @selector(heapBufferSizeAndAlignWithLength:options:), n, options(o)); }); });
    kit_swap(c, @selector(newCommandQueue), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me) __attribute__((ns_returns_retained)) { return line(((Made3)old)(me, @selector(newCommandQueue))); }); });
    kit_swap(c, @selector(newCommandQueueWithMaxCommandBufferCount:), ^IMP(IMP old) { return imp_implementationWithBlock(^id(id me, NSUInteger n) __attribute__((ns_returns_retained)) { return line(((Made4)old)(me, @selector(newCommandQueueWithMaxCommandBufferCount:), n)); }); });
})

static id made(void) { static id (*real)(void); if (!real) real = kit_real("MTLCreateSystemDefaultDevice"); return device(real()); }
id kit_device(void) __asm("_MTLCreateSystemDefaultDevice") __attribute__((ns_returns_retained));
id kit_device(void) { return made(); }
NSArray *kit_devices(void) __asm("_MTLCopyAllDevices") __attribute__((ns_returns_retained));
NSArray *kit_devices(void) { id d = made(); return d ? @[d] : @[]; }
NSArray *kit_devices_with(__strong id *watcher, id block) __asm("_MTLCopyAllDevicesWithObserver") __attribute__((ns_returns_retained));
NSArray *kit_devices_with(__strong id *watcher, id block) { if (watcher) *watcher = NSNull.null; return kit_devices(); }
void kit_unwatch(id w) __asm("_MTLRemoveDeviceObserver");
void kit_unwatch(id w) { }

void kit_metal(void) {
    kit_swap(object_getClass([MTLTextureDescriptor new]), @selector(setStorageMode:), ^IMP(IMP old) { return imp_implementationWithBlock(^(id me, NSUInteger m) { ((void (*)(id, SEL, NSUInteger))old)(me, @selector(setStorageMode:), m == MANAGED ? 0 : m); }); });
    kit_swap(object_getClass([MTLTextureDescriptor new]), @selector(setResourceOptions:), ^IMP(IMP old) { return imp_implementationWithBlock(^(id me, NSUInteger o) { ((void (*)(id, SEL, NSUInteger))old)(me, @selector(setResourceOptions:), options(o)); }); });
    kit_swap(object_getClass([MTLHeapDescriptor new]), @selector(setStorageMode:), ^IMP(IMP old) { return imp_implementationWithBlock(^(id me, NSUInteger m) { ((void (*)(id, SEL, NSUInteger))old)(me, @selector(setStorageMode:), m == MANAGED ? 0 : m); }); });
    kit_swap(object_getClass([MTLHeapDescriptor new]), @selector(setResourceOptions:), ^IMP(IMP old) { return imp_implementationWithBlock(^(id me, NSUInteger o) { ((void (*)(id, SEL, NSUInteger))old)(me, @selector(setResourceOptions:), options(o)); }); });
    for (NSString *n in @[@"setDepthAttachmentPixelFormat:", @"setStencilAttachmentPixelFormat:"]) {
        SEL set = NSSelectorFromString(n);
        kit_swap(object_getClass([MTLRenderPipelineDescriptor new]), set, ^IMP(IMP old) { return imp_implementationWithBlock(^(id me, NSUInteger f) { ((void (*)(id, SEL, NSUInteger))old)(me, set, f == 255 ? 260 : f); }); });
    }
    add(CAMetalLayer.class, @selector(displaySyncEnabled), (IMP)synced, "B@:");
    add(CAMetalLayer.class, @selector(setDisplaySyncEnabled:), (IMP)setSync, "v@:B");
    add(CALayer.class, @selector(setAutoresizingMask:), (IMP)nothing1, "v@:I");
}
