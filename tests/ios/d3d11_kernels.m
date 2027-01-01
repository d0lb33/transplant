// Compute shaders do not stop the program while Metal makes them, and a dispatch still has its result (w64/d3d11_kernels.h). probe <seed>
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
#define CTX(n, ...) w_ID3D11DeviceContext_##n(0, __VA_ARGS__)
enum { N = 8 };
static double now(void) { return 1e3 * CACurrentMediaTime(); }
static uint32_t code(int i) { return 0x1000 + i; }
/* the shader i, whose name says which bytes the program gives for it: slow to make, and new to Metal in every run */
static NSString *name(int i) { uint32_t c = code(i); return [NSString stringWithFormat:@"cs_%016llx", fnv((void *)&c, 4)]; }
static NSString *source(int i, uint32_t seed) {
    NSMutableString *s = [NSMutableString stringWithFormat:@"kernel void %@(device uint *o [[buffer(%d)]], uint3 id [[thread_position_in_grid]]) { float4 a = float4(id.x + 1, 2, 3, 4);\n", name(i), 0];
    for (int k = 0; k < 80; k++) { seed = seed * 1664525u + 1013904223u; [s appendFormat:@"a = sin(a.yzwx * %u.5) + sqrt(abs(a)) * %u.25; if (a.x > %u) a.w += cos(a.z);\n", seed >> 20, seed >> 8 & 255, seed & 4095]; }
    [s appendFormat:@"o[id.x] = %d + (a.x == 123.5 ? 1 : 0); }\n", 100 + i]; return s; }
static obj *create(int i) { uint32_t c = code(i); obj *o = 0; assert(!w_ID3D11Device_CreateComputeShader(0, &c, 4, 0, &o) && o); return o; }
int main(int c, char **v) { @autoreleasepool {
    g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; }
    g_q = [g_dev newCommandQueue]; g_vis = [g_dev newBufferWithLength:65536 options:MTLResourceStorageModeShared]; g_pso = [NSMutableDictionary new]; g_defsamp = [g_dev newSamplerStateWithDescriptor:[[MTLSamplerDescriptor new] autorelease]];
    uint32_t seed = (uint32_t)strtoul(v[1], 0, 10); NSMutableString *all = [NSMutableString stringWithString:@"#include <metal_stdlib>\nusing namespace metal;\n"]; NSMutableDictionary *bind = [NSMutableDictionary new];
    for (int i = 0; i <= N; i++) [all appendString:source(i, seed + 977 * i)]; NSError *e = nil; g_lib = [g_dev newLibraryWithSource:all options:nil error:&e]; if (!g_lib) { puts(e.description.UTF8String); return 1; }
    for (int i = 0; i < N; i++) bind[name(i)] = @{@"attr": @[], @"cb": @[], @"srv": @[], @"uav": @[], @"samp": @[], @"lens": @-1, @"threads": @[@1, @1, @1]}; g_bind = bind;
    /* what one of them takes: the last, which the program does not have */
    double t = now(); id<MTLFunction> f = [g_lib newFunctionWithName:name(N)]; assert([g_dev newComputePipelineStateWithFunction:f error:nil]); double one = now() - t;
    obj *o[N]; t = now(); for (int i = 0; i < N; i++) o[i] = create(i); double made = now() - t;
    fprintf(stderr, "MEASURED one takes %.1f ms; creating %d took %.1f ms\n", one, N, made); assert(one > 10); assert(made < one);
    puts("create ok");
    /* a dispatch right away: it waits for its own shader and is not left out */
    assert(kernel(o[N - 1]) && o[N - 1]->cps); assert(kernel(o[0]) && o[0]->cps && kernel(o[0]));
    id<MTLBuffer> b = [g_dev newBufferWithLength:64 options:MTLResourceStorageModeShared]; id<MTLCommandBuffer> cb = [g_q commandBuffer]; id<MTLComputeCommandEncoder> ce = [cb computeCommandEncoder];
    [ce setComputePipelineState:o[N - 1]->cps]; [ce setBuffer:b offset:0 atIndex:0]; [ce dispatchThreads:MTLSizeMake(4, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)]; [ce endEncoding]; [cb commit]; [cb waitUntilCompleted];
    assert(((uint32_t *)b.contents)[3] / 2 == (100 + N - 1) / 2);
    puts("dispatch ok");
    /* a while later the others are there, without anyone having asked: no wait worth the name */
    usleep((useconds_t)(1e3 * (one * N + 500))); t = now(); for (int i = 1; i < N - 1; i++) assert(kernel(o[i])); double later = now() - t;
    fprintf(stderr, "MEASURED %d later took %.1f ms\n", N - 2, later); assert(later < one); puts("later ok");
    /* one that shares as many blocks of memory between its threads as Metal allows: every block has to work, the last ones too */
    NSMutableString *many = [NSMutableString stringWithString:@"#include <metal_stdlib>\nusing namespace metal;\nkernel void many(device uint *o [[buffer(0)]], uint i [[thread_index_in_threadgroup]]"], *put = [NSMutableString string], *get = [NSMutableString string]; NSMutableArray *sizes = [NSMutableArray array];
    for (int k = 0; k < 31; k++) { [many appendFormat:@", threadgroup uint *g%d [[threadgroup(%d)]]", k, k]; [put appendFormat:@"g%d[i] = %d + i; ", k, 1000 * (k + 1)]; [get appendFormat:@"o[%d + i] = g%d[3 - i]; ", 4 * k, k]; [sizes addObject:@16]; }
    [many appendFormat:@") { %@ threadgroup_barrier(mem_flags::mem_threadgroup); %@ }\n", put, get]; id<MTLLibrary> ml = [g_dev newLibraryWithSource:many options:nil error:&e]; if (!ml) { puts(e.description.UTF8String); return 1; }
    obj *s = mk(K_SH, "ID3D11ComputeShader", "ID3D11DeviceChild"), *u = mk(K_BUF, "ID3D11Buffer", "ID3D11Resource"), *w = mk(K_UAV, "ID3D11UnorderedAccessView", "ID3D11View");
    s->fn = [ml newFunctionWithName:@"many"]; s->cps = [g_dev newComputePipelineStateWithFunction:s->fn error:nil]; assert(s->cps); s->bi = [@{@"cb": @[], @"srv": @[], @"uav": @[@[@0, @0, @"buf", @4, @"uint", @YES]], @"samp": @[], @"lens": @-1, @"tgsm": sizes, @"threads": @[@4, @1, @1]} retain];
    u->buf = [g_dev newBufferWithLength:4 * 31 * 4 options:MTLResourceStorageModeShared]; w->res = u; C.s[CS].sh = s; C.uav[0] = w; u->size = (uint32_t)u->buf.length; CTX(Dispatch, 1, 1, 1); flush(1);
    for (int k = 0; k < 31; k++) for (int i = 0; i < 4; i++) if (((uint32_t *)u->buf.contents)[4 * k + i] != 1000 * (k + 1) + 3 - i) { printf("block %d of 31 has no memory\n", k); return 1; }
    puts("shared ok");
    /* one that Metal cannot make says so once and is not asked again */
    obj *bad = mk(K_SH, "ID3D11ComputeShader", "ID3D11DeviceChild"); assert(!kernel(bad)); puts("missing ok"); return 0; } }
