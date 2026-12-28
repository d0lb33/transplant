"""A frame shown on a Mac is sRGB, whatever the screen's own colours are (pe2_present_surface in w64/d9glue.m)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]
MAIN = """
int main(void) { @autoreleasepool {
    id<MTLDevice> d = MTLCreateSystemDefaultDevice(); if (!d) { puts("no Metal here"); return 0; } id<MTLCommandQueue> q = [d newCommandQueue];
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:16 height:16 mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead; t.storageMode = MTLStorageModeShared;
    id<MTLTexture> red = [d newTextureWithDescriptor:t], screen = [d newTextureWithDescriptor:t]; uint32_t p[256]; for (int i = 0; i < 256; i++) p[i] = 0xffff0000;
    [red replaceRegion:MTLRegionMake2D(0, 0, 16, 16) mipmapLevel:0 withBytes:p bytesPerRow:64];
    CAMetalLayer *l = [CAMetalLayer layer]; l.frame = CGRectMake(0, 0, 16, 16);
    id<MTLCommandBuffer> c = [q commandBuffer]; if (!pe2_present_surface(l, red, c, 0)) return 1; [c commit]; [c waitUntilCompleted];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.3]];
    CGColorSpaceRef wide = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
    CARenderer *r = [CARenderer rendererWithMTLTexture:screen options:@{kCARendererColorSpace: (id)wide, kCARendererMetalCommandQueue: q}]; r.layer = l; r.bounds = l.frame; [CATransaction flush];
    for (int i = 0; i < 3; i++) { [r beginFrameAtTime:CACurrentMediaTime() timeStamp:0]; [r addUpdateRect:r.bounds]; [r render]; [r endFrame]; [NSThread sleepForTimeInterval:.1]; }
    uint8_t b[4]; [screen getBytes:b bytesPerRow:64 fromRegion:MTLRegionMake2D(8, 8, 1, 1) mipmapLevel:0];
    printf("red %d green %d blue %d\\n", b[2], b[1], b[0]);   /* sRGB red on Display P3: 234 51 35; the screen's own red: 255 0 0 */
    return !(b[2] > 224 && b[2] < 244 && b[1] > 41 && b[1] < 61 && b[0] > 25 && b[0] < 45);
} }
"""


class FrameColours(unittest.TestCase):
    def test_red_is_srgb_red(self):
        text = (HERE / "w64/d9glue.m").read_text()
        start = text.index("#import <IOSurface/IOSurface.h>")
        body = text[start:text.index("void pe2_layer_trace", start)]
        with tempfile.TemporaryDirectory() as t:
            Path(t, "c.m").write_text("#import <QuartzCore/QuartzCore.h>\n#include <stdio.h>\n" + body + MAIN)
            subprocess.run(["clang", "-w", *(x for f in ("QuartzCore", "Metal", "IOSurface", "Foundation", "CoreGraphics") for x in ("-framework", f)),
                            f"{t}/c.m", "-o", f"{t}/c"], check=True)
            r = subprocess.run([f"{t}/c"], capture_output=True, text=True, timeout=60)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()
