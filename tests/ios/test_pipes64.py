"""Pipelines one run of a Direct3D 11 program made are ready before the next run draws with them (w64/d3d11_pipes.h)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]

MAIN = r"""
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <fcntl.h>
#include <pthread.h>
#include <unistd.h>
#undef NDEBUG
#include <assert.h>
static id<MTLDevice> g_dev; static id<MTLLibrary> g_lib; static NSDictionary *g_bind;
static uint64_t fnv(const uint8_t *p, uint64_t n) { uint64_t h = 0xcbf29ce484222325ull; while (n--) { h ^= *p++; h *= 0x100000001b3ull; } return h; }
static MTLVertexFormat vfas(uint32_t f, NSString *reads) { return MTLVertexFormatFloat4; }
static MTLBlendFactor bfac(uint32_t b, int al) { return b == 5 ? MTLBlendFactorSourceAlpha : MTLBlendFactorOneMinusSourceAlpha; }
static NSArray *made_here(const char *n, const void *c, uint64_t k, const void *g, uint64_t gn, const char *gs, int ahead) { return @[]; }
static dispatch_queue_t maker(void) { return dispatch_get_global_queue(0, 0); }
#include "w64/d3d11_pipes.h"
static pipe11 one(const char *ps, uint32_t blend) {
    pipe11 d; memset(&d, 0, sizeof d); strcpy(d.vs, "vs_1"); strcpy(d.ps, ps); strcpy(d.el[0].sem, "position"); d.nel = 1; d.st[0] = 16;
    d.f[0] = MTLPixelFormatBGRA8Unorm; d.f[8] = MTLPixelFormatDepth32Float; d.smp = 1; d.tc = 3; d.blend = blend; d.bl[2] = 1; d.bl[3] = 5; d.bl[4] = 6; d.bl[5] = 1; d.bl[6] = 5; d.bl[7] = 6; d.bl[8] = 1; d.bl[9] = 7; return d; }
int main(int c, char **v) { @autoreleasepool {
    g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; }
    g_lib = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; struct I { float4 p [[attribute(0)]]; }; vertex float4 vs_1(I i [[stage_in]]) { return i.p; } fragment float4 ps_1() { return 1; } fragment float4 ps_2() { return 0; }" options:nil error:nil];
    g_bind = [@{@"vs_1": @{@"attr": @[@[@"POSITION", @0, @0]]}, @"ps_1": @{}, @"ps_2": @{}} retain];
    pipe11 d[3] = {one("ps_1", 0), one("ps_1", 1), one("ps_2", 1)};
    MTLRenderPipelineDescriptor *b = pipe_descriptor(&d[1], nil, nil, g_bind[@"vs_1"][@"attr"]);
    assert(b.colorAttachments[0].blendingEnabled && b.colorAttachments[0].writeMask == (MTLColorWriteMaskAll & ~MTLColorWriteMaskAlpha));
    assert(b.vertexDescriptor.layouts[30].stride == 16 && b.vertexDescriptor.attributes[0].bufferIndex == 30);
    assert(pipe_descriptor(&d[0], nil, nil, nil).colorAttachments[0].writeMask == MTLColorWriteMaskAll);
    pipes_ahead();
    int want = atoi(v[1]); double t0 = CACurrentMediaTime();
    for (int i = 0; i < 3; i++) { NSData *k = [NSData dataWithBytes:&d[i] length:sizeof d[i]]; id p = nil;
        while (i < want && !(p = pipe_ready(k))) { assert(CACurrentMediaTime() - t0 < 30); usleep(1000); }
        if (i < want) continue;
        assert(!pipe_ready(k)); id<MTLFunction> vf = [g_lib newFunctionWithName:@(d[i].vs)], pf = [g_lib newFunctionWithName:@(d[i].ps)]; NSError *e = nil;
        p = [g_dev newRenderPipelineStateWithDescriptor:pipe_descriptor(&d[i], vf, pf, g_bind[@"vs_1"][@"attr"]) error:&e]; assert(p);
        pipe_remember(k, p); pipe_remember(k, p); }
    puts("ok"); } return 0; }
"""


class Pipes(unittest.TestCase):
    def test_runs(self):
        with tempfile.TemporaryDirectory() as t:
            t = Path(t)
            (t / "a.m").write_text(MAIN)
            subprocess.run(["clang", "-w", "-fno-objc-arc", "-fsanitize=address,undefined", "-I", HERE, "-framework", "Metal", "-framework", "Foundation",
                            "-framework", "QuartzCore", t / "a.m", "-o", t / "a"], check=True)
            kept = t / "pipelines.cache"

            def run(ready):
                r = subprocess.run([t / "a", str(ready)], capture_output=True, text=True, timeout=90, env={"W64_LEARN_DIR": str(t), "HOME": str(t)})
                if "no GPU" in r.stdout:
                    self.skipTest("no GPU")
                self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
                return r.stderr
            self.assertNotIn("preparing", run(0))
            whole = kept.read_bytes()
            self.assertEqual(len(whole) % 3, 0)         # each once
            self.assertIn("preparing 3 pipelines", run(3))
            self.assertEqual(kept.read_bytes(), whole)
            size = len(whole) // 3
            broken = bytearray(whole[:-7])              # the last cut short, the second damaged
            broken[size + 40] ^= 1
            kept.write_bytes(broken)
            self.assertIn("preparing 1 pipelines", run(1))
            self.assertEqual(len(kept.read_bytes()), len(whole))    # the other two were made and kept again


if __name__ == "__main__":
    unittest.main()
