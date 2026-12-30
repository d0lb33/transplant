// Large Direct3D 11 buffers that the GPU keeps are in files, which do not count against the limit of iOS (w64/d3d11.m, filed).
// argv[1]: the shader of test_filed_buffers64.py, which adds one to every number of u0. argv[3]: files are off.
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
static uint64_t used(void) { task_vm_info_data_t v = {0}; mach_msg_type_number_t n = TASK_VM_INFO_COUNT; task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&v, &n); return v.phys_footprint >> 20; }
static double now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }
#define NOW_(n, ...) w_ID3D11DeviceContext_##n(g_ctx, ##__VA_ARGS__)
static obj *buf(uint32_t n, uint32_t usage, uint32_t bind, uint32_t cpu, void *data) { obj *o = 0; uint32_t d[6] = {n, usage, bind, cpu, bind & 0x80 ? 0x40u : 0, bind & 0x80 ? 4 : 0}; void *init[2] = {data}; assert(!w_ID3D11Device_CreateBuffer(0, d, data ? init : 0, &o)); return o; }
static int holds(obj *o, uint32_t from, uint32_t step) { obj *t = buf(o->size, 3, 0, 0x20000, 0); NOW_(CopyResource, t, o); flush(1); uint32_t *p = t->buf.contents; int ok = 1; for (uint32_t i = 0; i < o->size / 4; i++) ok &= p[i] == from + i * step; c_release(t); return ok; }
int main(int argc, char **argv) { int off = argc > 3; @autoreleasepool {
    g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; } NSError *e = nil;
    g_q = [g_dev newCommandQueue]; g_vis = [g_dev newBufferWithLength:65536 options:MTLResourceStorageModeShared]; g_pso = [NSMutableDictionary new]; g_defsamp = [g_dev newSamplerStateWithDescriptor:[[MTLSamplerDescriptor new] autorelease]];
    g_device = mk(K_DEV, "ID3D11Device1", "ID3D11Device"); g_ctx = mk(K_CTX, "ID3D11DeviceContext1", "ID3D11DeviceChild ID3D11DeviceContext");
    id<MTLLibrary> lib = [g_dev newLibraryWithSource:[NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:nil] options:nil error:&e]; if (!lib) { NSLog(@"%@", e); return 1; }
    obj *cs = mk(K_SH, "ID3D11ComputeShader", "ID3D11DeviceChild"); strcpy(cs->name, "cs"); cs->fn = [lib newFunctionWithName:@"cs"]; cs->bi = [[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:@(argv[2])] options:0 error:&e] retain]; cs->cps = [g_dev newComputePipelineStateWithFunction:cs->fn error:&e];
    /* sizes that are and are not whole pages, one above the largest that is cut from a shared file */
    enum { N = 40 }; uint32_t size[4] = {8u << 20, (4u << 20) + 12, 65536, 20u << 20}; static obj *b[N], *v[N]; uint32_t *data = malloc(20 << 20); memset(data, 1, 20 << 20);
    { obj *w = buf(4096, 0, 0x80, 0, data), *x = 0; assert(!w_ID3D11Device_CreateUnorderedAccessView(0, w, 0, &x)); NOW_(CSSetShader, cs, 0, 0); NOW_(CSSetUnorderedAccessViews, 0, 1, &x, 0); NOW_(Dispatch, 1, 1, 1); holds(w, 0, 0); }   /* the driver takes 112 MB for the first job */
    uint64_t empty = used(), all = 0;
    for (int i = 0; i < N; i++) @autoreleasepool { for (uint32_t k = 0; k < size[i % 4] / 4; k++) data[k] = i + k; b[i] = buf(size[i % 4], 0, i % 3 ? 0x88 : 0x80, 0, i % 5 ? data : 0); all += size[i % 4]; assert(!w_ID3D11Device_CreateUnorderedAccessView(0, b[i], 0, &v[i])); }
    fprintf(stderr, "MEASURED %llu made; ", used() - empty);
    NOW_(CSSetShader, cs, 0, 0);
    for (int r = 0; r < 3; r++) for (int i = 0; i < N; i++) { NOW_(CSSetUnorderedAccessViews, 0, 1, &v[i], 0); NOW_(Dispatch, (size[i % 4] / 4 + 255) / 256 > 65535 ? 65535 : (size[i % 4] / 4 + 255) / 256, 1, 1); }
    flush(1); uint64_t full = used() - empty; double t0 = now(); for (int r = 0; r < 20; r++) for (int i = 3; i < N; i += 4) { NOW_(CSSetUnorderedAccessViews, 0, 1, &v[i], 0); NOW_(Dispatch, 20480, 1, 1); } flush(1); fprintf(stderr, "MEASURED %llu MB in buffers, %llu counted; 4 GB written in %.1f ms\n", all >> 20, full, now() - t0);
    printf(off ? "ordinary %d\n" : "counted %d\n", off ? full > (all >> 20) / 2 : full > 40);
    for (int i = 0; i < N; i++) if (!holds(b[i], (i % 5 ? i : 0) + (i % 4 == 3 ? 23 : 3), i % 5 ? 1 : 0)) printf("buffer %d is wrong\n", i);
    /* a part is written, and what the program lets go of is given back once the GPU is done */
    uint32_t box[6] = {4096, 0, 0, 8192, 1, 1}; memset(data, 0, 4096); NOW_(UpdateSubresource, b[1], 0, box, data, 0, 0); assert(!holds(b[1], 4, 1));
    obj *none = 0; NOW_(CSSetUnorderedAccessViews, 0, 1, &none, 0); for (int i = 0; i < N; i++) { c_release(v[i]); c_release(b[i]); } reap(); flush(1); }
    @autoreleasepool { flush(1); reap(); usleep(200000); uint64_t have, left, big; w64_disk_use(&have, &left, &big); if (big || have != left) printf("%llu MB and %llu stay\n", big >> 20, (have - left) >> 20); }
    /* small ones and those that the processor maps are as before */
    @autoreleasepool { obj *s = buf(4096, 0, 0x80, 0, 0), *m = buf(1 << 20, 2, 1, 0x10000, 0); uint64_t have, left, big; w64_disk_use(&have, &left, &big); assert(have == left && !big && s->buf.length == 4096); c_release(s); c_release(m); }
    puts("ok"); return 0; }
