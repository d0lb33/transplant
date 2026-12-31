// A copy between Direct3D 12 textures of two formats copies their bits (w64/d3d12.h, thru12).
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
enum { N = 64, STEP = 1 << 16, SPACE = 32 * STEP };
static t12 *list, *queue, *up, *down;
static t12 *made(uint32_t heap, uint32_t dim, uint64_t w, uint32_t h, uint32_t layers, uint32_t mips, uint32_t fmt, uint32_t flags) { uint8_t d[56] = {0}; uint32_t p[5] = {heap}, f[] = {fmt, 1}; uint16_t z = layers, m = mips; d[0] = dim; memcpy(d + 16, &w, 8); memcpy(d + 24, &h, 4); memcpy(d + 28, &z, 2); memcpy(d + 30, &m, 2); memcpy(d + 32, f, 8); if (dim == 1) d[44] = 1; memcpy(d + 48, &flags, 4); t12 *o = 0; assert(!w_ID3D12Device_CreateCommittedResource(0, p, 0, d, 0, 0, 0, &o) && o); return o; }
static void image(uint8_t *b, t12 *t, uint32_t sub) { memset(b, 0, 48); memcpy(b, &t, 8); memcpy(b + 16, &sub, 4); }
static void rows(uint8_t *b, t12 *t, int k, uint32_t fmt, uint32_t w, uint32_t h, uint32_t row) { memset(b, 0, 48); memcpy(b, &t, 8); b[8] = 1; uint64_t at = (uint64_t)k * STEP; uint32_t f[] = {fmt, w, h, 1, row}; memcpy(b + 16, &at, 8); memcpy(b + 24, f, 20); }
static void run(void) { w_ID3D12GraphicsCommandList_Close(list); id<MTLCommandBuffer> c = [list->cb retain]; w_ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &list); [c waitUntilCompleted]; assert(!c.error); [c release]; w_ID3D12GraphicsCommandList_Reset(list, 0, 0); }

/* whole textures of 2 layers with 2 mips, and then a block of 16 by 16 texels from (16, 32) to (32, 16) */
static void pair(uint32_t from, uint32_t ff, uint32_t to, uint32_t tf, uint32_t bytes, uint32_t blk) { @autoreleasepool {
    t12 *s = made(1, 3, N, N, 2, 2, from, ff), *d = made(1, 3, N, N, 2, 2, to, tf), *part_of = made(1, 3, N, N, 1, 1, to, tf); uint8_t S[48], D[48]; uint32_t *q = up->buf.contents; int real = from == 40 || from == 41;
    for (uint32_t i = 0; i < 4 * STEP / 4; i++) { float x = (i % 4093) / 4096.f; if (real) memcpy(q + i, &x, 4); else q[i] = i * 2654435761u; } memset(down->buf.contents, 0x5a, SPACE);
    for (int k = 0; k < 4; k++) { uint32_t w = N >> (k & 1), row = w / blk * bytes; row = (row + 255) & ~255u; rows(S, up, k, from, w, w, row); image(D, s, k); w_ID3D12GraphicsCommandList_CopyTextureRegion(list, D, 0, 0, 0, S, 0); }
    w_ID3D12GraphicsCommandList_CopyResource(list, d, s); uint32_t box[] = {16, 32, 0, 32, 48, 1}; image(S, s, 0); image(D, part_of, 0); w_ID3D12GraphicsCommandList_CopyTextureRegion(list, D, 32, 16, 0, S, box);
    for (int k = 0; k < 5; k++) { uint32_t w = k == 4 ? N : N >> (k & 1), row = (w / blk * bytes + 255) & ~255u; image(S, k == 4 ? part_of : d, k == 4 ? 0 : k); rows(D, down, k, to, w, w, row); w_ID3D12GraphicsCommandList_CopyTextureRegion(list, D, 0, 0, 0, S, 0); } run();
    uint8_t *a = up->buf.contents, *b = down->buf.contents;
    for (int k = 0; k < 4; k++) { uint32_t w = N >> (k & 1), n = w / blk * bytes, row = (n + 255) & ~255u; for (uint32_t y = 0; y < w / blk; y++) if (memcmp(a + k * STEP + y * row, b + k * STEP + y * row, n)) { printf("%u to %u: other bits in part %d, row %u\n", from, to, k, y); exit(1); } }
    uint32_t row = (N / blk * bytes + 255) & ~255u; for (uint32_t y = 0; y < 16 / blk; y++) if (memcmp(a + (32 / blk + y) * row + 16 / blk * bytes, b + 4 * STEP + (16 / blk + y) * row + 32 / blk * bytes, 16 / blk * bytes)) { printf("%u to %u: other bits in the block, row %u\n", from, to, y); exit(1); }
    t_release(s); t_release(d); t_release(part_of); } }

int main(void) { @autoreleasepool {
    init(); if (!g_dev) { puts("no GPU"); return 0; } init12(); uint32_t qd[4] = {0}; w_ID3D12Device_CreateCommandQueue(0, qd, 0, &queue); w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &list); w_ID3D12GraphicsCommandList_Reset(list, 0, 0);
    up = made(2, 1, SPACE, 1, 1, 1, 0, 0); down = made(3, 1, SPACE, 1, 1, 1, 0, 0);
    assert(alike12(MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGBA8Unorm_sRGB) && !alike12(MTLPixelFormatRGBA8Snorm, MTLPixelFormatRGBA8Uint) && !alike12(MTLPixelFormatR32Uint, MTLPixelFormatR32Sint));
    static const uint32_t k[][6] = {{28, 1, 30, 1, 4, 1}, {31, 0, 30, 0, 4, 1}, {28, 0, 29, 0, 4, 1}, {27, 1, 30, 1, 4, 1}, {42, 0, 41, 1, 4, 1}, {42, 4, 43, 4, 4, 1}, {40, 2, 41, 1, 4, 1}, {41, 0, 40, 2, 4, 1}, {10, 1, 12, 0, 8, 1}, {71, 0, 72, 0, 8, 4}, {98, 0, 83, 0, 16, 4}};
    for (int i = 0; i < sizeof k / sizeof *k; i++) if (k[i][5] == 1 || g_dev.supportsBCTextureCompression) pair(k[i][0], k[i][1], k[i][2], k[i][3], k[i][4], k[i][5]);
    puts("copies ok"); return 0; } }
