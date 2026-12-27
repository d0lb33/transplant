// Random blocks through macios/kit/Blocks.c and through this Mac's GPU. Prints the greatest difference for each format.
#import <Metal/Metal.h>
#include "Blocks.h"
enum { SIDE = 512 };
int main(void) { @autoreleasepool {
    id<MTLDevice> d = MTLCreateSystemDefaultDevice();
    if (!d.supportsBCTextureCompression) { puts("skip"); return 0; }
    NSError *e = nil;
    id<MTLLibrary> l = [d newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;kernel void k(texture2d<float> t [[texture(0)]],device float4*o [[buffer(0)]],uint2 p [[thread_position_in_grid]]){o[p.y*512+p.x]=t.read(p);}" options:nil error:&e];
    id<MTLComputePipelineState> pipe = [d newComputePipelineStateWithFunction:[l newFunctionWithName:@"k"] error:&e];
    id<MTLCommandQueue> q = [d newCommandQueue];
    const struct { int kind; MTLPixelFormat format; } all[] = {{1, MTLPixelFormatBC1_RGBA}, {2, MTLPixelFormatBC2_RGBA}, {3, MTLPixelFormatBC3_RGBA}, {4, MTLPixelFormatBC4_RUnorm}, {5, MTLPixelFormatBC5_RGUnorm},
        {14, MTLPixelFormatBC4_RSnorm}, {15, MTLPixelFormatBC5_RGSnorm}, {7, MTLPixelFormatBC7_RGBAUnorm}};
    for (int n = 0; n < 8; n++) {
        int kind = all[n].kind, in = blocks_in(kind), size = blocks_out(kind);
        size_t row = SIDE / 4 * in, bytes = row * SIDE / 4;
        uint8_t *data = malloc(bytes), *mine = malloc(SIDE * SIDE * size);
        srandom(7);
        for (size_t i = 0; i < bytes; i++) data[i] = (uint8_t)random();
        if (kind == 7) for (size_t i = 0; i < bytes; i += 16) { int m = (int)(i / 16 % 8); data[i] = (uint8_t)((data[i] & ~((2 << m) - 1)) | 1 << m); }      // each mode as often
        blocks_decode(kind, data, row, mine, SIDE * size, SIDE, SIDE);
        MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:all[n].format width:SIDE height:SIDE mipmapped:NO];
        id<MTLTexture> x = [d newTextureWithDescriptor:t];
        [x replaceRegion:MTLRegionMake2D(0, 0, SIDE, SIDE) mipmapLevel:0 withBytes:data bytesPerRow:row];
        id<MTLBuffer> o = [d newBufferWithLength:SIDE * SIDE * 16 options:0];
        id<MTLCommandBuffer> b = [q commandBuffer];
        id<MTLComputeCommandEncoder> c = [b computeCommandEncoder];
        [c setComputePipelineState:pipe]; [c setTexture:x atIndex:0]; [c setBuffer:o offset:0 atIndex:0];
        [c dispatchThreads:MTLSizeMake(SIDE, SIDE, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [c endEncoding]; [b commit]; [b waitUntilCompleted];
        float worst = 0, *f = o.contents;
        for (int i = 0; i < SIDE * SIDE; i++) for (int k = 0; k < size; k++) {
            float v = kind > 10 ? (int8_t)mine[i * size + k] : mine[i * size + k], g = f[4 * i + k] * (kind > 10 ? 127 : 255);
            if (fabsf(v - g) > worst) worst = fabsf(v - g);
        }
        printf("%d %.2f\n", kind, worst);
    }
} }
