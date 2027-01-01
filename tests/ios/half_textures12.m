// Direct3D 12 textures that are kept without their largest level (half12 in w64/d3d12.h). argv[1]: the rule is off.
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
enum { W = 2048, H = 1024, MIPS = 12, SLICES = 2 };
static t12 *list, *queue, *up, *down;
static t12 *res(uint32_t heap, uint32_t dim, uint64_t w, uint32_t h, uint32_t arr, uint32_t mips, uint32_t fmt, uint32_t flags) { uint8_t d[56] = {0}; uint32_t k[5] = {heap}; t12 *o = 0; memcpy(d, &dim, 4); memcpy(d + 16, &w, 8); memcpy(d + 24, &h, 4);
    *(uint16_t *)(d + 28) = arr; *(uint16_t *)(d + 30) = mips; memcpy(d + 32, &fmt, 4); d[36] = 1; d[44] = dim == 1; memcpy(d + 48, &flags, 4); assert(!w_ID3D12Device_CreateCommittedResource(0, k, 0, d, 0, 0, 0, &o) && o); return o; }
static void begin(void) { w_ID3D12GraphicsCommandList_Reset(list, 0, 0); }
static void run(void) { w_ID3D12GraphicsCommandList_Close(list); id<MTLCommandBuffer> c = [list->cb retain]; w_ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &list); [c waitUntilCompleted]; assert(!c.error); [c release]; }
/* one of its levels and a buffer, as the program knows them. Every texel of a BC1 level has the colour `code` */
static void spot(uint8_t *T, uint8_t *B, t12 *t, uint32_t sub, t12 *b) { uint64_t n; memset(T, 0, 48); memset(B, 0, 48); memcpy(T, &t, 8); memcpy(T + 16, &sub, 4); memcpy(B, &b, 8); B[8] = 1; w_ID3D12Device_GetCopyableFootprints(0, t->desc, sub, 1, 0, B + 16, 0, 0, &n); assert(n <= b->buf.length); }
static uint16_t code(uint32_t sub) { return (uint16_t)(0x1081 * (sub + 1)); }
static void fill_level(t12 *t, uint32_t sub, uint16_t c) { uint8_t T[48], B[48]; uint64_t block = c | (uint32_t)c << 16; uint64_t *p = up->buf.contents; for (uint64_t i = 0; i < up->buf.length / 8; i++) p[i] = block; spot(T, B, t, sub, up); begin(); w_ID3D12GraphicsCommandList_CopyTextureRegion(list, T, 0, 0, 0, B, 0); run(); }
/* the first and the last block of the level. 0: nothing was copied out */
static uint16_t get(t12 *t, uint32_t sub) { uint8_t T[48], B[48]; memset(down->buf.contents, 0, down->buf.length); spot(T, B, t, sub, down); begin(); w_ID3D12GraphicsCommandList_CopyTextureRegion(list, B, 0, 0, 0, T, 0); run(); uint32_t w = *(uint32_t *)(B + 28), h = *(uint32_t *)(B + 32), pitch = *(uint32_t *)(B + 40);
    const uint16_t *a = down->buf.contents, *z = (const uint16_t *)((uint8_t *)down->buf.contents + (uint64_t)((h + 3) / 4 - 1) * pitch + ((w + 3) / 4 - 1) * 8); return *a == *z ? *a : 0xffff; }
static t12 *filled(void) { t12 *t = res(1, 3, W, H, SLICES, MIPS, 71, 0); for (uint32_t s = 0; s < MIPS * SLICES; s++) fill_level(t, s, code(s)); return t; }
/* what a shader gets from a view of the program: the colour of level `lod` of it, and how many levels it has */
static id<MTLComputePipelineState> look; static t12 *heap;
static uint16_t shader(t12 *t, uint32_t first, uint32_t levels, uint32_t slice, float clamp, float lod, uint32_t *has, uint32_t *wide) { uint32_t d[10] = {71, 5, 0x1688, 0, first, levels, slice, 1}; memcpy(d + 9, &clamp, 4); w_ID3D12Device_CreateShaderResourceView(0, t, (const uint8_t *)d, heap->slots);
    id<MTLBuffer> o = [g_dev newBufferWithLength:16 options:0]; begin(); id<MTLComputeCommandEncoder> e = [list->cb computeCommandEncoder]; [e setComputePipelineState:look]; [e setBuffer:heap->buf offset:0 atIndex:0]; [e setBuffer:o offset:0 atIndex:1]; [e setBytes:&lod length:4 atIndex:2]; [e useResource:heap->slots->tex usage:MTLResourceUsageRead]; [e dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)]; [e endEncoding]; run();
    const uint32_t *r = o.contents; uint32_t c = r[0]; if (has) *has = r[1]; if (wide) *wide = r[2]; [o release]; return (uint16_t)c; }

int main(int argc, char **argv) { @autoreleasepool { init(); if (!g_dev) { puts("no GPU"); return 0; } init12(); uint32_t skip = argc > 1 ? 0 : 1;
    uint32_t qd[4] = {0}, hd[4] = {0, 16, 1}; w_ID3D12Device_CreateCommandQueue(0, qd, 0, &queue); w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &list); w_ID3D12GraphicsCommandList_Close(list); w_ID3D12Device_CreateDescriptorHeap(0, hd, 0, &heap); up = res(2, 1, 2 << 20, 1, 1, 1, 0, 0); down = res(3, 1, 2 << 20, 1, 1, 1, 0, 0); NSError *er = nil;
    id<MTLLibrary> l = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; struct S { ulong a; texture2d_array<float> t; float least; }; kernel void look(device S &s [[buffer(0)]], device uint *o [[buffer(1)]], constant float &lod [[buffer(2)]]) { constexpr sampler p(mip_filter::nearest); float4 c = s.t.sample(p, float2(.9, .9), 0, level(max(lod, s.least))); o[0] = uint(round(c.x * 31)) << 11 | uint(round(c.y * 63)) << 5 | uint(round(c.z * 31)); o[1] = s.t.get_num_mip_levels(); o[2] = s.t.get_width(); }" options:nil error:&er]; if (!l) NSLog(@"%@", er); look = [g_dev newComputePipelineStateWithFunction:[l newFunctionWithName:@"look"] error:&er]; assert(look);

    /* a quarter of the memory, and the program sees the texture that it made */
    t12 *t = filled(); uint8_t d[56]; w_ID3D12Resource_GetDesc(t, d); assert(*(uint64_t *)(d + 16) == W && *(uint32_t *)(d + 24) == H && *(uint16_t *)(d + 30) == MIPS);
    assert(t->skip == skip && t->tex.width == W >> skip && t->tex.height == H >> skip && t->tex.mipmapLevelCount == MIPS - skip && t->tex.arrayLength == SLICES); puts("made ok");
    /* each level went where it belongs, in every slice, and the largest is left out */
    for (uint32_t s = 0; s < MIPS * SLICES; s++) assert(get(t, s) == (s % MIPS < skip ? 0 : code(s))); puts("levels ok");
    /* shaders: the whole texture, a part of its levels, one level alone, only the one that is not kept, and no closer than a level */
    uint32_t n, w; for (uint32_t s = 0; s < SLICES; s++) { uint32_t b = s * MIPS;
        assert(shader(t, 0, ~0u, s, 0, 0, &n, &w) == code(b + skip) && n == MIPS - skip && w == W >> skip); assert(shader(t, 0, ~0u, s, 0, 5 - skip, &n, 0) == code(b + 5));
        assert(shader(t, 2, 4, s, 0, 0, &n, &w) == code(b + 2) && n == 4 && w == W >> 2); assert(shader(t, 2, 4, s, 0, 9, 0, 0) == code(b + 5)); assert(shader(t, 1, 1, s, 0, 0, &n, 0) == code(b + 1) && n == 1);
        assert(shader(t, 0, 1, s, 0, 0, &n, 0) == code(b + skip) && n == 1); assert(shader(t, 0, ~0u, s, 3, 0, 0, 0) == code(b + 3)); } puts("shaders ok");
    /* copies: of all of it, of one level between slices and textures, and with a smaller one whose levels are one further on, as a game that streams its textures makes them */
    t12 *u = res(1, 3, W, H, SLICES, MIPS, 71, 0), *v = res(1, 3, W / 2, H / 2, 1, MIPS - 1, 71, 0), *x = res(1, 3, W / 4, H / 4, 1, MIPS - 2, 71, 0); assert(u->skip == skip && v->skip == skip && !x->skip);
    begin(); w_ID3D12GraphicsCommandList_CopyResource(list, u, t); run(); for (uint32_t s = 0; s < MIPS * SLICES; s++) assert(get(u, s) == (s % MIPS < skip ? 0 : code(s)));
    begin(); for (uint32_t m = 0; m < MIPS - 1; m++) { uint8_t D[48] = {0}, S[48] = {0}; uint32_t f = m + 1; memcpy(D, &v, 8); memcpy(D + 16, &m, 4); memcpy(S, &t, 8); memcpy(S + 16, &f, 4); w_ID3D12GraphicsCommandList_CopyTextureRegion(list, D, 0, 0, 0, S, 0); } run();
    begin(); for (uint32_t m = 0; m < MIPS - 2; m++) { uint8_t D[48] = {0}, S[48] = {0}; uint32_t f = m + 1; memcpy(D, &x, 8); memcpy(D + 16, &m, 4); memcpy(S, &v, 8); memcpy(S + 16, &f, 4); w_ID3D12GraphicsCommandList_CopyTextureRegion(list, D, 0, 0, 0, S, 0); } run();
    for (uint32_t m = skip; m < MIPS - 1; m++) assert(get(v, m) == code(m + 1)); for (uint32_t m = 0; m < MIPS - 2; m++) assert(get(x, m) == code(m + 2));
    begin(); for (uint32_t m = 0; m < MIPS - 2; m++) { uint8_t D[48] = {0}, S[48] = {0}; uint32_t to = m + 2 + MIPS; memcpy(D, &u, 8); memcpy(D + 16, &to, 4); memcpy(S, &x, 8); memcpy(S + 16, &m, 4); w_ID3D12GraphicsCommandList_CopyTextureRegion(list, D, 0, 0, 0, S, 0); } run(); for (uint32_t m = 2; m < MIPS; m++) assert(get(u, m + MIPS) == code(m));
    /* one of the two is kept whole, because its memory is not the GPU's own or something draws into it */
    t12 *y = res(1, 3, W, H, SLICES, MIPS, 71, 8); assert(!y->skip); begin(); w_ID3D12GraphicsCommandList_CopyResource(list, y, t); run(); for (uint32_t s = 0; s < MIPS * SLICES; s++) if (s % MIPS) assert(get(y, s) == code(s)); puts("copies ok");
    /* these stay as they are */
    static const struct { uint32_t w, h, mips, fmt, flags; } whole[] = {{W, H, MIPS, 28, 0}, {512, 512, 10, 71, 0}, {W, H, 1, 71, 0}, {W, 8, MIPS, 71, 0}, {W, H, MIPS, 28, 1}};
    for (int i = 0; i < 5; i++) { t12 *o = res(1, 3, whole[i].w, whole[i].h, 1, whole[i].mips, whole[i].fmt, whole[i].flags); assert(!o->skip && o->tex.width == whole[i].w && o->tex.mipmapLevelCount == whole[i].mips); t_release(o); } puts("others ok"); return 0; } }
