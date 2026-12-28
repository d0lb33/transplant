// Typed views of parts of a buffer go when no descriptor names them any more (w64/d3d12_views.h), and what games ask in every frame leaves nothing behind.
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
#include <malloc/malloc.h>
#include <sys/mman.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; } void w64_memory_now(uint64_t *a, uint64_t *b, uint64_t *c) { if (b) *b = 1ull << 33; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
enum { WORDS = 4 << 20, R32U = 42 };
static t12 *list, *queue, *heap, *cpu, *buf; static id<MTLComputePipelineState> look; static id<MTLBuffer> seen;
static size_t blocks(void) { malloc_statistics_t s; malloc_zone_statistics(0, &s); return s.blocks_in_use; }
static void typed(t12 *b, uint32_t first, uint32_t n, slot *to) { uint32_t d[10] = {R32U, 1, 0x1688}; uint64_t f = first; memcpy(d + 4, &f, 8); d[6] = n; w_ID3D12Device_CreateShaderResourceView(0, b, (void *)d, to); }
static void frame(void) { @autoreleasepool { exhume(); park12(); sweep_parts(); } }
static uint32_t shader(uint32_t i) { @autoreleasepool { w_ID3D12GraphicsCommandList_Reset(list, 0, 0); id<MTLComputeCommandEncoder> e = [list->cb computeCommandEncoder]; [e setComputePipelineState:look]; [e setBuffer:heap->buf offset:24 * i atIndex:0]; [e setBuffer:seen offset:0 atIndex:1]; [e useResource:buf->buf usage:MTLResourceUsageRead]; [e dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)]; [e endEncoding];
    w_ID3D12GraphicsCommandList_Close(list); id<MTLCommandBuffer> c = [list->cb retain]; w_ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &list); [c waitUntilCompleted]; assert(c.status == MTLCommandBufferStatusCompleted); [c release]; return *(uint32_t *)seen.contents; } }

int main(void) { @autoreleasepool {
    init(); if (!g_dev) { puts("no GPU"); return 0; } init12(); uint32_t qd[4] = {0}, hd[4] = {0, 4096, 1}, cd[4] = {0, 4096, 0}; w_ID3D12Device_CreateCommandQueue(0, qd, 0, &queue); w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &list); w_ID3D12Device_CreateDescriptorHeap(0, hd, 0, &heap); w_ID3D12Device_CreateDescriptorHeap(0, cd, 0, &cpu);
    uint8_t d[56] = {0}; uint32_t up[5] = {2}; uint64_t n = 4 * WORDS; d[0] = 1; memcpy(d + 16, &n, 8); d[24] = d[28] = d[30] = d[36] = d[44] = 1; assert(!w_ID3D12Device_CreateCommittedResource(0, up, 0, d, 0, 0, 0, &buf)); for (uint32_t i = 0; i < WORDS; i++) ((uint32_t *)buf->buf.contents)[i] = i * 7 + 1; seen = [g_dev newBufferWithLength:16 options:0]; NSError *er = nil;
    id<MTLLibrary> l = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; struct S { ulong a; texture_buffer<uint> t; ulong c; }; kernel void look(device S &s [[buffer(0)]], device uint &o [[buffer(1)]]) { o = s.t.read(uint(s.c >> 32 & 0xff)).x; }" options:nil error:&er]; if (!l) NSLog(@"%@", er); look = [g_dev newComputePipelineStateWithFunction:[l newFunctionWithName:@"look"] error:&er]; assert(look);

    /* the same part is one view, and one that stays in a table goes on working whatever else comes and goes */
    typed(buf, 12345, 100, cpu->slots + 4000); typed(buf, 12345, 100, cpu->slots + 4001); assert(g12partn == 1 && cpu->slots[4000].pk == cpu->slots[4001].pk && cpu->slots[4000].pk >> 31); w_ID3D12Device_CopyDescriptorsSimple(0, 1, heap->slots + 4000, cpu->slots + 4000, 0); typed(buf, 0, 1, cpu->slots + 4000); typed(buf, 0, 1, cpu->slots + 4001); assert(shader(4000) == 12345 * 7 + 1); puts("one ok");

    /* as a game does it: new parts in every frame, by way of a table the GPU does not see, for some seconds */
    double t = CACurrentMediaTime(); uint32_t made = 0, most = 0, k = 0; size_t was = blocks(); while (CACurrentMediaTime() - t < 6) { for (int i = 0; i < 100; i++, made++, k = (k + 1) % 2000) @autoreleasepool { uint32_t first = made * 61 % (WORDS - 300); typed(buf, first, 64 + made % 50, cpu->slots + k); w_ID3D12Device_CopyDescriptorsSimple(0, 1, heap->slots + k, cpu->slots + k, 0); if (!(made % 997)) assert(shader(k) == first * 7 + 1); } frame(); if (g12partn > most) most = g12partn; usleep(4000); }
    assert(shader(4000) == 12345 * 7 + 1); for (int i = 0; i < 4; i++) { frame(); sleep(1); } for (int i = 0; i < 200; i++) frame(); fprintf(stderr, "%u views made, at most %u at once, %u left, which 4002 descriptors name; %zd blocks more\n", made, most, g12partn, blocks() - was); assert(made > 20000 && g12partn < 2010 && g12partn > 1900); puts("many ok");

    /* a part that lies in a table still, and its buffer goes; and tables that go */
    t12 *b2 = 0; assert(!w_ID3D12Device_CreateCommittedResource(0, up, 0, d, 0, 0, 0, &b2)); typed(b2, 5000, 10, cpu->slots + 3000); w_ID3D12Device_CopyDescriptorsSimple(0, 1, heap->slots + 3000, cpu->slots + 3000, 0); uint32_t pk = cpu->slots[3000].pk; assert(part_of(pk)->used == 2); t_release(b2); assert(!part_of(pk)->tex && part_of(pk)->used == 2); typed(buf, 1, 1, cpu->slots + 3000); typed(buf, 1, 1, heap->slots + 3000); assert(!part_of(pk)->used);
    t_release(heap); t_release(cpu); for (int i = 0; i < 4; i++) { frame(); sleep(1); } for (int i = 0; i < 200; i++) frame(); assert(!g12partn && !buf->parts); puts("gone ok");

    /* a heap of a million descriptors takes what is used of it, whoever is first there, and one that shaders do not see stays apart */
    uint32_t md[4] = {0, 1000000, 1}, sd[4] = {0, 64, 0}; t12 *many = 0, *few = 0; w_ID3D12Device_CreateDescriptorHeap(0, md, 0, &many); w_ID3D12Device_CreateDescriptorHeap(0, sd, 0, &few); typed(buf, 777, 5, few->slots); assert(few->slots[0].gpu == SLOT_CPU && !few->slots[0].gva);
    uint64_t *at = (uint64_t *)many->buf.contents, va = many->buf.gpuAddress; dispatch_apply(8, dispatch_get_global_queue(0, 0), ^(size_t w) { for (uint32_t i = 0; i < 20000; i++) { if (w & 1) { place_slot(many->slots + i); assert(many->slots[i].gva == va + 24 * i); } else if (i % 4 == w / 2) w_ID3D12Device_CopyDescriptorsSimple(0, 1, many->slots + i, few->slots, 0); } });
    for (uint32_t i = 0; i < 20000; i++) assert(many->slots[i].gpu == at + 3 * i && many->slots[i].gva == va + 24 * i && !memcmp(at + 3 * i, few->slots[0].e, 24)); int pages = 80000000 / getpagesize(), here = 0; char *in = malloc(pages); mincore((void *)(((uintptr_t)many->slots + getpagesize() - 1) & -getpagesize()), (size_t)(pages - 1) * getpagesize(), in); for (int i = 0; i < pages - 1; i++) here += in[i] & 1; fprintf(stderr, "%d of %d pages of a large heap are in use\n", here, pages); assert(here < pages / 20); t_release(many); t_release(few); assert(!g12nseen); puts("large ok");

    /* a thread that never frees what it was handed by mistake */
    __block size_t more = 0; NSThread *th = [[NSThread alloc] initWithBlock:^{ uint64_t v[4]; w_IDXGIAdapter3_QueryVideoMemoryInfo(0, 0, 0, v); size_t a = blocks(); for (int i = 0; i < 5000; i++) w_IDXGIAdapter3_QueryVideoMemoryInfo(0, 0, 0, v); more = blocks() - a + 1; }]; [th start]; while (!more) usleep(1000); assert(more < 500); puts("asked ok"); return 0; } }
