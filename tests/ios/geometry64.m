// Direct3D 11 draws with a geometry shader that a build made for any vertex layout (tools/geometry.py, w64/d3d12.h merged12 and d11x).
// probe <folder of shaders> <file for the pictures> any|exact. test_geometry.py makes the shaders and compares the pictures of both.
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; } void w64_memory_now(uint64_t *a, uint64_t *b, uint64_t *c) { if (b) *b = 1ull << 33; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
#define CTX(n, ...) w_ID3D11DeviceContext_##n(0, ##__VA_ARGS__)
#define DEV(n, ...) w_ID3D11Device_##n(0, ##__VA_ARGS__)
enum { N = 32 };
static const char *dir; static NSData *code(const char *n) { NSData *d = [NSData dataWithContentsOfFile:[NSString stringWithFormat:@"%s/%s.dxbc", dir, n]]; assert(d); return [d retain]; }
static obj *buf(uint32_t bind, const void *v, uint32_t n) { obj *o = 0; uint32_t d[6] = {n, 0, bind}; uint64_t i[2] = {(uint64_t)v}; assert(!DEV(CreateBuffer, d, (void **)i, &o) && o); return o; }
int main(int argc, char **argv) { @autoreleasepool {
    dir = argv[1]; int any = !strcmp(argv[3], "any"), n = 0; init(); if (!g_dev) { puts("no GPU"); return 0; } FILE *out = fopen(argv[2], "wb");
    obj *rt = 0, *view = 0; assert(!mktex(2, N, N, 1, 1, 1, 2, 1, 0, 0x28, 0, 0, 0, &rt)); uint32_t rd[5] = {2, 4}; assert(!DEV(CreateRenderTargetView, rt, rd, &view)); CTX(OMSetRenderTargets, 1, &view, 0); float vp[6] = {0, 0, N, N, 0, 1}; CTX(RSSetViewports, 1, vp);
    uint8_t b[4000]; for (int i = 0; i < 4000; i++) b[i] = (uint8_t)(i * 73 + (i >> 3) * 11 + 5); for (int i = 0; i < 40; i++) { float p[2] = {(i % 6) / 3.f - 1, (i / 6) / 3.f - 1}; memcpy(b + 4 + 36 * i, p, 8); }
    float shift[16]; for (int i = 0; i < 8; i++) shift[2 * i] = i * .05f, shift[2 * i + 1] = i * .11f; uint16_t x16[41]; uint32_t x32[41]; for (int i = 0; i < 40; i++) x16[i + 1] = x32[i + 1] = (i * 7) % 36;
    float cv[4] = {.25f, .5f, 2, 1}, cg[4] = {.3f, .26f, 0, 0}; obj *vb[6] = {buf(1, b, 4000)}, *i16 = buf(2, x16, sizeof x16), *i32 = buf(2, x32, sizeof x32), *bv = buf(4, cv, 16), *bg = buf(4, cg, 16); vb[5] = buf(1, shift, 64); uint32_t st[6] = {36, 0, 0, 0, 0, 8}, of[6] = {4}; CTX(IASetVertexBuffers, 0, 6, vb, st, of);
    obj *gs = 0, *ps = 0; NSData *g = code("gs"), *p = code("ps"); DEV(CreateGeometryShader, g.bytes, g.length, 0, &gs); DEV(CreatePixelShader, p.bytes, p.length, 0, &ps); assert(gs && ps); CTX(GSSetShader, gs, 0, 0); CTX(PSSetShader, ps, 0, 0); CTX(VSSetConstantBuffers, 0, 1, &bv); CTX(GSSetConstantBuffers, 0, 1, &bg); CTX(IASetPrimitiveTopology, 1);
    uint32_t rs[10] = {3, 1, 0, 0, 0, 0, 1}; obj *both = 0; DEV(CreateRasterizerState, rs, &both); CTX(RSSetState, both);      /* the triangles show their backs */
    static const uint8_t F[] = {2, 6, 16, 41, 10, 11, 13, 34, 28, 87, 49, 24, 0, 3, 42, 36, 30, 25, 0, 38, 32, 0}; const char *kinds[3] = {"vsf", "vsu", "vsi"}; int kind = 0;
    for (size_t i = 0; i < sizeof F; i++) { if (!F[i]) { kind++; continue; } NSData *v = code(kinds[kind]); obj *vs = 0, *il = 0; DEV(CreateVertexShader, v.bytes, v.length, 0, &vs); assert(vs); CTX(VSSetShader, vs, 0, 0);
        uint8_t el[3][32] = {{0}}; const char *names[3] = {"POSITION", "VALUE", "SHIFT"}; uint32_t at = 8 + 4 * (i % 3), w[3][6] = {{0, 16, 0, 0, 0, 0}, {0, F[i], 0, at, 0, 0}, {1, 16, 5, 0, 1, 2}}; for (int j = 0; j < 3; j++) { memcpy(el[j], &names[j], 8); memcpy(el[j] + 8, w[j], 24); } DEV(CreateInputLayout, (void *)el, 3, v.bytes, v.length, &il); assert(il); CTX(IASetInputLayout, il);
        for (uint32_t how = 0; how < 3; how++) { static const float none[4] = {9, 9, 9, 9}; if (how && i % 5) continue; CTX(ClearRenderTargetView, view, none);
            if (!how) CTX(DrawInstanced, 30, 3, 2, 1); else { CTX(IASetIndexBuffer, how == 2 ? i32 : i16, how == 2 ? 42 : 57, how == 2 ? 4 : 2); CTX(DrawIndexedInstanced, 20, 2, 3, 2, 0); }
            t12 *o = d11pso(); if (!o || !o->P->ok || !o->P->vx || o->P->any != any) { printf("format %d: ready %d, any %d\n", F[i], o && o->P->ok, o ? o->P->any : 0); return 1; } if (!o->P->gsm) { puts("not a mesh shader"); return 1; }
            obj *s = 0; assert(!mktex(2, N, N, 1, 1, 1, 2, 1, 3, 0, 0x20000, 0, 0, &s)); CTX(CopyResource, s, rt); uint64_t m[2]; assert(!CTX(Map, s, 0, 1, 0, m)); uint32_t tag[2] = {F[i], how}; fwrite(tag, 8, 1, out); for (int y = 0; y < N; y++) fwrite((char *)m[0] + y * (uint32_t)m[1], 16, N, out); c_release(s); n++; } }
    fclose(out); printf("%d pictures\n", n); return 0; } }
