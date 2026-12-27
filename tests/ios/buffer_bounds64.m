// What a shader writes past the end of a buffer is dropped, and what it reads there is zero (pe2mac/dxbc.py, w64/dxbc.c, w64/d3d11.m bindstage).
// argv: the Metal source and what it binds, as the converter wrote them for a compute shader of test_buffer_bounds64.py.
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
#define NOW_(n, ...) w_ID3D11DeviceContext_##n(g_ctx, ##__VA_ARGS__)
enum { HAVE = 4, THREADS = 256, NEAR = 64 };   /* entries of 16 bytes in the small buffers, and how many the shader goes through */
static obj *buf(uint32_t n, uint32_t bind, uint32_t misc, uint32_t stride) { obj *o = 0; uint32_t d[6] = {n, 0, bind, 0, misc, stride}; assert(!w_ID3D11Device_CreateBuffer(0, d, 0, &o)); for (NSUInteger i = 0; i < o->buf.length / 4; i++) ((float *)o->buf.contents)[i] = 5; return o; }
int main(int argc, char **argv) { @autoreleasepool {
    g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; } NSError *e = nil; int bad = 0;
    g_q = [g_dev newCommandQueue]; g_vis = [g_dev newBufferWithLength:65536 options:MTLResourceStorageModeShared]; g_pso = [NSMutableDictionary new]; g_defsamp = [g_dev newSamplerStateWithDescriptor:[[MTLSamplerDescriptor new] autorelease]];
    g_device = mk(K_DEV, "ID3D11Device1", "ID3D11Device"); g_ctx = mk(K_CTX, "ID3D11DeviceContext1", "ID3D11DeviceChild ID3D11DeviceContext");
    id<MTLLibrary> lib = [g_dev newLibraryWithSource:[NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:nil] options:nil error:&e]; if (!lib) { NSLog(@"%@", e); return 1; }
    obj *cs = mk(K_SH, "ID3D11ComputeShader", "ID3D11DeviceChild"); strcpy(cs->name, "cs"); cs->fn = [lib newFunctionWithName:@"cs"]; cs->bi = [[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:@(argv[2])] options:0 error:&e] retain]; cs->cps = [g_dev newComputePipelineStateWithFunction:cs->fn error:&e]; assert(cs->cps && cs->bi);
    /* u0 structured, u1 raw, u2 counted in, u3 long enough, t0 read; every one with others around it */
    obj *all[5][NEAR], *u[4], *t = 0; for (int i = 0; i < NEAR; i++) for (int k = 0; k < 5; k++) all[k][i] = buf(k == 3 ? 16 * THREADS : 16 * HAVE, k == 4 ? 8 : 0x80, k == 1 || k == 2 ? 0x20 : 0x40, k == 1 || k == 2 ? 0 : 16);
    uint32_t raw[5] = {39, 1, 0, 4 * HAVE, 1}; for (int k = 0; k < 4; k++) { if (k == 2) memset(all[2][NEAR / 2]->buf.contents, 0, 16 * HAVE); assert(!w_ID3D11Device_CreateUnorderedAccessView(0, all[k][NEAR / 2], k == 1 || k == 2 ? raw : 0, &u[k])); }
    assert(!w_ID3D11Device_CreateShaderResourceView(0, all[4][NEAR / 2], 0, &t));
    NOW_(CSSetShader, cs, 0, 0); NOW_(CSSetUnorderedAccessViews, 0, 4, u, 0); NOW_(CSSetShaderResources, 0, 1, &t); NOW_(Dispatch, THREADS / 64, 1, 1); flush(1);
    for (int k = 0; k < 5; k++) for (int i = 0; i < NEAR; i++) { float *f = all[k][i]->buf.contents; uint32_t *w = (uint32_t *)f; int used = i == NEAR / 2, wrong = 0;
        for (uint32_t j = 0; j < all[k][i]->buf.length / 4; j++) { int in = used && j < all[k][i]->size / 4; float want = 5;
            if (in && k == 0 && j % 4 == 3) want = 6; if (in && k == 1 && j % 4 == 0) want = 6; if (in && k == 3 && j % 4 == 0) want = j / 4 < HAVE ? 5 : 0;
            if (in && k == 2) wrong += w[j] != (j % 4 ? 0u : 1u); else wrong += f[j] != want; }
        if (wrong) bad++, printf("buffer %d of kind %d%s: %d wrong\n", i, k, used ? ", the one in use" : "", wrong); }
    puts(bad ? "bad" : "ok"); return !!bad; } }
