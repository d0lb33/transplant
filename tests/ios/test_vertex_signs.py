"""A vertex shader that reads signed integers can be fed unsigned ones, and the other way round, as in Direct3D (w64/d3d11.m vfas)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]


class VertexSigns(unittest.TestCase):
    def test_every_pair_makes_a_pipeline_and_reads_the_values(self):
        text = (HERE / "w64/d3d11.m").read_text()
        a = text.index("static MTLVertexFormat vf(uint32_t f)")
        b = text.index("    return m; }", text.index("static MTLVertexFormat vfas(")) + len("    return m; }")
        with tempfile.TemporaryDirectory() as t:
            Path(t, "v.m").write_text("""#import <Metal/Metal.h>
""" + text[a:b] + """
int main(void) { @autoreleasepool {
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice(); if (!dev) { puts("no GPU"); return 0; }
    id<MTLCommandQueue> q = [dev newCommandQueue];
    struct { uint32_t f; int size; uint8_t data[16]; uint32_t want[4]; } c[] = {
        {30, 4, {5, 6, 7, 127}, {5, 6, 7, 127}}, {32, 4, {5, 6, 7, 127}, {5, 6, 7, 127}}, {50, 4, {5, 6}, {5, 6, 0, 1}}, {62, 4, {9}, {9, 0, 0, 1}},
        {12, 8, {1, 1, 2, 0, 3, 0, 4, 0}, {257, 2, 3, 4}}, {14, 8, {1, 1, 2, 0, 3, 0, 4, 0}, {257, 2, 3, 4}}, {36, 4, {1, 1, 2, 0}, {257, 2, 0, 1}}, {38, 4, {1, 1, 2, 0}, {257, 2, 0, 1}},
        {3, 16, {255, 255, 255, 255, 2, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 128}, {~0u, 2, 3, 0x80000000u}}, {4, 16, {255, 255, 255, 255, 2, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 128}, {~0u, 2, 3, 0x80000000u}},
        {42, 4, {255, 255, 255, 255}, {~0u, 0, 0, 1}}, {43, 4, {255, 255, 255, 255}, {~0u, 0, 0, 1}}};
    for (int s = 0; s < 2; s++) {
        NSString *T = s ? @"int" : @"uint", *src = [NSString stringWithFormat:@"#include <metal_stdlib>\\nusing namespace metal;\\nstruct In { %@4 a [[attribute(0)]]; };\\nvertex void v(In in [[stage_in]], device uint4 *o [[buffer(1)]]) { o[0] = uint4(in.a); }", T];
        NSError *e = nil; id<MTLLibrary> l = [dev newLibraryWithSource:src options:nil error:&e];
        for (int i = 0; i < (int)(sizeof c / sizeof *c); i++) {
            MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new]; d.vertexFunction = [l newFunctionWithName:@"v"]; d.rasterizationEnabled = NO; d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
            MTLVertexDescriptor *vd = [MTLVertexDescriptor vertexDescriptor]; vd.attributes[0].format = vfas(c[i].f, T); vd.attributes[0].bufferIndex = 30; vd.layouts[30].stride = c[i].size; d.vertexDescriptor = vd;
            id<MTLRenderPipelineState> p = [dev newRenderPipelineStateWithDescriptor:d error:&e];
            if (!p) { printf("format %u into %s: %s\\n", c[i].f, T.UTF8String, e.localizedDescription.UTF8String); return 1; }
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:4 height:4 mipmapped:NO]; td.usage = MTLTextureUsageRenderTarget;
            MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor]; rp.colorAttachments[0].texture = [dev newTextureWithDescriptor:td];
            id<MTLBuffer> o = [dev newBufferWithLength:16 options:0]; id<MTLCommandBuffer> cb = [q commandBuffer]; id<MTLRenderCommandEncoder> r = [cb renderCommandEncoderWithDescriptor:rp];
            [r setRenderPipelineState:p]; [r setVertexBytes:c[i].data length:16 atIndex:30]; [r setVertexBuffer:o offset:0 atIndex:1]; [r drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:1]; [r endEncoding]; [cb commit]; [cb waitUntilCompleted];
            uint32_t *g = o.contents; if (memcmp(g, c[i].want, 16)) { printf("format %u into %s read %u %u %u %u\\n", c[i].f, T.UTF8String, g[0], g[1], g[2], g[3]); return 1; } } }
    puts("passed"); } return 0; }
""")
            subprocess.run(["clang", "-w", "-framework", "Metal", "-framework", "Foundation", f"{t}/v.m", "-o", f"{t}/v"], check=True)
            r = subprocess.run([f"{t}/v"], capture_output=True, text=True, timeout=30)
        if "no GPU" in r.stdout:
            self.skipTest("no GPU")
        self.assertIn("passed", r.stdout, r.stderr)


if __name__ == "__main__":
    unittest.main()
