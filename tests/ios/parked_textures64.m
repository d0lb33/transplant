// Textures that nothing uses leave the memory of the app and come back as they were (w64/d3d11_park.h).
#define W64_TEST_REFUSE
int g_refuse;
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
#include "../../w64/vm_free.h"
id<MTLFence> pe2_present_fence; static uint64_t g_most; uint64_t w64_memory_limit(void) { return g_most; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
static uint64_t used(void) { task_vm_info_data_t v = {0}; mach_msg_type_number_t n = TASK_VM_INFO_COUNT; task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&v, &n); return v.phys_footprint >> 20; }
static double now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }
static uint8_t px(uint32_t seed, uint32_t sub, uint32_t at) { return (uint8_t)((seed * 31 + sub * 7 + at * 13 + (at >> 8) * 5) ^ seed >> 3); }
static obj *make(int dim, uint32_t w, uint32_t h, uint32_t d, uint32_t mips, uint32_t arr, uint32_t fmt, uint32_t misc, uint32_t seed) {
    obj q = {.w = w, .h = h, .d = d, .fmt = fmt}; uint64_t *init = calloc(2 * arr * mips, 8); obj *o = 0;
    for (uint32_t s = 0; s < arr * mips; s++) { uint32_t row, rows; pitch(&q, s % mips, &row, &rows); uint32_t n = row * rows * (dim == 3 ? mipd(d, s % mips) : 1); uint8_t *b = malloc(n); for (uint32_t i = 0; i < n; i++) b[i] = px(seed, s, i); init[2 * s] = (uint64_t)b; init[2 * s + 1] = (uint64_t)(row * rows) << 32 | row; }
    assert(!mktex(dim, w, h, d, mips, arr, fmt, 1, 0, 8, 0, misc, init, &o)); for (uint32_t s = 0; s < arr * mips; s++) free((void *)init[2 * s]); free(init); return o; }
/* what a level holds, looked at through `t` when given (a view), or copied by the program */
static int same_as(obj *o, uint32_t seed) { int ok = 1; for (uint32_t s = 0; s < o->arr * o->mips; s++) { uint32_t m = s % o->mips, row, rows, d = o->dim == 3 ? mipd(o->d, m) : 1; pitch(o, m, &row, &rows); obj *t = 0;
        assert(!mktex(o->dim, mipd(o->w, m), mipd(o->h, m), d, 1, 1, o->fmt, 1, 3, 0, 0x20000, 0, 0, &t)); copysub(t, 0, 0, 0, 0, o, s, 0); flush(1); uint8_t *p = t->stg.contents;
        for (uint32_t z = 0; z < d; z++) for (uint32_t y = 0; y < rows; y++) for (uint32_t x = 0; x < row; x++) if (p[(z * rows + y) * t->stgpitch[0] + x] != px(seed, s, (z * rows + y) * row + x)) ok = 0;
        c_release(t); } return ok; }
static void settle(void) { @autoreleasepool { flush(1); park(); id<MTLCommandBuffer> c = [g_q commandBuffer]; [c commit]; [c waitUntilCompleted]; } }
static void all_leave(void) { for (int i = 0; i < 23; i++) settle(), usleep(100000); for (int quiet = 0; quiet < 6;) { uint32_t n = g_nparked; settle(); usleep(4000); quiet = n == g_nparked && !g_making ? quiet + 1 : 0; } }
static _Atomic int stop; static void *loader(void *a) { for (uint32_t i = 0; !stop; i++) @autoreleasepool { obj *o = make(2, 256, 256, 1, 9, 1, 98, 0, i), *v = 0, *w = 0; assert(!w_ID3D11Device_CreateShaderResourceView(0, o, 0, &v)); assert(!w_ID3D11Device_CreateShaderResourceView(0, *(obj **)a, 0, &w)); assert(w->tex || w->res->shelf); c_release(w); c_release(v); c_release(o); usleep(500); } return 0; }
/* a level that loads: no frame is drawn, and the textures go to files as soon as half of what the app may have is in use */
static int loads(void) {
    enum { N = 1500 }; static obj *t[N]; uint64_t from = used(), most = 0; for (int i = 0; i < N; i++) @autoreleasepool { t[i] = make(2, 1024, 1024, 1, 1, 1, 98, 0, i); if (i % 50 == 49) flush(1), time_wait(t_last); most = MAX(most, used()); }
    int filed = 0; for (int i = 0; i < N; i++) filed += t[i]->shelf != 0; fprintf(stderr, "MEASURED %llu MB before, %llu at most, %d of %d in files\n", from, most, filed, N); assert(filed > N / 2 && most < 1000 && g_nshelf > 2 * ON_HAND && g_onhand <= ON_HAND + 1); for (int i = 0; i < N; i += 97) assert(same_as(t[i], i));
    /* a new scene: all of them in one frame */
    uint64_t top = 0; g_parkon = 0; for (int i = 0; i < N; i++) @autoreleasepool { obj *o = t[i * 37 % N]; wake(o, Drawn); assert(o->tex && !o->shelf); top = MAX(top, g_mapped); } fprintf(stderr, "MEASURED %llu MB mapped at most\n", top >> 20); assert(top > AT_MOST / 2 && top <= AT_MOST); for (int i = 0; i < N; i += 53) assert(same_as(t[i], i));
    /* no addresses for a buffer: what the program writes arrives all the same */
    for (int whole = 0; whole < 2; whole++) for (int bind = 1; bind <= 4; bind *= 4) { obj *b = 0, *s = 0; uint32_t d[] = {4096, 0, bind, 0, 0, 0}, sd[] = {4096, 3, 0, 0x20000, 0, 0}, box[6] = {1024, 0, 0, 2048, 1, 1}; uint64_t m[2]; static uint8_t in[4096]; memset(in, 7, sizeof in); assert(!w_ID3D11Device_CreateBuffer(0, d, 0, &b) && !w_ID3D11Device_CreateBuffer(0, sd, 0, &s));
        w_ID3D11DeviceContext_UpdateSubresource(0, b, 0, 0, in, 0, 0); g_refuse = 1; memset(in, 9, sizeof in); w_ID3D11DeviceContext_UpdateSubresource(0, b, 0, whole ? 0 : box, in, 0, 0); g_refuse = 0;
        w_ID3D11DeviceContext_CopyResource(0, s, b); assert(!w_ID3D11DeviceContext_Map(0, s, 0, 1, 0, m)); for (int i = 0; i < 4096; i++) assert(((uint8_t *)m[0])[i] == (whole || (i >= 1024 && i < 2048) ? 9 : 7)); c_release(b); c_release(s); }
    { obj *b = 0; uint32_t d[] = {4096, 2, 1, 0x10000, 0, 0}; uint64_t m[2]; assert(!w_ID3D11Device_CreateBuffer(0, d, 0, &b)); g_refuse = 1; assert(!w_ID3D11DeviceContext_Map(0, b, 0, 4, 0, m) && m[0]); memset((void *)m[0], 1, 4096); g_refuse = 0; c_release(b); }
    for (int i = 0; i < N; i++) c_release(t[i]); reap(); puts("ok"); return 0; }
int main(int argc, char **argv) { @autoreleasepool {
    if (argc > 1) g_most = 1200ull << 20;
    setvbuf(stdout, 0, _IONBF, 0); g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; } g_q = [g_dev newCommandQueue];
    g_device = mk(K_DEV, "ID3D11Device1", "ID3D11Device"); g_ctx = mk(K_CTX, "ID3D11DeviceContext1", "ID3D11DeviceChild ID3D11DeviceContext"); park(); g_parkon = 0;
    if (argc > 1) return loads();
    obj *k[] = {make(2, 1000, 300, 1, 10, 1, 98, 0, 1), make(2, 256, 256, 1, 9, 6, 71, 4, 2), make(3, 64, 64, 32, 7, 1, 28, 0, 3), make(2, 512, 512, 1, 1, 5, 77, 0, 4), make(1, 16384, 1, 1, 1, 4, 28, 0, 5), make(2, 300, 200, 1, 9, 1, 10, 0, 6)}; int n = sizeof k / sizeof *k;
    uint32_t part[6] = {98, 4, 3, 2}; obj *v[6], *low = 0; for (int i = 0; i < n; i++) assert(!w_ID3D11Device_CreateShaderResourceView(0, k[i], 0, &v[i])); assert(!w_ID3D11Device_CreateShaderResourceView(0, k[0], part, &low)); assert(low->tex.width == 125 && low->tex.mipmapLevelCount == 2);
    all_leave(); for (int i = 0; i < n; i++) if (!k[i]->shelf || k[i]->tex || v[i]->tex) printf("%d stayed\n", i);
    /* a view brings the texture back, and the other views of it too */
    assert(viewtex(low).width == 125 && low->tex.mipmapLevelCount == 2 && k[0]->tex && v[0]->tex && !k[0]->shelf);
    for (int i = 0; i < n; i++) if (!same_as(k[i], i + 1)) printf("%d came back different\n", i);
    /* a part that is written while the texture is away: the rest stays, and a second time away keeps both */
    all_leave(); assert(k[5]->shelf); uint8_t *z = malloc(300 * 200 * 8); for (int i = 0; i < 300 * 200 * 8; i++) z[i] = px(6, 0, i); memset(z, 0, 8); uint32_t box[6] = {0, 0, 0, 1, 1, 1}; upload(k[5], 0, z, 8, 8, box); assert(!same_as(k[5], 6)); all_leave(); assert(k[5]->shelf); for (int i = 0; i < 8; i++) z[i] = px(6, 0, i); upload(k[5], 0, z, 8, 8, box); if (!same_as(k[5], 6)) puts("lost what was written"); free(z);
    /* one that is used stays */
    for (int i = 0; i < 25; i++) { viewtex(v[1]); settle(); usleep(100000); } assert(k[1]->tex && !k[1]->shelf);
    viewtex(v[1]); sleep(3); uint32_t before = g_sec; settle(); assert(g_sec > before && g_sec <= before + 2 && k[1]->tex);   /* a pause is not time without use */
    /* a new view of one that is away; the texture and its views go while it is away */
    all_leave(); obj *late = 0; assert(k[2]->shelf && !w_ID3D11Device_CreateShaderResourceView(0, k[2], 0, &late) && !late->tex && viewtex(late) && v[2]->tex); c_release(late); reap(); assert(k[2]->views == v[2]); if (!same_as(k[2], 3)) puts("wrong after a new view");
    all_leave(); for (int i = 0; i < n; i++) { c_release(v[i]); c_release(k[i]); } c_release(low); reap(); assert(!g_nmov && !g_nparked && !g_parked);
    /* those that a game draws into leave too, and come back for what draws, clears, writes, makes levels or shows; depth and more than one sample stay */
    { obj *d[4], *rt[4], *uv = 0, *sv = 0, *ds = 0, *dv = 0, *ms = 0, *mv = 0; float red[4] = {1, 0, 0, 1}, blue[4] = {0, 0, 1, 1}; uint32_t second[5] = {28, 4, 1};
        for (int i = 0; i < 4; i++) { assert(!mktex(2, 256, 256, 1, i == 3 ? 9 : 2, i == 1 ? 6 : 1, 28, 1, 0, 0xa8, 0, i == 1 ? 4 : i == 3 ? 1 : 0, 0, &d[i]) && d[i]->tex && d[i]->moves); assert(!w_ID3D11Device_CreateRenderTargetView(0, d[i], i == 2 ? second : 0, &rt[i])); w_ID3D11DeviceContext_ClearRenderTargetView(g_ctx, rt[i], red); }
        assert(!mktex(2, 256, 256, 1, 1, 1, 40, 1, 0, 0x48, 0, 0, 0, &ds) && !ds->moves && !w_ID3D11Device_CreateDepthStencilView(0, ds, 0, &dv)); assert(!mktex(2, 256, 256, 1, 1, 1, 28, 4, 0, 0x28, 0, 0, 0, &ms) && !ms->moves && !w_ID3D11Device_CreateRenderTargetView(0, ms, 0, &mv));
        w_ID3D11DeviceContext_OMSetRenderTargets(g_ctx, 1, &rt[0], 0); all_leave(); for (int i = 0; i < 4; i++) assert(d[i]->shelf && !d[i]->tex && !rt[i]->tex); assert(ds->tex && ms->tex);
        assert(!w_ID3D11Device_CreateUnorderedAccessView(0, d[2], 0, &uv) && !uv->tex && d[2]->shelf); assert(!w_ID3D11Device_CreateShaderResourceView(0, d[3], 0, &sv) && !sv->tex);
        #define AT(o, sub, r, g, b_) do { obj *t = 0; uint32_t w = mipd((o)->w, (sub) % (o)->mips); assert(!mktex(2, w, w, 1, 1, 1, 28, 1, 3, 0, 0x20000, 0, 0, &t)); copysub(t, 0, 0, 0, 0, o, sub, 0); flush(1); uint8_t *p = (uint8_t *)t->stg.contents + (w / 2) * t->stgpitch[0]; if (p[0] != r || p[1] != g || p[2] != b_) printf("line %d: %d %d %d\n", __LINE__, p[0], p[1], p[2]); c_release(t); } while (0)
        assert(renc() && rt[0]->tex && rt[0]->tex.pixelFormat == MTLPixelFormatRGBA8Unorm && d[0]->tex && !d[0]->shelf); end_enc(); AT(d[0], 0, 255, 0, 0);      /* set before it left, drawn with after */
        AT(d[1], 6, 255, 0, 0); all_leave(); assert(d[1]->shelf); w_ID3D11DeviceContext_ClearRenderTargetView(g_ctx, rt[1], blue); AT(d[1], 4, 0, 0, 255);
        assert(d[2]->shelf); w_ID3D11DeviceContext_ClearRenderTargetView(g_ctx, rt[2], blue); assert(uv->tex); w_ID3D11DeviceContext_ClearUnorderedAccessViewFloat(g_ctx, uv, red); all_leave(); assert(d[2]->shelf); w_ID3D11DeviceContext_ClearUnorderedAccessViewFloat(g_ctx, uv, red); AT(d[2], 1, 0, 0, 255); AT(d[2], 0, 255, 0, 0);
        assert(d[3]->shelf); w_ID3D11DeviceContext_GenerateMips(g_ctx, sv); assert(sv->tex); AT(d[3], 5, 255, 0, 0); all_leave(); assert(viewtex(sv) && rt[3]->tex); AT(d[3], 5, 255, 0, 0);
        w_ID3D11DeviceContext_OMSetRenderTargets(g_ctx, 0, 0, 0); all_leave(); obj *gone_[] = {uv, sv, dv, mv, ds, ms}; for (int i = 0; i < 6; i++) c_release(gone_[i]); for (int i = 0; i < 4; i++) { c_release(rt[i]); c_release(d[i]); } flush(1); reap(); assert(!g_nmov && !g_nparked); }
    /* a lot of them: the memory of the app goes down, and all are back in one frame */
    enum { N = 600 }; static obj *t[N], *s[N]; uint64_t empty = used(); g_parkon = 0; for (int i = 0; i < N; i++) @autoreleasepool { t[i] = make(2, 1024, 1024, 1, 1, 1, 98, 0, i); assert(!w_ID3D11Device_CreateShaderResourceView(0, t[i], 0, &s[i])); if (i % 50 == 49) flush(1), time_wait(t_last); }
    settle(); uint64_t full = used(); all_leave(); uint64_t gone = used(); assert(g_nparked == N);
    /* a file that nothing uses has no addresses, and the textures in it come back as they were */
    vmf_use had, has; for (uint32_t i = 0; i < g_nshelf; i++) { pthread_mutex_lock(&g_parkm); assert(on_hand(g_shelf[i])); g_shelf[i]->pins++; pthread_mutex_unlock(&g_parkm); } assert(g_onhand == g_nshelf && g_nshelf >= 18); vmf_count(&had); for (uint32_t i = 0; i < g_nshelf; i++) g_shelf[i]->pins--;
    for (int i = 0; i < 90 && g_onhand; i++) settle(), usleep(100000); assert(!g_onhand); usleep(300000); vmf_count(&has); assert(has.free > had.free + (g_nshelf * 32ull - 40 << 20));
    { vmf_count(&had); uint64_t held = g_mapped; assert(viewtex(s[N - 1]) && !g_onhand && g_mapped == held + (1 << 20)); vmf_count(&has); assert(has.free + (8 << 20) > had.free); }   /* the GPU gets the texture alone, not its file */
    assert(same_as(t[N - 1], N - 1)); for (int i = 0; i < 100 && g_mapped; i++) settle(), usleep(1000); assert(!g_mapped);
    double a = now(); for (int i = 0; i < 100; i++) assert(viewtex(s[i])); double b = now(); flush(0); id<MTLCommandBuffer> c = [g_q commandBuffer]; [c commit]; [c waitUntilCompleted]; double d = now();
    pthread_t th[3]; for (int i = 0; i < 3; i++) pthread_create(&th[i], 0, loader, &t[i]); double worst = 0;
    for (int i = 0; i < 200; i++) @autoreleasepool { double from = now(); park(); worst = MAX(worst, now() - from); viewtex(s[i * 7 % N]); flush(0); usleep(8000); } stop = 1; for (int i = 0; i < 3; i++) pthread_join(th[i], 0); reap();
    fprintf(stderr, "MEASURED %llu MB before, %llu full, %llu when they left; the worst frame with threads that load %.2f ms; 100 of 1 MB back: %.2f ms, and %.2f until the GPU was done\n", empty, full, gone, worst, b - a, d - b);
    if (full < gone + 500)   /* the driver keeps some of the buffers they were filled from */ puts("the memory did not go down"); for (int i = 0; i < N; i += 37) if (!same_as(t[i], i)) printf("texture %d is different\n", i);
    /* while memory is short new ones start in a file: no peak, and what is given later goes there too, or to a part of it */
    g_parkon = 0; for (int i = 0; i < N; i++) { c_release(s[i]); c_release(t[i]); } reap(); settle(); g_parkon = 1; uint64_t low_ = used(), most = 0; obj *kinds[6];
    kinds[0] = make(2, 1000, 300, 1, 10, 1, 98, 0, 1), kinds[1] = make(2, 256, 256, 1, 9, 6, 71, 4, 2), kinds[2] = make(3, 64, 64, 32, 7, 1, 28, 0, 3), kinds[3] = make(2, 512, 512, 1, 1, 5, 77, 0, 4), kinds[4] = make(1, 16384, 1, 1, 1, 4, 28, 0, 5), kinds[5] = make(2, 300, 200, 1, 9, 1, 10, 0, 6);
    for (int i = 0; i < 6; i++) { obj *w = 0; assert(kinds[i]->shelf && !kinds[i]->tex); assert(!w_ID3D11Device_CreateShaderResourceView(0, kinds[i], 0, &w) && !w->tex); id<MTLTexture> x = viewtex(w); assert(x && x.textureType == kinds[i]->tex.textureType && x.arrayLength == kinds[i]->tex.arrayLength && x.mipmapLevelCount == kinds[i]->mips); if (!same_as(kinds[i], i + 1)) printf("%d started different\n", i); c_release(w); c_release(kinds[i]); }
    uint32_t bad[6] = {98, 4, 12, 1}; obj *q = make(2, 1024, 1024, 1, 1, 1, 98, 0, 9), *no = 0; assert(q->shelf && w_ID3D11Device_CreateShaderResourceView(0, q, bad, &no)); c_release(q);
    obj *late_ = 0; assert(!mktex(2, 1024, 1024, 1, 1, 1, 98, 1, 0, 8, 0, 0, 0, &late_) && late_->shelf); flush(1); settle(); uint8_t *whole = malloc(1 << 20); for (int i = 0; i < 1 << 20; i++) whole[i] = px(7, 0, i);
    uint32_t top[6] = {0, 0, 0, 1024, 512, 1}, left[6] = {0, 512, 0, 512, 1024, 1}, right[6] = {512, 512, 0, 1024, 1024, 1}; w_ID3D11DeviceContext_UpdateSubresource(g_ctx, late_, 0, top, whole, 4096, 0); w_ID3D11DeviceContext_UpdateSubresource(g_ctx, late_, 0, left, whole + (512 << 10), 4096, 0); w_ID3D11DeviceContext_UpdateSubresource(g_ctx, late_, 0, right, whole + (512 << 10) + 2048, 4096, 0); assert(late_->shelf); flush(1); if (!same_as(late_, 7)) puts("parts in a file are wrong"); free(whole); c_release(late_);
    /* what is loaded into textures in files stays there: while the GPU reads others of the same file, and by a copy from a staging texture */
    flush(1); settle(); { obj *f[8], *rd = 0, *rv = 0; assert(!mktex(2, 256, 256, 1, 1, 1, 28, 1, 0, 8, 0, 0, 0, &rd)); assert(!w_ID3D11Device_CreateShaderResourceView(0, rd, 0, &rv)); struct { uint32_t dim, w, h, d, m, a, fmt; } k[4] = {{2, 512, 300, 1, 10, 1, 98}, {2, 256, 256, 1, 1, 3, 28}, {3, 64, 64, 32, 1, 1, 28}, {2, 300, 200, 1, 9, 1, 10}};
        for (int i = 0; i < 8; i++) assert(!mktex(k[i % 4].dim, k[i % 4].w, k[i % 4].h, k[i % 4].d, k[i % 4].m, k[i % 4].a, k[i % 4].fmt, 1, 0, 8, 0, 0, 0, &f[i]) && f[i]->shelf);
        id<MTLSharedEvent> go = [g_dev newSharedEvent]; id<MTLCommandBuffer> hold_ = [g_q commandBuffer]; [hold_ encodeWaitForEvent:go value:1]; [hold_ commit]; viewtex(rv); hand_woken(); uint32_t was = g_nwoken;
        for (int i = 0; i < 8; i++) { obj *from = 0; uint32_t subs = f[i]->mips * f[i]->arr; assert(!mktex(k[i % 4].dim, k[i % 4].w, k[i % 4].h, k[i % 4].d, k[i % 4].m, k[i % 4].a, k[i % 4].fmt, 1, 3, 0, 0x20000, 0, 0, &from));
            for (uint32_t q = 0; q < subs; q++) { uint32_t row, rows, m = q % from->mips, deep = from->dim == 3 ? mipd(from->d, m) : 1; pitch(from, m, &row, &rows); uint8_t *all = malloc((size_t)row * rows * deep); for (size_t b = 0; b < (size_t)row * rows * deep; b++) all[b] = px(20 + i, q, b);
                for (uint32_t z = 0; z < deep; z++) for (uint32_t y = 0; y < rows; y++) memcpy((uint8_t *)from->stg.contents + from->stgoff[q] + ((size_t)z * rows + y) * from->stgpitch[m], all + ((size_t)z * rows + y) * row, row);
                if (i < 4) w_ID3D11DeviceContext_UpdateSubresource(g_ctx, f[i], q, 0, all, row, row * rows); else if (m || mipd(from->h, m) < 64) w_ID3D11DeviceContext_CopySubresourceRegion(g_ctx, f[i], q, 0, 0, 0, from, q, 0);
                else { uint32_t W = mipd(from->w, m), H = mipd(from->h, m), top[6] = {0, 0, 0, W, 32, deep}, low[6] = {0, 32, 0, W, H, deep}, l[6] = {0, 0, 0, 64, 32, deep}, r[6] = {64, 0, 0, W, 32, deep}; w_ID3D11DeviceContext_CopySubresourceRegion(g_ctx, f[i], q, 0, 32, 0, from, q, low); if (W > 64) { w_ID3D11DeviceContext_CopySubresourceRegion(g_ctx, f[i], q, 0, 0, 0, from, q, l); w_ID3D11DeviceContext_CopySubresourceRegion(g_ctx, f[i], q, 64, 0, 0, from, q, r); } else w_ID3D11DeviceContext_CopySubresourceRegion(g_ctx, f[i], q, 0, 0, 0, from, q, top); }
                free(all); } c_release(from); }
        if (g_nwoken != was) printf("%u came back to be filled\n", g_nwoken - was); go.signaledValue = 1; [hold_ waitUntilCompleted]; flush(1); settle(); for (int i = 0; i < 8; i++) { if (!same_as(f[i], 20 + i)) printf("filled in its file, %d is wrong\n", i); c_release(f[i]); } c_release(rv); c_release(rd); reap(); }
    double c0 = now(); for (int i = 0; i < N; i++) @autoreleasepool { t[i] = make(2, 1024, 1024, 1, 1, 1, 98, 0, i); assert(!w_ID3D11Device_CreateShaderResourceView(0, t[i], 0, &s[i])); if (i % 40 == 7) viewtex(s[i - 3]); if (i % 5 == 4) { flush(0); park(); } if (i % 20 == 19) most = MAX(most, used()); }
    fprintf(stderr, "MEASURED 600 made while memory is short: from %llu MB to at most %llu, in %.0f ms\n", low_, most, now() - c0); if (most > low_ + 150) puts("loading has a peak"); for (int i = 0; i < N; i += 23) if (!same_as(t[i], i)) printf("new texture %d is different\n", i);
    puts("ok"); return 0; } }
