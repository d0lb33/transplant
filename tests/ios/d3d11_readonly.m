// A read-only depth-stencil view keeps its buffer as it is, so a shader may read the depth its own draw is tested against (w64/d3d11.m).
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
#define CTX(n, ...) w_ID3D11DeviceContext_##n(0, __VA_ARGS__)
enum { N = 512, R32F = 41 };      /* many tiles of any Apple GPU */
static id<MTLLibrary> lib; static int bad;
static obj *tex(uint32_t fmt, uint32_t usage, uint32_t bind) { obj *o = 0; assert(!mktex(2, N, N, 1, 1, 1, fmt, 1, usage, bind, usage == 3 ? 0x30000 : 0, 0, 0, &o) && o); return o; }
static obj *shader(const char *iface, const char *name, int reads) { obj *o = mk(K_SH, iface, "ID3D11DeviceChild"); strcpy(o->name, name); o->fn = [lib newFunctionWithName:@(name)]; assert(o->fn);
    o->bi = [@{@"attr": @[], @"cb": @[], @"srv": reads ? @[@[@0, @0, @"tex", @3, @"float", @NO]] : @[], @"uav": @[], @"samp": @[], @"lens": @-1} retain]; return o; }
static obj *dsview(obj *t, uint32_t fmt, uint32_t flags) { uint32_t d[6] = {fmt, 3, flags}, got[6]; obj *v = 0; assert(!w_ID3D11Device_CreateDepthStencilView(0, t, d, &v)); w_ID3D11DepthStencilView_GetDesc(v, got); if (got[2] != flags) bad++, printf("the view says flags %u, not %u\n", got[2], flags); return v; }
static obj *state(uint32_t write, uint32_t cmp, uint32_t stencil, uint32_t scmp) { uint32_t d[13] = {1, write, cmp, stencil, 0xffff, 1, 1, stencil ? 3 : 1, scmp, 1, 1, stencil ? 3 : 1, scmp}; obj *o = 0; assert(!w_ID3D11Device_CreateDepthStencilState(0, d, &o)); return o; }
/* what a pixel should hold: another value in every one of 64 bands, or the same everywhere */
static float bands(int x, int y) { return .25f + (float)((x / 8 + y / 8) % 64) / 128; }
static void check(obj *t, const char *what, float same) { obj *s = tex(R32F, 3, 0); CTX(CopySubresourceRegion, s, 0, 0, 0, 0, t, 0, 0); uint64_t m[2]; assert(!CTX(Map, s, 0, 1, 0, m)); int n = 0; float first = 0;
    for (int y = 0; y < N; y++) for (int x = 0; x < N; x++) { float v = ((float *)((char *)m[0] + y * (uint32_t)m[1]))[x], w = same < 0 ? bands(x, y) : same; if (fabsf(v - w) > 1e-4f && !n++) first = v; }
    if (n) bad++, printf("%s: %d of %d pixels wrong, the first is %g\n", what, n, N * N, first); c_release(s); }
int main(void) { @autoreleasepool {
    g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; }
    g_q = [g_dev newCommandQueue]; g_vis = [g_dev newBufferWithLength:65536 options:MTLResourceStorageModeShared]; g_pso = [NSMutableDictionary new]; g_defsamp = [g_dev newSamplerStateWithDescriptor:[[MTLSamplerDescriptor new] autorelease]]; pipes_ahead();
    NSError *e = nil; lib = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; vertex float4 vs_near(uint i [[vertex_id]]) { return float4(i == 2 ? 3 : -1, i == 1 ? 3 : -1, .125, 1); }"
        "struct D { float c [[color(0)]]; float d [[depth(any)]]; }; fragment D ps_bed(float4 p [[position]]) { uint2 q = uint2(p.xy) / 8; float d = .25 + float((q.x + q.y) % 64) / 128; return {d, d}; }"
        "fragment float4 ps_read(float4 p [[position]], texture2d<float> t [[texture(0)]]) { return t.read(uint2(p.xy)).x; }"
        "fragment float4 ps_one() { return 1; }" options:nil error:&e]; if (!lib) { NSLog(@"%@", e); return 1; }
    obj *vs = shader("ID3D11VertexShader", "vs_near", 0), *bed = shader("ID3D11PixelShader", "ps_bed", 0), *reads = shader("ID3D11PixelShader", "ps_read", 1), *one = shader("ID3D11PixelShader", "ps_one", 0);
    obj *color = tex(R32F, 0, 0x28), *colorv = 0; uint32_t cd[5] = {R32F, 4}; assert(!w_ID3D11Device_CreateRenderTargetView(0, color, cd, &colorv));
    float vp[6] = {0, 0, N, N, 0, 1}, none[4] = {-1, 0, 0, 0}; CTX(RSSetViewports, 1, vp); CTX(IASetPrimitiveTopology, 4); CTX(VSSetShader, vs, 0, 0); obj *nil_ = 0;
    /* a depth buffer, and one with a stencil: the resource, its depth view and what a shader sees it as */
    static const uint32_t kinds[2][3] = {{39, 40, 41}, {44, 45, 46}};
    for (int k = 0; k < 2; k++) {
        const char *kind = k ? "with a stencil" : "depth only"; int was = bad; char what[96];
        obj *z = tex(kinds[k][0], 0, 0x48), *srv = 0, *rw = dsview(z, kinds[k][1], 0), *ro = dsview(z, kinds[k][1], k ? 3 : 1); uint32_t sd[6] = {kinds[k][2], 4, 0, 1}; assert(!w_ID3D11Device_CreateShaderResourceView(0, z, sd, &srv));
        obj *states[] = {0, state(1, 2, 0, 8)};
        for (int i = 0; i < 2; i++) {      /* no state at all also writes depth, and so does one that says it */
            CTX(PSSetShaderResources, 0, 1, &nil_); CTX(OMSetDepthStencilState, 0, 0); CTX(ClearDepthStencilView, rw, 3, 1, 0); CTX(OMSetRenderTargets, 1, &colorv, rw); CTX(PSSetShader, bed, 0, 0); CTX(Draw, 3, 0);
            /* water: in front of the bed, reads how deep the bed is, and would write its own depth */
            CTX(ClearRenderTargetView, colorv, none); CTX(OMSetRenderTargets, 1, &colorv, ro); CTX(OMSetDepthStencilState, states[i], 0); CTX(PSSetShaderResources, 0, 1, &srv); CTX(PSSetShader, reads, 0, 0); CTX(Draw, 3, 0); CTX(Draw, 3, 0);
            snprintf(what, sizeof what, "%s, state %d: the depth read in the pass", kind, i); check(color, what, -1);
            CTX(OMSetRenderTargets, 1, &colorv, nil_); CTX(Draw, 3, 0); snprintf(what, sizeof what, "%s, state %d: the depth left behind", kind, i); check(color, what, -1); }
        /* a clear that has not been done yet is in the buffer by the time a read-only pass reads it */
        CTX(ClearRenderTargetView, colorv, none); CTX(ClearDepthStencilView, rw, 1, .5f, 0); CTX(OMSetRenderTargets, 1, &colorv, ro); CTX(OMSetDepthStencilState, states[1], 0); CTX(Draw, 3, 0); snprintf(what, sizeof what, "%s: a clear just before", kind); check(color, what, .5f);
        /* a view that may write still does, with the same state object */
        CTX(PSSetShaderResources, 0, 1, &nil_); CTX(PSSetShader, one, 0, 0); CTX(OMSetRenderTargets, 1, &colorv, rw); CTX(Draw, 3, 0); CTX(OMSetRenderTargets, 1, &colorv, nil_); CTX(PSSetShaderResources, 0, 1, &srv); CTX(PSSetShader, reads, 0, 0); CTX(Draw, 3, 0);
        snprintf(what, sizeof what, "%s: written through the other view", kind); check(color, what, .125f);
        if (bad == was) printf("%s ok\n", kind);
        if (!k) continue;
        /* each half is protected on its own: draw 1 replaces the stencil with 7 through the view, draw 2 shows where it is 7 */
        obj *put = state(1, 8, 1, 8), *is7 = state(0, 8, 1, 3); static const float left[4] = {7, 7, 0, 0};
        for (uint32_t f = 0; f < 4; f++) { obj *v = dsview(z, 45, f); CTX(PSSetShaderResources, 0, 1, &nil_); CTX(PSSetShader, one, 0, 0); CTX(ClearDepthStencilView, rw, 3, 1, 0); CTX(OMSetRenderTargets, 1, &colorv, v); CTX(OMSetDepthStencilState, put, 7); CTX(Draw, 3, 0);
            CTX(ClearRenderTargetView, colorv, (float[4]){0}); CTX(OMSetRenderTargets, 1, &colorv, rw); CTX(OMSetDepthStencilState, is7, 7); CTX(Draw, 3, 0); snprintf(what, sizeof what, "flags %u: the stencil is written", f); check(color, what, left[f] ? 1 : 0);
            CTX(OMSetRenderTargets, 1, &colorv, nil_); CTX(PSSetShaderResources, 0, 1, &srv); CTX(PSSetShader, reads, 0, 0); CTX(Draw, 3, 0); snprintf(what, sizeof what, "flags %u: the depth is written", f); check(color, what, f & 1 ? 1 : .125f); }
        if (bad == was) puts("halves ok"); }
    return bad != 0; } }
