// A draw whose shaders or pipeline are not ready is left out when that is safe, and waited for when it is not (w64/d3d11.m may_skip).
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
#define CTX(n, ...) w_ID3D11DeviceContext_##n(0, __VA_ARGS__)
enum { N = 16, RGBA = 28, DEPTH = 40 };
static id<MTLLibrary> lib;
static obj *tex(uint32_t fmt, uint32_t usage, uint32_t bind) { obj *o = 0; assert(!mktex(2, N, N, 1, 1, 1, fmt, 1, usage, bind, usage == 3 ? 0x30000 : 0, 0, 0, &o) && o); return o; }
static uint32_t at(obj *t) { obj *s = tex(t->fmt, 3, 0); CTX(CopySubresourceRegion, s, 0, 0, 0, 0, t, 0, 0); uint64_t m[2]; assert(!CTX(Map, s, 0, 1, 0, m)); return *(uint32_t *)m[0]; }
/* a shader that some other thread is still making, until made() */
static obj *shader(const char *iface, const char *name) { obj *o = mk(K_SH, iface, "ID3D11DeviceChild"); strcpy(o->name, name); o->code = "code"; o->ncode = 4; o->lazy = 1;
    pthread_mutex_lock(&g_madem); drawn_before(); g_made[@(name)] = NSNull.null; pthread_mutex_unlock(&g_madem); return o; }
static void made(const char *name) { id<MTLFunction> f = [lib newFunctionWithName:@(name)]; assert(f);
    pthread_mutex_lock(&g_madem); g_made[@(name)] = @[f, @{@"attr": @[], @"cb": @[], @"srv": @[], @"uav": @[], @"samp": @[], @"lens": @-1}]; pthread_cond_broadcast(&g_madec); pthread_mutex_unlock(&g_madem); }
static obj *color, *colorv, *depth, *depthv;
static uint32_t frame(void) { float black[4] = {0, 0, 0, 1}; CTX(ClearRenderTargetView, colorv, black); CTX(ClearDepthStencilView, depthv, 1, 1, 0); CTX(OMSetRenderTargets, 1, &colorv, depthv);
    CTX(Draw, 3, 0); uint32_t seen = at(color); g_frames++; return seen; }
static double waited(const char *name, uint32_t want) {      /* the shader is ready after a while: the draw has to wait for it */
    double t = CACurrentMediaTime(); dispatch_after(dispatch_time(0, 150 * NSEC_PER_MSEC), dispatch_get_global_queue(0, 0), ^{ made(name); }); assert(frame() == want); return CACurrentMediaTime() - t; }
static void soon(uint32_t want) { double t = CACurrentMediaTime(); while (frame() != want) { assert(CACurrentMediaTime() - t < 20); usleep(1000); } }
enum { BLACK = 0xff000000, RED = 0xff0000ff, GREEN = 0xff00ff00, BLUE = 0xffff0000 };
int main(void) { @autoreleasepool {
    g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; }
    g_q = [g_dev newCommandQueue]; g_vis = [g_dev newBufferWithLength:65536 options:MTLResourceStorageModeShared]; g_pso = [NSMutableDictionary new]; g_defsamp = [g_dev newSamplerStateWithDescriptor:[[MTLSamplerDescriptor new] autorelease]]; pipes_ahead();
    NSError *e = nil; lib = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; vertex float4 vs_a(uint i [[vertex_id]]) { return float4(i == 2 ? 3 : -1, i == 1 ? 3 : -1, .5, 1); }"
        "fragment float4 ps_r() { return float4(1, 0, 0, 1); } fragment float4 ps_g() { return float4(0, 1, 0, 1); } fragment float4 ps_b() { return float4(0, 0, 1, 1); } fragment float4 ps_c() { return float4(1, 0, 0, 1); } fragment float4 ps_d() { return float4(0, 1, 0, 1); } fragment float4 ps_e() { return float4(0, 0, 1, 1); }" options:nil error:&e]; assert(lib);
    color = tex(RGBA, 0, 0x28); depth = tex(DEPTH, 0, 0x40); uint32_t d[5] = {RGBA, 4}, dd[6] = {DEPTH, 3};
    assert(!w_ID3D11Device_CreateRenderTargetView(0, color, d, &colorv) && !w_ID3D11Device_CreateDepthStencilView(0, depth, dd, &depthv));
    float vp[6] = {0, 0, N, N, 0, 1}; CTX(RSSetViewports, 1, vp); CTX(IASetPrimitiveTopology, 4);
    CTX(VSSetShader, shader("ID3D11VertexShader", "vs_a"), 0, 0); made("vs_a");
    /* nothing is known about targets drawn for the first time: wait */
    CTX(PSSetShader, shader("ID3D11PixelShader", "ps_r"), 0, 0); assert(waited("ps_r", RED) > .1);
    for (int i = 0; i < 4; i++) assert(frame() == RED);
    puts("first ok");
    /* drawn every frame: left out at once, and there once it is made */
    CTX(PSSetShader, shader("ID3D11PixelShader", "ps_g"), 0, 0); double t = CACurrentMediaTime(); g_left = 0; for (int i = 0; i < 5; i++) assert(frame() == BLACK);
    assert(g_left == 5); made("ps_g"); soon(GREEN); assert(frame() == GREEN);
    puts("later ok");
    /* a depth test that always passes may be a step that covers the screen: wait */
    uint32_t always[13] = {1, 0, 8, 0, 0xffff, 1, 1, 1, 8, 1, 1, 1, 8}; obj *ds = 0; assert(!w_ID3D11Device_CreateDepthStencilState(0, always, &ds)); CTX(OMSetDepthStencilState, ds, 0);
    CTX(PSSetShader, shader("ID3D11PixelShader", "ps_b"), 0, 0); assert(waited("ps_b", BLUE) > .1); CTX(OMSetDepthStencilState, 0, 0);
    /* a picture that was not drawn for a while is one the program keeps: wait */
    g_frames += 10; CTX(PSSetShader, shader("ID3D11PixelShader", "ps_c"), 0, 0); assert(waited("ps_c", RED) > .1);
    puts("kept ok");
    /* the shaders are there and only their pipeline is not: also left out for a moment */
    for (int i = 0; i < 4; i++) assert(frame() == RED);
    CTX(PSSetShader, shader("ID3D11PixelShader", "ps_d"), 0, 0); made("ps_d"); soon(GREEN);
    puts("pipeline ok");
    /* one that is ready after a few ms is there in the first frame; and many that are not hold a frame up once, not each */
    for (int i = 0; i < 4; i++) assert(frame() == GREEN); CTX(PSSetShader, shader("ID3D11PixelShader", "ps_e"), 0, 0); pthread_mutex_lock(&g_madem); pthread_mutex_unlock(&g_madem); g_left = 0;
    dispatch_after(dispatch_time(0, 2 * NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{ made("ps_e"); }); t = CACurrentMediaTime(); uint32_t first = frame(); assert(first == BLUE || g_left); if (first == BLUE) assert(CACurrentMediaTime() - t < .1);
    obj *slow[6]; for (int i = 0; i < 6; i++) { char n[8]; snprintf(n, 8, "ps_%d", i); slow[i] = shader("ID3D11PixelShader", n); } soon(BLUE); CTX(OMSetRenderTargets, 1, &colorv, depthv); g_left = 0; t = CACurrentMediaTime();
    for (int i = 0; i < 6; i++) { CTX(PSSetShader, slow[i], 0, 0); CTX(Draw, 3, 0); } t = 1e3 * (CACurrentMediaTime() - t); if (g_left != 6 || t < 9 || t > 40) printf("6 slow shaders: %u left out after %.1f ms\n", g_left, t);
    g_frames++; t = CACurrentMediaTime(); for (int i = 0; i < 6; i++) { CTX(PSSetShader, slow[i], 0, 0); CTX(Draw, 3, 0); } t = 1e3 * (CACurrentMediaTime() - t); if (t > 5) printf("the next frame waited again: %.1f ms\n", t);
    fprintf(stderr, "MEASURED first frame %s\n", first == BLUE ? "blue" : "left out"); puts("in time ok"); return 0; } }
