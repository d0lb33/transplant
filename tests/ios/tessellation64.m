// Tessellated draws on Metal's tessellator (w64/d3d11_tess.h), and buffers that shaders append to. test_tessellation64.py makes the shaders.
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; } void w64_memory_now(uint64_t *a, uint64_t *b, uint64_t *c) { if (b) *b = 1ull << 33; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
#define CTX(n, ...) w_ID3D11DeviceContext_##n(0, ##__VA_ARGS__)
#define DEV(n, ...) w_ID3D11Device_##n(0, ##__VA_ARGS__)
enum { N = 64 };
static int bad, lines; static const char *dir; static float seen[3][N][N][4];
static NSData *code(const char *n) { NSData *d = [NSData dataWithContentsOfFile:[NSString stringWithFormat:@"%s/%s.dxbc", dir, n]]; assert(d); return [d retain]; }
static obj *buf(uint32_t bind, uint32_t misc, uint32_t stride, const void *v, uint32_t n) { obj *o = 0; uint32_t d[6] = {n, 0, bind, 0, misc, stride}; uint64_t i[2] = {(uint64_t)v}; assert(!DEV(CreateBuffer, d, v ? (void **)i : 0, &o) && o); return o; }
static void look(obj *t, int k) { obj *s = 0; assert(!mktex(2, N, N, 1, 1, 1, 2, 1, 3, 0, 0x20000, 0, 0, &s)); CTX(CopyResource, s, t); uint64_t m[2]; assert(!CTX(Map, s, 0, 1, 0, m)); for (int y = 0; y < N; y++) memcpy(seen[k][y], (char *)m[0] + y * (uint32_t)m[1], N * 16); c_release(s); }
static void is(const char *what, float got, float want) { if (fabsf(got - want) > .004f) { bad++; if (lines++ < 2) printf("%s: %g, not %g\n", what, got, want); } }
static obj *rt[3], *view_[3];
static void clear(void) { static const float none[4] = {9, 9, 9, 9}; for (int i = 0; i < 3; i++) CTX(ClearRenderTargetView, view_[i], none); }
/* the picture: squares of half the target's width, the colour goes from 0 to 1 across and up, and the numbers of the patches */
static void check(const char *how, int quad, int squares, int blank) { char w[96]; lines = 0; for (int i = 0; i < 3; i++) look(rt[i], i);
    for (int y = 1; y < N; y += 5) for (int x = 1; x < N; x += 3) { int sq = x / (N / 2); float fx = (x + .5f - sq * N / 2) / (N / 2), fy = 1 - (y + .5f) / N; if (fabsf(fx - fy) < .06f) continue;      /* not on the diagonal */
        float *c = seen[0][y][x], *p = seen[1][y][x], *u = seen[2][y][x]; snprintf(w, sizeof w, "%s, %d %d", how, x, y); if (blank || sq >= squares) { is(w, c[0], 9); continue; }
        is(w, c[0], fx); is(w, c[1], fy); is(w, c[2], 1); for (int i = 0; i < 4; i++) is(w, p[i], (float[]){1, 2, 3, 6}[i]);      /* what the fork and join phases made */
        is(w, u[0], quad ? 0 : fx > fy); if (quad) is(w, u[1], fx), is(w, u[2], 1 - fy); } }
int main(int argc, char **argv) { @autoreleasepool {
    dir = argv[1]; init(); if (!g_dev) { puts("no GPU"); return 0; } if (getenv("NO_LIBRARY")) { [g_lib release]; g_lib = nil; [g_bind release]; g_bind = [NSMutableDictionary new]; } else assert(g_lib && g_bind);      /* without it every shader is made here */
    for (int i = 0; i < 3; i++) { assert(!mktex(2, N, N, 1, 1, 1, 2, 1, 0, 0x28, 0, 0, 0, &rt[i])); uint32_t d[5] = {2, 4}; assert(!DEV(CreateRenderTargetView, rt[i], d, &view_[i])); }
    CTX(OMSetRenderTargets, 3, view_, 0); float vp[6] = {0, 0, N, N, 0, 1}; CTX(RSSetViewports, 1, vp);
    /* a corner is a place and a colour in four bytes. Unused ones come first, for the base vertex. */
    struct { float p[3]; uint8_t c[4]; } v[8] = {{{0}}, {{0}}, {{0}}, {{0}}, {{-1, -1, 0}, {0, 0, 255, 255}}, {{-1, 1, 0}, {0, 255, 255, 255}}, {{0, 1, 0}, {255, 255, 255, 255}}, {{0, -1, 0}, {255, 0, 255, 255}}};
    uint32_t stride = 16, zero = 0; obj *vb = buf(1, 0, 0, v, sizeof v); CTX(IASetVertexBuffers, 0, 1, &vb, &stride, &zero);
    static const uint16_t cut[2][8] = {{9, 9, 0, 1, 2, 0, 2, 3}, {9, 9, 1, 2, 0, 3}}; static const uint32_t cut32[2][8] = {{9, 9, 0, 1, 2, 0, 2, 3}, {9, 9, 1, 2, 0, 3}};
    float cv[8] = {0, 0, 0, 0, 1, 0, 0, 0}, ch[4] = {5, 7, 0, 0}, none[4] = {0}; obj *bv = buf(4, 0, 0, cv, 32), *bh = buf(4, 0, 0, ch, 16), *b0 = buf(4, 0, 0, none, 16);
    uint8_t el[2][32] = {{0}}; const char *names[2] = {"POSITION", "TEXCOORD"}; for (int i = 0; i < 2; i++) { memcpy(el[i], &names[i], 8); memcpy(el[i] + 8, (uint32_t[]){0, i ? 28 : 6, 0, i ? 12 : 0, 0, 0}, 24); } obj *il = 0; DEV(CreateInputLayout, (void *)el, 2, 0, 0, &il); assert(il); CTX(IASetInputLayout, il);
    for (int quad = 0; quad < 2; quad++) for (int points = 0; points < 2; points++) {
        obj *vs = 0, *hs = 0, *ds = 0, *ps = 0; char how[64]; NSData *c[4]; const char *kinds[4] = {"vs", "hs", "ds", "ps"}; for (int i = 0; i < 4; i++) { snprintf(how, sizeof how, "%s%d%d", kinds[i], quad, points); c[i] = code(how); }
        DEV(CreateVertexShader, c[0].bytes, c[0].length, 0, &vs); DEV(CreateHullShader, c[1].bytes, c[1].length, 0, &hs); DEV(CreateDomainShader, c[2].bytes, c[2].length, 0, &ds); DEV(CreatePixelShader, c[3].bytes, c[3].length, 0, &ps); need(hs); need(ds); need(ps); assert(hs->fn && ds->fn && ps->fn);
        CTX(VSSetShader, vs, 0, 0); CTX(HSSetShader, hs, 0, 0); CTX(DSSetShader, ds, 0, 0); CTX(PSSetShader, ps, 0, 0); CTX(VSSetConstantBuffers, 0, 1, &bv); CTX(HSSetConstantBuffers, 0, 1, &bh);
        int n = quad ? 4 : 6; CTX(IASetPrimitiveTopology, quad ? 36 : 35); obj *ib = buf(2, 0, 0, cut[quad], 16), *ib32 = buf(2, 0, 0, cut32[quad], 32);
        /* a list without indices: its corners in order */
        char flat[16 * 7]; memset(flat, 0, sizeof flat); for (int i = 0; i < n; i++) memcpy(flat + 16 * (i + 1), &v[4 + cut[quad][2 + i]], 16); obj *fb = buf(1, 0, 0, flat, sizeof flat);
#define SAY(t) (snprintf(how, sizeof how, "%s, %s, %s", quad ? "quads" : "triangles", points ? "own points" : "passed points", t), how)
        clear(); CTX(IASetIndexBuffer, ib, 57, 0); CTX(DrawIndexedInstanced, n, 2, 2, 4, 7); check(SAY("indexed"), quad, 2, 0);
        clear(); CTX(IASetIndexBuffer, ib, 57, 2); CTX(DrawIndexed, n, 1, 4); check(SAY("indices at an odd place"), quad, 1, 0);
        clear(); CTX(IASetIndexBuffer, ib32, 42, 4); CTX(DrawIndexed, n, 1, 4); check(SAY("large indices"), quad, 1, 0);
        uint32_t ai[8] = {77, n, 2, 2, 4, 3}, an[8] = {77, n, 2, 1, 3}, no[5] = {n, 0, 2, 4, 0}; obj *bi = buf(0x80, 0x10, 0, ai, 32), *bn = buf(0x80, 0x10, 0, an, 32), *b_ = buf(0x80, 0x10, 0, no, 20);
        clear(); CTX(IASetIndexBuffer, ib, 57, 0); CTX(DrawIndexedInstancedIndirect, bi, 4); check(SAY("counts in a buffer"), quad, 2, 0); clear(); CTX(DrawIndexedInstancedIndirect, b_, 0); check(SAY("no instances"), quad, 0, 1);
        CTX(IASetVertexBuffers, 0, 1, &fb, &stride, &zero); clear(); CTX(DrawInstanced, n, 2, 1, 0); check(SAY("without indices"), quad, 2, 0); clear(); CTX(DrawInstancedIndirect, bn, 4); check(SAY("without indices, counts in a buffer"), quad, 2, 0);
        /* Direct3D keeps what goes clockwise and drops the back, as here without a state; the other way round nothing is left */
        uint32_t rd[10] = {3, 2, 0, 0, 0, 0, 1}; obj *front = 0; DEV(CreateRasterizerState, rd, &front); clear(); CTX(RSSetState, front); CTX(DrawInstanced, n, 1, 1, 0); check(SAY("only backs"), quad, 0, 1); CTX(RSSetState, 0);
        clear(); CTX(HSSetConstantBuffers, 0, 1, &b0); CTX(DrawInstanced, n, 1, 1, 0); check(SAY("factors of 0"), quad, 0, 1);
        CTX(HSSetConstantBuffers, 0, 1, &bh); clear(); CTX(HSSetShader, 0, 0, 0); CTX(DSSetShader, 0, 0, 0); CTX(IASetVertexBuffers, 0, 1, &vb, &stride, &zero); }
    if (!bad) puts("draws ok");

    /* 16 threads append their numbers behind the three that are there, and 8 take the last ones off again */
    int was = bad; obj *add = 0, *take = 0, *data = buf(0x88, 0x40, 4, 0, 256), *u = 0, *total = buf(0, 0, 0, 0, 16), *s = 0; NSData *a = code("append"), *t = code("consume"); DEV(CreateComputeShader, a.bytes, a.length, 0, &add); DEV(CreateComputeShader, t.bytes, t.length, 0, &take); need(add); need(take); assert(kernel(add) && kernel(take));
    uint32_t ud[5] = {0, 1, 0, 64, 2}, count = 3, keep = ~0u; assert(!DEV(CreateUnorderedAccessView, data, ud, &u)); CTX(CSSetShader, add, 0, 0); CTX(CSSetUnorderedAccessViews, 0, 1, &u, &count); CTX(Dispatch, 2, 1, 1); CTX(CopyStructureCount, total, 4, u);
    CTX(CSSetShader, take, 0, 0); CTX(CSSetUnorderedAccessViews, 0, 1, &u, &keep); CTX(Dispatch, 1, 1, 1); CTX(CopyStructureCount, total, 8, u);
    uint32_t sd[6] = {256, 3, 0, 0x20000}; assert(!DEV(CreateBuffer, sd, 0, &s)); CTX(CopyResource, s, data); uint64_t m[2]; assert(!CTX(Map, s, 0, 1, 0, m)); const uint32_t *p = (void *)m[0]; uint32_t got = 0, *n = total->buf.contents;
    for (int i = 0; i < 64; i++) { if (i < 3 || i > 18) is("beside the appended", p[i], 0); else if (i > 10) is("taken", p[i], 99); else got |= 1u << (p[i] - 1); } is("different numbers", __builtin_popcount(got), 8); is("the count", n[1], 19); is("the count after", n[2], 11);
    if (bad == was) puts("counters ok"); return bad != 0; } }
