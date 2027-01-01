/* The Direct3D 11 and DXGI calls of 64-bit programs, written on Metal. Shaders come from the built library (W64_SHADERS
   folder or the app's Resources: shaders.metallib + shaders.json). One that is not there is made the first time the
   program draws with it: by a helper on the Mac, by the app itself on iOS. */
#include "../runtime/refresh.h"
#include "../runtime/modes.h"
#include "w64.h"
/* Most calls into Direct3D leave the processor in the program's mode (maths, a64glue.c). What makes shaders and pipelines takes the system's */
#ifdef __aarch64__
static inline uint64_t own_maths(void) { uint64_t v; __asm__ volatile("mrs %0, fpcr" : "=r"(v)); if (v & 2) __asm__ volatile("msr fpcr, %0" : : "r"(v & ~2ull)); return v; }
static inline void back_maths(uint64_t v) { if (v & 2) __asm__ volatile("msr fpcr, %0" : : "r"(v)); }
#else
static inline uint64_t own_maths(void) { return 0; }
static inline void back_maths(uint64_t v) {}
#endif
#include <TargetConditionals.h>
#if TARGET_OS_IOS
#import <UIKit/UIKit.h>
typedef UIView W64NativeView;
typedef UIWindow W64NativeWindow;
#else
#import <Cocoa/Cocoa.h>
typedef NSView W64NativeView;
typedef NSWindow W64NativeWindow;
#endif
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <spawn.h>
#include <sys/wait.h>
#include <sys/stat.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <fcntl.h>
extern char **environ;
#include "d3d11_vtbl.h"
#include "picture.h"
#ifdef DAISY_TOUCH_CONTROLLER
#import "PerfMonitor.h"      /* what the HUD and the log are made from */
#include "../runtime/Background.h"
#endif
void *w64_proc_or_missing(const char *dll, const char *name);
#define E_INVALIDARG 0x80070057u
#define E_NOINTERFACE 0x80004002u
#define E_FAIL 0x80004005u
typedef struct obj obj;
#include "disk_memory.h"
#include <sys/mman.h>
#include "private_data.h"
#include "../runtime/small_formats.h"
enum { K_DEV = 1, K_CTX, K_BUF, K_TEX, K_SRV, K_RTV, K_DSV, K_UAV, K_SH, K_IL, K_BLEND, K_DS, K_RS, K_SAMP, K_QUERY, K_FACTORY, K_ADAPTER, K_OUTPUT, K_SWAP, K_DXGIDEV, K_DEFER, K_LIST };
typedef struct { uint32_t fmt, aspect; MTLPixelFormat pf; uint32_t bpp, blk; } fmtinfo;
/* what a shader reads, out of its description once: constant buffers, resources, images it writes, samplers */
typedef struct { uint8_t slot, at, tex; uint32_t unit; } bnd;
struct binds { int n[4], lens, ntg, ncount; uint8_t count[8][2]; /* the slot of a buffer with a counter, and where the counter goes */ bnd *of[4]; uint32_t tg[31]; /* as many as Metal lets a function have */ MTLSize threads; };
/* A program can have 100,000 of these (Halo: Reach), so what only some kinds need lies behind the object, or in its own block, and is
   NULL in the others: 5 KB for every buffer and view took half a gigabyte. */
struct element { char sem[32]; uint32_t idx, fmt, slot, off, cls, step; };
struct obj { void **vt; int ref, kind, gone; uint64_t id; const char *iface, *also; obj *res; void *priv; struct kept_data *data;
    id<MTLCommandBuffer> wcb, ucb; /* last GPU work that wrote this staging resource, and that read it */ /* buffer */ id<MTLBuffer> buf; uint32_t size, usage, bind, cpu, misc, stride; void *shadow;
    /* texture */ id<MTLTexture> tex; union { struct { uint32_t w, h, d, mips, arr; }; uint32_t look[5]; /* of a view: what tview made it from */ }; uint32_t fmt, samples, dim; id<MTLBuffer> stg; uint32_t *stgpitch, *stgoff /* a row and the place of each level, only with stg */, skip, drawn, drawn_run;   /* drawn: the last frame that drew into it, drawn_run: how many before it did without a gap; skip: the largest levels, which tex leaves out (halved) */
    /* d3d11_park.h: of a texture its views and where it is, of a view the next one and what points at this one. A texture and a view share places: 100,000 objects */ union { obj *views, *back; }; union { struct shelf *shelf; obj **from; W64NativeWindow *win; };
    /* view */ union { struct { uint32_t vfmt, first, num, vmip; }; struct { uint32_t place, at, seen, moves; }; /* of a texture */ }; uint32_t vslice, vcount, vdim, desc[8], keeps;   /* keeps: a depth view that writes no depth (1), no stencil (2) */
    /* shader */ const void *code; uint64_t ncode; id<MTLFunction> fn; NSDictionary *bi; struct binds *tab; id<MTLComputePipelineState> cps; char *name; int lazy, asked; struct obj **var; uint64_t *vgs;
    /* layout */ struct element *el; int nel;
    /* state */ uint32_t *st; id<MTLDepthStencilState> dss, kept[4]; id<MTLSamplerState> ss;
    /* query */ uint32_t qtype; uint64_t qser; int polls; uint32_t *qoff; int nq; uint64_t qval;
    /* swap chain, with win and back above */ union { CAMetalLayer *layer; struct tiles *tiles; /* of a texture: d3d11_tiles.h */ };
    /* deferred context, command list (d3d11_deferred.h) */ struct tape *tape; struct cstate *own; };
static id<MTLDevice> g_dev; static id<MTLCommandQueue> g_q; static id<MTLCommandBuffer> g_cb, g_last; static id<MTLRenderCommandEncoder> g_re; static id<MTLComputeCommandEncoder> g_ce; static id<MTLLibrary> g_lib; static NSDictionary *g_bind;
static obj *g_device, *g_ctx; static NSMutableDictionary *g_pso; static id<MTLBuffer> g_vis; static uint32_t g_visn; static id<MTLSamplerState> g_defsamp;
typedef struct { obj *sh, *cb[14], *srv[128], *samp[16]; uint32_t cbo[14]; } stage;
typedef struct cstate { stage s[6]; obj *vb[16], *il, *ib, *rtv[8], *dsv, *uav[8], *ouav[8], *blend, *ds, *rs, *q; uint32_t vbs[16], vbo[16], ibf, ibo, topo, sref, nvp, nsc; float bf[4]; float vp[16][6]; int32_t sc[16][4]; uint32_t smask; } cstate; static cstate C = {.smask = ~0u};
enum { VS, PS, CS, GS, HS, DS };
/* a method may be written under the interface itself or an older version of it (ID3D11Device1 -> ID3D11Device) */
void *w64_native_fn(const char *dll, const char *name);
static void *method(const char *iface, const char *m) {
    char b[64]; snprintf(b, 64, "%s", iface);
    for (;;) { char d[72]; snprintf(d, 72, "%s.dll", b); void *f = w64_native_fn(d, m); if (f) return f; size_t n = strlen(b); if (b[n - 1] < '1' || b[n - 1] > '9' || n < 6) break; if (b[n - 1] > '1') b[n - 1]--; else if (!strncmp(b + n - 2, "11", 2) && n < 7) break; else b[n - 1] = 0; }
    char d[72]; snprintf(d, 72, "%s.dll", iface); if (getenv("W64_MISSING")) fprintf(stderr, "d3d11: no code for %s::%s\n", iface, m); return w64_proc_or_missing(d, m); }
static void **vtfor(const char *iface) {
    static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER; static struct { const char *n; void **v; } cache[128]; pthread_mutex_lock(&mu);
    int i = 0; for (; cache[i].n; i++) if (!strcmp(cache[i].n, iface)) { void **v = cache[i].v; pthread_mutex_unlock(&mu); return v; }
    for (size_t k = 0; k < sizeof vt_all / sizeof *vt_all; k++) if (!strcmp(vt_all[k].iface, iface)) {
        int n = 0; while (vt_all[k].m[n]) n++; void **v = calloc(n, 8); void *w64_trace_method(const char *, const char *, void *);
        for (int j = 0; j < n; j++) v[j] = w64_trace_method(iface, vt_all[k].m[j], method(iface, vt_all[k].m[j]));
        cache[i].v = v; cache[i].n = iface; pthread_mutex_unlock(&mu); return v; }
    fprintf(stderr, "d3d11: no method table for %s\n", iface); abort(); }
/* id: what is remembered of an object goes by this and never by its address, which the next object can get when this one is released. A
   game that changes scenes was drawn with the vertex layout of one that was gone (Halo: shapes pulled across the screen). */
#define ID(o) ((o) ? (o)->id : 0)
static void list_add(obj *o);
static obj *mk(int kind, const char *iface, const char *also) { static uint64_t made; size_t more = 0; switch (kind) { case K_SH: more = 64 + 8 * (sizeof(obj *) + 8); break; case K_IL: more = 32 * sizeof(struct element); break; case K_BLEND: case K_DS: case K_RS: case K_SAMP: case K_SWAP: more = 72 * 4; break; case K_QUERY: more = 16 * 4; }
    size_t own = (sizeof(obj) + 15) & ~(size_t)15; obj *o = calloc(1, own + more); void *behind = (char *)o + own;
    if (kind == K_SH) o->var = behind, o->vgs = (uint64_t *)(o->var + 8), o->name = (char *)(o->vgs + 8); else if (kind == K_IL) o->el = behind; else if (kind == K_QUERY) o->qoff = behind; else if (more) o->st = behind;
    o->id = __sync_add_and_fetch(&made, 1); o->ref = 1; o->kind = kind; o->iface = iface; o->also = also; o->vt = vtfor(iface); if (kind == K_BUF || kind == K_TEX) list_add(o); return o; }
static WINAPI64 uint32_t c_addref(obj *o) { return __sync_add_and_fetch(&o->ref, 1); }
/* Metal hands out command buffers, encoders and descriptors that live until the thread's autorelease pool ends, and a
   program's own threads have none: every pass and every command buffer stayed for good, with the memory the driver had
   given it (1 GB after a minute in a Unity menu). Each call from the program that makes such objects gets a pool. */
void *objc_autoreleasePoolPush(void); void objc_autoreleasePoolPop(void *);
static inline void pool_end(void **p) { objc_autoreleasePoolPop(*p); }
#define POOL __attribute__((cleanup(pool_end), unused)) void *pool_ = objc_autoreleasePoolPush()
static int g_keyed;   /* pso(): the formats of the bound targets are in its key */
static int g_counted;   /* may_skip(): it has looked at the bound targets */
static int g_rec; static void rec_late(id<MTLCommandBuffer> c); static void rec_close(void); static void rec_buffers(void);   /* d3d11_record.h */
static void end_enc(void) { g_keyed = g_counted = 0; if (g_re) { [g_re endEncoding]; [g_re release]; g_re = nil; if (g_rec) rec_close(); } if (g_ce) { [g_ce endEncoding]; [g_ce release]; g_ce = nil; } if (g_rec) rec_buffers(); }
static void tape_free(struct tape *k);
/* Direct3D keeps what is set on the context after the program has let go of it, and lets any thread do that while another one draws. So
   the last Release of such an object only puts it on a list. The thread that uses the context goes through the list when it hands work to
   the GPU, and frees what is no longer set. A Get may have given the program a new reference by then. Twice, because a view lets go of its resource; what others add meanwhile waits. */
static obj **g_gone; static uint32_t g_ngone, g_maxgone; static pthread_mutex_t g_gonem = PTHREAD_MUTEX_INITIALIZER;
static int still_set(const obj *o) {
    for (int s = 0; s < 6; s++) { const stage *g = &C.s[s]; if (g->sh == o) return 1; switch (o->kind) { case K_BUF: for (int i = 0; i < 14; i++) if (g->cb[i] == o) return 1; break; case K_SRV: for (int i = 0; i < 128; i++) if (g->srv[i] == o) return 1; break; case K_SAMP: for (int i = 0; i < 16; i++) if (g->samp[i] == o) return 1; } }
    for (int i = 0; i < 16; i++) if (C.vb[i] == o) return 1; for (int i = 0; i < 8; i++) if (C.rtv[i] == o || C.uav[i] == o || C.ouav[i] == o) return 1;
    return C.il == o || C.ib == o || C.dsv == o || C.blend == o || C.ds == o || C.rs == o || C.q == o; }
static WINAPI64 uint32_t c_release(obj *o);
static void list_drop(obj *o); static void tiles_drop(obj *o); static void tiles_queue(id<MTLCommandQueue> q); static void tiles_free(id<MTLCommandBuffer> c); static void park_forget(obj *o); static void wake(obj *r, int why); static int copy_to_file(obj *d, uint32_t ds, uint32_t x, uint32_t y, uint32_t z, obj *s, uint32_t ss, const uint32_t *b); static int update_file(obj *o, uint32_t sub, const uint8_t *p, uint32_t rowp, uint32_t slp, const uint32_t *box); static int start_in_file(obj *o, const uint64_t *init);
#if TARGET_OS_IOS
#include "fullscreen.h"
#endif
static void destroy(obj *o) {
#if TARGET_OS_IOS
    if (o->kind == K_SWAP) full_gone(o);
#endif
    list_drop(o); park_forget(o); tiles_drop(o);
    [o->buf release]; [o->tex release]; [o->stg release]; [o->dss release]; for (int i = 0; i < 4; i++) [o->kept[i] release]; [o->ss release]; [o->fn release]; [o->cps release]; [o->wcb release]; [o->ucb release]; free(o->shadow); free(o->stgpitch); if (o->tab) { for (int i = 0; i < 4; i++) free(o->tab->of[i]); free(o->tab); }
    if (o->res) c_release(o->res); free(o); }
static void reap(void) { for (int more = 2; more-- > 0;) { pthread_mutex_lock(&g_gonem); obj **l = g_gone; uint32_t n = g_ngone, kept = 0; g_gone = 0; g_ngone = g_maxgone = 0;
        for (uint32_t i = 0; i < n; i++) if (l[i]->ref > 0) { l[i]->gone = 0; l[i] = 0; } pthread_mutex_unlock(&g_gonem);
        for (uint32_t i = 0; i < n; i++) if (l[i]) { if (still_set(l[i])) l[kept++] = l[i]; else destroy(l[i]); }
        pthread_mutex_lock(&g_gonem); for (uint32_t i = 0; i < kept; i++) { if (g_ngone == g_maxgone && !(g_gone = realloc(g_gone, sizeof *g_gone * (g_maxgone = g_maxgone ? 2 * g_maxgone : 256)))) abort(); g_gone[g_ngone++] = l[i]; } pthread_mutex_unlock(&g_gonem); free(l); } }
/* The views of an image that the program has let go of, now and not at the next flush: a back buffer can only be replaced when nothing has it. */
static void drop_views(obj *res) { obj *l[64]; uint32_t n; do { n = 0; pthread_mutex_lock(&g_gonem);
        for (uint32_t i = 0; i < g_ngone && n < 64;) { obj *o = g_gone[i]; if (o->res == res && o->ref <= 0) l[n++] = o, g_gone[i] = g_gone[--g_ngone]; else i++; } pthread_mutex_unlock(&g_gonem);
        for (uint32_t k = 0; k < n; k++) { obj *o = l[k]; for (int s = 0; s < 6; s++) for (int i = 0; i < 128; i++) if (C.s[s].srv[i] == o) C.s[s].srv[i] = 0;
            for (int i = 0; i < 8; i++) { if (C.rtv[i] == o) C.rtv[i] = 0; if (C.uav[i] == o) C.uav[i] = 0; if (C.ouav[i] == o) C.ouav[i] = 0; } if (C.dsv == o) C.dsv = 0; destroy(o); } } while (n == 64); }
static WINAPI64 uint32_t c_release(obj *o) {
    /* a texture is only set through its views, which have a reference to it, and a staging buffer never is */
    if (o->kind >= K_BUF && o->kind <= K_QUERY && o->kind != K_TEX && !(o->kind == K_BUF && (o->usage == 3 || !o->bind))) { pthread_mutex_lock(&g_gonem); uint32_t r = __sync_sub_and_fetch(&o->ref, 1); struct kept_data *data = 0;
        if (!r) { static int said; if (said < 4 && still_set(o)) said++, fprintf(stderr, "d3d11: the program let go of a %s that is still set: it stays until it is not\n", o->iface); data = o->data; o->data = 0; if (!o->gone) { o->gone = 1; if (g_ngone == g_maxgone && !(g_gone = realloc(g_gone, sizeof *g_gone * (g_maxgone = g_maxgone ? 2 * g_maxgone : 256)))) abort(); g_gone[g_ngone++] = o; } }
        pthread_mutex_unlock(&g_gonem); if (data) kept_free(data); return r; }
    uint32_t r = __sync_sub_and_fetch(&o->ref, 1); if (r || o->kind == K_DEV || o->kind == K_CTX || o->kind == K_FACTORY || o->kind == K_ADAPTER) return r;
    struct kept_data *data = o->data;
    if (o->tape) { tape_free(o->tape); free(o->own); free(o); kept_free(data); return 0; }
    destroy(o); kept_free(data); return 0; }
/* ID3D10Multithread: nothing is locked here. Programs that use the context on more than one thread take turns themselves */
static WINAPI64 int mt_lock(void *t) { return 1; }
static WINAPI64 uint32_t mt_qi(void *t, const void *i, void **o) { *o = t; return 0; }
static void *mt_vt[] = {mt_qi, mt_lock, mt_lock, mt_lock, mt_lock, mt_lock, mt_lock}; static void *g_mt = mt_vt;
static WINAPI64 uint32_t c_qi(obj *o, const uint8_t *iid, obj **out) {
    if (*(uint32_t *)iid == 0x9b7e4e00) { *out = (obj *)&g_mt; return 0; }
    for (size_t i = 0; i < sizeof iids / sizeof *iids; i++) if (!memcmp(iids[i].g, iid, 16)) {
        char pad[256]; snprintf(pad, 256, " IUnknown %s %s ", o->iface, o->also ? o->also : ""); char w[80]; snprintf(w, 80, " %s ", iids[i].name);
        if (strstr(pad, w)) { c_addref(o); *out = o; return 0; }
        if (o->kind == K_DEV && strstr(iids[i].name, "IDXGIDevice")) { *out = mk(K_DXGIDEV, "IDXGIDevice1", "IDXGIObject IDXGIDevice"); return 0; }
        if (o->kind == K_DXGIDEV && !strcmp(iids[i].name, "ID3D11Device")) { *out = g_device; c_addref(g_device); return 0; }
    }
    /* a refused interface is often why a program quietly gives up on Direct3D 11: name it once */
    static uint32_t said[64]; static int ns; uint32_t h = *(uint32_t *)iid; int seen = 0; for (int i = 0; i < ns; i++) seen |= said[i] == h;
    if (!seen && ns < 64) { said[ns++] = h; const char *nm = "?"; for (size_t i = 0; i < sizeof iids / sizeof *iids; i++) if (!memcmp(iids[i].g, iid, 16)) nm = iids[i].name;
        fprintf(stderr, "d3d11: %s asked for %s {%08x-%04x-%04x-...}, not offered\n", o->iface, nm, h, *(uint16_t *)(iid + 4), *(uint16_t *)(iid + 6)); }
    *out = 0; return E_NOINTERFACE; }
#define M(I, n, ret, ...) W64(I, n, ret, __VA_ARGS__)
#define UNK(I) W64ADDR(I, QueryInterface, c_qi) W64ADDR(I, AddRef, c_addref) W64ADDR(I, Release, c_release)
static WINAPI64 void c_getdev(obj *o, obj **d) { *d = g_device; c_addref(g_device); }
static WINAPI64 uint32_t c_zero(void) { return 0; }
PRIVATE_DATA(obj, c_getpriv, c_setpriv, c_setobj)
#define CHILD(I) UNK(I) W64ADDR(I, GetDevice, c_getdev) W64ADDR(I, GetPrivateData, c_getpriv) W64ADDR(I, SetPrivateData, c_setpriv) W64ADDR(I, SetPrivateDataInterface, c_setobj)
/* ---- formats */
static fmtinfo fi(uint32_t f, int depth) {
#define F(n, p, b, k) case n: return (fmtinfo){f, 0, MTLPixelFormat##p, b, k};
    if (depth) switch (f) { case 19: case 20: case 44: case 45: case 46: return (fmtinfo){f, 3, MTLPixelFormatDepth32Float_Stencil8, 8, 1}; case 39: case 40: case 41: return (fmtinfo){f, 1, MTLPixelFormatDepth32Float, 4, 1}; case 53: case 54: case 55: case 56: return (fmtinfo){f, 1, MTLPixelFormatDepth16Unorm, 2, 1}; }
    switch (f) {
    F(1, RGBA32Float, 16, 1) F(2, RGBA32Float, 16, 1) F(3, RGBA32Uint, 16, 1) F(4, RGBA32Sint, 16, 1) F(9, RGBA16Float, 8, 1) F(10, RGBA16Float, 8, 1) F(11, RGBA16Unorm, 8, 1) F(12, RGBA16Uint, 8, 1) F(13, RGBA16Snorm, 8, 1) F(14, RGBA16Sint, 8, 1)
    F(15, RG32Float, 8, 1) F(16, RG32Float, 8, 1) F(17, RG32Uint, 8, 1) F(18, RG32Sint, 8, 1) F(20, Depth32Float_Stencil8, 8, 1) F(23, RGB10A2Unorm, 4, 1) F(24, RGB10A2Unorm, 4, 1) F(25, RGB10A2Uint, 4, 1) F(26, RG11B10Float, 4, 1)
    F(27, RGBA8Unorm, 4, 1) F(28, RGBA8Unorm, 4, 1) F(29, RGBA8Unorm_sRGB, 4, 1) F(30, RGBA8Uint, 4, 1) F(31, RGBA8Snorm, 4, 1) F(32, RGBA8Sint, 4, 1) F(33, RG16Float, 4, 1) F(34, RG16Float, 4, 1) F(35, RG16Unorm, 4, 1) F(36, RG16Uint, 4, 1) F(37, RG16Snorm, 4, 1) F(38, RG16Sint, 4, 1)
    F(39, R32Float, 4, 1) F(40, Depth32Float, 4, 1) F(41, R32Float, 4, 1) F(42, R32Uint, 4, 1) F(43, R32Sint, 4, 1) F(45, Depth32Float_Stencil8, 8, 1) F(19, Depth32Float_Stencil8, 8, 1) F(21, Depth32Float_Stencil8, 8, 1) F(22, Depth32Float_Stencil8, 8, 1) F(44, Depth32Float_Stencil8, 8, 1) F(46, Depth32Float_Stencil8, 8, 1) F(47, Depth32Float_Stencil8, 8, 1) F(48, RG8Unorm, 2, 1) F(49, RG8Unorm, 2, 1) F(50, RG8Uint, 2, 1) F(51, RG8Snorm, 2, 1) F(52, RG8Sint, 2, 1)
    F(53, R16Float, 2, 1) F(54, R16Float, 2, 1) F(55, Depth16Unorm, 2, 1) F(56, R16Unorm, 2, 1) F(57, R16Uint, 2, 1) F(58, R16Snorm, 2, 1) F(59, R16Sint, 2, 1) F(60, R8Unorm, 1, 1) F(61, R8Unorm, 1, 1) F(62, R8Uint, 1, 1) F(63, R8Snorm, 1, 1) F(64, R8Sint, 1, 1) F(65, A8Unorm, 1, 1) F(67, RGB9E5Float, 4, 1)
    F(70, BC1_RGBA, 8, 4) F(71, BC1_RGBA, 8, 4) F(72, BC1_RGBA_sRGB, 8, 4) F(73, BC2_RGBA, 16, 4) F(74, BC2_RGBA, 16, 4) F(75, BC2_RGBA_sRGB, 16, 4) F(76, BC3_RGBA, 16, 4) F(77, BC3_RGBA, 16, 4) F(78, BC3_RGBA_sRGB, 16, 4) F(79, BC4_RUnorm, 8, 4) F(80, BC4_RUnorm, 8, 4) F(81, BC4_RSnorm, 8, 4)
    F(82, BC5_RGUnorm, 16, 4) F(83, BC5_RGUnorm, 16, 4) F(84, BC5_RGSnorm, 16, 4) F(87, BGRA8Unorm, 4, 1) F(88, BGRA8Unorm, 4, 1) F(90, BGRA8Unorm, 4, 1) F(91, BGRA8Unorm_sRGB, 4, 1) F(92, BGRA8Unorm, 4, 1) F(93, BGRA8Unorm_sRGB, 4, 1) F(94, BC6H_RGBUfloat, 16, 4) F(95, BC6H_RGBUfloat, 16, 4) F(96, BC6H_RGBFloat, 16, 4) F(97, BC7_RGBAUnorm, 16, 4) F(98, BC7_RGBAUnorm, 16, 4) F(99, BC7_RGBAUnorm_sRGB, 16, 4)
    }
    return (fmtinfo){f, 0, MTLPixelFormatInvalid, 0, 1}; }
static MTLVertexFormat vf(uint32_t f) { switch (f) { case 2: return MTLVertexFormatFloat4; case 3: return MTLVertexFormatUInt4; case 4: return MTLVertexFormatInt4; case 6: return MTLVertexFormatFloat3; case 7: return MTLVertexFormatUInt3; case 8: return MTLVertexFormatInt3; case 10: return MTLVertexFormatHalf4; case 11: return MTLVertexFormatUShort4Normalized; case 12: return MTLVertexFormatUShort4; case 13: return MTLVertexFormatShort4Normalized; case 14: return MTLVertexFormatShort4; case 16: return MTLVertexFormatFloat2; case 17: return MTLVertexFormatUInt2; case 18: return MTLVertexFormatInt2; case 24: return MTLVertexFormatUInt1010102Normalized; case 28: return MTLVertexFormatUChar4Normalized; case 30: return MTLVertexFormatUChar4; case 31: return MTLVertexFormatChar4Normalized; case 32: return MTLVertexFormatChar4; case 34: return MTLVertexFormatHalf2; case 35: return MTLVertexFormatUShort2Normalized; case 36: return MTLVertexFormatUShort2; case 37: return MTLVertexFormatShort2Normalized; case 38: return MTLVertexFormatShort2; case 41: return MTLVertexFormatFloat; case 42: return MTLVertexFormatUInt; case 43: return MTLVertexFormatInt; case 49: return MTLVertexFormatUChar2Normalized; case 50: return MTLVertexFormatUChar2; case 54: return MTLVertexFormatHalf; case 56: return MTLVertexFormatUShortNormalized; case 57: return MTLVertexFormatUShort; case 61: return MTLVertexFormatUCharNormalized; case 62: return MTLVertexFormatUChar; case 87: return MTLVertexFormatUChar4Normalized_BGRA; default: return MTLVertexFormatInvalid; } }
/* Direct3D lets a shader that reads signed integers be given unsigned ones, and the other way round (bone numbers: int4 fed by
   R8G8B8A8_UINT is common); Metal makes no such pipeline. The format of the other sign reads the same bits. An 8 or 16-bit
   value with its top bit set is then extended the other way: bone 128 and up, and negative values. */
static MTLVertexFormat vfas(uint32_t f, NSString *reads) {
    static const MTLVertexFormat same[][2] = {{MTLVertexFormatUInt, MTLVertexFormatInt}, {MTLVertexFormatUInt2, MTLVertexFormatInt2}, {MTLVertexFormatUInt3, MTLVertexFormatInt3}, {MTLVertexFormatUInt4, MTLVertexFormatInt4},
        {MTLVertexFormatUShort, MTLVertexFormatShort}, {MTLVertexFormatUShort2, MTLVertexFormatShort2}, {MTLVertexFormatUShort4, MTLVertexFormatShort4}, {MTLVertexFormatUChar, MTLVertexFormatChar}, {MTLVertexFormatUChar2, MTLVertexFormatChar2}, {MTLVertexFormatUChar4, MTLVertexFormatChar4}};
    MTLVertexFormat m = vf(f); int to = [reads isEqual:@"int"] ? 1 : [reads isEqual:@"uint"] ? 0 : -1;
    for (int i = 0; to >= 0 && i < 10; i++) if (same[i][!to] == m) return same[i][to];
    return m; }
static uint32_t fsize(uint32_t f) { if (f >= 5 && f <= 8) return 12; return fi(f, 0).bpp; }
/* ---- commands */
/* Optional D3D11 performance samples. The render thread never waits on a
   timing query. Completed command buffer totals can lag by in-flight work. */
static int timing;
static uint64_t gpu_ns, gpu_count, wait_ns, limit_ns;
static unsigned passes, maps, draws;
static void time_buffer(id<MTLCommandBuffer> b) {
    [b addCompletedHandler:^(id<MTLCommandBuffer> done) {
        double dt = done.GPUEndTime - done.GPUStartTime;
        if (dt > 0) {
            __atomic_fetch_add(&gpu_ns, (uint64_t)(dt * 1e9), __ATOMIC_RELAXED);
            __atomic_fetch_add(&gpu_count, 1, __ATOMIC_RELAXED);
        }
    }];
}
static void time_wait(id<MTLCommandBuffer> b) {
    uint64_t start = timing ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0;
    [b waitUntilCompleted];
    if (timing) wait_ns += clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start;
}
static void time_present(void) {
    static uint64_t then;
    static unsigned frames;
    static double worst;
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    static uint64_t prev;
    if (!then) { then = prev = now; return; }
    double ms = (now - prev) * 1e-6;
    prev = now;
    if (ms > worst) worst = ms;
    if (++frames < 120) return;
    double span = (now - then) * 1e-6;
    uint64_t gpu = __atomic_exchange_n(&gpu_ns, 0, __ATOMIC_RELAXED);
    uint64_t buffers = __atomic_exchange_n(&gpu_count, 0, __ATOMIC_RELAXED);
    fprintf(stderr, "d3d11 timing: %.1f fps, %.2f ms/frame, worst %.1f, GPU sum %.2f, waits %.2f, limit %.2f, %.1f buffers, %.1f passes, %.1f maps, %.1f draws\n",
            frames * 1000.0 / span, span / frames, worst, gpu * 1e-6 / frames, wait_ns * 1e-6 / frames,
            limit_ns * 1e-6 / frames, (double)buffers / frames, (double)passes / frames,
            (double)maps / frames, (double)draws / frames);
    wait_ns = limit_ns = passes = maps = draws = frames = 0;
    then = now; worst = 0;
}
/* what the program's threads did for one frame, and seconds of the thread that shows it. A hitch in the log says them (ios/PerfMonitor.h) */
static struct { _Atomic uint32_t draws, passes, uploads, textures; _Atomic uint64_t bytes; } g_did;
static __thread double t_screen, t_encoding, t_making;
static inline double secs_now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }
#include "../runtime/slow.h"
#include <stdatomic.h>
#ifdef DAISY_TOUCH_CONTROLLER
#define NEXT_DRAWABLE(l) ({ double at_ = secs_now(); id<CAMetalDrawable> got_ = daisy_next_drawable(l); t_screen += secs_now() - at_; got_; })
#define WAIT_FRONT() daisy_wait_front()
#define FRAME_SHOWN() daisy_frame_shown()
static void frame_parts(double pipelines, uint32_t made) {
    double s[4] = {0};
#if SLOW_LOG
    slow_frame(s);
#endif
    daisy_frame_detail(&(daisy_frame_parts){.pipelines = pipelines, .uploads = t_making, .screen = t_screen, .draws = t_encoding, .idle = s[0], .clock = s[1], .files = s[2], .running = s[3],
        .calls = atomic_exchange(&g_did.draws, 0), .passes = atomic_exchange(&g_did.passes, 0), .upload_count = atomic_exchange(&g_did.uploads, 0), .upload_kb = (uint32_t)(atomic_exchange(&g_did.bytes, 0) >> 10),
        .textures = atomic_exchange(&g_did.textures, 0), .new_pipelines = made});
    t_screen = t_encoding = t_making = 0; }
#define SHOW(c, d) daisy_show(c, d)
#define GPU_TIME(c) [c addCompletedHandler:^(id<MTLCommandBuffer> done) { daisy_gpu_ran(done.GPUStartTime, done.GPUEndTime); }]
#else
#define NEXT_DRAWABLE(l) [l nextDrawable]
#define WAIT_FRONT() (void)0
#define FRAME_SHOWN() (void)0
static void frame_parts(double pipelines, uint32_t made) {}
#define SHOW(c, d) [c presentDrawable:d]
#define GPU_TIME(c) (void)0
#endif
static int nclr; static void clears(void);
/* Command buffers are numbered as they are committed: g_ser is the number of the one being filled, g_done the last that finished. */
static uint64_t g_ser = 1; static _Atomic uint64_t g_done; static pthread_mutex_t g_donem = PTHREAD_MUTEX_INITIALIZER; static pthread_cond_t g_donec = PTHREAD_COND_INITIALIZER;
static void numbered(id<MTLCommandBuffer> c) { uint64_t n = g_ser++; [c addCompletedHandler:^(id<MTLCommandBuffer> b) { pthread_mutex_lock(&g_donem); if (g_done < n) g_done = n; pthread_cond_broadcast(&g_donec); pthread_mutex_unlock(&g_donem); }]; }
/* A buffer that the processor fills. When the system has no addresses for one, what nobody uses is given back first. Still nil: whoever asks waits for
   the GPU and writes where the old contents were. */
static id<MTLBuffer> fresh(NSUInteger n) {
#ifdef W64_TEST_REFUSE
    extern int g_refuse; if (g_refuse) return nil;
#endif
    id<MTLBuffer> b = [g_dev newBufferWithLength:n options:MTLResourceStorageModeShared]; for (int i = 0; !b && i < 4 && w64_make_room(n); i++) b = [g_dev newBufferWithLength:n options:MTLResourceStorageModeShared]; return b; }
static void flush(int wait);
/* A constant, vertex or index buffer the program discards comes back once the GPU is past everything that could read it. Making a new one
   for each Map is a call into the kernel, thousands of times a frame. */
static struct { NSUInteger len; struct { id<MTLBuffer> b; uint64_t ser; uint32_t used; } *q; uint32_t at, n, cap; } g_pool[256]; static uint64_t g_pooled;
static id<MTLBuffer> renewed(id<MTLBuffer> old, uint32_t bind, uint32_t size) {   /* takes old, gives one of the same length with undefined contents, and zeros behind its size (reach) */
    NSUInteger len = old.length; uint32_t h = (uint32_t)(len >> 8) * 2654435761u >> 24, k = 0; while (k < 256 && g_pool[(h + k) & 255].len && g_pool[(h + k) & 255].len != len) k++;
    if (k == 256 || bind & ~7u) { id<MTLBuffer> b = fresh(len); if (!b) { flush(1); return old; } [old release]; return b; }
    typeof(&g_pool[0]) p = &g_pool[(h + k) & 255]; p->len = len; uint32_t used = 0; id<MTLBuffer> b = nil; if (p->n && p->q[p->at].ser <= g_done) { b = p->q[p->at].b; used = p->q[p->at].used; p->at = (p->at + 1) % p->cap; p->n--; g_pooled -= len; }
    if (!b && !(b = fresh(len))) { flush(1); return old; }
    if (g_pooled + len > 64u << 20) [old release]; else {
        if (p->n == p->cap) { uint32_t c = p->cap ? 2 * p->cap : 8; typeof(p->q) q = malloc(c * sizeof *q); for (uint32_t i = 0; i < p->n; i++) q[i] = p->q[(p->at + i) % p->cap]; free(p->q); p->q = q; p->cap = c; p->at = 0; }
        uint32_t e = (p->at + p->n++) % p->cap; p->q[e].b = old; p->q[e].ser = g_ser; p->q[e].used = size; g_pooled += len; }
    if (used > size) memset((char *)b.contents + size, 0, used - size);   /* behind what its last owner had it is zeros already */
    return b; }
/* When the GPU fails in the middle of a job, Metal turns away everything that its queue is given afterwards: the picture stands still for good, half drawn, while the program
   runs on (Halo: Reach). Each job is therefore watched. One that failed says which pass it was in and what that drew with, and what follows goes to a new queue. */
struct pass { uint32_t no, n, w, h, fmt[9]; char sh[40][2][24]; }; static struct pass g_passes[512]; static uint32_t g_passn; static _Atomic int g_failed;
static NSString *pass_open(void) { struct pass *p = &g_passes[++g_passn & 511]; p->no = g_passn; p->n = p->w = p->h = 0; memset(p->fmt, 0, sizeof p->fmt); return [NSString stringWithFormat:@"%u", g_passn]; }
static void pass_draws(const obj *a, const obj *b) { struct pass *p = &g_passes[g_passn & 511]; char (*q)[24] = p->sh[p->n++ % 40]; strlcpy(q[0], a ? a->name : "-", 24); strlcpy(q[1], b ? b->name : "-", 24); }
static void pass_says(const char *how, uint32_t no) { struct pass *p = &g_passes[no & 511]; char t[2400]; int n = snprintf(t, sizeof t, "d3d11:   %s pass %u", how, no);
    if (no && p->no == no) { n += snprintf(t + n, sizeof t - n, ", %ux%u, targets", p->w, p->h); for (int k = 0; k < 9; k++) if (p->fmt[k]) n += snprintf(t + n, sizeof t - n, " %u", p->fmt[k]); n += snprintf(t + n, sizeof t - n, ", %u pipelines:", p->n);
        for (uint32_t k = p->n > 40 ? p->n - 40 : 0; k < p->n && n < (int)sizeof t - 60; k++) n += snprintf(t + n, sizeof t - n, " %s+%s", p->sh[k % 40][0], p->sh[k % 40][1]); }
    fprintf(stderr, "%s\n", t); }
static uint32_t g_passes_from;   /* the last pass of the job before the open one */
static void watched(id<MTLCommandBuffer> c) { uint32_t from = g_passes_from + 1, to = g_passn; g_passes_from = to; [c addCompletedHandler:^(id<MTLCommandBuffer> b) { if (b.status != MTLCommandBufferStatusError) return; static _Atomic int said; g_failed = 1; if (said++ >= 6) return;
    fprintf(stderr, "d3d11: GPU error: %s\n", b.error.localizedDescription.UTF8String); int known = 0;
    for (id<MTLCommandBufferEncoderInfo> i in b.error.userInfo[MTLCommandBufferEncoderInfoErrorKey]) { int in = i.errorState == MTLCommandEncoderErrorStateFaulted; if (in || i.errorState == MTLCommandEncoderErrorStateAffected) { known |= in; pass_says(in ? "failed in" : "also hit", (uint32_t)i.label.intValue); } }
    for (uint32_t k = from; !known && k <= to && k < from + 100; k++) pass_says("may be in", k); }]; }
static id<MTLCommandBuffer> cb(void) { if (nclr) clears(); if (!g_cb) { static MTLCommandBufferDescriptor *d; if (!d) { d = [MTLCommandBufferDescriptor new]; d.errorOptions = MTLCommandBufferErrorOptionEncoderExecutionStatus; } g_cb = [[g_q commandBufferWithDescriptor:d] retain]; } return g_cb; }
static void new_queue(void) { static int n; g_failed = 0; if (n++ >= 20) return; [g_last waitUntilCompleted]; g_failed = 0; id<MTLCommandQueue> q = [g_dev newCommandQueue]; if (!q) return;   /* the old one stays: another thread may be uploading through it */
    tiles_queue(q); g_q = q; fprintf(stderr, "d3d11: drawing goes on in a new queue (%d%s)\n", n, n == 20 ? ", the last" : ""); }
static void hand_woken(void);
static void flush(int wait) { end_enc(); if (g_ngone) reap(); if (nclr) clears(); hand_woken(); if (g_cb) { if (timing) time_buffer(g_cb); if (g_rec) rec_late(g_cb); numbered(g_cb); watched(g_cb); GPU_TIME(g_cb); tiles_free(g_cb); [g_cb commit]; [g_last release]; g_last = g_cb; g_cb = nil; if (g_failed) new_queue(); } if (wait && g_last) { time_wait(g_last); } }
static id<MTLBlitCommandEncoder> blit(void) { end_enc(); return [cb() blitCommandEncoder]; }
static uint32_t mipd(uint32_t v, uint32_t m) { v >>= m; return v ? v : 1; }
static void pitch(const obj *t, uint32_t m, uint32_t *row, uint32_t *rows) { fmtinfo f = fi(t->fmt, t->bind & 0x40); *row = (mipd(t->w, m) + f.blk - 1) / f.blk * f.bpp; *rows = (mipd(t->h, m) + f.blk - 1) / f.blk; }
/* ---- creation */
/* A large buffer that only the GPU writes is in a file (disk_memory.h), so that iOS does not count it. The rest behind its size is zero, as for others. */
static id<MTLBuffer> in_file(NSUInteger n, MTLResourceOptions how) { n = (n + 65535) & ~(NSUInteger)65535; int small = n < W64_BIG; void *p = small ? w64_pages_take(n) : w64_disk_filled(n); if (!p) return nil;
    id<MTLBuffer> b = [g_dev newBufferWithBytesNoCopy:p length:n options:how deallocator:^(void *q, NSUInteger l) { if (small) w64_pages_give(q, l); else munmap(q, l); }];
    if (!b) { if (small) w64_pages_give(p, n); else munmap(p, n); } return b; }
static id<MTLBuffer> filed(uint32_t size, uint32_t usage, uint32_t bind, uint32_t cpu) { return size < 65536 || usage > 1 || cpu || bind & 4 ? nil : in_file(size, MTLResourceStorageModeShared); }
static uint32_t mkbuffer(const uint32_t *d, void **init, obj **out) { POOL;
    if (!out) return 1; obj *o = mk(K_BUF, "ID3D11Buffer", "ID3D11DeviceChild ID3D11Resource"); o->size = d[0]; o->usage = d[1]; o->bind = d[2]; o->cpu = d[3]; o->misc = d[4]; o->stride = d[5];
    o->buf = filed(d[0], d[1], d[2], d[3]); if (!o->buf) o->buf = [g_dev newBufferWithLength:(d[0] + 255) & ~255u options:MTLResourceStorageModeShared]; for (int i = 0; !o->buf && i < 4 && w64_make_room(d[0]); i++) o->buf = [g_dev newBufferWithLength:(d[0] + 255) & ~255u options:MTLResourceStorageModeShared]; if (init && init[0]) memcpy(o->buf.contents, init[0], d[0]);
    *out = o; return 0; }
M(ID3D11Device, CreateBuffer, uint32_t, obj *t, const uint32_t *d, void **init, obj **out) { return mkbuffer(d, init, out); }
/* D3D11 creates resources from any thread. A texture's initial data is written through its own command buffer, committed
   at once: the queue runs it before any later frame, and the context's encoder (another thread's) is never touched.
   Sharing it made a loader thread end the render thread's pass and encode into the same buffer: random driver crashes. */
/* Where the system allows the app too little memory (iOS stops it at the limit), a large detailed texture leaves out its
   largest level: a quarter of the memory for half the sharpness. The program still sees the texture it made; what it
   writes to that level is dropped. Only compressed pictures with all their levels that nothing draws into: a smaller
   copy of the same picture is there already, and the coordinates a shader samples with run from 0 to 1. */
uint64_t w64_memory_limit(void);
static int half_size(uint32_t w, uint32_t h, uint32_t mips, uint32_t blk) {   /* for Direct3D 12 too (d3d12.h) */
    static int on = -1;
    if (on < 0) { uint64_t m = w64_memory_limit(); const char *e = getenv("W64_HALF_TEXTURES"); on = e ? atoi(e) != 0 : m && m < 4608ull << 20; if (on) fprintf(stderr, "Direct3D: textures of 1024 and more are kept at half their size (%llu MB allowed for everything)\n", (unsigned long long)(m >> 20)); }
    return on && blk > 1 && (w > h ? w : h) >= 1024 && (w > h ? h : w) >= 16 && mips > 4;
}
static int halved(const obj *o, uint32_t blk) { return o->dim == 2 && o->usage < 2 && o->bind == 8 && !(o->misc & ~4u) && o->samples == 1 && half_size(o->w, o->h, o->mips, blk); }
#include "d3d11_tiles.h"
static __thread int t_creating; static __thread id<MTLCommandBuffer> t_last;   /* this thread's last committed upload */
static void upload(obj *o, uint32_t sub, const uint8_t *p, uint32_t rowp, uint32_t slp, const uint32_t *box) {
    uint32_t m = sub % o->mips, a = sub / o->mips; if (m < o->skip || (!t_creating && update_file(o, sub, p, rowp, slp, box))) return; fmtinfo f = fi(o->fmt, o->bind & 0x40); uint32_t x = box ? box[0] : 0, y = box ? box[1] : 0, z = box ? box[2] : 0, w = box ? box[3] - x : mipd(o->w, m), h = box ? box[4] - y : mipd(o->h, m), d = box ? box[5] - z : o->dim == 3 ? mipd(o->d, m) : 1;
    uint32_t row = (w + f.blk - 1) / f.blk * f.bpp, rows = (h + f.blk - 1) / f.blk; g_did.uploads++; g_did.bytes += (uint64_t)row * rows * d; id<MTLBuffer> b = fresh((NSUInteger)row * rows * d);
    /* a loader thread can have many uploads in flight, each holding its staging buffer until the GPU runs it, and then a
       large staging buffer is refused (FFXIV: three 4 MB BC7 textures lost). Wait for this thread's last upload, try
       again, and if that still fails send the rows in two halves. */
    if (!b && o->tex && t_last) { time_wait(t_last); [t_last release]; t_last = nil; b = fresh((NSUInteger)row * rows * d); }
    if (!b && o->tex && rows > 1 && o->tex.pixelFormat != MTLPixelFormatDepth32Float_Stencil8) { uint32_t hr = rows / 2, bx[6] = {x, y, z, x + w, y + hr * f.blk, z + d}; upload(o, sub, p, rowp, slp, bx);
        bx[1] = y + hr * f.blk; bx[4] = y + h; upload(o, sub, p + (size_t)hr * rowp, rowp, slp, bx); return; }
    if (!b || !o->tex) { fprintf(stderr, "d3d11: upload skipped: format %u %ux%ux%u, bytes %u, texture %s\n", o->fmt, w, h, d, row * rows * d, o->tex ? "ok" : "MISSING"); [b release]; return; }
    if (o->tex.pixelFormat != MTLPixelFormatDepth32Float_Stencil8) for (uint32_t k = 0; k < d; k++) for (uint32_t r = 0; r < rows; r++) memcpy((uint8_t *)b.contents + (NSUInteger)(k * rows + r) * row, p + (size_t)k * slp + (size_t)r * rowp, row);
    if (o->tex.pixelFormat == MTLPixelFormatDepth32Float_Stencil8) {
        /* depth+stencil storage takes only a depth plane of floats (Metal refuses a plain copy; the driver crashed on one).
           D24S8 data (formats 44-47) is 4 bytes a texel: 24-bit depth scaled to float. 32-bit depth formats (19-22) carry
           the float in the first 4 of 8 bytes. Stencil initial data is dropped. */
        int d24 = o->fmt >= 44 && o->fmt <= 47; uint32_t sb = d24 ? 4 : 8; [b release]; b = [g_dev newBufferWithLength:(NSUInteger)w * h * d * 4 options:MTLResourceStorageModeShared]; float *df = b.contents;
        for (uint32_t k = 0; k < d; k++) for (uint32_t r = 0; r < h; r++) for (uint32_t c = 0; c < w; c++) { const uint8_t *q = p + (size_t)k * slp + (size_t)r * rowp + (size_t)c * sb;
            df[((size_t)k * h + r) * w + c] = d24 ? (float)(*(const uint32_t *)q & 0xffffff) / 16777215.0f : *(const float *)q; }
        row = w * 4; rows = h;
        /* NVK writes a depth image from a buffer by drawing, and that draw crashes inside a blit pass. Starting depth is
           almost always one value everywhere: set it with a clear instead (what a Windows driver does too). */
        size_t nf = (size_t)w * h * d, i = 1; while (i < nf && df[i] == df[0]) i++;
        if (i == nf && !box) { float v = df[0]; [b release]; id<MTLCommandBuffer> uc = t_creating ? [g_q commandBuffer] : nil; if (!uc) end_enc();
            MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor]; rp.depthAttachment.texture = o->tex; rp.depthAttachment.level = m; rp.depthAttachment.slice = a;
            rp.depthAttachment.loadAction = MTLLoadActionClear; rp.depthAttachment.clearDepth = v; rp.depthAttachment.storeAction = MTLStoreActionStore;
            rp.stencilAttachment.texture = o->tex; rp.stencilAttachment.level = m; rp.stencilAttachment.slice = a; rp.stencilAttachment.loadAction = MTLLoadActionClear; rp.stencilAttachment.storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> re = [(uc ? uc : cb()) renderCommandEncoderWithDescriptor:rp]; [re endEncoding]; if (uc) [uc commit]; return; }
        static int said; if (!said++) fprintf(stderr, "d3d11: depth initial data that is not one value is not uploaded (format %u)\n", o->fmt);
        [b release]; return;
    }
    static int ul = -1; if (ul < 0) ul = getenv("W64_UPLOADLOG") != 0; if (ul) fprintf(stderr, "d3d11: upload fmt %u -> mtl %lu, %ux%ux%u level %u slice %u, row %u; texture %lux%lu, %lu levels, %lu slices\n", o->fmt, (unsigned long)o->tex.pixelFormat, w, h, d, m, a, row, (unsigned long)o->tex.width, (unsigned long)o->tex.height, (unsigned long)o->tex.mipmapLevelCount, (unsigned long)o->tex.arrayLength);
    written(o, sub, x, y, w, h); id<MTLCommandBuffer> uc = t_creating ? [g_q commandBuffer] : nil; id<MTLBlitCommandEncoder> e = uc ? [uc blitCommandEncoder] : blit(); MTLBlitOption op = o->tex.pixelFormat == MTLPixelFormatDepth32Float_Stencil8 ? MTLBlitOptionDepthFromDepthStencil : MTLBlitOptionNone;
    [e copyFromBuffer:b sourceOffset:0 sourceBytesPerRow:row sourceBytesPerImage:(NSUInteger)row * rows sourceSize:MTLSizeMake(w, h, d) toTexture:o->tex destinationSlice:a destinationLevel:m - o->skip destinationOrigin:MTLOriginMake(x, y, z) options:op]; [e endEncoding]; if (uc) { [uc commit]; [t_last release]; t_last = [uc retain]; } [b release]; }
/* Whether a texture can be looked at in formats that lay its bits out differently: made without a type, or written as an image.
   Metal keeps what is drawn to any other compressed on the chip, and views that only add or drop sRGB need no permission. */
static int recast(uint32_t fmt, uint32_t bind) { switch (fmt) { case 90: case 92: return bind & 0x80; case 1: case 9: case 15: case 19: case 23: case 27: case 33: case 39: case 44: case 48: case 53: case 60: case 79: case 82: case 94: return 1; } return bind & 0x80 && fmt >= 41 && fmt <= 43; }
static MTLTextureType textype(const obj *o) { return o->dim == 3 ? MTLTextureType3D : o->misc & 4 ? o->arr > 6 ? MTLTextureTypeCubeArray : MTLTextureTypeCube : o->samples > 1 ? o->arr > 1 ? MTLTextureType2DMultisampleArray : MTLTextureType2DMultisample : o->arr > 1 ? MTLTextureType2DArray : MTLTextureType2D; }
/* the Metal texture that o's description asks for, with nothing in it. parts: only one that gets its memory in parts (d3d11_tiles.h), or nil */
static id<MTLTexture> newtex(obj *o, int parts) { g_did.textures++; fmtinfo f = fi(o->fmt, o->bind & 0x40); uint32_t w = o->w, h = o->h, dep = o->d, mips = o->mips, arr = o->arr, fmt = o->fmt, samp = o->samples, bind = o->bind, misc = o->misc; int dim = o->dim;
    MTLTextureDescriptor *t = [MTLTextureDescriptor new]; t.pixelFormat = f.pf; t.width = mipd(w, o->skip); t.height = mipd(h, o->skip); t.mipmapLevelCount = mips - o->skip; t.storageMode = MTLStorageModePrivate; t.usage = MTLTextureUsageShaderRead | (recast(fmt, bind) ? MTLTextureUsagePixelFormatView : 0) | (bind & 0x60 ? MTLTextureUsageRenderTarget : 0) | (bind & 0x80 ? MTLTextureUsageShaderWrite : 0); if ((bind & 0x80) && (f.pf == MTLPixelFormatR32Uint || f.pf == MTLPixelFormatR32Sint)) { if (@available(macOS 14.0, *)) t.usage |= MTLTextureUsageShaderAtomic; }
    if (misc & 1 && f.blk == 1) t.usage |= MTLTextureUsageRenderTarget;
    t.textureType = textype(o); if (dim == 3) t.depth = dep; else if (misc & 4) t.arrayLength = arr > 6 ? arr / 6 : 1; else { t.arrayLength = arr; if (samp > 1) t.sampleCount = samp; }
    id<MTLTexture> x = parts ? tiles_make(o, t) : nil; if (!parts) { x = [g_dev newTextureWithDescriptor:t]; for (int i = 0; !x && i < 4 && w64_make_room([g_dev heapTextureSizeAndAlignWithDescriptor:t].size); i++) x = [g_dev newTextureWithDescriptor:t]; } [t release]; return x; }
static void movable(obj *o);
static uint32_t mktex(int dim, uint32_t w, uint32_t h, uint32_t dep, uint32_t mips, uint32_t arr, uint32_t fmt, uint32_t samp, uint32_t usage, uint32_t bind, uint32_t cpu, uint32_t misc, uint64_t *init, obj **out) { POOL;
    fmtinfo f = fi(fmt, bind & 0x40); if (f.pf == MTLPixelFormatInvalid) { fprintf(stderr, "d3d11: texture format %u not handled\n", fmt); return E_INVALIDARG; }
    uint32_t mx = w > h ? w : h; if (dim == 3 && dep > mx) mx = dep; uint32_t full = 32 - __builtin_clz(mx); if (!mips) mips = full; if (!out) return 1;
    static const char *const nm[] = {0, "ID3D11Texture1D", "ID3D11Texture2D", "ID3D11Texture3D"}; obj *o = mk(K_TEX, nm[dim], "ID3D11DeviceChild ID3D11Resource");
    o->w = w; o->h = h; o->d = dep; o->mips = mips; o->arr = arr; o->fmt = fmt; o->samples = samp ? samp : 1; o->dim = dim; o->usage = usage; o->bind = bind; o->cpu = cpu; o->misc = misc;
    if (usage == 3 || usage == 2) { o->stgpitch = calloc(16 + (size_t)arr * mips, 4); o->stgoff = o->stgpitch + 16; uint32_t n = 0; for (uint32_t a = 0; a < arr; a++) for (uint32_t m = 0; m < mips; m++) { uint32_t r, rs; pitch(o, m, &r, &rs); r = (r + 255) & ~255u; o->stgpitch[m] = r; o->stgoff[a * mips + m] = n; n += r * rs * (dim == 3 ? mipd(dep, m) : 1); } o->stg = [g_dev newBufferWithLength:n options:MTLResourceStorageModeShared]; }
    if (usage == 3) { if (init) for (uint32_t s = 0; s < arr * mips; s++) { uint32_t r, rs; pitch(o, s % mips, &r, &rs); for (uint32_t y = 0; y < rs; y++) memcpy((uint8_t *)o->stg.contents + o->stgoff[s] + y * o->stgpitch[s % mips], (uint8_t *)init[2*s] + y * (uint32_t)init[2*s+1], r); } *out = o; return 0; }
    if (halved(o, f.blk)) o->skip = 1; if (!init && (o->tex = newtex(o, 1))) { *out = o; return 0; } if (start_in_file(o, init)) { movable(o); *out = o; return 0; } o->tex = newtex(o, 0); if (!o->tex) return E_FAIL;
    if (init) { t_creating = 1; for (uint32_t s = 0; s < arr * mips; s++) if (init[2*s]) upload(o, s, (void *)init[2*s], (uint32_t)init[2*s+1], init[2*s+1] >> 32, 0); t_creating = 0; }
    movable(o); *out = o; return 0; }
M(ID3D11Device, CreateTexture2D, uint32_t, obj *t, const uint32_t *d, uint64_t *i, obj **o) { return mktex(2, d[0], d[1], 1, d[2], d[3], d[4], d[5], d[7], d[8], d[9], d[10], i, o); }
M(ID3D11Device, CreateTexture1D, uint32_t, obj *t, const uint32_t *d, uint64_t *i, obj **o) { return mktex(1, d[0], 1, 1, d[1], d[2], d[3], 1, d[4], d[5], d[6], d[7], i, o); }
M(ID3D11Device, CreateTexture3D, uint32_t, obj *t, const uint32_t *d, uint64_t *i, obj **o) { return mktex(3, d[0], d[1], d[2], d[3], 1, d[4], 1, d[5], d[6], d[7], d[8], i, o); }
static obj *view(int kind, const char *iface, obj *r) { obj *o = mk(kind, iface, "ID3D11DeviceChild ID3D11View"); o->res = r; c_addref(r); return o; }
static id<MTLTexture> tview(obj *r, uint32_t fmt, MTLTextureType ty, uint32_t m, uint32_t nm, uint32_t s, uint32_t ns) {
    /* UINT_MAX means all remaining levels or array slices in a D3D view. */
    if (m >= r->mips || s >= r->arr) return nil;
    if (nm == ~0u) nm = r->mips - m;
    if (ns == ~0u) ns = r->arr - s;
    if (!nm || nm > r->mips - m || !ns || ns > r->arr - s) return nil;
    MTLPixelFormat pf = r->bind & 0x40 ? r->tex.pixelFormat : fi(fmt, 0).pf; if (pf == MTLPixelFormatInvalid) pf = r->tex.pixelFormat;
    if (r->bind & 0x40 && (fmt == 47 || fmt == 22)) pf = MTLPixelFormatX32_Stencil8;
    if (pf == r->tex.pixelFormat && ty == r->tex.textureType && !m && nm == r->mips && !s && ns == r->arr) return [r->tex retain];
    if (r->skip) { uint32_t e = m + nm > r->skip ? m + nm - r->skip : 1; m = m > r->skip ? m - r->skip : 0; nm = e - m; }
    /* X24_TYPELESS_G8_UINT and X32_TYPELESS_G8X24_UINT: Direct3D has the stencil in green, Metal in red. Shaders read green
       and got 0, so what they made of a stencil was wrong everywhere (the icons of Cohtml's interfaces were solid boxes). */
    if (pf == MTLPixelFormatX32_Stencil8) return [r->tex newTextureViewWithPixelFormat:pf textureType:ty levels:NSMakeRange(m, nm) slices:NSMakeRange(s, ns) swizzle:MTLTextureSwizzleChannelsMake(MTLTextureSwizzleZero, MTLTextureSwizzleRed, MTLTextureSwizzleZero, MTLTextureSwizzleOne)];
    return [r->tex newTextureViewWithPixelFormat:pf textureType:ty levels:NSMakeRange(m, nm) slices:NSMakeRange(s, ns)]; }
#include "d3d11_park.h"
#include "d3d11_list.h"
/* what a view made without a description describes: the whole resource */
static void defdesc(obj *o, obj *r, uint32_t f, int srv) { o->desc[0] = f; if (r->kind == K_BUF) { o->desc[1] = 1; o->desc[3] = r->size / (r->stride ? r->stride : 4); return; } int ms = r->samples > 1, ar = r->arr > 1; uint32_t ds = r->dim; if (srv) { o->desc[1] = r->dim == 3 ? 8 : r->misc & 4 ? (r->arr > 6 ? 10 : 9) : r->dim == 1 ? 2 + ar : ms ? 6 + ar : 4 + ar; o->desc[2] = 0; o->desc[3] = r->mips; o->desc[5] = r->misc & 4 ? r->arr / 6 : r->arr; } else { o->desc[1] = r->dim == 3 ? 8 : r->dim == 1 ? 2 + ar : ms ? 6 + ar : 4 + ar; o->desc[4] = r->dim == 3 ? r->d : r->arr; } }
/* A typed view of a buffer is a texture over the memory the buffer had when it was made. Map with DISCARD and a whole
   UpdateSubresource give the buffer other memory, and the view then has to follow: a shader read what the buffer held at
   first (the light lists Farming Simulator 2019 fills for every frame). */
static id<MTLTexture> buftex(obj *o) {
    fmtinfo q = fi(o->vfmt, 0); MTLTextureDescriptor *td = [MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:q.pf width:o->num resourceOptions:MTLResourceStorageModeShared usage:MTLTextureUsageShaderRead | (o->kind == K_UAV ? MTLTextureUsageShaderWrite : 0)];
    return [o->res->buf newTextureWithDescriptor:td offset:(NSUInteger)o->first * q.bpp bytesPerRow:((NSUInteger)o->num * q.bpp + 255) & ~255ul]; }
static id<MTLTexture> viewtex(obj *o) {
    if (o->res->kind == K_BUF && o->tex && o->tex.buffer != o->res->buf) { [o->tex release]; o->tex = buftex(o); }
    if (o->tex) o->res->seen = g_sec; else if (o->res->moves) wake(o->res, 0);
    return o->tex; }
M(ID3D11Device, CreateShaderResourceView, uint32_t, obj *t, obj *r, const uint32_t *d, obj **out) { POOL;
    if (!out) return 1; obj *o = view(K_SRV, "ID3D11ShaderResourceView", r); uint32_t dim = d ? d[1] : 0, f = d && d[0] ? d[0] : r->fmt; o->vfmt = f; if (d) memcpy(o->desc, d, 24); else defdesc(o, r, f, 1);
    if (r->kind == K_BUF) { o->first = d ? d[2] : 0; o->num = d ? d[3] : r->size / (r->stride ? r->stride : 4); o->vdim = 1;
        if (f && !(r->misc & 0x60)) o->tex = buftex(o);
        *out = o; return 0; }
    int parks = r->moves; if (parks) pthread_mutex_lock(&g_parkm);   /* until the view is in the texture's list. One that is in a file stays there: the first use of the view brings it back */
    uint32_t m = 0, nm = r->mips, s = 0, ns = r->arr; int filed = parks && r->shelf; MTLTextureType ty = filed ? textype(r) : r->tex.textureType;
    if (d) { m = d[2]; nm = d[3]; switch (dim) { case 2: case 4: ty = MTLTextureType2D; ns = 1; break; case 3: case 5: ty = MTLTextureType2DArray; s = d[4]; ns = d[5]; break; case 6: m = 0; nm = 1; break; case 7: m = 0; nm = 1; s = d[2]; ns = d[3]; break; case 8: ty = MTLTextureType3D; ns = 1; break; case 9: ty = MTLTextureTypeCube; ns = 6; break; case 10: ty = MTLTextureTypeCubeArray; s = d[4]; ns = d[5] == ~0u ? ~0u : d[5] * 6; break; } }
    if (nm == ~0u) nm = r->mips - m; if (ns == ~0u) ns = r->arr - s; o->vmip = m; o->vdim = dim; int fits = m < r->mips && s < r->arr && nm && nm <= r->mips - m && ns && ns <= r->arr - s; o->tex = filed ? nil : tview(r, f, ty, m, nm, s, ns);
    if (parks) { if (o->tex || (filed && fits)) { uint32_t k[5] = {(uint32_t)ty, m, nm, s, ns}; memcpy(o->look, k, sizeof k); if ((o->views = r->views)) o->views->from = &o->views; o->from = &r->views; r->views = o; } pthread_mutex_unlock(&g_parkm); } if (!o->tex && !(filed && fits)) return E_FAIL; *out = o; return 0; }
/* the part of a texture that a view to draw or write through shows. One that is in a file stays there, as for a view to read */
static int part_shown(obj *o, obj *r, uint32_t f, MTLTextureType ty, uint32_t m, uint32_t nm, uint32_t s, uint32_t ns) {
    int parks = r->moves; if (parks) pthread_mutex_lock(&g_parkm); int ok = m < r->mips && s < r->arr; if (!parks || !r->shelf) { o->tex = tview(r, f, ty, m, nm, s, ns); ok = o->tex != nil; }
    if (parks) { if (ok) { uint32_t k[5] = {(uint32_t)ty, m, nm, s, ns}; memcpy(o->look, k, sizeof k); if ((o->views = r->views)) o->views->from = &o->views; o->from = &r->views; r->views = o; } pthread_mutex_unlock(&g_parkm); } return ok; }
M(ID3D11Device, CreateUnorderedAccessView, uint32_t, obj *t, obj *r, const uint32_t *d, obj **out) { POOL;
    if (!out) return 1; obj *o = view(K_UAV, "ID3D11UnorderedAccessView", r); uint32_t f = d && d[0] ? d[0] : r->fmt; o->vfmt = f; if (d) memcpy(o->desc, d, 20); else defdesc(o, r, f, 0);
    if (r->kind == K_BUF) { o->first = d ? d[2] : 0; o->num = d ? d[3] : r->size / (r->stride ? r->stride : 4); if (f && !(r->misc & 0x60)) o->tex = buftex(o); *out = o; return 0; }
    uint32_t m = d ? d[2] : 0, s = 0, ns = r->arr; MTLTextureType ty = textype(r); if (d && d[1] == 4) { ty = MTLTextureType2D; ns = 1; } if (d && d[1] == 5) { ty = MTLTextureType2DArray; s = d[3]; ns = d[4]; } o->vmip = m; if (!part_shown(o, r, f, ty, m, 1, s, ns)) return E_FAIL; *out = o; return 0; }
M(ID3D11Device, CreateRenderTargetView, uint32_t, obj *t, obj *r, const uint32_t *d, obj **out) { POOL;
    if (!out) return 1; obj *o = view(K_RTV, "ID3D11RenderTargetView", r); o->vfmt = d && d[0] ? d[0] : r->fmt; o->vcount = r->arr; if (d) memcpy(o->desc, d, 20); else defdesc(o, r, o->vfmt, 0);
    if (d) { uint32_t dim = d[1]; if (dim == 4 || dim == 2) { o->vmip = d[2]; o->vcount = 1; } if (dim == 5 || dim == 3) { o->vmip = d[2]; o->vslice = d[3]; o->vcount = d[4]; } if (dim == 7) { o->vslice = d[2]; o->vcount = d[3]; } if (dim == 8) { o->vmip = d[2]; o->vslice = d[3]; o->vcount = d[4]; } }
    if (r->dim == 3 && (!d || o->vcount == ~0u)) o->vcount = mipd(r->d, o->vmip) - o->vslice; if (o->vcount == ~0u) o->vcount = r->arr - o->vslice; if (!part_shown(o, r, o->vfmt, textype(r), 0, r->mips, 0, r->arr)) return E_FAIL; *out = o; return 0; }
M(ID3D11Device, CreateDepthStencilView, uint32_t, obj *t, obj *r, const uint32_t *d, obj **out) { POOL;
    if (!out) return 1; obj *o = view(K_DSV, "ID3D11DepthStencilView", r); o->vfmt = d && d[0] ? d[0] : r->fmt; o->vcount = 1; if (d) { o->keeps = d[2] & 3; if (d[1] == 3) o->vmip = d[3]; if (d[1] == 4) { o->vmip = d[3]; o->vslice = d[4]; o->vcount = d[5]; } if (d[1] == 6) { o->vslice = d[3]; o->vcount = d[4]; } } o->tex = [r->tex retain]; *out = o; return 0; }
/* ---- shaders: found by the hash of their bytecode */
static uint64_t fnv(const uint8_t *p, uint64_t n) { uint64_t h = 0xcbf29ce484222325ull; while (n--) { h ^= *p++; h *= 0x100000001b3ull; } return h; }
static id<MTLFunction> from_source(const char *name, NSString *src) {
    MTLCompileOptions *o = [[MTLCompileOptions new] autorelease]; o.fastMathEnabled = NO; NSError *e = nil;
    if (strncmp(name, "vs_", 3) && strncmp(name, "ds_", 3)) if (@available(macOS 15.0, iOS 18.0, *)) { o.mathMode = MTLMathModeRelaxed; o.mathFloatingPointFunctions = MTLMathFloatingPointFunctionsFast; }   /* as in tools/build_dx11lib.py */
    id<MTLLibrary> l = [g_dev newLibraryWithSource:small_source(src) options:o error:&e]; id<MTLFunction> f = small_first(l, [NSString stringWithUTF8String:name]); [l release];
    if (!f) fprintf(stderr, "d3d11: shader source %s did not compile: %s\n", name, e.localizedDescription.UTF8String ?: "no such function");
    return f;
}
/* A shader the app's library lacks is rewritten to Metal source, and the system compiles that, which takes a tenth of a
   second or more the first time: long enough to see at a draw. The system keeps what it compiled, so a later run gets the
   same source back at once. A shader is therefore made ahead, on threads of their own, from the moment the program creates
   it: first the ones an earlier run drew with, then others up to a limit, because a program may create thousands it never
   draws with. */
enum { AHEAD = 1000 };
static pthread_mutex_t g_madem = PTHREAD_MUTEX_INITIALIZER; static pthread_cond_t g_madec = PTHREAD_COND_INITIALIZER;
static NSMutableDictionary *g_made;     /* name: [function or null, bindings], [] when it cannot be made, null while a thread makes it */
static NSMutableSet *g_drawn; static FILE *g_drawnf; static NSOperationQueue *g_ahead; static int g_others;
#if TARGET_OS_IOS || defined(DAISY_SHADERS_HERE)       /* the latter for a test on a Mac */
/* iOS starts no helper, so the app rewrites a shader itself (w64/dxbc.c, well under a millisecond). The names of the ones
   it drew with are kept in the app's caches. */
#include "dxbc.h"
static void drawn_before(void) {       /* with g_madem held */
    if (g_made) return;
    g_made = [NSMutableDictionary new]; g_drawn = [NSMutableSet new]; g_ahead = [NSOperationQueue new]; g_ahead.maxConcurrentOperationCount = MAX(2, (NSInteger)NSProcessInfo.processInfo.activeProcessorCount - 2); g_ahead.qualityOfService = NSQualityOfServiceUtility;
    NSString *p = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"Direct3D 11 shaders.txt"];
    for (NSString *s in [[NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:nil] componentsSeparatedByString:@"\n"]) if (s.length == 19) [g_drawn addObject:s];
    [NSFileManager.defaultManager createDirectoryAtPath:p.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil]; g_drawnf = fopen(p.fileSystemRepresentation, "a");
    if (g_drawn.count) fprintf(stderr, "d3d11: %lu shaders of earlier runs are made ahead\n", (unsigned long)g_drawn.count);
}
static NSArray *make_here(const char *name, const void *code, uint64_t n, const void *gs, uint64_t gn, const char *gsname) {
    char *metal, *bind, why[200] = "";
    if (!daisy_dxbc(code, n, name, gs, gn, &metal, &bind, why, sizeof why)) { if (gs || strncmp(why, "vertex shader without a position", 32)) fprintf(stderr, "d3d11: %s cannot be rewritten: %s\n", name, why); return @[]; }
    id b = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytesNoCopy:bind length:strlen(bind)] options:0 error:nil];
    id<MTLFunction> f = metal ? [from_source(name, [NSString stringWithUTF8String:metal]) autorelease] : nil; int failed = metal && !f; free(metal);
    if (failed || !b) return @[];
    return @[f ?: (id)NSNull.null, b];
}
#else
/* On a Mac the shader's bytecode goes to the learn folder beside the app, and the converter's shader tool
   (Contents/Helpers/dxshader, left in the app by the converter) rewrites it to Metal source there. The program holds no
   shader rewriter. */
/* the helper runs once for the whole session (dxone.py --serve): one request line out, one answer line back */
static pthread_mutex_t g_helper_lock = PTHREAD_MUTEX_INITIALIZER;
static FILE *g_helper_in, *g_helper_out; static int g_helper_dead;
static int helper_ask(const char *tool, const char *src, const char *base, const char *gs) {
    pthread_mutex_lock(&g_helper_lock);
    if (!g_helper_in && !g_helper_dead) {
        int to[2], from[2]; posix_spawn_file_actions_t fa; pid_t pid;
        if (pipe(to) || pipe(from)) { g_helper_dead = 1; pthread_mutex_unlock(&g_helper_lock); return 0; }
        posix_spawn_file_actions_init(&fa);
        posix_spawn_file_actions_adddup2(&fa, to[0], 0); posix_spawn_file_actions_adddup2(&fa, from[1], 1);
        posix_spawn_file_actions_addclose(&fa, to[1]); posix_spawn_file_actions_addclose(&fa, from[0]);
        char *argv[] = {(char *)tool, "--serve", 0};
        int e = posix_spawn(&pid, tool, &fa, 0, argv, environ); posix_spawn_file_actions_destroy(&fa);
        close(to[0]); close(from[1]);
        if (e) { close(to[1]); close(from[0]); g_helper_dead = 1; }
        else { g_helper_in = fdopen(to[1], "w"); g_helper_out = fdopen(from[0], "r"); signal(SIGPIPE, SIG_IGN); }
    }
    int ok = 0; char ans[512];
    if (g_helper_in && fprintf(g_helper_in, "%s\t%s%s%s\n", src, base, gs ? "\t" : "", gs ? gs : "") > 0 && !fflush(g_helper_in)
            && fgets(ans, sizeof ans, g_helper_out)) {
        ok = !strncmp(ans, "ok", 2);
        if (!ok) fprintf(stderr, "d3d11: shader helper: %s", ans);
    } else if (g_helper_in) {             /* the helper ended: say so once and make no more shaders */
        fprintf(stderr, "d3d11: the shader helper stopped\n"); fclose(g_helper_in); fclose(g_helper_out); g_helper_in = 0; g_helper_dead = 1;
    }
    pthread_mutex_unlock(&g_helper_lock); return ok;
}
static NSArray *make_here(const char *name, const void *code, uint64_t n, const void *gs, uint64_t gn, const char *gsname) {
    const char *dir = getenv("W64_LEARN_DIR"); if (!dir) return @[];
    char base[1100], p[1200], g[1200] = ""; snprintf(base, sizeof base, "%s/%s", dir, name); snprintf(p, sizeof p, "%s.json", base);
    if (access(p, R_OK)) {
        NSString *tool = [[NSBundle mainBundle].bundlePath stringByAppendingPathComponent:@"Contents/Helpers/dxshader"];
        if (!code || access(tool.fileSystemRepresentation, X_OK)) return @[];
        snprintf(p, sizeof p, "%s.dxbc", base); if (access(p, R_OK) && ![[NSData dataWithBytes:code length:n] writeToFile:@(p) atomically:YES]) return @[];
        if (gs) { snprintf(g, sizeof g, "%s/%s.dxbc", dir, gsname); if (access(g, R_OK) && ![[NSData dataWithBytes:gs length:gn] writeToFile:@(g) atomically:YES]) return @[]; }
        if (!helper_ask(tool.fileSystemRepresentation, p, base, gs ? g : 0)) return @[];
    }
    NSData *j = [NSData dataWithContentsOfFile:[NSString stringWithFormat:@"%s.json", base]]; id b = j ? [NSJSONSerialization JSONObjectWithData:j options:0 error:nil] : nil; if (!b) return @[];
    NSString *src = [NSString stringWithContentsOfFile:[NSString stringWithFormat:@"%s.metal", base] encoding:NSUTF8StringEncoding error:nil];
    id<MTLFunction> f = src ? [from_source(name, src) autorelease] : nil; if (src && !f) return @[];
    return @[f ?: (id)NSNull.null, b];
}
static NSArray *made_here(const char *name, const void *code, uint64_t n, const void *gs, uint64_t gn, const char *gsname, int ahead);
/* The learn folder names every shader an earlier run made. They are started at once, without waiting for the program: it
   may create a shader just before it draws with it. */
static void drawn_before(void) {       /* with g_madem held */
    if (g_made) return;
    g_made = [NSMutableDictionary new]; g_drawn = [NSMutableSet new]; g_ahead = [NSOperationQueue new]; g_ahead.maxConcurrentOperationCount = MAX(2, (NSInteger)NSProcessInfo.processInfo.activeProcessorCount / 2); g_ahead.qualityOfService = NSQualityOfServiceUtility;
    if (@available(macOS 13.3, *)) g_dev.shouldMaximizeConcurrentCompilation = YES;
    const char *dir = getenv("W64_LEARN_DIR"); if (!dir) return;
    for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:@(dir) error:nil]) {
        NSString *k = f.stringByDeletingPathExtension; if (![f.pathExtension isEqual:@"metal"] || k.length < 19 || g_drawn.count >= AHEAD) continue;
        [g_drawn addObject:k]; [g_ahead addOperationWithBlock:^{ @autoreleasepool { made_here(k.UTF8String, 0, 0, 0, 0, 0, 1); } }];
    }
    if (g_drawn.count) fprintf(stderr, "d3d11: %lu shaders of earlier runs are made ahead\n", (unsigned long)g_drawn.count);
}
#endif
static NSArray *made_here(const char *name, const void *code, uint64_t n, const void *gs, uint64_t gn, const char *gsname, int ahead) {
    double t = CACurrentMediaTime(); NSString *k = [NSString stringWithUTF8String:name]; pthread_mutex_lock(&g_madem); drawn_before(); id m;
    while ((m = g_made[k]) == NSNull.null) pthread_cond_wait(&g_madec, &g_madem);
    if (!m) {
        g_made[k] = NSNull.null; pthread_mutex_unlock(&g_madem);
        uint64_t was = own_maths(); m = make_here(name, code, n, gs, gn, gsname); back_maths(was);
        pthread_mutex_lock(&g_madem); g_made[k] = m; pthread_cond_broadcast(&g_madec);
    }
    if (!ahead && !gs && ![g_drawn containsObject:k]) { [g_drawn addObject:k]; if (g_drawnf) { fprintf(g_drawnf, "%s\n", name); fflush(g_drawnf); } }
    pthread_mutex_unlock(&g_madem); t = 1e3 * (CACurrentMediaTime() - t);
    if (!ahead && t >= 2) fprintf(stderr, "d3d11: the program waited %.0f ms for %s\n", t, name);
    return m;
}
static void make_ahead(obj *o) {
    pthread_mutex_lock(&g_madem); drawn_before(); NSString *k = [NSString stringWithUTF8String:o->name];
    int before = [g_drawn containsObject:k], go = !g_made[k] && !strncmp(o->name + 1, "s_", 2) && strchr("vpc", o->name[0]) && (before || g_others++ < AHEAD); pthread_mutex_unlock(&g_madem);
    if (!go) return;
    NSData *code = [NSData dataWithBytes:o->code length:o->ncode];     /* the program may let go of its shader first */
    NSBlockOperation *op = [NSBlockOperation blockOperationWithBlock:^{ @autoreleasepool { NSArray *m = made_here(k.UTF8String, code.bytes, code.length, 0, 0, 0, 1);
        if ([k hasPrefix:@"cs_"] && m.count && m[0] != NSNull.null) [[g_dev newComputePipelineStateWithFunction:m[0] error:nil] release]; } }];      /* Metal keeps it (d3d11_kernels.h) */
    op.queuePriority = before ? NSOperationQueuePriorityHigh : NSOperationQueuePriorityLow; [g_ahead addOperation:op];
}
static void made_shader(const char *name, const void *code, uint64_t n, const void *gs, uint64_t gn, const char *gsname, id<MTLFunction> *fn, id *bi) {
    @autoreleasepool {
        NSArray *m = made_here(name, code, n, gs, gn, gsname, 0); if (!m.count) return;
        *fn = m[0] == NSNull.null ? nil : [m[0] retain]; *bi = [m[1] retain];
    }
}
/* A program may create thousands of shaders it never draws with, so one the library lacks is made only when it is
   first used: at the draw for a vertex or pixel shader, when it is bound for the others. */
static void need(obj *o) {
    if (!o || !o->lazy) return; o->lazy = 0;
    if (!strncmp(o->name, "gs_", 3)) return;     /* one is never made alone: d11pso in d3d12.h draws it with its vertex shader, and says so if not */
    made_shader(o->name, o->code, o->ncode, 0, 0, 0, &o->fn, &o->bi);
    if (!o->fn && !o->bi) { fprintf(stderr, "d3d11: MISSING SHADER %s\n", o->name); return; }
}
#include "d3d11_kernels.h"
/* What a draw needs and nothing has made yet. Three queues, apart from g_ahead, whose threads may all be busy with
   shaders nobody has drawn with: more would take the fast cores the program runs on. */
static dispatch_queue_t maker(void) {
    static dispatch_queue_t q[3]; static unsigned turn;
    if (!q[0]) for (int i = 0; i < 3; i++) q[i] = dispatch_queue_create("daisy.d3d11", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    return q[turn++ % 3];
}
/* An object that is left out for a few frames flashes: another pass may have drawn it already. Most shaders and pipelines are ready within a
   few ms, so the first draw that needs one waits for it, for no more than WAIT_FRAME ms in one frame. ready is asked with the lock held. */
#define WAIT_FRAME 10.0
static uint32_t g_frames = 1, g_left, g_intime;   /* frames presented; draws left out, and what was waited for in time, since the log last said so */
static int wait_a_little(pthread_mutex_t *m, pthread_cond_t *c, int (^ready)(void)) {
    static uint32_t frame; static double spent; if (frame != g_frames) { frame = g_frames; spent = 0; }
    double from = CACurrentMediaTime(); int ok; pthread_mutex_lock(m);
    while (!(ok = ready())) { double left = WAIT_FRAME - spent - 1e3 * (CACurrentMediaTime() - from); if (left <= 0) break; struct timespec t = {0, (long)(left * 1e6)}; pthread_cond_timedwait_relative_np(c, m, &t); }
    pthread_mutex_unlock(m); spent += 1e3 * (CACurrentMediaTime() - from); g_intime += ok; return ok; }
/* Can a draw use this shader now? With later the draw may be left out, so one that is not made yet is made on another
   thread and the answer is no. Without it the program waits. */
static int have(obj *o, int later) {
    if (!o || !o->lazy) return 1;
    if (later) {
        NSString *k = [NSString stringWithUTF8String:o->name];
        pthread_mutex_lock(&g_madem); id m = g_made[k]; int made = m && m != (id)NSNull.null; pthread_mutex_unlock(&g_madem);
        if (!made) {
            if (o->asked) return 0; o->asked = 1; NSData *code = [NSData dataWithBytes:o->code length:o->ncode];
            dispatch_async(maker(), ^{ @autoreleasepool { made_here(k.UTF8String, code.bytes, code.length, 0, 0, 0, 1); } });
            if (!wait_a_little(&g_madem, &g_madec, ^{ id x = g_made[k]; return (int)(x && x != (id)NSNull.null); })) return 0; } }
    need(o); return 1; }
static uint32_t mkshader(const char *k, const char *iface, const void *code, uint64_t n, obj **out) { POOL;
    if (!out) return 1; obj *o = mk(K_SH, iface, "ID3D11DeviceChild"); snprintf(o->name, 40, "%s_%016llx", k, fnv(code, n)); NSString *s = [NSString stringWithUTF8String:o->name];
    o->code = memcpy(malloc(n), code, n); o->ncode = n; o->fn = [g_lib newFunctionWithName:s]; o->bi = [g_bind[s] retain]; kernels_ahead();
    if (!o->fn && !o->bi) {     /* not in the library: made when first bound (need) */
        make_ahead(o);
        o->lazy = 1; *out = o; return 0; }
    if (!o->fn && !o->bi) { fprintf(stderr, "d3d11: MISSING SHADER %s\n", o->name); const char *dir = getenv("W64_LEARN_DIR"); if (dir) { char p[1024]; snprintf(p, 1024, "%s/%s.dxbc", dir, o->name); FILE *f = fopen(p, "wb"); if (f) { fwrite(code, 1, n, f); fclose(f); } } }
    else if (!strcmp(k, "cs")) kernel_ahead(o);
    *out = o; return 0; }
M(ID3D11Device, CreateVertexShader, uint32_t, obj *t, const void *c, uint64_t n, void *l, obj **o) { return mkshader("vs", "ID3D11VertexShader", c, n, o); }
M(ID3D11Device, CreatePixelShader, uint32_t, obj *t, const void *c, uint64_t n, void *l, obj **o) { return mkshader("ps", "ID3D11PixelShader", c, n, o); }
M(ID3D11Device, CreateComputeShader, uint32_t, obj *t, const void *c, uint64_t n, void *l, obj **o) { return mkshader("cs", "ID3D11ComputeShader", c, n, o); }
M(ID3D11Device, CreateGeometryShader, uint32_t, obj *t, const void *c, uint64_t n, void *l, obj **o) { return mkshader("gs", "ID3D11GeometryShader", c, n, o); }
M(ID3D11Device, CreateHullShader, uint32_t, obj *t, const void *c, uint64_t n, void *l, obj **o) { return mkshader("hs", "ID3D11HullShader", c, n, o); }
M(ID3D11Device, CreateDomainShader, uint32_t, obj *t, const void *c, uint64_t n, void *l, obj **o) { return mkshader("ds", "ID3D11DomainShader", c, n, o); }
M(ID3D11Device, CreateInputLayout, uint32_t, obj *t, const uint8_t *d, uint32_t n, const void *c, uint64_t cn, obj **out) { POOL;
    if (!out) return 1; obj *o = mk(K_IL, "ID3D11InputLayout", "ID3D11DeviceChild"); uint32_t off[16] = {0};
    for (uint32_t i = 0; i < n && i < 32; i++, d += 32) { const uint32_t *u = (void *)d; snprintf(o->el[i].sem, 32, "%s", *(char **)d); o->el[i].idx = u[2]; o->el[i].fmt = u[3]; o->el[i].slot = u[4]; uint32_t a = u[5], z = fsize(u[3]); if (a == ~0u) { a = off[u[4]]; uint32_t al = z < 4 ? z : 4; a = (a + al - 1) & ~(al - 1); } o->el[i].off = a; off[u[4] & 15] = a + z; o->el[i].cls = u[6]; o->el[i].step = u[7]; o->nel++; }
    *out = o; return 0; }
static uint32_t mkstate(int k, const char *iface, const void *d, int n, obj **out) { POOL; if (!out) return 1; obj *o = mk(k, iface, "ID3D11DeviceChild"); memcpy(o->st, d, n); *out = o; return 0; }
M(ID3D11Device, CreateBlendState, uint32_t, obj *t, const void *d, obj **o) { POOL; return mkstate(K_BLEND, "ID3D11BlendState", d, 264, o); }
M(ID3D11Device, CreateRasterizerState, uint32_t, obj *t, const void *d, obj **o) { POOL; return mkstate(K_RS, "ID3D11RasterizerState", d, 40, o); }
static MTLCompareFunction cmpf(uint32_t f) { return f ? (MTLCompareFunction)(f - 1) : MTLCompareFunctionAlways; }
static MTLStencilOperation sop(uint32_t o) { static const MTLStencilOperation t[] = {0, MTLStencilOperationKeep, MTLStencilOperationZero, MTLStencilOperationReplace, MTLStencilOperationIncrementClamp, MTLStencilOperationDecrementClamp, MTLStencilOperationInvert, MTLStencilOperationIncrementWrap, MTLStencilOperationDecrementWrap}; return t[o & 15]; }
static id<MTLDepthStencilState> mkds(const uint32_t *d) {
    MTLDepthStencilDescriptor *p = [[MTLDepthStencilDescriptor new] autorelease]; p.depthCompareFunction = d[0] ? cmpf(d[2]) : MTLCompareFunctionAlways; p.depthWriteEnabled = d[0] && d[1];
    if (d[3]) for (int b = 0; b < 2; b++) { const uint32_t *q = d + 5 + 4 * b; MTLStencilDescriptor *s = [[MTLStencilDescriptor new] autorelease]; s.readMask = d[4] & 255; s.writeMask = d[4] >> 8 & 255; s.stencilFailureOperation = sop(q[0]); s.depthFailureOperation = sop(q[1]); s.depthStencilPassOperation = sop(q[2]); s.stencilCompareFunction = cmpf(q[3]); if (b) p.backFaceStencil = s; else p.frontFaceStencil = s; }
    return [g_dev newDepthStencilStateWithDescriptor:p]; }
/* The state a draw uses. Through a view that is only for reading (D3D11_DSV_READ_ONLY_DEPTH, _STENCIL) nothing is written,
   whatever the program's state says. That is what lets a shader read the depth its own draw is tested against: water
   compares its depth with that of the bed behind it. When such a draw wrote its depth, the shader read that back in some
   tiles of the GPU and the bed in the others (Farming Simulator 2019 without multisampling: a dry river with squares of water). */
static id<MTLDepthStencilState> depth_state(void) {
    static const uint32_t usual[13] = {1, 1, 2, 0, 0xffff, 1, 1, 1, 8, 1, 1, 1, 8}; static id<MTLDepthStencilState> none, dd[4];
    if (!C.dsv) { if (!none) none = mkds((const uint32_t[]){0, 0, 8, 0, 0xffff, 1, 1, 1, 8, 1, 1, 1, 8}); return none; }
    uint32_t k = C.dsv->keeps; if (C.ds && !k) return C.ds->dss;
    id<MTLDepthStencilState> *at = C.ds ? &C.ds->kept[k] : &dd[k];
    if (!*at) { uint32_t d[13]; memcpy(d, C.ds ? C.ds->st : usual, sizeof d); if (k & 1) d[1] = 0; if (k & 2) d[4] &= 0xff; *at = mkds(d); }
    return *at; }
M(ID3D11Device, CreateDepthStencilState, uint32_t, obj *t, const uint32_t *d, obj **o) { POOL; uint32_t r = mkstate(K_DS, "ID3D11DepthStencilState", d, 52, o); if (!r) (*o)->dss = mkds(d); return r; }
M(ID3D11Device, CreateSamplerState, uint32_t, obj *t, const uint32_t *d, obj **out) { POOL;
    uint32_t r = mkstate(K_SAMP, "ID3D11SamplerState", d, 52, out); if (r) return r; const float *f = (void *)d; MTLSamplerDescriptor *s = [[MTLSamplerDescriptor new] autorelease];
    s.mipFilter = d[0] & 1 ? MTLSamplerMipFilterLinear : MTLSamplerMipFilterNearest; s.magFilter = d[0] & 4 ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest; s.minFilter = d[0] & 0x10 ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest; if (d[0] & 0x40) s.maxAnisotropy = d[5] ? d[5] : 1;
    static const MTLSamplerAddressMode a[] = {0, MTLSamplerAddressModeRepeat, MTLSamplerAddressModeMirrorRepeat, MTLSamplerAddressModeClampToEdge, MTLSamplerAddressModeClampToBorderColor, MTLSamplerAddressModeMirrorClampToEdge}; s.sAddressMode = a[d[1] & 7]; s.tAddressMode = a[d[2] & 7]; s.rAddressMode = a[d[3] & 7];
    if (d[0] & 0x80) s.compareFunction = cmpf(d[6]); s.borderColor = f[10] > .5f ? (f[7] > .5f ? MTLSamplerBorderColorOpaqueWhite : MTLSamplerBorderColorOpaqueBlack) : MTLSamplerBorderColorTransparentBlack; s.lodMinClamp = f[11] > 0 ? f[11] : 0; s.lodMaxClamp = f[12] > s.lodMinClamp ? f[12] : s.lodMinClamp; (*out)->ss = [g_dev newSamplerStateWithDescriptor:s]; return 0; }
M(ID3D11Device, CreateQuery, uint32_t, obj *t, const uint32_t *d, obj **o) { if (!o) return 1; *o = mk(K_QUERY, "ID3D11Query", "ID3D11DeviceChild ID3D11Asynchronous"); (*o)->qtype = d[0]; (*o)->polls = -1; return 0; }
/* query results by type (D3D11_QUERY): event 4, occlusion 8, timestamp 8, disjoint 16, pipeline statistics 88, predicates 4, stream-out statistics 16 */
M(ID3D11Query, GetDataSize, uint32_t, obj *q) { uint32_t t = q->qtype; return t == 0 || t == 5 || t == 7 || (t >= 9 && t % 2) ? 4 : t == 1 || t == 2 ? 8 : t == 4 ? 88 : 16; }
M(ID3D11Query, GetDesc, void, obj *q, uint32_t *d) { d[0] = q->qtype; d[1] = 0; }
/* D3D11_DEPTH_STENCIL_VIEW_DESC: format, dimension (2D = 3, 2D array = 4, 2DMS = 5), flags, then mip / first slice / count */
M(ID3D11DepthStencilView, GetDesc, void, obj *v, uint32_t *d) { memset(d, 0, 24); d[0] = v->vfmt; int arr = v->vcount > 1; d[1] = arr ? 4 : 3; d[2] = v->keeps; d[3] = v->vmip; if (arr) { d[4] = v->vslice; d[5] = v->vcount; } }
M(ID3D11Device, CreatePredicate, uint32_t, obj *t, const uint32_t *d, obj **o) { if (!o) return 1; *o = mk(K_QUERY, "ID3D11Predicate", "ID3D11DeviceChild ID3D11Asynchronous ID3D11Query"); (*o)->qtype = d[0]; (*o)->polls = -1; return 0; }
M(ID3D11Device, CheckFormatSupport, uint32_t, obj *t, uint32_t f, uint32_t *o) { fmtinfo q = fi(f, 0); int vx = vf(f) != MTLVertexFormatInvalid; if (q.pf == MTLPixelFormatInvalid && !vx) { *o = 0; return E_FAIL; } int dep = f == 20 || f == 40 || f == 45 || f == 55; *o = (vx ? 2 : 0) | (q.pf ? 0x70 | 0x100 | 0x200 | 0x400 | 0x800 : 0) | (dep ? 0x10000 : q.blk == 1 && q.pf ? 0x4000 | 0x8000 | 0x200000 | 0x400000 | 0x1000 : 0) | (f == 57 || f == 42 ? 4 : 0) | (f == 10 || f == 24 || f == 28 || f == 29 || f == 87 || f == 91 ? 0x80000 : 0) /* on a screen: Unreal looks for one that can be */ | 0x800000;
    /* Typed UAVs: the formats that every device of feature level 11 lets a shader write. Metal writes them all.
       A program makes no texture in a format that is missing here (16-bit heights of a terrain) */
    switch (f) {
    case 2: case 3: case 4:                                    /* R32G32B32A32 */
    case 10: case 11: case 12: case 13: case 14:               /* R16G16B16A16 */
    case 16: case 17: case 18:                                 /* R32G32 */
    case 24: case 25: case 26:                                 /* R10G10B10A2, R11G11B10 */
    case 28: case 30: case 31: case 32:                        /* R8G8B8A8, without sRGB */
    case 34: case 35: case 36: case 37: case 38:               /* R16G16 */
    case 41: case 42: case 43:                                 /* R32 */
    case 49: case 50: case 51: case 52:                        /* R8G8 */
    case 54: case 56: case 57: case 58: case 59:               /* R16 */
    case 61: case 62: case 63: case 64:                        /* R8 */
        *o |= 0x02000000u; break;
    }
    return 0; }
M(ID3D11Device, CheckMultisampleQualityLevels, uint32_t, obj *t, uint32_t f, uint32_t n, uint32_t *o) { *o = n && [g_dev supportsTextureSampleCount:n] && fi(f, 0).pf ? 1 : 0; return 0; }
M(ID3D11Device, CheckFeatureSupport, uint32_t, obj *t, uint32_t f, void *d, uint32_t n) {
    /* D3D11_OPTIONS3: vertex outputs select a viewport and render target
       layer. Both DXBC paths emit these indices for Metal's rasterizer. */
    if (f == 15) {
        if (!d || n != sizeof(uint32_t)) return E_INVALIDARG;
        *(uint32_t *)d = [g_dev supportsFamily:MTLGPUFamilyMac2] || [g_dev supportsFamily:MTLGPUFamilyApple6];
        return 0;
    }
    memset(d, 0, n); if (f == 4) ((uint32_t *)d)[0] = 1;
    /* D3D11_FEATURE_THREADING: command lists of our own (d3d11_deferred.h). A program that hears of none takes the place of a part off the address of its data in a deferred
       UpdateSubresource, for what Windows does wrong there. Ours reads from the address it is given, so every part got the data of the first (the loading screen of a Scaleform game) */
    if (f == 0 && n >= 8) ((uint32_t *)d)[1] = 1;
    /* D3D11_OPTIONS: ConstantBufferOffsetting (field 7; *SetConstantBuffers1 keeps the offsets). Qt Quick's smoke test refuses D3D11 without it */
    if (f == 5 && n >= 32) ((uint32_t *)d)[7] = 1;
    return 0; }
M(ID3D11Device, GetFeatureLevel, uint32_t, obj *t) { return 0xb000; }
M(ID3D11Device, GetCreationFlags, uint32_t, obj *t) { return 0; }
M(ID3D11Device, GetDeviceRemovedReason, uint32_t, obj *t) { return 0; }
M(ID3D11Device, SetExceptionMode, uint32_t, obj *t, uint32_t f) { return 0; }
M(ID3D11Device, GetExceptionMode, uint32_t, obj *t) { return 0; }
M(ID3D11Device, GetImmediateContext, void, obj *t, obj **o) { *o = g_ctx; c_addref(g_ctx); }
M(ID3D11Buffer, GetDesc, void, obj *o, uint32_t *d) { uint32_t v[] = {o->size, o->usage, o->bind, o->cpu, o->misc, o->stride}; memcpy(d, v, 24); }
M(ID3D11Texture2D, GetDesc, void, obj *o, uint32_t *d) { uint32_t v[] = {o->w, o->h, o->mips, o->arr, o->fmt, o->samples, 0, o->usage, o->bind, o->cpu, o->misc}; memcpy(d, v, 44); }
M(ID3D11Texture3D, GetDesc, void, obj *o, uint32_t *d) { uint32_t v[] = {o->w, o->h, o->d, o->mips, o->fmt, o->usage, o->bind, o->cpu, o->misc}; memcpy(d, v, 36); }
static WINAPI64 void r_type(obj *o, uint32_t *t) { *t = o->kind == K_BUF ? 1 : o->dim + 1; }
static WINAPI64 void v_res(obj *o, obj **r) { *r = o->res; c_addref(o->res); }
#define RESO(I) CHILD(I) W64ADDR(I, GetType, r_type) W64ADDR(I, SetEvictionPriority, c_zero) W64ADDR(I, GetEvictionPriority, c_zero)
#define VIEWO(I) CHILD(I) W64ADDR(I, GetResource, v_res)
UNK(ID3D11Device) RESO(ID3D11Buffer) RESO(ID3D11Texture1D) RESO(ID3D11Texture2D) RESO(ID3D11Texture3D) VIEWO(ID3D11ShaderResourceView) VIEWO(ID3D11RenderTargetView) VIEWO(ID3D11DepthStencilView) VIEWO(ID3D11UnorderedAccessView)
CHILD(ID3D11VertexShader) CHILD(ID3D11PixelShader) CHILD(ID3D11ComputeShader) CHILD(ID3D11GeometryShader) CHILD(ID3D11HullShader) CHILD(ID3D11DomainShader) CHILD(ID3D11InputLayout) CHILD(ID3D11BlendState) CHILD(ID3D11DepthStencilState) CHILD(ID3D11RasterizerState) CHILD(ID3D11SamplerState) CHILD(ID3D11Query) CHILD(ID3D11Predicate) CHILD(ID3D11DeviceContext)
W64ADDR(ID3D11Device, GetPrivateData, c_getpriv) W64ADDR(ID3D11Device, SetPrivateData, c_setpriv)
/* ---- context */
#define X(n, ret, ...) M(ID3D11DeviceContext, n, ret, obj *self, __VA_ARGS__)
/* what a context has set: a deferred one keeps that of its own */
#define ST(c) (*((c) && (c)->kind == K_DEFER ? (c)->own : &C))
#define IMMEDIATE(c) if (!(c) || (c)->kind != K_DEFER)
#define STAGE(P, S) \
 X(P##SetShader, void, obj *s, void *ci, uint32_t n) { IMMEDIATE(self) if (S != VS && S != PS) need(s); ST(self).s[S].sh = s; } \
 X(P##SetConstantBuffers, void, uint32_t f, uint32_t n, obj *const *b) { for (uint32_t i = 0; i < n && f + i < 14; i++) { ST(self).s[S].cb[f + i] = b ? b[i] : 0; ST(self).s[S].cbo[f + i] = 0; } } \
 X(P##SetConstantBuffers1, void, uint32_t f, uint32_t n, obj *const *b, const uint32_t *fc, const uint32_t *nc) { for (uint32_t i = 0; i < n && f + i < 14; i++) { ST(self).s[S].cb[f + i] = b ? b[i] : 0; ST(self).s[S].cbo[f + i] = fc ? fc[i] : 0; } } \
 X(P##GetConstantBuffers, void, uint32_t f, uint32_t n, obj **b) { for (uint32_t i = 0; i < n; i++) { b[i] = f + i < 14 ? ST(self).s[S].cb[f + i] : 0; if (b[i]) c_addref(b[i]); } } \
 X(P##GetConstantBuffers1, void, uint32_t f, uint32_t n, obj **b, uint32_t *fc, uint32_t *nc) { for (uint32_t i = 0; i < n; i++) { obj *o = f + i < 14 ? ST(self).s[S].cb[f + i] : 0; if (b) { b[i] = o; if (o) c_addref(o); } if (fc) fc[i] = o ? ST(self).s[S].cbo[f + i] : 0; if (nc) nc[i] = o ? 4096 : 0; } } \
 X(P##GetShaderResources, void, uint32_t f, uint32_t n, obj **b) { for (uint32_t i = 0; i < n; i++) { b[i] = f + i < 128 ? ST(self).s[S].srv[f + i] : 0; if (b[i]) c_addref(b[i]); } } \
 X(P##GetSamplers, void, uint32_t f, uint32_t n, obj **b) { for (uint32_t i = 0; i < n; i++) { b[i] = f + i < 16 ? ST(self).s[S].samp[f + i] : 0; if (b[i]) c_addref(b[i]); } } \
 X(P##SetShaderResources, void, uint32_t f, uint32_t n, obj *const *b) { for (uint32_t i = 0; i < n && f + i < 128; i++) ST(self).s[S].srv[f + i] = b ? b[i] : 0; } \
 X(P##SetSamplers, void, uint32_t f, uint32_t n, obj *const *b) { for (uint32_t i = 0; i < n && f + i < 16; i++) ST(self).s[S].samp[f + i] = b ? b[i] : 0; } \
 X(P##GetShader, void, obj **s, void *ci, uint32_t *n) { *s = ST(self).s[S].sh; if (*s) c_addref(*s); if (n) *n = 0; }
STAGE(VS, VS) STAGE(PS, PS) STAGE(CS, CS) STAGE(GS, GS) STAGE(HS, HS) STAGE(DS, DS)
#define g_gs C.s[GS].sh
#define g_hs C.s[HS].sh
#define g_ds C.s[DS].sh
#define IGN(n) W64ADDR(ID3D11DeviceContext, n, c_zero)
IGN(SOSetTargets) IGN(SetResourceMinLOD)
X(IASetInputLayout, void, obj *l) { ST(self).il = l; }
X(IASetVertexBuffers, void, uint32_t f, uint32_t n, obj *const *b, const uint32_t *s, const uint32_t *o) { for (uint32_t i = 0; i < n && f + i < 16; i++) { ST(self).vb[f + i] = b ? b[i] : 0; ST(self).vbs[f + i] = s ? s[i] : 0; ST(self).vbo[f + i] = o ? o[i] : 0; } }
X(IASetIndexBuffer, void, obj *b, uint32_t f, uint32_t o) { ST(self).ib = b; ST(self).ibf = f; ST(self).ibo = o; }
X(IASetPrimitiveTopology, void, uint32_t t) { ST(self).topo = t; }
/* getters hand back what was set, each with a reference the caller releases (COM rule) */
#define REF(o) ((o) ? (c_addref(o), (o)) : 0)
X(IAGetPrimitiveTopology, void, uint32_t *t) { *t = ST(self).topo; }
X(IAGetInputLayout, void, obj **l) { *l = REF(ST(self).il); }
X(IAGetVertexBuffers, void, uint32_t f, uint32_t n, obj **b, uint32_t *s, uint32_t *o) { for (uint32_t i = 0; i < n; i++) { int k = f + i < 16; if (b) b[i] = k ? REF(ST(self).vb[f + i]) : 0; if (s) s[i] = k ? ST(self).vbs[f + i] : 0; if (o) o[i] = k ? ST(self).vbo[f + i] : 0; } }
X(IAGetIndexBuffer, void, obj **b, uint32_t *f, uint32_t *o) { if (b) *b = REF(ST(self).ib); if (f) *f = ST(self).ibf; if (o) *o = ST(self).ibo; }
X(RSGetState, void, obj **s) { *s = REF(ST(self).rs); }
X(RSGetScissorRects, void, uint32_t *n, int32_t *v) { if (v) { uint32_t k = *n < ST(self).nsc ? *n : ST(self).nsc; memcpy(v, ST(self).sc, k * 16); if (*n > k) memset(v + 4 * k, 0, (*n - k) * 16); } else *n = ST(self).nsc; }
X(OMGetBlendState, void, obj **b, float *f, uint32_t *m) { if (b) *b = REF(ST(self).blend); if (f) memcpy(f, ST(self).bf, 16); if (m) *m = ST(self).smask; }
X(OMGetDepthStencilState, void, obj **d, uint32_t *r) { if (d) *d = REF(ST(self).ds); if (r) *r = ST(self).sref; }
X(OMGetRenderTargetsAndUnorderedAccessViews, void, uint32_t n, obj **r, obj **d, uint32_t us, uint32_t un, obj **u) { for (uint32_t i = 0; r && i < n; i++) r[i] = i < 8 ? REF(ST(self).rtv[i]) : 0; if (d) *d = REF(ST(self).dsv); for (uint32_t i = 0; u && i < un; i++) u[i] = us + i < 8 ? REF(ST(self).ouav[us + i]) : 0; }
X(CSGetUnorderedAccessViews, void, uint32_t f, uint32_t n, obj **u) { for (uint32_t i = 0; i < n; i++) u[i] = f + i < 8 ? REF(ST(self).uav[f + i]) : 0; }
X(RSSetState, void, obj *s) { ST(self).rs = s; }
X(RSSetViewports, void, uint32_t n, const float *v) { ST(self).nvp = n > 16 ? 16 : n; if (v) memcpy(ST(self).vp, v, ST(self).nvp * 24); }
X(RSSetScissorRects, void, uint32_t n, const int32_t *v) { ST(self).nsc = n > 16 ? 16 : n; if (v) memcpy(ST(self).sc, v, ST(self).nsc * 16); }
X(RSGetViewports, void, uint32_t *n, float *v) { uint32_t k = ST(self).nvp; if (v) memcpy(v, ST(self).vp, (k < *n ? k : *n) * 24); *n = k; }
X(OMSetRenderTargets, void, uint32_t n, obj *const *r, obj *d) { IMMEDIATE(self) end_enc(); for (int i = 0; i < 8; i++) ST(self).rtv[i] = r && i < (int)n ? r[i] : 0; ST(self).dsv = d; memset(ST(self).ouav, 0, sizeof ST(self).ouav); }
X(OMGetRenderTargets, void, uint32_t n, obj **r, obj **d) { for (uint32_t i = 0; r && i < n; i++) { r[i] = i < 8 ? ST(self).rtv[i] : 0; if (r[i]) c_addref(r[i]); } if (d) { *d = ST(self).dsv; if (*d) c_addref(*d); } }
X(OMSetBlendState, void, obj *b, const float *f, uint32_t m) { ST(self).blend = b; for (int i = 0; i < 4; i++) ST(self).bf[i] = f ? f[i] : 1; ST(self).smask = m; }
X(OMSetDepthStencilState, void, obj *d, uint32_t r) { ST(self).ds = d; ST(self).sref = r; }
/* the counter of a buffer that shaders append to and consume from. It belongs to the view and starts at 0; the program sets it when it binds the view. */
static id<MTLBuffer> counter(obj *v) { if (!v->stg) v->stg = [g_dev newBufferWithLength:16 options:MTLResourceStorageModeShared]; return v->stg; }
static void count_from(obj *v, uint32_t n) { POOL; if (!v || n == ~0u || v->res->kind != K_BUF || !(v->desc[4] & 6)) return; id<MTLBuffer> b = [[g_dev newBufferWithBytes:&n length:4 options:MTLResourceStorageModeShared] autorelease]; id<MTLBlitCommandEncoder> e = blit(); [e copyFromBuffer:b sourceOffset:0 toBuffer:counter(v) destinationOffset:0 size:4]; [e endEncoding]; }
X(OMSetRenderTargetsAndUnorderedAccessViews, void, uint32_t n, obj *const *r, obj *d, uint32_t us, uint32_t un, obj *const *u, const uint32_t *cnt) { if (n != ~0u) { IMMEDIATE(self) end_enc(); for (int i = 0; i < 8; i++) ST(self).rtv[i] = r && i < (int)n ? r[i] : 0; ST(self).dsv = d; } if (un != ~0u) { for (int i = 0; i < 8; i++) ST(self).ouav[i] = 0; for (uint32_t i = 0; i < un && us + i < 8; i++) ST(self).ouav[us + i] = u ? u[i] : 0; IMMEDIATE(self) for (uint32_t i = 0; cnt && u && i < un; i++) count_from(u[i], cnt[i]); } }
X(CSSetUnorderedAccessViews, void, uint32_t f, uint32_t n, obj *const *u, const uint32_t *c) { for (uint32_t i = 0; i < n && f + i < 8; i++) ST(self).uav[f + i] = u ? u[i] : 0; IMMEDIATE(self) for (uint32_t i = 0; c && u && i < n; i++) count_from(u[i], c[i]); }
X(CopyStructureCount, void, obj *d, uint32_t at, obj *v) { POOL; if (!d || !v || at + 4 > d->buf.length) return; id<MTLBlitCommandEncoder> e = blit(); [e copyFromBuffer:counter(v) sourceOffset:0 toBuffer:d->buf destinationOffset:at size:4]; [e endEncoding]; }
X(Flush, void, int x) { POOL; flush(0); }
/* a query that counts goes on counting */
M(ID3D11DeviceContext, ClearState, void, obj *t) { IMMEDIATE(t) end_enc(); obj *q = ST(t).q; memset(&ST(t), 0, sizeof C); ST(t).smask = ~0u; ST(t).q = q; }
M(ID3D11DeviceContext, GetType, uint32_t, obj *t) { return t && t->kind == K_DEFER; }
M(ID3D11DeviceContext, GetContextFlags, uint32_t, obj *t) { return 0; }
static void attach(MTLRenderPassAttachmentDescriptor *a, obj *v) { a.texture = viewtex(v); a.level = v->vmip; if (v->res->dim == 3) a.depthPlane = v->vslice; else a.slice = v->vslice; a.loadAction = MTLLoadActionLoad; a.storeAction = MTLStoreActionStore; }
static int has_stencil(obj *v) { return v->res->tex.pixelFormat == MTLPixelFormatDepth32Float_Stencil8; }
/* A clear waits for the pass that draws next and becomes its load action. A pass of its own would store the whole target only for the
   next to load it again, which is what a tile-based GPU is slowest at. Whatever else comes first (cb) gets the clears as they were. So does a pass whose
   depth is only read: a shader may read it there, and a load action does not reach the memory it reads from. */
static struct { MTLRenderPassDescriptor *p; id<MTLTexture> of; int depth; } clr[16];
static void clears(void) { int n = nclr; nclr = 0; for (int i = 0; i < n; i++) { MTLRenderPassDescriptor *p = clr[i].p; [[cb() renderCommandEncoderWithDescriptor:p] endEncoding]; [p release]; } }
static void clear_later(MTLRenderPassDescriptor *p, obj *v, int depth) { if (nclr == 16) clears(); clr[nclr].p = [p retain]; clr[nclr].of = v->res->tex; clr[nclr++].depth = depth; }
static MTLRenderPassAttachmentDescriptor *clr_at(int i) { return clr[i].depth ? (id)clr[i].p.depthAttachment : (id)clr[i].p.colorAttachments[0]; }
static int same_image(MTLRenderPassAttachmentDescriptor *a, MTLRenderPassAttachmentDescriptor *b) { return a.texture == b.texture && a.level == b.level && a.slice == b.slice && a.depthPlane == b.depthPlane; }
static void clears_into(MTLRenderPassDescriptor *p) {
    MTLRenderPassAttachmentDescriptor *at[9]; int n = 0; if (p.renderTargetArrayLength) return; for (int i = 0; i < 8; i++) if (C.rtv[i]) at[n++] = p.colorAttachments[i]; if (C.dsv) at[n++] = p.depthAttachment;
    for (int i = 1; i < n; i++) if (mipd((uint32_t)at[i].texture.width, (uint32_t)at[i].level) != mipd((uint32_t)at[0].texture.width, (uint32_t)at[0].level) || mipd((uint32_t)at[i].texture.height, (uint32_t)at[i].level) != mipd((uint32_t)at[0].texture.height, (uint32_t)at[0].level)) return;   /* a pass covers what all its targets share */
    for (int i = 0; i < nclr; i++) for (int j = 0; j < 9; j++) { obj *v = j < 8 ? C.rtv[j] : C.dsv; if (v && v->res->tex == clr[i].of && (j == 8) == clr[i].depth && clr_at(i).texture != v->tex) return; }   /* the same image seen through another view */
    int left = 0; for (int i = 0; i < nclr; i++) { MTLRenderPassDescriptor *c = clr[i].p; int hit = 0;
        if (!clr[i].depth) for (int j = 0; j < 8; j++) { if (C.rtv[j] && same_image(p.colorAttachments[j], c.colorAttachments[0])) { p.colorAttachments[j].loadAction = MTLLoadActionClear; p.colorAttachments[j].clearColor = c.colorAttachments[0].clearColor; hit = 1; } }
        else if (C.dsv && !C.dsv->keeps && same_image(p.depthAttachment, c.depthAttachment)) { hit = 1; if (c.depthAttachment.loadAction == MTLLoadActionClear) { p.depthAttachment.loadAction = MTLLoadActionClear; p.depthAttachment.clearDepth = c.depthAttachment.clearDepth; } if (c.stencilAttachment.texture && c.stencilAttachment.loadAction == MTLLoadActionClear) { p.stencilAttachment.loadAction = MTLLoadActionClear; p.stencilAttachment.clearStencil = c.stencilAttachment.clearStencil; } }
        if (hit) [c release]; else clr[left++] = clr[i]; }
    nclr = left; }
X(ClearRenderTargetView, void, obj *v, const float *c) { POOL; end_enc(); for (uint32_t k = 0; k < (v->vcount ? v->vcount : 1); k++) { MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor]; attach(p.colorAttachments[0], v); if (k) { if (v->res->dim == 3) p.colorAttachments[0].depthPlane = v->vslice + k; else p.colorAttachments[0].slice = v->vslice + k; } p.colorAttachments[0].loadAction = MTLLoadActionClear; p.colorAttachments[0].clearColor = MTLClearColorMake(c[0], c[1], c[2], c[3]); clear_later(p, v, 0); } }
X(ClearDepthStencilView, void, obj *v, uint32_t f, float d, uint8_t s) { POOL; end_enc(); for (uint32_t k = 0; k < (v->vcount ? v->vcount : 1); k++) { MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor]; attach(p.depthAttachment, v); p.depthAttachment.slice = v->vslice + k; if (f & 1) { p.depthAttachment.loadAction = MTLLoadActionClear; p.depthAttachment.clearDepth = d; } if (has_stencil(v)) { attach(p.stencilAttachment, v); p.stencilAttachment.slice = v->vslice + k; if (f & 2) { p.stencilAttachment.loadAction = MTLLoadActionClear; p.stencilAttachment.clearStencil = s; } } clear_later(p, v, 1); } }
static void qmark(void) { if (C.q && g_re) { if (C.q->nq < 16) { uint32_t o = (g_visn++ % 8192) * 8; C.q->qoff[C.q->nq++] = o; [g_re setVisibilityResultMode:MTLVisibilityResultModeCounting offset:o]; } } }
/* What the open encoder was last given. Setting the same thing again costs as much as the first time, and most draws change little.
   An encoder keeps what it is given alive, so the same pointer is the same object. */
static struct { id buf[3][31], tex[3][128], smp[3][16], pso, dss; NSUInteger off[3][31]; uint32_t lens[3][31], rs[10], sref, nvp; int lensat[3], state; float bf[4]; MTLViewport vp[16]; MTLScissorRect sc; } E;
static void rec_open(void);
static id<MTLRenderCommandEncoder> renc(void) {
    if (g_re) return g_re; if (g_ce) end_enc(); memset(&E, 0, sizeof E); MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor]; int any = 0;
    for (int i = 0; i < 8; i++) if (C.rtv[i]) { attach(p.colorAttachments[i], C.rtv[i]); any = 1; if (C.rtv[i]->vcount > 1) p.renderTargetArrayLength = C.rtv[i]->vcount; }
    if (C.dsv) { attach(p.depthAttachment, C.dsv); if (has_stencil(C.dsv)) attach(p.stencilAttachment, C.dsv); any = 1; if (C.dsv->vcount > 1) p.renderTargetArrayLength = C.dsv->vcount; }
    if (!any) return nil; if (nclr) clears_into(p); p.visibilityResultBuffer = g_vis; g_did.passes++; if (timing) passes++; g_re = [[cb() renderCommandEncoderWithDescriptor:p] retain]; g_re.label = pass_open();
    struct pass *q = &g_passes[g_passn & 511]; for (int i = 0; i < 9; i++) { obj *v = i < 8 ? C.rtv[i] : C.dsv; if (v) { q->fmt[i] = (uint32_t)v->tex.pixelFormat; q->w = mipd(v->res->w, v->vmip); q->h = mipd(v->res->h, v->vmip); } } if (g_rec) rec_open(); qmark(); return g_re; }
static MTLBlendFactor bfac(uint32_t b, int al) { switch (b) { case 1: return 0; case 2: return MTLBlendFactorOne; case 3: return MTLBlendFactorSourceColor; case 4: return MTLBlendFactorOneMinusSourceColor; case 5: return MTLBlendFactorSourceAlpha; case 6: return MTLBlendFactorOneMinusSourceAlpha; case 7: return MTLBlendFactorDestinationAlpha; case 8: return MTLBlendFactorOneMinusDestinationAlpha; case 9: return MTLBlendFactorDestinationColor; case 10: return MTLBlendFactorOneMinusDestinationColor; case 11: return MTLBlendFactorSourceAlphaSaturated; case 14: return al ? MTLBlendFactorBlendAlpha : MTLBlendFactorBlendColor; case 15: return al ? MTLBlendFactorOneMinusBlendAlpha : MTLBlendFactorOneMinusBlendColor; case 16: return MTLBlendFactorSource1Color; case 17: return MTLBlendFactorOneMinusSource1Color; case 18: return MTLBlendFactorSource1Alpha; case 19: return MTLBlendFactorOneMinusSource1Alpha; } return MTLBlendFactorOne; }
/* May this draw be left out while its shaders or its pipeline are made? Then an object appears a moment late and the
   program does not stop for it. The rule is the one of runtime/d3d9_draw.m: only depth-tested drawing into targets that are
   drawn again every frame or two. A picture made once (a cached reflection, a still shadow map) would stay wrong, and a
   full-screen step left out would blank the frame. A pixel shader that also writes elsewhere is waited for.
   W64_WAIT_SHADERS=1 waits for all. */
static int drawn_often(obj *t) {
    if (t->drawn != g_frames) { t->drawn_run = t->drawn && g_frames - t->drawn <= 2 ? t->drawn_run + 1 : 0; t->drawn = g_frames; }
    return t->drawn_run >= 3; }
static int may_skip(void) {
    static int often, wait = -1; if (wait < 0) wait = getenv("W64_WAIT_SHADERS") && atoi(getenv("W64_WAIT_SHADERS"));
    if (!g_counted) { g_counted = 1; often = C.dsv != 0;      /* every target is counted, whatever the first one says */
        for (int i = 0; i < 8; i++) if (C.rtv[i]) often &= drawn_often(C.rtv[i]->res); if (C.dsv) often &= drawn_often(C.dsv->res); }
    if (wait || !often || (C.ds && (!C.ds->st[0] || C.ds->st[2] == 8))) return 0;      /* 8: a depth test that always passes */
    for (int i = 0; i < 8; i++) if (C.ouav[i]) return 0;
    return 1; }
#include "d3d11_pipes.h"
/* The pipelines drawn with lately, in front of g_pso, whose keys and their hashes cost more than the rest of a draw. g_pso keeps what it once had. */
enum { LATELY = 512 };
static uint32_t key_place(const void *k, size_t n) { uint64_t h = 0, v; for (size_t i = 0; i + 8 <= n; i += 8) { memcpy(&v, (const char *)k + i, 8); h = (h ^ v) * 0x9e3779b97f4a7c15ull; h ^= h >> 32; } return (uint32_t)h % LATELY; }
static id<MTLRenderPipelineState> pso(int later) {
    static struct { uint64_t vs, ps, il; uint32_t st[16], f[9], smp, tc; uint32_t bl[66]; } k; obj *vs = C.s[VS].sh, *ps = C.s[PS].sh, *il = C.il; k.vs = ID(vs); k.ps = ID(ps); k.il = ID(il); for (int i = 0; i < 16; i++) k.st[i] = C.vb[i] ? C.vbs[i] : 0;
    if (!g_keyed) { g_keyed = 1; memset(k.f, 0, sizeof k.f); k.smp = 1; for (int i = 0; i < 8; i++) if (C.rtv[i]) { k.f[i] = (uint32_t)viewtex(C.rtv[i]).pixelFormat; k.smp = (uint32_t)C.rtv[i]->tex.sampleCount; } if (C.dsv) { k.f[8] = (uint32_t)C.dsv->tex.pixelFormat; k.smp = (uint32_t)C.dsv->tex.sampleCount; } }
    if (C.blend) memcpy(k.bl, C.blend->st, 264); else memset(k.bl, 0, 264); k.tc = C.topo == 1 ? 1 : C.topo <= 3 ? 2 : 3;
    static typeof(k) was; static id wasp; if (wasp && !memcmp(&was, &k, sizeof k)) return wasp == [NSNull null] ? nil : wasp;   /* most draws use the pipeline of the one before (g_pso keeps it) */
    _Static_assert(sizeof k % 8 == 0, "key_place reads all of it"); static struct { typeof(k) k; id p; } lately[LATELY]; typeof(&lately[0]) l8 = &lately[key_place(&k, sizeof k)];
    if (l8->p && !memcmp(&l8->k, &k, sizeof k)) { memcpy(&was, &k, sizeof k); wasp = l8->p; return wasp == [NSNull null] ? nil : wasp; }
    NSData *kd = [NSData dataWithBytes:&k length:sizeof k]; id p = g_pso[kd]; if (p) { memcpy(&was, &k, sizeof k); memcpy(&l8->k, &k, sizeof k); wasp = l8->p = p; return p == [NSNull null] ? nil : p; }
    pipe11 w; memset(&w, 0, sizeof w); strlcpy(w.vs, vs->name, sizeof w.vs); if (ps) strlcpy(w.ps, ps->name, sizeof w.ps);
    for (int i = 0; il && i < il->nel; i++) { pelem *e = &w.el[w.nel++]; strlcpy(e->sem, il->el[i].sem, sizeof e->sem); e->idx = il->el[i].idx; e->fmt = il->el[i].fmt; e->slot = il->el[i].slot; e->off = il->el[i].off; e->cls = il->el[i].cls; e->step = il->el[i].step; if (e->slot < 16) w.st[e->slot] = k.st[e->slot]; }
    memcpy(w.f, k.f, sizeof w.f); w.smp = k.smp; w.tc = k.tc; w.blend = C.blend != 0; memcpy(w.bl, k.bl, sizeof w.bl);
    NSData *wk = [NSData dataWithBytes:&w length:sizeof w]; if ((p = pipe_ready(wk))) { g_pso[kd] = p; [p release]; return p; }
    int l = later ? pipe_later(wk, vs->fn, ps ? ps->fn : nil, vs->bi[@"attr"]) : 0;
    if (l) { if (l == 2 && wait_a_little(&g_warm_lock, &g_warm_made, ^{ id x = g_warm[wk]; return (int)(x && x != (id)NSNull.null); }) && (p = pipe_ready(wk))) { g_pso[kd] = p; [p release]; return p; } g_left++; return nil; }
    MTLRenderPipelineDescriptor *d = pipe_descriptor(&w, vs->fn, ps ? ps->fn : nil, vs->bi[@"attr"]);
    NSError *e = nil; double t = CACurrentMediaTime(); p = [g_dev newRenderPipelineStateWithDescriptor:d error:&e]; t = 1e3 * (CACurrentMediaTime() - t);
    if (t >= 4) fprintf(stderr, "d3d11: the program waited %.0f ms for the pipeline %s + %s\n", t, vs->name, ps ? ps->name : "-");
    if (!p) { fprintf(stderr, "d3d11: pipeline %s + %s: %s\n", vs->name, ps ? ps->name : "-", e.localizedDescription.UTF8String);
        static int nlog; if (nlog++ < 12) { MTLVertexDescriptor *vd = d.vertexDescriptor; for (int i = 0; i < 31; i++) { MTLVertexAttributeDescriptor *a = vd.attributes[i]; if (a.format == MTLVertexFormatInvalid) continue;
            MTLVertexBufferLayoutDescriptor *l = vd.layouts[a.bufferIndex]; fprintf(stderr, "d3d11:   attr %d fmt %lu off %lu buf %lu stride %lu step %lu/%lu\n", i, (unsigned long)a.format, (unsigned long)a.offset, (unsigned long)a.bufferIndex, (unsigned long)l.stride, (unsigned long)l.stepFunction, (unsigned long)l.stepRate); }
            for (int i = 0; i < 8; i++) { MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[i]; if (c.pixelFormat) fprintf(stderr, "d3d11:   color %d fmt %lu blend %d\n", i, (unsigned long)c.pixelFormat, (int)c.blendingEnabled); }
            fprintf(stderr, "d3d11:   depth %lu stencil %lu samples %lu\n", (unsigned long)d.depthAttachmentPixelFormat, (unsigned long)d.stencilAttachmentPixelFormat, (unsigned long)d.rasterSampleCount); } } if (p) pipe_remember(wk, p); g_pso[kd] = p ? p : [NSNull null]; [p release]; return p; }
static struct binds *binds(obj *o) {
    if (o->tab) return o->tab; struct binds *t = calloc(1, sizeof *t); NSDictionary *b = o->bi; static NSString *const names[4] = {@"cb", @"srv", @"uav", @"samp"};
    for (int k = 0; k < 4; k++) { NSArray *l = b[names[k]]; t->of[k] = calloc(l.count + 1, sizeof(bnd)); for (NSArray *a in l) { bnd *q = &t->of[k][t->n[k]++]; q->slot = [a[0] intValue]; q->at = [a[1] intValue]; if (!k && a.count > 2) q->unit = MIN([a[2] intValue], 4096) * 16;   /* the bytes a shader declares */ if (k == 1 || k == 2) { q->tex = [a[2] isEqual:@"tex"]; if (!q->tex) q->unit = [a[3] intValue] ?: 4; } } }
    t->lens = [b[@"lens"] intValue]; for (NSNumber *n in b[@"tgsm"]) if (t->ntg < 31) t->tg[t->ntg++] = ([n unsignedIntValue] + 15) & ~15u; for (NSArray *a in b[@"count"]) if (t->ncount < 8) t->count[t->ncount][0] = [a[0] intValue], t->count[t->ncount++][1] = [a[1] intValue]; NSArray *g = b[@"threads"]; if (g.count == 3) t->threads = MTLSizeMake([g[0] intValue], [g[1] intValue], [g[2] intValue]);
    return o->tab = t; }
#define ON(s, vertex, fragment, compute) do { if (s == VS) [enc vertex]; else if (s == PS) [enc fragment]; else [enc compute]; } while (0)
static void usebuf(int s, id enc, id<MTLBuffer> b, NSUInteger off, int ix) {
    if (E.buf[s][ix] == b && b) { if (E.off[s][ix] == off) return; E.off[s][ix] = off; ON(s, setVertexBufferOffset:off atIndex:ix, setFragmentBufferOffset:off atIndex:ix, setBufferOffset:off atIndex:ix); return; }
    E.buf[s][ix] = b; E.off[s][ix] = off; if (E.lensat[s] == ix + 1) E.lensat[s] = 0; ON(s, setVertexBuffer:b offset:off atIndex:ix, setFragmentBuffer:b offset:off atIndex:ix, setBuffer:b offset:off atIndex:ix); }
static void usetex(int s, id enc, id<MTLTexture> t, int ix) { if (E.tex[s][ix] == t) return; E.tex[s][ix] = t; ON(s, setVertexTexture:t atIndex:ix, setFragmentTexture:t atIndex:ix, setTexture:t atIndex:ix); }
/* A shader may be given a constant buffer shorter than it declares, or a place near the end of one. Direct3D reads zeros past the end.
   Metal reads what lies there, often another object's constants: a rock lit by them for one frame (Halo: Reach). So such a buffer is
   made longer the first time it is drawn with, before the encoder that uses it is opened, and what is behind its size stays zero. */
/* o gets a buffer of at least need bytes, with what it holds and zeros behind that */
static void longer(obj *o, NSUInteger need) { id<MTLBuffer> n = fresh((need + 255) & ~(NSUInteger)255); if (!n) return;
    if (o->usage == 2) memcpy(n.contents, o->buf.contents, o->size); else { id<MTLBlitCommandEncoder> e = blit(); [e copyFromBuffer:o->buf sourceOffset:0 toBuffer:n destinationOffset:0 size:MIN(o->size, o->buf.length)]; [e endEncoding]; }
    [o->buf release]; o->buf = n; }
static void reach_(int s, obj *sh) { stage *g = &C.s[s]; if (!sh) return; struct binds *t = binds(sh);
    for (bnd *q = t->of[0], *z = q + t->n[0]; q < z; q++) { obj *o = g->cb[q->slot]; if (!o || !q->unit) continue; NSUInteger need = (NSUInteger)g->cbo[q->slot] * 16 + q->unit, was = o->buf.length; if (need <= was) continue;
        static int said; if (said++ < 8) fprintf(stderr, "d3d11: %s reads %u bytes of constants from %u in a buffer of %u: zeros past its end\n", sh->name, q->unit, g->cbo[q->slot] * 16, o->size);
        longer(o, need); } }
static void reach(int s) { reach_(s, C.s[s].sh); }
/* The same for vertices, once per draw: what a vertex reads past the end of a buffer, or from a slot with nothing in it, is zero. A mesh that is
   lit by another's shorter list of colours took what lay behind that in memory, and was white in some frames (Halo: Reach). reads: the vertices
   an unindexed draw goes through, or as many as its indices can name; how many of those there are is what the longest buffer holds. */
static void reach_vertices(uint64_t reads, uint64_t insts) { obj *il = C.il; uint64_t most = 0; uint32_t slots = 0, inst = 0; if (!il) return;
    for (int i = 0; i < il->nel; i++) { uint32_t s = il->el[i].slot; if (s > 15) continue; slots |= 1u << s; if (il->el[i].cls) inst |= 1u << s; }
    for (int s = 0; s < 16; s++) if (slots >> s & 1 && !(inst >> s & 1) && C.vb[s] && C.vbs[s] && C.vb[s]->size > C.vbo[s]) most = MAX(most, (C.vb[s]->size - C.vbo[s]) / C.vbs[s]);
    if (reads > most) reads = most;
    for (int s = 0; s < 16; s++) { obj *o = C.vb[s]; if (!(slots >> s & 1) || !o || !C.vbs[s]) continue; uint64_t step = 1; if (inst >> s & 1) for (int i = 0; i < il->nel; i++) if (il->el[i].slot == s) step = il->el[i].step;
        uint64_t n = !(inst >> s & 1) ? reads : step ? (insts + step - 1) / step : 1, need = C.vbo[s] + n * C.vbs[s]; if (need <= o->size || need <= o->buf.length || need > 64u << 20) continue;
        static int said; if (said++ < 8) fprintf(stderr, "d3d11: %s may read %llu bytes of vertices in slot %d from a buffer of %u: zeros past its end\n", C.s[VS].sh->name, need, s, o->size);
        longer(o, need); } }
/* what the program set for stage s, given to the encoder where a shader of stage as takes it. They differ in a tessellated draw (d3d11_tess.h). */
static void bindshader(int s, obj *sh, int as, id enc) {
    stage *g = &C.s[s]; if (!sh) return; struct binds *t = binds(sh); uint32_t lens[31] = {0};
    static id<MTLBuffer> zero; if (!zero) zero = [g_dev newBufferWithLength:65536 options:MTLResourceStorageModeShared];
    for (bnd *q = t->of[0], *z = q + t->n[0]; q < z; q++) { obj *o = g->cb[q->slot]; usebuf(as, enc, o ? o->buf : zero, o ? (NSUInteger)g->cbo[q->slot] * 16 : 0, q->at); }   /* SetConstantBuffers1 offsets count 16-byte constants */
    for (int k = 1; k < 3; k++) for (bnd *q = t->of[k], *z = q + t->n[k]; q < z; q++) { obj *o = k == 1 ? g->srv[q->slot] : (s == CS ? C.uav : C.ouav)[q->slot];
        if (q->tex) usetex(as, enc, o ? viewtex(o) : nil, q->at); else if (!o) { static int said; if (E.buf[as][q->at] && E.buf[as][q->at] != zero && said < 4) said++, fprintf(stderr, "d3d11: %s reads buffer %u, and nothing is set there: zeros\n", sh->name, q->slot); usebuf(as, enc, zero, 0, q->at); } else { usebuf(as, enc, o->res->buf, (NSUInteger)o->first * q->unit, q->at); uint64_t from = (uint64_t)o->first * q->unit, all = o->res->size; lens[q->at] = from >= all ? 0 : (uint32_t)MIN((uint64_t)o->num * q->unit, all - from); } }
    for (int i = 0; i < t->ncount; i++) { obj *o = (s == CS ? C.uav : C.ouav)[t->count[i][0]]; usebuf(as, enc, o ? counter(o) : zero, 0, t->count[i][1]); }
    for (bnd *q = t->of[3], *z = q + t->n[3]; q < z; q++) { obj *o = g->samp[q->slot]; id<MTLSamplerState> ss = o ? o->ss : g_defsamp; int ix = q->at; if (E.smp[as][ix] == ss && ss) continue; E.smp[as][ix] = ss; ON(as, setVertexSamplerState:ss atIndex:ix, setFragmentSamplerState:ss atIndex:ix, setSamplerState:ss atIndex:ix); }
    int li = t->lens; if (li >= 0 && (E.lensat[as] != li + 1 || memcmp(lens, E.lens[as], sizeof lens))) { memcpy(E.lens[as], lens, sizeof lens); E.lensat[as] = li + 1; E.buf[as][li] = nil; ON(as, setVertexBytes:lens length:sizeof lens atIndex:li, setFragmentBytes:lens length:sizeof lens atIndex:li, setBytes:lens length:sizeof lens atIndex:li); } }
static void bindstage(int s, id enc) { bindshader(s, C.s[s].sh, s, enc); }
/* a geometry shader that only passes vertices on and picks the slice is built into a second form of each vertex shader it fits. A vertex shader that
   feeds a hull shader has a second form too: a compute shader (d3d11_tess.h) */
static obj *slice_vs(obj *vs, obj *gs) { for (int i = 0; i < 8; i++) if (vs->vgs[i] == gs->id) return vs->var[i]; NSString *s = [NSString stringWithFormat:@"%s__%s", vs->name, gs->name]; obj *o = 0; id<MTLFunction> mf = nil; id mb = nil; if (!g_bind[s] && vs->code && gs->code) made_shader(s.UTF8String, vs->code, vs->ncode, gs->code, gs->ncode, gs->name, &mf, &mb);
    if (g_bind[s] || mb) { o = mk(K_SH, "ID3D11VertexShader", "ID3D11DeviceChild"); snprintf(o->name, 64, "%s", s.UTF8String); o->fn = mf ?: [g_lib newFunctionWithName:s]; o->bi = mb ?: [g_bind[s] retain]; } else fprintf(stderr, "d3d11: no form of %s for %s\n", vs->name, gs->name); for (int i = 0; i < 8; i++) if (!vs->vgs[i]) { vs->vgs[i] = gs->id; vs->var[i] = o; break; } return o; }
static uint64_t g_reads, g_insts;   /* of the draw that is being made: see reach_vertices */
static int predraw_(void); static int d11state(id<MTLRenderCommandEncoder> e); static int d11vb(id<MTLRenderCommandEncoder> e);
static void d11x(int indexed, uint32_t n, uint32_t ni, uint32_t first, int32_t base, uint32_t si);
static void forget(void) { E.pso = nil; memset(E.buf, 0, sizeof E.buf); memset(E.lensat, 0, sizeof E.lensat); }   /* d11x sets its own pipeline and buffers */
/* A geometry shader that is more than a pass-through runs through the Direct3D 12 path (d3d12.h d11x), and tessellation that d3d11_tess.h cannot draw. */
static int x11(void) { return g_hs || g_ds || (g_gs && !g_gs->bi); }
static int predraw(void) { g_did.draws++; if (timing) draws++; if (!g_gs || !g_gs->bi || g_hs || !C.s[VS].sh) return predraw_(); obj *vs = C.s[VS].sh, *gs = g_gs, *v = slice_vs(vs, gs); if (!v) return 0; C.s[VS].sh = v; g_gs = 0; int r = predraw_(); g_gs = gs; C.s[VS].sh = vs; return r; }
static int predraw_(void) {
    if (g_gs || g_hs || g_ds) { static int n; if (n++ < 5) fprintf(stderr, "d3d11: draw with a geometry or tessellation shader skipped\n"); return 0; }
    if (!C.s[VS].sh || C.topo < 1 || C.topo > 5) return 0;
    int later = may_skip(), vs = have(C.s[VS].sh, later), ps = have(C.s[PS].sh, later); if (!vs || !ps) { g_left++; return 0; }
    if (!C.s[VS].sh->fn || (C.s[PS].sh && !C.s[PS].sh->fn)) return 0;
    id<MTLRenderPipelineState> p = pso(later); if (!p) return 0; reach(VS); reach(PS); reach_vertices(g_reads, g_insts); id<MTLRenderCommandEncoder> e = renc(); if (!e) return 0; if (E.pso != p) { [e setRenderPipelineState:E.pso = p]; pass_draws(C.s[VS].sh, C.s[PS].sh); } return d11state(e) && d11vb(e); }
static int d11state(id<MTLRenderCommandEncoder> e) {
    uint32_t tw = ~0u, th = ~0u; for (int i = 0; i < 8; i++) if (C.rtv[i]) { tw = mipd(C.rtv[i]->res->w, C.rtv[i]->vmip); th = mipd(C.rtv[i]->res->h, C.rtv[i]->vmip); break; } if (tw == ~0u && C.dsv) { tw = mipd(C.dsv->res->w, C.dsv->vmip); th = mipd(C.dsv->res->h, C.dsv->vmip); }
    MTLViewport v[16]; for (uint32_t i = 0; i < C.nvp; i++) v[i] = (MTLViewport){C.vp[i][0], C.vp[i][1], C.vp[i][2], C.vp[i][3], C.vp[i][4], C.vp[i][5]}; int all = !E.state; E.state = 1;   /* a new encoder has nothing yet */
    if (C.nvp && (C.nvp != E.nvp || memcmp(v, E.vp, C.nvp * sizeof *v))) { E.nvp = C.nvp; memcpy(E.vp, v, C.nvp * sizeof *v); [e setViewports:v count:C.nvp]; }
    const uint32_t *r = C.rs ? C.rs->st : (const uint32_t[]){3, 3, 0, 0, 0, 0, 1, 0, 0, 0}; if (all || memcmp(r, E.rs, sizeof E.rs)) { memcpy(E.rs, r, sizeof E.rs); [e setTriangleFillMode:r[0] == 2 ? MTLTriangleFillModeLines : MTLTriangleFillModeFill]; [e setCullMode:r[1] == 2 ? MTLCullModeFront : r[1] == 3 ? MTLCullModeBack : MTLCullModeNone]; [e setFrontFacingWinding:r[2] ? MTLWindingCounterClockwise : MTLWindingClockwise]; float cl, sl; memcpy(&cl, r + 4, 4); memcpy(&sl, r + 5, 4); [e setDepthBias:(float)(int32_t)r[3] slopeScale:sl clamp:cl]; [e setDepthClipMode:r[6] ? MTLDepthClipModeClip : MTLDepthClipModeClamp]; }
    MTLScissorRect sc = {0, 0, tw, th}; if (r[7] && C.nsc) { int32_t *q = C.sc[0]; int32_t x0 = q[0] < 0 ? 0 : q[0], y0 = q[1] < 0 ? 0 : q[1], x1 = q[2] > (int32_t)tw ? (int32_t)tw : q[2], y1 = q[3] > (int32_t)th ? (int32_t)th : q[3]; if (x1 <= x0 || y1 <= y0) return 0; sc = (MTLScissorRect){x0, y0, x1 - x0, y1 - y0}; } if (all || memcmp(&sc, &E.sc, sizeof sc)) [e setScissorRect:E.sc = sc];
    id<MTLDepthStencilState> ds = depth_state(); if (E.dss != ds) [e setDepthStencilState:E.dss = ds];
    if (all || E.sref != C.sref) [e setStencilReferenceValue:E.sref = C.sref]; if (all || memcmp(E.bf, C.bf, sizeof E.bf)) { memcpy(E.bf, C.bf, sizeof E.bf); [e setBlendColorRed:C.bf[0] green:C.bf[1] blue:C.bf[2] alpha:C.bf[3]]; }
    return 1; }
static id<MTLBuffer> zeros(void) { static id<MTLBuffer> z; if (!z) z = [g_dev newBufferWithLength:65536 options:MTLResourceStorageModeShared]; return z; }
static int d11vb(id<MTLRenderCommandEncoder> e) { for (int i = 0; i < 16; i++) if (C.vb[i]) usebuf(VS, e, C.vb[i]->buf, C.vbo[i], 30 - i);
    if (C.il) for (int i = 0; i < C.il->nel; i++) { uint32_t s = C.il->el[i].slot; if (s < 16 && !C.vb[s]) usebuf(VS, e, zeros(), 0, 30 - s); } bindstage(VS, e); bindstage(PS, e); return 1; }
static MTLPrimitiveType prim(void) { static const MTLPrimitiveType t[] = {0, MTLPrimitiveTypePoint, MTLPrimitiveTypeLine, MTLPrimitiveTypeLineStrip, MTLPrimitiveTypeTriangle, MTLPrimitiveTypeTriangleStrip}; return t[C.topo]; }
#include "d3d11_record.h"
#include "d3d11_tess.h"
static void drw(uint32_t n, uint32_t inst, uint32_t first, uint32_t fi_) { POOL; if (n && inst && x11()) { if (tess(0, n, inst, first, 0, fi_, 0, 0)) return; d11x(0, n, inst, first, 0, fi_); forget(); return; } if (n && inst) { g_reads = (uint64_t)first + n; g_insts = (uint64_t)fi_ + inst; int go = predraw(); if (g_rec) rec_draw(go ? "d" : "left", n, inst, first, 0, 0); if (go) [g_re drawPrimitives:prim() vertexStart:first vertexCount:n instanceCount:inst baseInstance:fi_]; } }
static void dri(uint32_t n, uint32_t inst, uint32_t first, int32_t bv, uint32_t fi_) { POOL; if (n && inst && x11()) { if (tess(1, n, inst, first, bv, fi_, 0, 0)) return; d11x(1, n, inst, first, bv, fi_); forget(); return; } if (n && inst && C.ib) { g_reads = C.ibf == 57 ? (uint64_t)MAX(0, (int64_t)bv + 65536) : ~0ull; g_insts = (uint64_t)fi_ + inst; int go = predraw(); if (g_rec) rec_draw(go ? "d" : "left", n, inst, first, bv, 1); if (!go) return; int s = C.ibf == 57; [g_re drawIndexedPrimitives:prim() indexCount:n indexType:s ? MTLIndexTypeUInt16 : MTLIndexTypeUInt32 indexBuffer:C.ib->buf indexBufferOffset:C.ibo + first * (s ? 2 : 4) instanceCount:inst baseVertex:bv baseInstance:fi_]; } }
X(Draw, void, uint32_t n, uint32_t f) { drw(n, 1, f, 0); }
X(DrawIndexed, void, uint32_t n, uint32_t f, int32_t b) { dri(n, 1, f, b, 0); }
X(DrawInstanced, void, uint32_t n, uint32_t i, uint32_t f, uint32_t fi_) { drw(n, i, f, fi_); }
X(DrawIndexedInstanced, void, uint32_t n, uint32_t i, uint32_t f, int32_t b, uint32_t fi_) { dri(n, i, f, b, fi_); }
X(DrawInstancedIndirect, void, obj *b, uint32_t o) { POOL; if (x11() && tess(0, 0, 0, 0, 0, 0, b, o)) return; if (predraw()) [g_re drawPrimitives:prim() indirectBuffer:b->buf indirectBufferOffset:o]; }
X(DrawIndexedInstancedIndirect, void, obj *b, uint32_t o) { POOL; if (x11() && tess(1, 0, 0, 0, 0, 0, b, o)) return; if (C.ib && predraw()) [g_re drawIndexedPrimitives:prim() indexType:C.ibf == 57 ? MTLIndexTypeUInt16 : MTLIndexTypeUInt32 indexBuffer:C.ib->buf indexBufferOffset:C.ibo indirectBuffer:b->buf indirectBufferOffset:o]; }
/* Dispatches that follow each other share an encoder, which runs them in order. One that reads its size from a buffer starts a new one: the buffer may
   be what the dispatch before it wrote. */
static void disp(uint32_t x, uint32_t y, uint32_t z, obj *ib, uint32_t io) { POOL; obj *s = C.s[CS].sh; if (!s || !kernel(s)) return; reach(CS); if (!g_ce || ib) { end_enc(); g_ce = [[cb() computeCommandEncoder] retain]; g_ce.label = pass_open(); memset(&E, 0, sizeof E); }
    id<MTLComputeCommandEncoder> e = g_ce; struct binds *t = binds(s); id<MTLComputePipelineState> cps = s->cps;
#if SMALL_FORMATS
    uint32_t small = 0; for (int i = 0; i < 8; i++) { id<MTLTexture> at = C.uav[i] ? viewtex(C.uav[i]) : nil; if (at) small |= small_kind(at.pixelFormat) << 2 * i; }
    cps = small_compute(cps, s->fn, small);
#endif
    if (E.pso != cps) { [e setComputePipelineState:E.pso = cps]; pass_draws(s, 0); for (int i = 0; i < t->ntg; i++) [e setThreadgroupMemoryLength:t->tg[i] atIndex:i]; } bindstage(CS, e); if (g_rec) rec_draw("k", x, y, z, 0, 0);
    if (ib) [e dispatchThreadgroupsWithIndirectBuffer:ib->buf indirectBufferOffset:io threadsPerThreadgroup:t->threads]; else [e dispatchThreadgroups:MTLSizeMake(x, y, z) threadsPerThreadgroup:t->threads]; }
X(Dispatch, void, uint32_t x, uint32_t y, uint32_t z) { if (x && y && z) disp(x, y, z, 0, 0); }
X(DispatchIndirect, void, obj *b, uint32_t o) { disp(0, 0, 0, b, o); }
/* A staging resource waits only for the work that wrote it. Work that still reads what the program is about to change keeps the old memory and
   the program gets a copy: waiting for all of it would make the processor and the GPU take turns, once in every frame that uploads this way. */
static uint32_t readwait(obj *r, uint32_t type, uint32_t fl) { if (r->usage != 3) { flush(1); return 0; }
    id<MTLCommandBuffer> c = r->wcb; if (c) { if (c == g_cb) flush(0); if (c.status < MTLCommandBufferStatusCompleted) { if (fl & 0x100000) return 0x887a000au; time_wait(c); } [r->wcb release]; r->wcb = nil; }
    if (type != 1 && r->ucb) { if (r->ucb.status < MTLCommandBufferStatusCompleted) { id<MTLBuffer> *b = r->kind == K_BUF ? &r->buf : &r->stg, n = fresh((*b).length); if (n) { memcpy(n.contents, (*b).contents, n.length); [*b release]; *b = n; } else { flush(0); time_wait(r->ucb); } } [r->ucb release]; r->ucb = nil; }
    return 0; }
X(Map, uint32_t, obj *r, uint32_t sub, uint32_t type, uint32_t fl, uint64_t *m) { POOL;
    if (timing) maps++;
    if (r->kind == K_BUF) { if (type == 4) r->buf = renewed(r->buf, r->bind, r->size); else if (type != 5) { uint32_t w = readwait(r, type, fl); if (w) return w; } m[0] = (uint64_t)r->buf.contents; m[1] = (uint64_t)r->size << 32 | r->size; return 0; }
    if (!r->stg) return E_INVALIDARG; if (type == 4) { id<MTLBuffer> n = fresh(r->stg.length); if (n) { [r->stg release]; r->stg = n; } else flush(1); } else if (type != 5) { uint32_t w = readwait(r, type, fl); if (w) return w; }
    uint32_t row, rows; pitch(r, sub % r->mips, &row, &rows); m[0] = (uint64_t)r->stg.contents + r->stgoff[sub]; m[1] = (uint64_t)(r->stgpitch[sub % r->mips] * rows) << 32 | r->stgpitch[sub % r->mips]; return 0; }
X(Unmap, void, obj *r, uint32_t sub) { POOL; if (r->kind == K_TEX && r->usage == 2) { uint32_t m = sub % r->mips, row, rows; pitch(r, m, &row, &rows); upload(r, sub, (uint8_t *)r->stg.contents + r->stgoff[sub], r->stgpitch[m], r->stgpitch[m] * rows, 0); } }
X(UpdateSubresource, void, obj *r, uint32_t sub, const uint32_t *box, const void *p, uint32_t rp, uint32_t dp) { POOL;
    if (r->kind == K_BUF) { uint32_t o = box ? box[0] : 0, n = box ? box[3] - box[0] : r->size; if (!o && n == r->size && r->bind == 4) { r->buf = renewed(r->buf, 4, r->size); memcpy(r->buf.contents, p, n); return; }
        int all = !o && n == r->size; id<MTLBuffer> s = fresh(n), f = s && all ? fresh(r->buf.length) : nil; if (!s || (all && !f)) { [s release]; flush(1); memcpy((uint8_t *)r->buf.contents + o, p, n); return; } memcpy(s.contents, p, n);
        if (all) { memcpy(f.contents, p, n); if (r->bind & ~4u) { id<MTLBlitCommandEncoder> e = blit(); [e copyFromBuffer:s sourceOffset:0 toBuffer:r->buf destinationOffset:0 size:n]; [e endEncoding]; [f release]; } else { [r->buf release]; r->buf = f; } } else { id<MTLBlitCommandEncoder> e = blit(); [e copyFromBuffer:s sourceOffset:0 toBuffer:r->buf destinationOffset:o size:n]; [e endEncoding]; } [s release]; return; }
    if (r->tex || r->moves) upload(r, sub, p, rp, dp, box); }   /* one that is in a file has no tex */
static void copysub(obj *d, uint32_t ds, uint32_t x, uint32_t y, uint32_t z, obj *s, uint32_t ss, const uint32_t *box) {
    if (d->kind != K_BUF && ((d->tex && ds % d->mips < d->skip) || (s->tex && ss % s->mips < s->skip))) {   /* a level that is not kept */
        static int said; if (!(d->tex && ds % d->mips < d->skip) && !said++) fprintf(stderr, "d3d11: a copy from the largest level of a texture kept at half its size is left out\n"); return; }
    if (g_rec) fprintf(g_rect, "copy %llu.%u %llu.%u\n", d->id, ds, s->id, ss);
    if (copy_to_file(d, ds, x, y, z, s, ss, box)) return; wake(s, 2); wake(d, 2); if ((s->moves && !s->tex) || (d->moves && !d->tex)) return;
    if (d->tiles) { uint32_t m = ss % s->mips; if (box) written(d, ds, x, y, box[3] - box[0], box[4] - box[1]); else written(d, ds, x, y, mipd(s->w, m), mipd(s->h, m)); } id<MTLBlitCommandEncoder> e = blit();
    if (d->kind == K_BUF) { uint32_t o = box ? box[0] : 0, n = box ? box[3] - box[0] : s->size; [e copyFromBuffer:s->buf sourceOffset:o toBuffer:d->buf destinationOffset:x size:n]; [e endEncoding]; return; }
    uint32_t sm = ss % s->mips, dm = ds % d->mips; fmtinfo f = fi(s->fmt, s->bind & 0x40); MTLSize sz = box ? MTLSizeMake(box[3] - box[0], box[4] - box[1], box[5] - box[2]) : MTLSizeMake(mipd(s->w, sm), mipd(s->h, sm), s->dim == 3 ? mipd(s->d, sm) : 1); MTLOrigin so = box ? MTLOriginMake(box[0], box[1], box[2]) : MTLOriginMake(0, 0, 0), dd = MTLOriginMake(x, y, z); uint32_t rows = (uint32_t)(sz.height + f.blk - 1) / f.blk, sl = sm - (s->tex ? s->skip : 0), dl = dm - (d->tex ? d->skip : 0);
    if (s->tex && d->tex) [e copyFromTexture:s->tex sourceSlice:ss / s->mips sourceLevel:sl sourceOrigin:so sourceSize:sz toTexture:d->tex destinationSlice:ds / d->mips destinationLevel:dl destinationOrigin:dd];
    else if (s->tex) [e copyFromTexture:s->tex sourceSlice:ss / s->mips sourceLevel:sl sourceOrigin:so sourceSize:sz toBuffer:d->stg destinationOffset:d->stgoff[ds] + y / f.blk * d->stgpitch[dm] + x / f.blk * f.bpp destinationBytesPerRow:d->stgpitch[dm] destinationBytesPerImage:(NSUInteger)d->stgpitch[dm] * rows options:s->bind & 0x40 && f.aspect == 3 ? MTLBlitOptionDepthFromDepthStencil : MTLBlitOptionNone];
    else if (d->tex) [e copyFromBuffer:s->stg sourceOffset:s->stgoff[ss] + so.y / f.blk * s->stgpitch[sm] + so.x / f.blk * f.bpp sourceBytesPerRow:s->stgpitch[sm] sourceBytesPerImage:(NSUInteger)s->stgpitch[sm] * rows sourceSize:sz toTexture:d->tex destinationSlice:ds / d->mips destinationLevel:dl destinationOrigin:dd];
    else for (uint32_t r = 0; r < rows; r++) [e copyFromBuffer:s->stg sourceOffset:s->stgoff[ss] + r * s->stgpitch[sm] toBuffer:d->stg destinationOffset:d->stgoff[ds] + r * d->stgpitch[dm] size:(sz.width + f.blk - 1) / f.blk * f.bpp];
    [e endEncoding]; }
static void copied(obj *d, obj *s) { if (d->usage == 3) { id<MTLCommandBuffer> c = [cb() retain]; [d->wcb release]; d->wcb = c; } if (s->usage == 3) { id<MTLCommandBuffer> c = [cb() retain]; [s->ucb release]; s->ucb = c; } }
X(UpdateSubresource1, void, obj *r, uint32_t sub, const uint32_t *box, const void *p, uint32_t rp, uint32_t dp, uint32_t fl) { w_ID3D11DeviceContext_UpdateSubresource(self, r, sub, box, p, rp, dp); }   /* NO_OVERWRITE / DISCARD only allow skipping work */
X(CopySubresourceRegion, void, obj *d, uint32_t ds, uint32_t x, uint32_t y, uint32_t z, obj *s, uint32_t ss, const uint32_t *box) { POOL; copysub(d, ds, x, y, z, s, ss, box); copied(d, s); }
X(CopySubresourceRegion1, void, obj *d, uint32_t ds, uint32_t x, uint32_t y, uint32_t z, obj *s, uint32_t ss, const uint32_t *box, uint32_t fl) { POOL; copysub(d, ds, x, y, z, s, ss, box); copied(d, s); }   /* the copy flags only allow a driver to skip work */
X(CopyResource, void, obj *d, obj *s) { POOL; uint32_t n = d->kind == K_BUF ? 1 : d->mips * d->arr; for (uint32_t i = 0; i < n; i++) copysub(d, i, 0, 0, 0, s, i, 0); copied(d, s); }
X(GenerateMips, void, obj *v) { POOL; if (viewtex(v) && v->tex.mipmapLevelCount > 1) { id<MTLBlitCommandEncoder> e = blit(); [e generateMipmapsForTexture:v->tex]; [e endEncoding]; } }
X(ResolveSubresource, void, obj *d, uint32_t ds, obj *s, uint32_t ss, uint32_t f) { POOL; wake(s, 2); wake(d, 2); if (d->tiles) written(d, ds, 0, 0, mipd(d->w, ds % d->mips), mipd(d->h, ds % d->mips)); end_enc(); MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor]; p.colorAttachments[0].texture = s->tex; p.colorAttachments[0].slice = ss; p.colorAttachments[0].loadAction = MTLLoadActionLoad; p.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve; p.colorAttachments[0].resolveTexture = d->tex; p.colorAttachments[0].resolveLevel = ds % d->mips; p.colorAttachments[0].resolveSlice = ds / d->mips; [[cb() renderCommandEncoderWithDescriptor:p] endEncoding]; }
/* an image is cleared by a render pass that only clears; its texture must have been made drawable */
static void clear_image(obj *v, const double *c) { end_enc(); viewtex(v); if (!(v->res->tex.usage & MTLTextureUsageRenderTarget)) { static int n; if (n++ < 3) fprintf(stderr, "d3d11: clear of a not drawable image, format %u\n", v->vfmt); return; } uint32_t nk = v->res->dim == 3 ? (uint32_t)(v->res->d >> v->vmip ? v->res->d >> v->vmip : 1) : v->vcount ? v->vcount : 1; for (uint32_t k = 0; k < nk; k++) { MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor]; attach(p.colorAttachments[0], v); if (v->res->dim == 3) p.colorAttachments[0].depthPlane = k; else if (k) p.colorAttachments[0].slice = v->vslice + k; p.colorAttachments[0].loadAction = MTLLoadActionClear; p.colorAttachments[0].clearColor = MTLClearColorMake(c[0], c[1], c[2], c[3]); [[cb() renderCommandEncoderWithDescriptor:p] endEncoding]; } }
X(ClearUnorderedAccessViewUint, void, obj *v, const uint32_t *c) { POOL; if (v->res->kind == K_BUF) { id<MTLBuffer> s = [g_dev newBufferWithLength:v->res->size options:MTLResourceStorageModeShared]; for (uint32_t i = 0; i < v->res->size / 4; i++) ((uint32_t *)s.contents)[i] = c[0]; id<MTLBlitCommandEncoder> e = blit(); [e copyFromBuffer:s sourceOffset:0 toBuffer:v->res->buf destinationOffset:0 size:v->res->size & ~3u]; [e endEncoding]; [s release]; } else { double k[4]; for (int i = 0; i < 4; i++) k[i] = c[i]; clear_image(v, k); } }
X(ClearUnorderedAccessViewFloat, void, obj *v, const float *c) { POOL; if (v->res->kind == K_BUF) w_ID3D11DeviceContext_ClearUnorderedAccessViewUint(self, v, (const uint32_t *)c); else { double k[4]; for (int i = 0; i < 4; i++) k[i] = c[i]; clear_image(v, k); } }
X(Begin, void, obj *q) { POOL; q->nq = 0; if (q->qtype == 1 || q->qtype == 5) { C.q = q; qmark(); } }
/* A query ends with the work before it. When nothing has been recorded since the last commit that is the work already sent: counting the next
   buffer instead makes a program that paces itself with an event after Present wait for the frame it is about to draw. */
X(End, void, obj *q) { POOL; if (q->qtype == 1 || q->qtype == 5) { if (g_re) [g_re setVisibilityResultMode:MTLVisibilityResultModeDisabled offset:0]; C.q = 0; } q->qser = g_cb || nclr ? g_ser : g_ser - 1; q->polls = 0; q->qval = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
X(GetData, uint32_t, obj *q, void *d, uint32_t n, uint32_t fl) { POOL; if (q->polls < 0) return 0x887a0001u; if (q->qser == g_ser && !(fl & 1)) flush(0);
    if (g_done < q->qser) { if (++q->polls < 32 || q->qser == g_ser) return 1;   /* a program that asks over and over is waiting: rest until a buffer finishes, a millisecond at most */
        struct timespec ms = {0, 1000000}; pthread_mutex_lock(&g_donem); if (g_done < q->qser) pthread_cond_timedwait_relative_np(&g_donec, &g_donem, &ms); pthread_mutex_unlock(&g_donem); if (g_done < q->qser) return 1; }
    q->polls = 0; if (!d || !n) return 0; uint64_t v = 0; if (q->qtype == 0) { *(uint32_t *)d = 1; return 0; } if (q->qtype == 1 || q->qtype == 5) { for (int i = 0; i < q->nq; i++) v += ((uint64_t *)g_vis.contents)[q->qoff[i] / 8]; if (g_rec) fprintf(g_rect, "query %llu = %llu\n", q->id, v); if (q->qtype == 5) { *(uint32_t *)d = v != 0; return 0; } } if (q->qtype == 2) v = q->qval; memset(d, 0, n); if (q->qtype == 3) v = 1000000000; memcpy(d, &v, n < 8 ? n : 8); return 0; }
X(SetPredication, void, obj *p, int v) { if (p) { static int n; if (n++ < 3) fprintf(stderr, "d3d11: predication ignored\n"); } }
/* ---- devices, DXGI */
static int init(void) {
    if (g_dev) return 1; g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) return 0; g_q = [g_dev newCommandQueue]; g_pso = [NSMutableDictionary new]; g_vis = [g_dev newBufferWithLength:65536 options:MTLResourceStorageModeShared]; const char *dir = getenv("W64_SHADERS"); NSString *base = dir ? [NSString stringWithUTF8String:dir] : [[NSBundle mainBundle] resourcePath]; NSError *e = nil;
    g_lib = [g_dev newLibraryWithURL:[NSURL fileURLWithPath:[base stringByAppendingPathComponent:@"shaders.metallib"]] error:&e]; NSData *j = [NSData dataWithContentsOfFile:[base stringByAppendingPathComponent:@"shaders.json"]]; if (j) g_bind = [[NSJSONSerialization JSONObjectWithData:j options:0 error:nil] retain];
    MTLSamplerDescriptor *s = [[MTLSamplerDescriptor new] autorelease]; s.minFilter = s.magFilter = MTLSamplerMinMagFilterLinear; s.mipFilter = MTLSamplerMipFilterLinear; g_defsamp = [g_dev newSamplerStateWithDescriptor:s];
    fprintf(stderr, "d3d11: %s, %lu shaders\n", g_dev.name.UTF8String, g_lib ? (unsigned long)g_lib.functionNames.count : 0ul); g_device = mk(K_DEV, "ID3D11Device1", "ID3D11Device"); g_ctx = mk(K_CTX, "ID3D11DeviceContext1", "ID3D11DeviceChild ID3D11DeviceContext"); pipes_ahead(); return 1; }
W64(d3d11, D3D11CreateDevice, uint32_t, void *ad, uint32_t ty, void *sw, uint32_t fl, const uint32_t *lv, uint32_t nl, uint32_t sdk, obj **dev, uint32_t *fl_out, obj **ctx) { @autoreleasepool { if (!init()) return 0x887a0004u; uint32_t L = 0xb000; if (lv && nl) { L = 0; for (uint32_t i = 0; i < nl && !L; i++) if (lv[i] <= 0xb000) L = lv[i]; if (!L) return E_INVALIDARG; } if (fl_out) *fl_out = L; if (dev) { *dev = g_device; c_addref(g_device); } if (ctx) { *ctx = g_ctx; c_addref(g_ctx); } return 0; } }
UNK(IDXGIFactory1) UNK(IDXGIAdapter1) UNK(IDXGIOutput) UNK(IDXGISwapChain) UNK(IDXGIDevice1)
static obj *g_fac, *g_ada, *g_outp;
static obj *fac(void) { if (!g_fac) { init(); g_fac = mk(K_FACTORY, "IDXGIFactory6", "IDXGIObject IDXGIFactory IDXGIFactory1 IDXGIFactory2 IDXGIFactory3 IDXGIFactory4 IDXGIFactory5"); g_ada = mk(K_ADAPTER, "IDXGIAdapter4", "IDXGIObject IDXGIAdapter IDXGIAdapter1 IDXGIAdapter2 IDXGIAdapter3"); g_outp = mk(K_ADAPTER, "IDXGIOutput6", "IDXGIObject IDXGIOutput IDXGIOutput1 IDXGIOutput2 IDXGIOutput3 IDXGIOutput4 IDXGIOutput5"); } c_addref(g_fac); return g_fac; }
W64(dxgi, CreateDXGIFactory, uint32_t, const void *iid, obj **o) { *o = fac(); return 0; }
W64(dxgi, CreateDXGIFactory1, uint32_t, const void *iid, obj **o) { *o = fac(); return 0; }
static WINAPI64 uint32_t f_enum(obj *t, uint32_t i, obj **o) { if (i) { *o = 0; return 0x887a0002u; } *o = g_ada; c_addref(g_ada); return 0; }
W64ADDR(IDXGIFactory1, EnumAdapters, f_enum) W64ADDR(IDXGIFactory1, EnumAdapters1, f_enum) W64ADDR(IDXGIFactory1, MakeWindowAssociation, c_zero)
static WINAPI64 uint32_t a_desc1(obj *t, uint8_t *d) { WINAPI64 uint32_t a_desc(obj *, uint8_t *); memset(d + 304, 0, 8); return a_desc(t, d); }
WINAPI64 uint32_t a_desc(obj *t, uint8_t *d) { memset(d, 0, 304); static NSString *n; static dispatch_once_t once; dispatch_once(&once, ^{ @autoreleasepool { n = [g_dev.name copy]; } }); /* games ask in every frame, on threads that free nothing by themselves */ for (NSUInteger i = 0; i < n.length && i < 127; i++) ((uint16_t *)d)[i] = [n characterAtIndex:i]; uint32_t v[2] = {0x10de, 0x2d05}; memcpy(d + 256, v, 8); uint64_t m = g_dev.recommendedMaxWorkingSetSize, l = w64_memory_limit(); if (!l) sysctlbyname("hw.memsize", &l, &(size_t){8}, 0, 0); if (l && m > l / 2) m = l / 2; /* one memory for the program and its graphics: half each */ memcpy(d + 272, &m, 8); return 0; }
W64ADDR(IDXGIAdapter1, GetDesc, a_desc) W64ADDR(IDXGIAdapter1, GetDesc1, a_desc1)
M(IDXGIAdapter1, EnumOutputs, uint32_t, obj *t, uint32_t i, obj **o) { if (i) { *o = 0; return 0x887a0002u; } *o = g_outp; c_addref(g_outp); return 0; }
static WINAPI64 uint32_t d_adapter(obj *t, obj **o) { obj *f = fac(); c_release(f); *o = g_ada; c_addref(g_ada); return 0; }
static WINAPI64 uint32_t d_parent(obj *t, const void *iid, obj **o) { *o = fac(); return 0; }
W64ADDR(IDXGIDevice1, GetAdapter, d_adapter) W64ADDR(IDXGIAdapter1, GetParent, d_parent) W64ADDR(IDXGIDevice1, SetMaximumFrameLatency, c_zero)
/* ---- swap chain: the back buffer is an ordinary texture, copied to the window's drawable by Present */
W64NativeView *w64_view(void *);
struct t12; static uint32_t present12(obj *s, uint32_t sync, uint32_t fl); static void sw12_make(obj *s, struct t12 *q, uint32_t n); static void swbufs(obj *s); static void sw12_count(obj *s, uint32_t n); static void *sw12_buf(obj *s, uint32_t i); static int is12(void *dev);
/* a 0 width or height means "the window's size". Take the size the program gave its window first: the Mac view may not
   be laid out yet and must not be read off the main thread. A 0 x 0 back buffer made SDL drop Direct3D 11 in 3 of 4
   ScummVM starts. Never 0: a later ResizeBuffers brings the real size. */
static void swsize(void *hwnd, uint32_t *w, uint32_t *h) {
    if (!*w || !*h) { void *w64_native_fn(const char *, const char *); WINAPI64 int (*gcr)(void *, int32_t *) = w64_native_fn("USER32.dll", "GetClientRect"); int32_t r[4] = {0};
        if (gcr && gcr(hwnd, r)) { if (!*w) *w = r[2] - r[0]; if (!*h) *h = r[3] - r[1]; } }
    if (!*w || !*h) { W64NativeView *v = w64_view(hwnd); __block CGSize z = {0, 0}; void (^g)(void) = ^{ z = v.bounds.size;
#if TARGET_OS_IOS
            if (v) z = w64_ios_guest();
#else
            z.width *= w64_backing_scale(); z.height *= w64_backing_scale();
#endif
        }; if (pthread_main_np()) g(); else dispatch_sync(dispatch_get_main_queue(), g);
        if (!*w) *w = z.width; if (!*h) *h = z.height; }
    if (!*w) *w = 1; if (!*h) *h = 1; }
/* A program's thread never sleeps in a run loop, so what it changes on a layer stays in a transaction nobody commits, and
   then every drawable of that layer is dropped (presentedTime 0): a black window over a running game. Send it now. */
static void layer_changed(void) { [CATransaction flush]; }
/* Windows programs mean sRGB by an 8-bit picture: said, so that no wide-gamut screen takes it for its own colours. */
static void layer_format(CAMetalLayer *l, MTLPixelFormat f) {
    l.pixelFormat = f; CGColorSpaceRef c = f == MTLPixelFormatRGBA16Float ? 0 : CGColorSpaceCreateWithName(kCGColorSpaceSRGB); l.colorspace = c; if (c) CGColorSpaceRelease(c); }
/* The automatic resolution gives the window another size and counts on the program to follow. One that was refused goes on
   drawing into the picture it has, and what is past the edge of that is lost (Farming Simulator 2019, whose menu slid off
   the screen). The resolution, the size of its window and the shape
   on the screen then stay those of its picture until the program starts again. */
static void size_stays(const obj *s) {
#if TARGET_OS_IOS
    w64_ios_keep_size(s->st[0], s->st[1]);
#ifdef DAISY_TOUCH_CONTROLLER
    daisy_keep_lines((int)MIN(s->st[0], s->st[1]));
#endif
#endif
}
#include "frame_latency.h"
static obj *mkswap(const uint32_t *d) { /* DXGI_SWAP_CHAIN_DESC: w h refresh(2) fmt order scaling samples qual usage bufs pad hwnd(8) windowed effect flags */
    obj *s = mk(K_SWAP, "IDXGISwapChain4", "IDXGIObject IDXGIDeviceSubObject IDXGISwapChain IDXGISwapChain1 IDXGISwapChain2 IDXGISwapChain3"); memcpy(s->st, d, 72); latency_make(s); void *h = *(void **)(d + 12); W64NativeView *v = w64_view(h); uint32_t aw = s->st[0], ah = s->st[1]; swsize(h, &s->st[0], &s->st[1]);
    fprintf(stderr, "d3d11: swap chain %ux%u (asked %ux%u), format %u, view %s\n", s->st[0], s->st[1], aw, ah, s->st[4], v ? "ok" : "MISSING");
    s->layer = [CAMetalLayer layer]; s->layer.device = g_dev; layer_format(s->layer, MTLPixelFormatBGRA8Unorm); s->layer.framebufferOnly = NO; s->layer.drawableSize = CGSizeMake(s->st[0], s->st[1]);
    CAMetalLayer *ly = [s->layer retain]; __block W64NativeWindow *wn = nil;
#if TARGET_OS_IOS
    void (^at)(void) = ^{ [CATransaction begin]; [CATransaction setDisableActions:YES];
        ly.frame = w64_ios_picture(v.layer.bounds); ly.opaque = YES; ly.contentsScale = UIScreen.mainScreen.scale; [v.layer addSublayer:ly];
        [CATransaction commit]; [CATransaction flush]; wn = v.window;
        fprintf(stderr, "d3d11: ios swap chain layer on %s %.0fx%.0f\n", NSStringFromClass(v.class).UTF8String, v.bounds.size.width, v.bounds.size.height); };
#else
    s->layer.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
    void (^at)(void) = ^{ [CATransaction begin]; [CATransaction setDisableActions:YES];
        /* the game's layer sits on top of the window's own layer, filling it: replacing the layer of a layer-backed view is
           undone by AppKit on some Macs, which left the window showing only its background */
        v.wantsLayer = YES; ly.frame = v.layer.bounds; ly.opaque = YES;
        ly.contentsScale = w64_backing_scale();
        [v.layer addSublayer:ly]; [CATransaction commit]; [CATransaction flush]; wn = v.window;
        fprintf(stderr, "d3d11: swap chain layer on %s %.0fx%.0f points, %.0fx%.0f backing, scale %.1f (view layer %s)\n",
                v.className.UTF8String, v.bounds.size.width, v.bounds.size.height,
                [v convertRectToBacking:v.bounds].size.width, [v convertRectToBacking:v.bounds].size.height,
                ly.contentsScale, v.layer.className.UTF8String); };
#endif
    if (pthread_main_np()) at(); else dispatch_sync(dispatch_get_main_queue(), at); layer_changed(); s->win = wn;
    uint32_t f = s->st[4] == 28 || s->st[4] == 29 ? s->st[4] : s->st[4]; mktex(2, s->st[0], s->st[1], 1, 1, 1, f, 1, 0, 0x28, 0, 0, 0, &s->back); return s; }
M(IDXGIFactory1, CreateSwapChain, uint32_t, obj *t, void *dev, const uint32_t *d, obj **o) { @autoreleasepool { init(); *o = mkswap(d); if (is12(dev)) sw12_make(*o, dev, d[10]); return 0; } }
W64(d3d11, D3D11CreateDeviceAndSwapChain, uint32_t, void *ad, uint32_t ty, void *sw, uint32_t fl, const uint32_t *lv, uint32_t nl, uint32_t sdk, const uint32_t *sd, obj **sc, obj **dev, uint32_t *flo, obj **ctx) { @autoreleasepool { uint32_t r = w_d3d11_D3D11CreateDevice(ad, ty, sw, fl, lv, nl, sdk, dev, flo, ctx); if (!r && sd && sc) *sc = mkswap(sd); return r; } }
M(IDXGISwapChain, GetBuffer, uint32_t, obj *s, uint32_t i, const void *iid, obj **o) { if (s->priv) { *o = sw12_buf(s, i); return *o ? 0 : E_INVALIDARG; } *o = s->back; c_addref(s->back); return 0; }
M(IDXGISwapChain, GetDesc, uint32_t, obj *s, uint32_t *d) { memcpy(d, s->st, 72); return 0; }
/* A program that still holds the back buffer (a view of it counts) is refused and goes on drawing into the same one, as on
   Windows. Given a new one it never asked for, the window showed that, empty, for good (Farming Simulator 2019). */
M(IDXGISwapChain, ResizeBuffers, uint32_t, obj *s, uint32_t n, uint32_t w, uint32_t h, uint32_t f, uint32_t fl) { POOL; end_enc(); if (!s->priv && s->back) drop_views(s->back);
    if (!s->priv && s->back && s->back->ref > 1) { static int said; if (!said++) fprintf(stderr, "d3d11: buffers not resized: the program still holds the back buffer\n"); size_stays(s); return 0x887a0001u; }
    swsize(*(void **)(s->st + 12), &w, &h); s->st[0] = w; s->st[1] = h; if (f) s->st[4] = f; if (s->priv) { s->layer.drawableSize = CGSizeMake(w, h); layer_changed(); sw12_count(s, n); swbufs(s); return 0; } c_release(s->back); s->layer.drawableSize = CGSizeMake(w, h); layer_changed(); return mktex(2, w, h, 1, 1, 1, s->st[4], 1, 0, 0x28, 0, 0, 0, &s->back); }
#if TARGET_OS_IOS
M(IDXGISwapChain, ResizeTarget, uint32_t, obj *s, const uint32_t *m) { if (!m) return 0x887a0001u; full_target(s, m[0], m[1]); return 0; }
M(IDXGISwapChain, SetFullscreenState, uint32_t, obj *s, int on, obj *t) { full_set(s, on != 0, s->st[0], s->st[1]); s->st[14] = !on; return 0; }
M(IDXGISwapChain, GetFullscreenState, uint32_t, obj *s, int *f, obj **t) { int is = full_is(s); if (f) *f = is; if (t) { *t = is ? g_outp : 0; if (*t) c_addref(*t); } return 0; }
#else   /* a window of macOS keeps the size the program gives it */
W64ADDR(IDXGISwapChain, ResizeTarget, c_zero) W64ADDR(IDXGISwapChain, SetFullscreenState, c_zero)
M(IDXGISwapChain, GetFullscreenState, uint32_t, obj *s, int *f, obj **t) { if (f) *f = 0; if (t) *t = 0; return 0; }
#endif
static id<MTLRenderPipelineState> g_blitp;
/* the back buffer drawn over the whole drawable: converts the pixel format and scales to the window's size */
int pe2_present_surface(CAMetalLayer *ly, id<MTLTexture> src, id<MTLCommandBuffer> cb, void (*draw)(id<MTLTexture>, id<MTLTexture>));
static id<MTLCommandBuffer> g_pcb;   /* Direct3D 12 presents into its own command buffer */
extern id<MTLFence> pe2_present_fence;
static void present_draw(id<MTLTexture> src, id<MTLTexture> dst) {
    static MTLPixelFormat pf; if (g_blitp && pf != dst.pixelFormat) { [g_blitp release]; g_blitp = nil; }
    if (!g_blitp) {
        NSString *code = @"#include <metal_stdlib>\nusing namespace metal;\nstruct V { float4 p [[position]]; float2 t; };\n"
            "vertex V pv(uint i [[vertex_id]]) { float2 q = float2((i << 1) & 2, i & 2); V o; o.p = float4(q * float2(2, -2) + float2(-1, 1), 0, 1); o.t = q; return o; }\n"
            "fragment float4 pf(V i [[stage_in]], texture2d<float> t [[texture(0)]]) { constexpr sampler s(filter::linear, address::clamp_to_edge); return t.sample(s, i.t); }\n";
        NSError *e = nil; id<MTLLibrary> l = [g_dev newLibraryWithSource:code options:nil error:&e];
        if (!l) { static int said; if (!said++) fprintf(stderr, "d3d11: present shader did not compile: %s\n", e.localizedDescription.UTF8String); return; }
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new]; id<MTLFunction> v = [l newFunctionWithName:@"pv"], f = [l newFunctionWithName:@"pf"];
        d.vertexFunction = v; d.fragmentFunction = f; d.colorAttachments[0].pixelFormat = dst.pixelFormat;
        g_blitp = [g_dev newRenderPipelineStateWithDescriptor:d error:&e]; pf = dst.pixelFormat; [v release]; [f release]; [d release]; [l release];
        if (!g_blitp) { static int said; if (!said++) fprintf(stderr, "d3d11: present pipeline failed: %s\n", e.localizedDescription.UTF8String); return; }
    }
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor]; rp.colorAttachments[0].texture = dst; rp.colorAttachments[0].loadAction = MTLLoadActionDontCare; rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> r = [(g_pcb ? g_pcb : cb()) renderCommandEncoderWithDescriptor:rp]; if (pe2_present_fence) [r waitForFence:pe2_present_fence beforeStages:MTLRenderStageFragment]; [r setRenderPipelineState:g_blitp]; [r setFragmentTexture:src atIndex:0]; [r drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    if (pe2_present_fence) [r updateFence:pe2_present_fence afterStages:MTLRenderStageFragment];
    [r endEncoding];
}
M(IDXGISwapChain, Present, uint32_t, obj *s, uint32_t sync, uint32_t fl) { WAIT_FRONT();
#if TARGET_OS_IOS
    full_frame(s, s->st[0], s->st[1]);
#endif
#if TARGET_OS_MACCATALYST
    extern void w64_ios_shown(void *, int); if (!(fl & 1)) w64_ios_shown(*(void **)(s->st + 12), full_is(s));
#endif
    if (s->priv) return present12(s, sync, fl); @autoreleasepool { end_enc(); if (fl & 1) return 0;
    if (++g_frames % 300 == 0 && (g_left || g_intime)) { fprintf(stderr, "d3d11: %u draws left out in the last 300 frames, until their shaders and pipelines were ready; %u more were waited for and ready in time\n", g_left, g_intime); g_left = g_intime = 0; }
#if !TARGET_OS_IOS
    s->layer.displaySyncEnabled = sync != 0;
    /* Optional pacing for games that spin without waiting on IOSurface presentation. */
    static int fps = -1;
    static _Thread_local uint64_t last;
    if (fps < 0) {
        fps = getenv("W64_FPS_LIMIT") ? atoi(getenv("W64_FPS_LIMIT")) : 0;
        timing = getenv("W64_FRAME_STATS") && atoi(getenv("W64_FRAME_STATS"));
    }
    if (timing) time_present();
    if (fps > 0) {
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        uint64_t due = last + 1000000000ull / fps;
        if (due > now) [NSThread sleepForTimeInterval:(due-now) * 1e-9];
        last = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (timing && due > now) limit_ns += last - now;
    }
#endif
    wake(s->back, Drawn);   /* a program may show a picture that it has not drawn into for long */
    static uint64_t n, t0; id<CAMetalDrawable> dr = pe2_present_surface(s->layer, s->back->tex, cb(), present_draw) ? nil : NEXT_DRAWABLE(s->layer);   /* frames reach the window as IOSurfaces (d9glue.m) */ n++; if (n == 60) fprintf(stderr, "d3d11: 60 frames presented\n"); if (n % 600 == 1) { uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); if (n > 1) fprintf(stderr, "d3d11: %.1f fps (600 frames)\n", 600e9 / (t - t0)); t0 = t; }
    if (dr) { MTLPixelFormat p = s->back->tex.pixelFormat; id<MTLTexture> src = s->back->tex;
        /* a window layer takes BGRA, not RGBA (Apple's drivers refuse RGBA8 and keep the old format) */
        MTLPixelFormat lf = p == MTLPixelFormatRGBA8Unorm ? MTLPixelFormatBGRA8Unorm : p == MTLPixelFormatRGBA8Unorm_sRGB ? MTLPixelFormatBGRA8Unorm_sRGB : p;
        if (lf != s->layer.pixelFormat) { layer_format(s->layer, lf); layer_changed(); }
        if (dr.texture.pixelFormat == src.pixelFormat && dr.texture.width == src.width && dr.texture.height == src.height) {
            id<MTLBlitCommandEncoder> e = [cb() blitCommandEncoder]; [e copyFromTexture:src sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(src.width, src.height, 1) toTexture:dr.texture destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)]; [e endEncoding];
        } else present_draw(src, dr.texture);   /* another format or size (Retina, a resized window): drawn, not copied; nothing was shown before */
        SHOW(cb(), dr); }
    const char *sd = getenv("W64_SHOT"); static uint64_t at; if (!at) at = getenv("W64_SHOT_AT") ? strtoull(getenv("W64_SHOT_AT"), 0, 0) : 30; if (sd && n % at == 0) { id<MTLBuffer> b = [g_dev newBufferWithLength:s->st[0] * s->st[1] * 4 options:MTLResourceStorageModeShared]; id<MTLBlitCommandEncoder> e = [cb() blitCommandEncoder]; [e copyFromTexture:s->back->tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(s->st[0], s->st[1], 1) toBuffer:b destinationOffset:0 destinationBytesPerRow:s->st[0] * 4 destinationBytesPerImage:s->st[0] * s->st[1] * 4]; [e endEncoding]; flush(1); FILE *f = fopen(sd, "wb"); if (f) { fwrite(b.contents, 1, b.length, f); fclose(f); } }
    rec_present(s->back->tex); latency_shown(s, cb()); flush(0); park(); tiles_say("d3d11"); list_say(); frame_parts(0, 0); FRAME_SHOWN(); return 0; } }

/* 11.1 and DXGI 1.2 */
M(IDXGIFactory2, CreateSwapChainForHwnd, uint32_t, obj *t, void *dev, void *hwnd, const uint32_t *d, void *fs, void *out, obj **o) { @autoreleasepool { init(); uint32_t k[18] = {d[0], d[1], 0, 1, d[2], 0, 0, d[4] ? d[4] : 1, d[5], d[6], d[7]}; memcpy(k + 12, &hwnd, 8); k[14] = 1; k[15] = d[9]; k[16] = d[11]; *o = mkswap(k); if (is12(dev)) sw12_make(*o, dev, d[7]); return 0; } }
M(IDXGIFactory2, IsWindowedStereoEnabled, int, obj *t) { return 0; }
M(IDXGISwapChain1, GetDesc1, uint32_t, obj *s, uint32_t *d) { uint32_t v[12] = {s->st[0], s->st[1], s->st[4], 0, 1, 0, s->st[9], s->st[10], 0, s->st[15], 0, s->st[16]}; memcpy(d, v, 48); return 0; }
M(IDXGISwapChain1, Present1, uint32_t, obj *s, uint32_t sync, uint32_t fl, void *p) { return w_IDXGISwapChain_Present(s, sync, fl); }
M(IDXGISwapChain1, GetHwnd, uint32_t, obj *s, void **h) { memcpy(h, s->st + 12, 8); return 0; }
W64ADDR(IDXGISwapChain1, SetRotation, c_zero) W64ADDR(IDXGIAdapter1, EnumOutputs_, c_zero)
M(ID3D11DeviceContext1, DiscardView, void, obj *t, obj *v) {}
M(ID3D11DeviceContext1, DiscardResource, void, obj *t, obj *v) {}
M(ID3D11Device1, CreateBlendState1, uint32_t, obj *t, const uint32_t *d, obj **o) { POOL; uint32_t k[66] = {d[0], d[1]}; for (int i = 0; i < 8; i++) { const uint32_t *q = d + 2 + 10 * i; uint32_t v[8] = {q[0], q[2], q[3], q[4], q[5], q[6], q[7], q[9]}; memcpy(k + 2 + 8 * i, v, 32); } return mkstate(K_BLEND, "ID3D11BlendState", k, 264, o); }
M(ID3D11Device1, CreateRasterizerState1, uint32_t, obj *t, const void *d, obj **o) { POOL; return mkstate(K_RS, "ID3D11RasterizerState", d, 40, o); }

/* display modes and the small queries engines make at start */
static uint32_t g_modes[16][2];
static int nmodes(void) {
#if TARGET_OS_IOS
    CGSize z = w64_ios_largest();
#else
    CGSize z = w64_screen();
#endif
    static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER; pthread_mutex_lock(&mu); int k = screen_modes((int)z.width, (int)z.height, g_modes, 16); pthread_mutex_unlock(&mu); return k; }
static void mode1(uint32_t *o, int i, uint32_t f) { if (i < 0) i = 0; uint32_t v[7] = {g_modes[i][0], g_modes[i][1], (uint32_t)daisy_refresh(), 1, f ? f : 28, 1, 0}; memcpy(o, v, 28); }
M(IDXGIOutput, GetDisplayModeList, uint32_t, obj *t, uint32_t f, uint32_t fl, uint32_t *n, uint32_t *o) { int k = nmodes(); if (o) { uint32_t m = *n; for (uint32_t i = 0; i < m && i < (uint32_t)k; i++) mode1(o + 7 * i, i, f); if (m < (uint32_t)k) return 0x887a0003u; } *n = k; return 0; }
M(IDXGIOutput, FindClosestMatchingMode, uint32_t, obj *t, const uint32_t *m, uint32_t *o, void *dev) { memcpy(o, m, 28); if (!o[0] || !o[1]) mode1(o, nmodes() - 1, m[4]); if (!o[4]) o[4] = 28; if (!o[2]) { o[2] = (uint32_t)daisy_refresh(); o[3] = 1; } o[5] = 1; return 0; }
M(IDXGIOutput, WaitForVBlank, uint32_t, obj *t) { usleep(960000u / (uint32_t)daisy_refresh()); return 0; }
W64ADDR(IDXGIOutput, TakeOwnership, c_zero) W64ADDR(IDXGIOutput, ReleaseOwnership, c_zero) W64ADDR(IDXGIOutput, SetGammaControl, c_zero) W64ADDR(IDXGIAdapter1, CheckInterfaceSupport_, c_zero)
M(IDXGIOutput, GetGammaControlCapabilities, uint32_t, obj *t, uint8_t *o) { memset(o, 0, 4116); return 0; }
M(IDXGIOutput, GetFrameStatistics, uint32_t, obj *t, void *o) { memset(o, 0, 32); return 0x887a000bu; }
M(IDXGIAdapter1, CheckInterfaceSupport, uint32_t, obj *t, const void *g, uint64_t *v) { if (v) *v = 0x001f000f000d0000ull; return 0; }
M(IDXGIFactory1, IsCurrent, int, obj *t) { return 1; }
M(IDXGIFactory1, GetWindowAssociation, uint32_t, obj *t, void **h) { *h = 0; return 0; }
M(IDXGIFactory1, CreateSoftwareAdapter, uint32_t, obj *t, void *m, obj **o) { *o = 0; return 0x887a0002u; }
M(IDXGIFactory2, RegisterOcclusionStatusWindow, uint32_t, obj *t, void *w, uint32_t m, uint32_t *c) { *c = 1; return 0; }
W64ADDR(IDXGIFactory2, UnregisterOcclusionStatus, c_zero) W64ADDR(IDXGIFactory2, UnregisterStereoStatus, c_zero)
M(IDXGISwapChain, GetContainingOutput, uint32_t, obj *s, obj **o) { obj *f = fac(); c_release(f); *o = g_outp; c_addref(g_outp); return 0; }
M(IDXGISwapChain, GetFrameStatistics, uint32_t, obj *s, void *o) { memset(o, 0, 32); return 0x887a000bu; }
M(IDXGISwapChain, GetLastPresentCount, uint32_t, obj *s, uint32_t *n) { *n = 0; return 0; }
M(IDXGISwapChain1, GetFullscreenDesc, uint32_t, obj *s, uint32_t *d) { uint32_t v[5] = {(uint32_t)daisy_refresh(), 1, 1, 0, s->st[14] != 0}; memcpy(d, v, 20); return 0; }
M(IDXGISwapChain1, IsTemporaryMonoSupported, int, obj *s) { return 0; }
M(IDXGIDevice1, GetMaximumFrameLatency, uint32_t, obj *t, uint32_t *n) { *n = 3; return 0; }
W64ADDR(IDXGIDevice1, SetGPUThreadPriority, c_zero)
M(IDXGIDevice1, GetGPUThreadPriority, uint32_t, obj *t, int *n) { *n = 0; return 0; }
W64(dxgi, CreateDXGIFactory2, uint32_t, uint32_t fl, const void *iid, obj **o) { *o = fac(); return 0; }
W64(dxgi, DXGIGetDebugInterface1, uint32_t, uint32_t fl, const void *iid, void **o) { *o = 0; return E_NOINTERFACE; }
M(ID3D11Device, CreateClassLinkage, uint32_t, obj *t, void **o) { *o = 0; return E_FAIL; }
M(ID3D11Device, CheckCounterInfo, void, obj *t, uint32_t *o) { memset(o, 0, 12); }
#include "d3d11_deferred.h"
M(ID3D11Device1, GetImmediateContext1, void, obj *t, obj **o) { *o = g_ctx; c_addref(g_ctx); }
M(ID3D11DeviceContext, GetResourceMinLOD, float, obj *t, obj *r) { return 0; }
M(IDXGIOutput, GetDesc, uint32_t, obj *t, uint8_t *d) { memset(d, 0, 96); static const char nm[] = "\\\\.\\DISPLAY1"; for (int i = 0; nm[i]; i++) ((uint16_t *)d)[i] = nm[i]; CGSize z = w64_screen(); int32_t r[4] = {0, 0, z.width, z.height}; memcpy(d + 64, r, 16); uint32_t v[2] = {1, 1}; memcpy(d + 80, v, 8); uint64_t mon = 0x77; memcpy(d + 88, &mon, 8); return 0; }
M(ID3D11ShaderResourceView, GetDesc, void, obj *v, uint32_t *d) { memcpy(d, v->desc, 24); if (!d[0]) d[0] = v->vfmt; }
M(ID3D11RenderTargetView, GetDesc, void, obj *v, uint32_t *d) { memcpy(d, v->desc, 20); if (!d[0]) d[0] = v->vfmt; }
M(ID3D11UnorderedAccessView, GetDesc, void, obj *v, uint32_t *d) { memcpy(d, v->desc, 20); if (!d[0]) d[0] = v->vfmt; }
M(ID3D11SamplerState, GetDesc, void, obj *v, uint32_t *d) { memcpy(d, v->st, 52); }
M(ID3D11BlendState, GetDesc, void, obj *v, uint32_t *d) { memcpy(d, v->st, 264); }
M(ID3D11RasterizerState, GetDesc, void, obj *v, uint32_t *d) { memcpy(d, v->st, 40); }
M(ID3D11DepthStencilState, GetDesc, void, obj *v, uint32_t *d) { memcpy(d, v->st, 52); }

#include "d3d12.h"
int is12(void *dev) { return dev && ((t12 *)dev)->kind == T_QUEUE; }
void *sw12_buf(obj *s, uint32_t i) { sw12 *w = s->priv; if (i >= w->n) return 0; t_addref(w->b[i]); return w->b[i]; }

/* D3DCompile: HLSL source compiled at run time (OBS builds every effect this way). The app carries the vkd3d-shader
   compiler (LGPL, Wine's HLSL compiler; Contents/Helpers/hlslc, added by convert.sh when the program imports
   d3dcompiler), which writes the same DXBC the existing shader path turns into Metal. The result is an ID3DBlob;
   a failure returns the compiler's messages as the error blob, as Windows does. */
UNK(ID3D10Blob)
M(ID3D10Blob, GetBufferPointer, void *, obj *t) { return t->shadow; }
M(ID3D10Blob, GetBufferSize, uint64_t, obj *t) { return t->size; }
static obj *blob(const void *p, size_t n) { obj *o = mk(0, "ID3D10Blob", 0); o->shadow = malloc(n ? n : 1); if (n) memcpy(o->shadow, p, n); o->size = (uint32_t)n; return o; }
static char *slurp(const char *f, size_t *n) { FILE *h = fopen(f, "rb"); if (!h) return 0; fseek(h, 0, SEEK_END); long z = ftell(h); fseek(h, 0, SEEK_SET); char *b = malloc(z > 0 ? z : 1); *n = z > 0 && fread(b, 1, z, h) == (size_t)z ? (size_t)z : 0; fclose(h); return b; }
typedef struct { const char *name, *def; } shmacro;
static WINAPI64 uint32_t d3dcompile(const void *src, uint64_t n, const char *srcname, const shmacro *defs, void *inc, const char *entry, const char *target, uint32_t f1, uint32_t f2, obj **code, obj **errs) {
    const char *en = entry ? entry : "main", *tg = target ? target : "?";
    if (code) *code = 0; if (errs) *errs = 0;
    if (!src || !target) { fprintf(stderr, "d3d11: D3DCompile entry=%s profile=%s failed (invalid arguments)\n", en, tg); return 0x80070057; }
    static char tool[1024]; if (!tool[0]) snprintf(tool, sizeof tool, "%s/Contents/Helpers/hlslc", [NSBundle mainBundle].bundlePath.fileSystemRepresentation);
    char dir[256]; if (!confstr(_CS_DARWIN_USER_TEMP_DIR, dir, sizeof dir)) strcpy(dir, "/tmp/");
    static int seq; char in[400], out[400], log[400]; int k = __sync_add_and_fetch(&seq, 1);
    snprintf(in, sizeof in, "%sdaisy-hlsl-%d-%d.hlsl", dir, getpid(), k); snprintf(out, sizeof out, "%s.dxbc", in); snprintf(log, sizeof log, "%s.log", in);
    FILE *h = fopen(in, "wb"); if (!h) { fprintf(stderr, "d3d11: D3DCompile entry=%s profile=%s failed (no temporary source file)\n", en, tg); return 0x80004005; }
    for (const shmacro *d = defs; d && d->name; d++) fprintf(h, "#define %s %s\n", d->name, d->def ? d->def : "1");
    fwrite(src, 1, n, h); fclose(h);
    /* Direct3D 9 feature levels of a shader model 4 profile (vs_4_0_level_9_3) compile as plain shader model 4 */
    char prof[32]; snprintf(prof, sizeof prof, "%s", target); char *lv = strstr(prof, "_level_"); if (lv) *lv = 0;
    char *argv[] = {tool, "-x", "hlsl", "-b", "dxbc-tpf", "-p", prof, "-e", (char *)(entry ? entry : "main"), "-o", out, in, 0};
    posix_spawn_file_actions_t fa; posix_spawn_file_actions_init(&fa); posix_spawn_file_actions_addopen(&fa, 2, log, O_WRONLY | O_CREAT | O_TRUNC, 0600); posix_spawn_file_actions_addopen(&fa, 1, "/dev/null", O_WRONLY, 0);
    pid_t pid; int st = -1; extern char **environ;
    if (posix_spawn(&pid, tool, &fa, 0, argv, environ) == 0) while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
    posix_spawn_file_actions_destroy(&fa);
    size_t on = 0, ln = 0; char *ob = WIFEXITED(st) && !WEXITSTATUS(st) ? slurp(out, &on) : 0; char *lb = slurp(log, &ln);
    unlink(in); unlink(out); unlink(log);
    if (ob && on) { if (code) *code = blob(ob, on); else free(ob); if (errs && lb && ln) *errs = blob(lb, ln + 1); free(lb); fprintf(stderr, "d3d11: D3DCompile entry=%s profile=%s ok\n", en, tg); return 0; }
    free(ob); fprintf(stderr, "d3d11: D3DCompile entry=%s profile=%s failed\n", en, tg);
    if (errs) { const char *m = lb && ln ? lb : "DAISY: the HLSL compiler (Contents/Helpers/hlslc) is missing"; *errs = blob(m, strlen(m) + 1); }
    free(lb); return 0x80004005; }
/* every D3DCompiler version a program may ask for by name (OBS tries 49 down to 33) */
W64ADDR(d3dcompiler_47, D3DCompile, d3dcompile) W64ADDR(d3dcompiler_46, D3DCompile, d3dcompile) W64ADDR(d3dcompiler_43, D3DCompile, d3dcompile)
/* an empty blob of the size asked for: OBS builds its shader cache entries in one */
static WINAPI64 int32_t d3dcreateblob(uint64_t n, obj **o) { if (!o) return 0x80070057; *o = blob(0, 0); if (n) { free((*o)->shadow); (*o)->shadow = calloc(1, n); (*o)->size = (uint32_t)n; } return 0; }
W64ADDR(d3dcompiler_47, D3DCreateBlob, d3dcreateblob) W64ADDR(d3dcompiler_46, D3DCreateBlob, d3dcreateblob) W64ADDR(d3dcompiler_43, D3DCreateBlob, d3dcreateblob)
uint8_t *w64_input_signature(const uint8_t *b, uint64_t n, uint32_t *size);   /* d3dreflect.c */
static WINAPI64 int32_t d3dinputsig(const void *code, uint64_t n, obj **o) { if (!o) return 0x80070057; *o = 0; uint32_t z = 0; uint8_t *p = w64_input_signature(code, n, &z); if (!p) return 0x80004005; *o = blob(p, z); free(p); return 0; }
W64ADDR(d3dcompiler_47, D3DGetInputSignatureBlob, d3dinputsig) W64ADDR(d3dcompiler_46, D3DGetInputSignatureBlob, d3dinputsig) W64ADDR(d3dcompiler_43, D3DGetInputSignatureBlob, d3dinputsig)
