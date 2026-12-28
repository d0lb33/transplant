// Typed views of a buffer that start between two multiples of 16 bytes, read and written by shaders from Apple's converter (tools/msc12/target_os.c).
// probe <shader folder> <folder of compiled shaders>
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; } void w64_memory_now(uint64_t *a, uint64_t *b, uint64_t *c) { if (b) *b = 1ull << 33; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
enum { FLOAT4 = 2, R32U = 42, R16U = 57, R8U = 62 };
static NSData *file(const char *from, const char *name) { NSData *d = [[NSData alloc] initWithContentsOfFile:[NSString stringWithFormat:@"%s/%s", from, name]]; assert(d.length); return d; }
static t12 *buffer(uint32_t n) { uint8_t d[56] = {0}; uint32_t up[5] = {2}; uint64_t w = n; d[0] = 1; memcpy(d + 16, &w, 8); d[24] = d[28] = d[30] = d[36] = d[44] = 1; t12 *b = 0; assert(!w_ID3D12Device_CreateCommittedResource(0, up, 0, d, 0, 0, 0, &b) && b && b->buf); return b; }
static void srv(t12 *b, uint32_t fmt, uint64_t first, uint32_t n, slot *s) { uint32_t d[10] = {fmt, 1, 0x1688}; memcpy(d + 4, &first, 8); d[6] = n; w_ID3D12Device_CreateShaderResourceView(0, b, (void *)d, s); }
static void uav(t12 *b, uint32_t fmt, uint64_t first, uint32_t n, slot *s) { uint32_t d[10] = {fmt, 1}; memcpy(d + 2, &first, 8); d[4] = n; w_ID3D12Device_CreateUnorderedAccessView(0, b, 0, (void *)d, s); }

int main(int argc, char **argv) { @autoreleasepool {
    init(); if (!g_dev) { puts("no GPU"); return 0; } init12(); g12sc = @(argv[1]); t12 *list, *queue, *heap, *rs = 0, *cs = 0; uint32_t qd[4] = {0}, hd[4] = {0, 64, 1}; w_ID3D12Device_CreateCommandQueue(0, qd, 0, &queue); w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &list); w_ID3D12Device_CreateDescriptorHeap(0, hd, 0, &heap);
    NSData *r = file(argv[2], "all.rts"), *code = file(argv[2], "cs.dxc"); assert(!w_ID3D12Device_CreateRootSignature(0, 0, r.bytes, r.length, 0, &rs)); struct { t12 *rs; const void *c; uint64_t n, x[4]; } cd = {rs, code.bytes, code.length}; assert(!w_ID3D12Device_CreateComputePipelineState(0, (void *)&cd, 0, &cs)); await12(cs); assert(cs->P->ok);
    t12 *data = buffer(65536), *out = buffer(65536); uint32_t *w = data->buf.contents, *o = out->buf.contents; uint16_t *h = (uint16_t *)w + 8192; uint8_t *b = (uint8_t *)w + 32768; for (int i = 0; i < 1024; i++) { w[i] = 1000 + i; h[i] = 5000 + i; b[i] = i; }
    /* where each view starts, in elements. The last value of a view is read too, and nothing before or after its part of the output may change */
    uint32_t at[][4] = {{0, 0, 0, 0}, {1, 1, 1, 1}, {2, 3, 5, 2}, {3, 7, 15, 3}, {5, 9, 250, 6}, {64, 8, 16, 4}}; int bad = 0;
    for (int k = 0; k < 6; k++) { slot *s = heap->slots + 8 * k; srv(data, R32U, at[k][0], 8, s); srv(data, R16U, 8192 + at[k][1], 8, s + 1); srv(data, R8U, 32768 + at[k][2], 8, s + 2); uav(out, R32U, 64 * k + at[k][3], 24, s + 3); }
    t12 *hp = heap; w_ID3D12GraphicsCommandList_Reset(list, 0, cs); w_ID3D12GraphicsCommandList_SetDescriptorHeaps(list, 1, &hp); w_ID3D12GraphicsCommandList_SetComputeRootSignature(list, rs);
    for (int k = 0; k < 6; k++) { w_ID3D12GraphicsCommandList_SetComputeRootDescriptorTable(list, 0, heap->slots + 8 * k); w_ID3D12GraphicsCommandList_Dispatch(list, 1, 1, 1); }
    w_ID3D12GraphicsCommandList_Close(list); id<MTLCommandBuffer> c = [list->cb retain]; w_ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &list); [c waitUntilCompleted]; assert(c.status == MTLCommandBufferStatusCompleted);
    for (int k = 0; k < 6; k++) for (uint32_t i = 0; i < 64; i++) { uint32_t j = i - at[k][3], v = i < at[k][3] || j >= 24 ? 0 : j < 8 ? 1000 + at[k][0] + j : j < 16 ? 5000 + at[k][1] + j - 8 : (uint8_t)(at[k][2] + j - 16); if (o[64 * k + i] != v && bad++ < 8) printf("view %d, word %u is %u, not %u\n", k, i, o[64 * k + i], v); }
    puts(bad ? "wrong" : "ok"); return 0; } }
