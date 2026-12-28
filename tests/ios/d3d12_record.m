// Two frames of a Direct3D 12 program, step by step (w64/d3d12_record.h). One draw makes numbers that are not numbers.
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
static t12 *queue, *lists[2], *heap, *rtvs, *rs, *good, *broken, *after;
static t12 *texture(uint32_t w, uint32_t flags) { uint8_t d[56] = {0}; uint32_t f[] = {10, 1}, rb[5] = {1}; uint64_t W = w; d[0] = 3; memcpy(d + 16, &W, 8); memcpy(d + 24, &w, 4); d[28] = d[30] = 1; memcpy(d + 32, f, 8); memcpy(d + 48, &flags, 4); t12 *o = 0; assert(!w_ID3D12Device_CreateCommittedResource(0, rb, 0, d, 0, 0, 0, &o)); return o; }
static t12 *made(int compute, const char *name) { t12 *o = mk12(T_PSO, "ID3D12PipelineState", ""); struct pso12 *p = o->P = calloc(1, sizeof *p); p->compute = compute; p->ok = 1; p->st = P12_DONE; p->tg[0] = p->tg[1] = 8; p->tg[2] = 1; p->topo = 3; p->rast[0] = 3; p->rast[1] = 1; p->rast[6] = 1; snprintf(p->nm, 160, "%s", name); return o; }
static void with(t12 *l, t12 *p) { w_ID3D12GraphicsCommandList_SetDescriptorHeaps(l, 1, &heap); w_ID3D12GraphicsCommandList_SetPipelineState(l, p); }
static void compute(t12 *l, t12 *p, int srv, int uav) { with(l, p); w_ID3D12GraphicsCommandList_SetComputeRootSignature(l, rs); w_ID3D12GraphicsCommandList_SetComputeRootDescriptorTable(l, 0, heap->slots + srv); w_ID3D12GraphicsCommandList_SetComputeRootDescriptorTable(l, 1, heap->slots + uav); w_ID3D12GraphicsCommandList_Dispatch(l, 32, 32, 1); }
static void frame(void) { @autoreleasepool { for (int i = 0; i < 2; i++) w_ID3D12GraphicsCommandList_Reset(lists[i], 0, 0);
    compute(lists[1], after, 1, 8);                                  /* recorded first, and runs last */
    compute(lists[0], good, 0, 4); with(lists[0], broken); w_ID3D12GraphicsCommandList_SetGraphicsRootSignature(lists[0], rs); slot *t = rtvs->slots; w_ID3D12GraphicsCommandList_OMSetRenderTargets(lists[0], 1, &t, 0, 0);
    float v[6] = {0, 0, 256, 256, 0, 1}; int32_t c[4] = {0, 0, 256, 256}; w_ID3D12GraphicsCommandList_RSSetViewports(lists[0], 1, v); w_ID3D12GraphicsCommandList_RSSetScissorRects(lists[0], 1, c); w_ID3D12GraphicsCommandList_IASetPrimitiveTopology(lists[0], 4); w_ID3D12GraphicsCommandList_DrawInstanced(lists[0], 3, 1, 0, 0);
    id<MTLCommandBuffer> last = nil; for (int i = 0; i < 2; i++) { w_ID3D12GraphicsCommandList_Close(lists[i]); if (i) last = [lists[i]->cb retain]; } w_ID3D12CommandQueue_ExecuteCommandLists(queue, 2, lists); [last waitUntilCompleted]; assert(last.status == MTLCommandBufferStatusCompleted); [last release]; exhume(); rec12_present(); } }

int main(int c, char **a) { @autoreleasepool {
    init(); if (!g_dev) { puts("no GPU"); return 0; } init12(); g_recdir = [@(a[1]) retain]; NSError *e = nil;
    uint32_t qd[4] = {0}, hd[4] = {0, 64, 1}, rd[4] = {2, 4, 0}; w_ID3D12Device_CreateCommandQueue(0, qd, 0, &queue); for (int i = 0; i < 2; i++) w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &lists[i]); w_ID3D12Device_CreateDescriptorHeap(0, hd, 0, &heap); w_ID3D12Device_CreateDescriptorHeap(0, rd, 0, &rtvs);
    uint32_t r[2][5] = {{0, 1, 0, 0, 0}, {1, 4, 0, 0, 0}}; uint64_t p[2][4] = {{0, 1, (uint64_t)r[0]}, {0, 1, (uint64_t)r[1]}}, d[5] = {2, (uint64_t)p}; t12 *blob = 0; assert(!w_d3d12_D3D12SerializeRootSignature((uint8_t *)d, 1, &blob, 0)); assert(!w_ID3D12Device_CreateRootSignature(0, 0, blob->blob, blob->blobn, 0, &rs));
    id<MTLLibrary> l = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; struct I { ulong a; texture2d<float> t; ulong m; }; struct O { ulong a; texture2d<float, access::write> t; ulong m; }; struct R { constant I *i; constant O *o; };\n"
        "kernel void good(constant R &r [[buffer(2)]], uint2 p [[thread_position_in_grid]]) { r.o->t.write(float4(p.x < 128 ? 0.0 : 0.5), p); } kernel void after(constant R &r [[buffer(2)]], uint2 p [[thread_position_in_grid]]) { r.o->t.write(r.i->t.read(p) * 2, p); }\n"
        "vertex float4 v(uint i [[vertex_id]]) { return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); } fragment float4 f(float4 p [[position]]) { return p.x < 10 && p.y < 3 ? as_type<float4>(uint4(0x7fc00000)) : p.y > 250 ? as_type<float4>(uint4(0x7f800000)) : float4(.25); }" options:nil error:&e]; if (!l) NSLog(@"%@", e);
    good = made(1, "cs_good MainCS"); after = made(1, "cs_after"); broken = made(0, "ps_broken"); good->P->cps = [g_dev newComputePipelineStateWithFunction:[l newFunctionWithName:@"good"] error:&e]; after->P->cps = [g_dev newComputePipelineStateWithFunction:[l newFunctionWithName:@"after"] error:&e];
    MTLRenderPipelineDescriptor *q = [MTLRenderPipelineDescriptor new]; q.vertexFunction = [l newFunctionWithName:@"v"]; q.fragmentFunction = [l newFunctionWithName:@"f"]; q.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float; broken->P->rps = [g_dev newRenderPipelineStateWithDescriptor:q error:&e]; assert(good->P->cps && after->P->cps && broken->P->rps);
    t12 *x = texture(256, 4), *y = texture(256, 1), *z = texture(256, 4), *gone = texture(64, 4), *gone2 = texture(64, 4); w_ID3D12Device_CreateShaderResourceView(0, x, 0, heap->slots); w_ID3D12Device_CreateShaderResourceView(0, y, 0, heap->slots + 1); w_ID3D12Device_CreateRenderTargetView(0, y, 0, rtvs->slots);
    w_ID3D12Device_CreateUnorderedAccessView(0, x, 0, 0, heap->slots + 4); w_ID3D12Device_CreateUnorderedAccessView(0, gone, 0, 0, heap->slots + 5); w_ID3D12Device_CreateUnorderedAccessView(0, z, 0, 0, heap->slots + 8); w_ID3D12Device_CreateUnorderedAccessView(0, gone2, 0, 0, heap->slots + 9);
    t_release(gone); t_release(gone2); for (int i = 0; i < 6; i++) exhume();      /* what a program leaves in its table */
    int frames = 0; while (access([g_recdir stringByAppendingPathComponent:@"Recording/steps.txt"].fileSystemRepresentation, F_OK) && frames < 60) { frame(); frames++; }
    printf("x %llx\ny %llx\nz %llx\n", (uint64_t)x, (uint64_t)y, (uint64_t)z); assert(frames < 60 && !g12rec && !g12pend); id<MTLTexture> t = x->tex; t_release(z); for (t12 *o = g12live; o; o = o->lnext) assert(o != z); (void)t; return 0; } }
