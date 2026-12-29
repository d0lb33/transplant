"""A typed view of a Direct3D 11 buffer reads what the program last wrote, also after the buffer was given other memory (w64/d3d11.m)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]


class BufferViews(unittest.TestCase):
    def test_a_view_follows_its_buffer(self):
        text = (HERE / "w64/d3d11.m").read_text()
        code = text[text.index("static id<MTLTexture> buftex("):text.index("M(ID3D11Device, CreateShaderResourceView,")]
        self.assertIn("viewtex(o)", text[text.index("static void bindshader("):text.index("static obj *slice_vs(")])
        with tempfile.TemporaryDirectory() as t:
            Path(t, "b.m").write_text("""#import <Metal/Metal.h>
enum { K_BUF, K_SRV, K_UAV };
typedef struct obj { int kind; uint32_t vfmt, first, num; id<MTLBuffer> buf; id<MTLTexture> tex; struct obj *res; int moves, seen; } obj; static int g_sec; static void wake(obj *o, int why) {}
typedef struct { MTLPixelFormat pf; uint32_t bpp; } fmtinfo; static fmtinfo fi(uint32_t f, int d) { return (fmtinfo){MTLPixelFormatR32Uint, 4}; }
""" + code + """
int main(void) { @autoreleasepool {
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice(); if (!dev) { puts("no GPU"); return 0; }
    id<MTLLibrary> l = [dev newLibraryWithSource:@"#include <metal_stdlib>\\nusing namespace metal; kernel void k(texture_buffer<uint> t [[texture(0)]], device uint *o [[buffer(0)]]) { o[0] = t.read(uint(3)).x; }" options:nil error:nil];
    id<MTLComputePipelineState> p = [dev newComputePipelineStateWithFunction:[l newFunctionWithName:@"k"] error:nil]; id<MTLCommandQueue> q = [dev newCommandQueue];
    for (int kind = K_SRV; kind <= K_UAV; kind++) {
        obj b = {K_BUF}, v = {kind, 42, 64, 16}; v.res = &b; b.buf = [dev newBufferWithLength:512 options:0]; v.tex = buftex(&v);
        id<MTLTexture> first = viewtex(&v); if (first != v.tex || viewtex(&v) != first) { puts("made again for nothing"); return 1; }
        for (uint32_t n = 1; n < 4; n++) {
            [b.buf release]; b.buf = [dev newBufferWithLength:512 options:0]; ((uint32_t *)b.buf.contents)[67] = n;
            id<MTLBuffer> o = [dev newBufferWithLength:4 options:0]; id<MTLCommandBuffer> c = [q commandBuffer]; id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
            [e setComputePipelineState:p]; [e setTexture:viewtex(&v) atIndex:0]; [e setBuffer:o offset:0 atIndex:0]; [e dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)]; [e endEncoding]; [c commit]; [c waitUntilCompleted];
            if (*(uint32_t *)o.contents != n) { printf("read %u, wrote %u\\n", *(uint32_t *)o.contents, n); return 1; } } }
    puts("passed"); } return 0; }
""")
            subprocess.run(["clang", "-w", "-fno-objc-arc", "-framework", "Metal", "-framework", "Foundation", f"{t}/b.m", "-o", f"{t}/b"], check=True)
            r = subprocess.run([f"{t}/b"], capture_output=True, text=True, timeout=30)
        if "no GPU" in r.stdout:
            self.skipTest("no GPU")
        self.assertIn("passed", r.stdout, r.stderr)


if __name__ == "__main__":
    unittest.main()
