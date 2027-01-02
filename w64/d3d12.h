/* Direct3D 12 on Metal (part of d3d11.m: shares its formats, method tables and DXGI objects).
   Shaders come only from converted files made at build (Resources/sc or W64_SC): <kind>_<shader hash>_<root signature hash>.metallib + .json, made by
   tools/msc12 with Apple's shader converter. What is not there is written to W64_LEARN_DIR for the next build.
   Bindings follow that converter: root arguments in one block at buffer 2, descriptor heaps at 0 and 1, 24-byte descriptors. */
#include <pthread.h>
#include <stdatomic.h>
#include "root_signature.h"
enum { T_DEV = 100, T_QUEUE, T_ALLOC, T_LIST, T_FENCE, T_RES, T_HEAP, T_DHEAP, T_RS, T_PSO, T_QH, T_SIG, T_BLOB, T_LIB, T_READER };
/* one descriptor: its handle (CPU and GPU alike) is the address of this record */
typedef struct slot { uint64_t e[3]; uint64_t *gpu; uint64_t gva; id<MTLTexture> tex; struct t12 *res; uint32_t level, slice, count, fmt, kind, pk; /* its texture's number in d3d12_park.h, or that of a buffer's typed view in d3d12_views.h */ } slot;
_Static_assert(sizeof(slot) == 80, "slot");
typedef struct { uint8_t type; uint32_t off, n; } rparam;
typedef struct t12 { void **vt; int ref, kind; const char *iface, *also; struct kept_data *data; pthread_mutex_t mu;
    /* resource */ id<MTLBuffer> buf; uint64_t at, size; struct tiles *tiles; /* d3d11_tiles.h */ int lot; /* where in buf, how much of it, and whether buf is a lot (d3d12_lots.h) */ id<MTLTexture> tex; uint8_t desc[56]; uint32_t heap, skip; /* how many of its largest levels are not kept (half12) */ uint64_t va; NSMutableDictionary *views; struct t12 *pheap, *twin; uint64_t poff; long drawn, cleared; int run, shown; /* the last frame it was a target and was cleared (+ 1), for how many in a row, and whether it is a picture of the window (d3d12_pipes.h) */
    /* heaps */ slot *slots; uint32_t nslots, hflags, htype;
    /* queue, list */ uint32_t ltype; id<MTLCommandBuffer> cb; id<MTLRenderCommandEncoder> re; id<MTLComputeCommandEncoder> ce; id<MTLBlitCommandEncoder> be; struct lst *L;
    /* fence */ id<MTLSharedEvent> ev; uint64_t val; _Atomic uint64_t asked; /* the most that somebody waits for */ uint64_t given; /* by the last signal, done or not */ struct { uint64_t v; void *h; } wait[64]; int nwait; pthread_cond_t cv;
    /* root signature */ rparam rp[64]; int nrp; uint32_t rsize, sampoff; id<MTLBuffer> samp; uint64_t hash; void *blob; uint64_t blobn;
    /* pipeline */ struct pso12 *P; /* bundle */ NSMutableData *blog;
    /* signature */ uint32_t stride, nargs, argt[16][4]; /* a resource's memory, and what it counts as */ uint64_t mem; int memk; uint32_t pk; id pages; /* a large buffer's own (d3d12_lots.h) */
    /* placed: where, and in a heap: what lies in it, and the memory they share (d3d12_heaps.h) */ struct t12 *in; uint64_t from, till; int turns; struct t12 **has; uint32_t nhas, chas; id<MTLHeap> mh; uint64_t alone; uint32_t parts; /* a buffer's typed views (d3d12_views.h) */ struct t12 *lnext, *lprev; /* d3d12_record.h */ } t12;
typedef struct pso12 { int compute; uint32_t tg[3]; id<MTLComputePipelineState> cps; id<MTLRenderPipelineState> rps; MTLRenderPipelineDescriptor *rd; NSMutableDictionary *var; id<MTLDepthStencilState> dss;
    struct { int slot; uint32_t off, fmt, cls, step, attr; } el[32]; int nel; uint32_t slots, rast[11], topo; uint32_t stride0[32], packed[32]; _Atomic int drawn; t12 *rs; id<MTLFunction> vs, ps; int ok; int vx, np, nv, vpp, vout, voff; uint8_t vsl[16]; int any; struct { uint32_t slot, off, step, form; } in[32]; /* merged stages made for any vertex layout (merged12) */ char nm[160]; void *src; struct t12 *pull[4]; int mesh; uint32_t otg[3]; id<MTLFunction> ms, as; int gsm, inst, tile; /* mesh11: input primitives of one group are tile / inst */
    struct own12 *own[3]; /* d3d12_own.h */ /* made on another thread (d3d12_pipes.h) */ _Atomic int st, hot; int hold, tested, writes, over, fed, early, deep; void *want; uint64_t key; } pso12;
typedef struct { id<MTLBuffer> from, to; uint64_t so, dof, n; } copy12;     /* a copy that a list of the copy queue noted (d3d12_queue.h) */
typedef struct lst { t12 *pso, *rs[2], *hp[2]; uint8_t root[2][768]; int rdirty[2], pdirty, sdirty; slot rt[8], ds; int nrt, hasds; uint32_t topo; struct { uint64_t va; uint32_t size, stride; } vb[32]; struct { uint64_t va; uint32_t size, fmt; } ib;
    float vp[16][6]; int32_t sc[16][4]; int nvp, nsc; float bf[4]; uint32_t sref; struct { slot s; float c[4]; float d; uint32_t st, fl; } clr[16]; int nclr; int closed, vbdirty; t12 *qh; uint32_t vismode, visoff; id<MTLBuffer> vis; uint64_t lastkey; t12 *arm[8]; int narm, armleft, armuse; uint32_t ndraw, ndisp, npass, nup; int seenb, seent, waited, wrote, fresh, shown; /* d3d12_order.h */ uint64_t upb; char lab[64]; int counted, often, screen, few, nodepth; uint32_t *held, nheld, maxheld; uint64_t *holds; /* a bit for each that it holds */ uint32_t nholds; /* d3d12_park.h */ id<MTLBuffer> room, *rooms; /* the full ones */ uint32_t nrooms, roomat; struct pso12 *owner[2]; /* d3d12_own.h */ struct rec12 *rec; /* d3d12_record.h */ copy12 *row; uint32_t nrow, maxrow; int noting; /* d3d12_queue.h */ } lst;
static t12 *g12; static id<MTLCommandQueue> g12q[3]; static id<MTLFence> g12f[3], g12v[3], g12w[3], g12t[3]; static int g12overlap = 1, g12simul; static id g12set; static int g12setdirty; static pthread_mutex_t g12mu = PTHREAD_MUTEX_INITIALIZER;
/* W64_GPUTIME=<frame>: how long the GPU spent on each command list of that frame, named by its first pipeline */
static long g12frame, g12watch, g12gpt; static int g12names;     /* W64_NAMES=1: every encoder has the name of its first pipeline, for Instruments. 2: every dispatch has an encoder. 3: every pipeline that draws, too */
static NSMutableArray *g12old; static NSString *g12sc; static id<MTLTexture> g12null[12]; static int g12trace;
static pthread_rwlock_t g12vl = PTHREAD_RWLOCK_INITIALIZER; static struct { uint64_t a, b; id<MTLBuffer> buf; } *g12va; static int g12nva, g12cva;
static int qidx(uint32_t t) { return t == 2 ? 1 : t == 3 ? 2 : 0; }
static void **vtfor(const char *iface);
static t12 *mk12(int kind, const char *iface, const char *also) { t12 *o = calloc(1, sizeof *o); o->ref = 1; o->kind = kind; o->iface = iface; o->also = also; o->vt = vtfor(iface); pthread_mutex_init(&o->mu, 0); return o; }
static void once12(const char *what) { static const char *seen[128]; static int n; for (int i = 0; i < n; i++) if (seen[i] == what) return; if (n < 128) seen[n++] = what; fprintf(stderr, "d3d12: %s\n", what); }
static void uncounted12(t12 *o);
static WINAPI64 uint32_t t_addref(t12 *o) { return __sync_add_and_fetch(&o->ref, 1); }
/* Without residency sets (a GPU that has none, and the iOS Simulator) every encoder is told of all there is */
static NSHashTable *g12all;
static void resident(id a, int on) { if (!a || (!g12set && !g12all)) return; pthread_mutex_lock(&g12mu); if (g12all) { if (on) [g12all addObject:a]; else [g12all removeObject:a]; } else if (@available(macOS 15, *)) { if (on) [g12set addAllocation:a]; else [g12set removeAllocation:a]; g12setdirty = 1; } pthread_mutex_unlock(&g12mu); }
static void uses12(id e, int render) { if (!g12all) return; pthread_mutex_lock(&g12mu); MTLResourceUsage rw = MTLResourceUsageRead | MTLResourceUsageWrite; MTLRenderStages st = MTLRenderStageVertex | MTLRenderStageFragment;
    for (id a in g12all) if ([a conformsToProtocol:@protocol(MTLHeap)]) { if (render) [e useHeap:a stages:st]; else [e useHeap:a]; } else { MTLResourceUsage u = [a conformsToProtocol:@protocol(MTLTexture)] && !([a usage] & MTLTextureUsageShaderWrite) ? MTLResourceUsageRead : rw; if (render) [e useResource:a usage:u stages:st]; else [e useResource:a usage:u]; }
    pthread_mutex_unlock(&g12mu); }
static void vaadd(id<MTLBuffer> b, uint64_t a, uint64_t n) { pthread_rwlock_wrlock(&g12vl); if (g12nva == g12cva) { g12cva = g12cva ? 2 * g12cva : 1024; g12va = realloc(g12va, g12cva * sizeof *g12va); } int lo = 0, hi = g12nva; while (lo < hi) { int m = (lo + hi) / 2; if (g12va[m].a < a) lo = m + 1; else hi = m; } memmove(g12va + lo + 1, g12va + lo, (g12nva - lo) * sizeof *g12va); g12va[lo].a = a; g12va[lo].b = a + n; g12va[lo].buf = b; g12nva++; pthread_rwlock_unlock(&g12vl); }
static void vadel(uint64_t a) { pthread_rwlock_wrlock(&g12vl); int lo = 0, hi = g12nva; while (lo < hi) { int m = (lo + hi) / 2; if (g12va[m].a < a) lo = m + 1; else hi = m; } if (lo < g12nva && g12va[lo].a == a) { memmove(g12va + lo, g12va + lo + 1, (g12nva - lo - 1) * sizeof *g12va); g12nva--; } pthread_rwlock_unlock(&g12vl); }
static id<MTLBuffer> vafind(uint64_t a, uint64_t *off) { id<MTLBuffer> r = nil; pthread_rwlock_rdlock(&g12vl); int lo = 0, hi = g12nva; while (lo < hi) { int m = (lo + hi) / 2; if (g12va[m].a <= a) lo = m + 1; else hi = m; } if (lo && a < g12va[lo - 1].b) { r = g12va[lo - 1].buf; *off = a - g12va[lo - 1].a; } pthread_rwlock_unlock(&g12vl); return r; }
static _Atomic int g12rec; static t12 *g12live; static pthread_mutex_t g12livem = PTHREAD_MUTEX_INITIALIZER; static int rec12_open_in(const t12 *l); static void rec12_close(t12 *l); static void rec12_ran(t12 *l); static void live12(t12 *o, int on);   /* d3d12_record.h */
static int meshes12(void) { static int is = -1; if (is < 0) is = ([g_dev supportsFamily:MTLGPUFamilyApple7] || [g_dev supportsFamily:MTLGPUFamilyMac2]) && !getenv("W64_NOMESH"); return is; }
static MTLRenderStages first12(void) { return MTLRenderStageVertex | (meshes12() ? MTLRenderStageObject | MTLRenderStageMesh : 0); }     /* what runs before the pixels of a pass */
static void endl(t12 *l) { if (l->re) { [l->re updateFence:g12f[qidx(l->ltype)] afterStages:first12() | MTLRenderStageFragment]; if (l->L->wrote) { l->L->wrote = 0; [l->re updateFence:g12w[qidx(l->ltype)] afterStages:first12() | MTLRenderStageFragment]; } if (l->L->shown) { l->L->shown = 0; [l->re updateFence:g12t[qidx(l->ltype)] afterStages:first12() | MTLRenderStageFragment]; } [l->re endEncoding]; [l->re release]; l->re = nil; } if (l->ce) { [l->ce updateFence:g12f[qidx(l->ltype)]]; [l->ce updateFence:g12w[qidx(l->ltype)]]; if (l->L->shown) { l->L->shown = 0; [l->ce updateFence:g12t[qidx(l->ltype)]]; } [l->ce endEncoding]; [l->ce release]; l->ce = nil; } if (l->be) { [l->be updateFence:g12f[qidx(l->ltype)]]; [l->be updateFence:g12w[qidx(l->ltype)]]; if (l->L->shown) { l->L->shown = 0; [l->be updateFence:g12t[qidx(l->ltype)]]; } [l->be endEncoding]; [l->be release]; l->be = nil; } if (l->L && l->L->rec && rec12_open_in(l)) rec12_close(l); }
static pthread_mutex_t g12dmu = PTHREAD_MUTEX_INITIALIZER; static NSMutableSet *g12deadres; static NSMutableArray *g12dead[5]; static int g12age; /* released memory is kept for four presented frames: work already queued still reads it through descriptors, which hold nothing */
static void bury(id x, int res) { if (!x) return; pthread_mutex_lock(&g12dmu); NSMutableArray **a = &g12dead[g12age]; if (!*a) *a = [NSMutableArray new]; [*a addObject:x]; if (res) { if (!g12deadres) g12deadres = [NSMutableSet new]; [g12deadres addObject:x]; } pthread_mutex_unlock(&g12dmu); [x release]; }
#include "d3d12_spare.h"
#include "vm_free.h"
#include "d3d12_lots.h"
static void exhume(void) { pthread_mutex_lock(&g12dmu); g12age = (g12age + 1) % 5; NSMutableArray *a = g12dead[g12age]; g12dead[g12age] = nil; NSMutableArray *r = [NSMutableArray array]; for (id x in a) if ([g12deadres containsObject:x]) { [r addObject:x]; [g12deadres removeObject:x]; } pthread_mutex_unlock(&g12dmu); for (id x in r) resident(x, 0); [a release]; spare_turn(); lot_turn(); }
static pthread_mutex_t g12pmu = PTHREAD_MUTEX_INITIALIZER; static t12 **g12pl; static int g12npl, g12cpl; /* textures placed in heaps, to find a compressed texture and the plain one that writes its blocks */
static void unplace(t12 *o) { pthread_mutex_lock(&g12pmu); for (int i = 0; i < g12npl; i++) if (g12pl[i] == o) { g12pl[i] = g12pl[--g12npl]; break; } if (o->twin) { if (o->twin->twin == o) o->twin->twin = 0; o->twin = 0; } pthread_mutex_unlock(&g12pmu); }
static void use12(uint32_t i); static void let12(uint32_t i); static void gone12(t12 *o); static void drop_held12(lst *L); static void before12(int k); static void setcommit(void); static uint32_t g12npk; static void let_part(uint32_t i); static uint32_t kept12(uint32_t i); static void parts_gone(t12 *r); static void heap_seen(t12 *h, int is);
static void leave12(t12 *o); static void heap_gone12(t12 *h);
static void drop12(t12 *o); static void free12(t12 *o); static void pdfree(void *d);
static WINAPI64 uint32_t t_release(t12 *o) { uint32_t r = __sync_sub_and_fetch(&o->ref, 1); if (r || o->kind == T_DEV) return r; if (o->P) drop12(o); else free12(o); return 0; }
static void free12(t12 *o) {
    @autoreleasepool { if (o->kind == T_RES) { live12(o, 0); leave12(o); uncounted12(o); gone12(o); tiles_end(o->tiles); o->tiles = 0; if (o->buf) { if (!o->lot) vadel(o->va); parts_gone(o); } if (o->pheap) unplace(o); }
    if (o->kind == T_HEAP) heap_gone12(o);
    if (o->kind == T_LIST) { endl(o); [o->cb release]; drop_held12(o->L); free(o->L->row); free(o->L->holds); free(o->L); }
    if (o->kind == T_DHEAP && o->buf) heap_seen(o, 0);
    if (o->kind == T_DHEAP) for (uint32_t i = 0; i <= o->nslots; i++) { uint32_t k = o->slots[i].pk; if (o->buf) let12(kept12(k)); if (k >> 31) let_part(k); }
    if (o->P) { [o->P->cps release]; [o->P->rps release]; [o->P->rd release]; [o->P->var release]; [o->P->dss release]; [o->P->vs release]; [o->P->ms release]; [o->P->as release]; [o->P->ps release]; if (o->P->rs) t_release(o->P->rs); for (int i = 0; i < 4; i++) if (o->P->pull[i]) t_release(o->P->pull[i]); pdfree(o->P->src); for (int i = 0; i < 3; i++) free(o->P->own[i]); free(o->P); }
    if (o->lot) lot_leave(o->buf, o->at, o->size, o->pages); else bury(o->buf, o->kind == T_RES || o->kind == T_DHEAP); bury(o->tex, o->kind == T_RES && !o->mh); bury(o->mh, o->kind == T_HEAP); bury(o->views, 0); [o->ev release]; [o->samp release]; free(o->blob); free(o->slots); struct kept_data *data = o->data; free(o); kept_free(data); } }
static WINAPI64 uint32_t t_qi(t12 *o, const uint8_t *iid, void **out) {
    for (size_t i = 0; i < sizeof iids / sizeof *iids; i++) if (!memcmp(iids[i].g, iid, 16)) { char pad[512]; snprintf(pad, 512, " IUnknown %s %s ", o->iface, o->also ? o->also : ""); char w[80]; snprintf(w, 80, " %s ", iids[i].name);
        if (strstr(pad, w)) { t_addref(o); if (out) *out = o; return 0; } }
    if (out) *out = 0; return E_NOINTERFACE; }
static WINAPI64 uint32_t t_dev(t12 *o, const void *iid, t12 **d) { *d = g12; t_addref(g12); return 0; }
#define IUNKNOWN12(I) W64ADDR(I, QueryInterface, t_qi) W64ADDR(I, AddRef, t_addref) W64ADDR(I, Release, t_release)
PRIVATE_DATA(t12, t_getpriv, t_setpriv, t_setobj)
#define UNK12(I) IUNKNOWN12(I) W64ADDR(I, SetName, c_zero) W64ADDR(I, GetPrivateData, t_getpriv) W64ADDR(I, SetPrivateData, t_setpriv) W64ADDR(I, SetPrivateDataInterface, t_setobj)
#define CH12(I) UNK12(I) W64ADDR(I, GetDevice, t_dev)
UNK12(ID3D12Device) CH12(ID3D12CommandQueue) CH12(ID3D12CommandAllocator) CH12(ID3D12GraphicsCommandList) CH12(ID3D12Fence) CH12(ID3D12Resource) CH12(ID3D12Heap) CH12(ID3D12DescriptorHeap) CH12(ID3D12RootSignature) CH12(ID3D12PipelineState) CH12(ID3D12QueryHeap) CH12(ID3D12CommandSignature) CH12(ID3D12PipelineLibrary)
/* ---- blobs */
static WINAPI64 uint32_t b_qi(t12 *o, const void *i, void **p) { t_addref(o); *p = o; return 0; }
static WINAPI64 void *b_ptr(t12 *o) { return o->blob; }
static WINAPI64 uint64_t b_len(t12 *o) { return o->blobn; }
static void *blob_vt[] = {b_qi, t_addref, t_release, b_ptr, b_len};
static t12 *mkblob(const void *p, uint64_t n) { t12 *b = calloc(1, sizeof *b); b->ref = 1; b->kind = T_BLOB; b->vt = blob_vt; b->blob = malloc(n + 8); memcpy(b->blob, p, n); b->blobn = n; return b; }
/* ---- root signatures: written and read in their file form (container with one RTS0 part) */
typedef struct { uint8_t *p; uint32_t n, cap; } wbuf;
static uint32_t put32(wbuf *w, uint32_t v) { if (w->n + 4 > w->cap) { w->cap = w->cap ? 2 * w->cap : 4096; w->p = realloc(w->p, w->cap); } memcpy(w->p + w->n, &v, 4); w->n += 4; return w->n - 4; }
static void set32(wbuf *w, uint32_t at, uint32_t v) { memcpy(w->p + at, &v, 4); }
static uint32_t rs_serialize(uint32_t ver, const uint8_t *d, t12 **out) { /* D3D12_ROOT_SIGNATURE_DESC / _DESC1: n, params, n, samplers, flags */
    uint32_t np = *(uint32_t *)d, ns = *(uint32_t *)(d + 16), fl = *(uint32_t *)(d + 32); const uint8_t *P = *(uint8_t **)(d + 8); const uint32_t *S = *(uint32_t **)(d + 24); wbuf w = {0};
    for (int i = 0; i < 9; i++) put32(&w, 0); put32(&w, 0x30535452); put32(&w, 0); uint32_t b = w.n; /* 44 = part data */
    put32(&w, ver); put32(&w, np); put32(&w, 24); put32(&w, ns); uint32_t so = put32(&w, 0); put32(&w, fl); uint32_t pt = w.n;
    for (uint32_t i = 0; i < np; i++) { put32(&w, *(uint32_t *)(P + 32 * i)); put32(&w, *(uint32_t *)(P + 32 * i + 24)); put32(&w, 0); }
    for (uint32_t i = 0; i < np; i++) { const uint8_t *q = P + 32 * i; uint32_t ty = *(uint32_t *)q; set32(&w, pt + 12 * i + 8, w.n - b);
        if (ty == 0) { uint32_t nr = *(uint32_t *)(q + 8); const uint32_t *r = *(uint32_t **)(q + 16); put32(&w, nr); put32(&w, w.n - b + 4); uint32_t words = ver == 1 ? 5 : 6; for (uint32_t k = 0; k < nr; k++, r += words) { put32(&w, r[0]); put32(&w, r[1]); put32(&w, r[2]); put32(&w, r[3]); if (ver == 1) put32(&w, r[4]); else { put32(&w, r[4]); put32(&w, r[5]); } } }
        else if (ty == 1) { const uint32_t *r = (uint32_t *)(q + 8); put32(&w, r[0]); put32(&w, r[1]); put32(&w, r[2]); }
        else { const uint32_t *r = (uint32_t *)(q + 8); put32(&w, r[0]); put32(&w, r[1]); if (ver >= 2) put32(&w, r[2]); } }
    set32(&w, so, w.n - b); for (uint32_t i = 0; i < ns * 13; i++) put32(&w, S[i]);
    uint32_t h[9] = {0x43425844, 0, 0, 0, 0, 1, w.n, 1, 36}; memcpy(w.p, h, 36); set32(&w, 40, w.n - 44); *out = mkblob(w.p, w.n); free(w.p); return 0; }
W64(d3d12, D3D12SerializeRootSignature, uint32_t, const uint8_t *d, uint32_t ver, t12 **o, t12 **e) { if (e) *e = 0; return rs_serialize(1, d, o); }
W64(d3d12, D3D12SerializeVersionedRootSignature, uint32_t, const uint8_t *d, t12 **o, t12 **e) { if (e) *e = 0; uint32_t v = *(uint32_t *)d; if (v > 3) { once12("root signature newer than 1.2 not handled"); return E_INVALIDARG; } if (v < 3) return rs_serialize(v, d + 8, o);
    /* 1.2 is 1.1 with a flags word after each static sampler: written as 1.1 */
    uint8_t q[40]; memcpy(q, d + 8, 40); uint32_t ns; memcpy(&ns, q + 16, 4); const uint8_t *ss = *(const uint8_t **)(q + 24); uint8_t *t = ns ? malloc(52 * (size_t)ns) : 0; for (uint32_t i = 0; i < ns; i++) memcpy(t + 52 * i, ss + 56 * i, 52); memcpy(q + 24, &t, 8);
    uint32_t r = rs_serialize(2, q, o); free(t); return r; }
W64(d3d12, D3D12GetDebugInterface, uint32_t, const void *i, void **o) { if (o) *o = 0; return E_NOINTERFACE; }
W64(d3d12, D3D12GetInterface, uint32_t, const void *c, const void *i, void **o) { if (o) *o = 0; return E_NOINTERFACE; }
W64(d3d12, D3D12EnableExperimentalFeatures, uint32_t, uint32_t n, void *a, void *b, void *c) { return E_NOINTERFACE; }
static uint32_t reader12(const uint8_t *p, uint64_t n, const void *iid, void **out, int versioned) {
    if (!out) return E_INVALIDARG;
    *out = NULL;
    rs_part part;
    if (!iid || !rs_parse(p, n, &part)) return E_INVALIDARG;
    t12 *o = mk12(T_READER, versioned ? "ID3D12VersionedRootSignatureDeserializer" : "ID3D12RootSignatureDeserializer", NULL);
    o->blob = rs_decode(part, versioned ? 3 : 1);
    o->blobn = part.version;
    uint32_t result = o->blob ? t_qi(o, iid, out) : 0x8007000eu;
    t_release(o);
    return result;
}
W64(d3d12, D3D12CreateRootSignatureDeserializer, uint32_t, void *p, uint64_t n, const void *i, void **o) { return reader12(p, n, i, o, 0); }
W64(d3d12, D3D12CreateVersionedRootSignatureDeserializer, uint32_t, void *p, uint64_t n, const void *i, void **o) { return reader12(p, n, i, o, 1); }
IUNKNOWN12(ID3D12RootSignatureDeserializer)
IUNKNOWN12(ID3D12VersionedRootSignatureDeserializer)
M(ID3D12RootSignatureDeserializer, GetRootSignatureDesc, const rs_desc *, t12 *o) {
    return &((rs_versioned *)o->blob)->desc;
}
M(ID3D12VersionedRootSignatureDeserializer, GetRootSignatureDescAtVersion, uint32_t, t12 *o, uint32_t v, const rs_versioned **out) {
    if (!out) return E_INVALIDARG;
    *out = v >= 1 && v <= 3 ? (rs_versioned *)o->blob + (v-1) : NULL;
    return *out ? 0 : E_INVALIDARG;
}
M(ID3D12VersionedRootSignatureDeserializer, GetUnconvertedRootSignatureDesc, const rs_versioned *, t12 *o) {
    return (rs_versioned *)o->blob + (o->blobn-1);
}
static id<MTLSamplerState> samp12(uint32_t filt, uint32_t u, uint32_t v, uint32_t w, uint32_t an, uint32_t cmp, float b0, float b3, float lo, float hi) {
    uint32_t k[10] = {filt, u, v, w, an, cmp}; memcpy(k + 6, &b0, 4); memcpy(k + 7, &b3, 4); memcpy(k + 8, &lo, 4); memcpy(k + 9, &hi, 4);
    static __thread struct { uint32_t k[10]; id<MTLSamplerState> s; } seen[32]; uint32_t h = 0; for (int i = 0; i < 10; i++) h = (h ^ k[i]) * 16777619u; h = h >> 27; if (seen[h].s && !memcmp(seen[h].k, k, 40)) return seen[h].s;   /* samplers are never freed */
    static NSMutableDictionary *D; static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER; pthread_mutex_lock(&m); if (!D) D = [NSMutableDictionary new]; NSData *key = [NSData dataWithBytes:k length:40]; id<MTLSamplerState> s = D[key];
    if (!s) { static const MTLSamplerAddressMode A[6] = {0, MTLSamplerAddressModeRepeat, MTLSamplerAddressModeMirrorRepeat, MTLSamplerAddressModeClampToEdge, MTLSamplerAddressModeClampToBorderColor, MTLSamplerAddressModeMirrorClampToEdge}; MTLSamplerDescriptor *d = [MTLSamplerDescriptor new]; d.supportArgumentBuffers = YES; d.sAddressMode = A[u % 6]; d.tAddressMode = A[v % 6]; d.rAddressMode = A[w % 6];
        d.mipFilter = filt & 1 ? MTLSamplerMipFilterLinear : MTLSamplerMipFilterNearest; d.magFilter = filt & 4 ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest; d.minFilter = filt & 16 ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest; if (filt & 64 && an) d.maxAnisotropy = an > 16 ? 16 : an;
        if (filt & 0x80) d.compareFunction = (MTLCompareFunction)(cmp ? cmp - 1 : 0); d.borderColor = b3 < 0.5f ? MTLSamplerBorderColorTransparentBlack : b0 < 0.5f ? MTLSamplerBorderColorOpaqueBlack : MTLSamplerBorderColorOpaqueWhite; d.lodMinClamp = lo < 0 ? 0 : lo; d.lodMaxClamp = hi < d.lodMinClamp ? d.lodMinClamp : hi; s = [g_dev newSamplerStateWithDescriptor:d]; [d release]; if (s) { D[key] = s; [s release]; } }
    if (s) { memcpy(seen[h].k, k, 40); seen[h].s = s; } pthread_mutex_unlock(&m); return s; }
M(ID3D12Device, CreateRootSignature, uint32_t, t12 *t, uint32_t node, const uint8_t *p, uint64_t n, const void *iid, t12 **out) { @autoreleasepool {
    rs_part part;
    if (!out) return E_INVALIDARG;
    *out = NULL;
    if (!rs_parse(p, n, &part)) return E_INVALIDARG;
    const uint8_t *r = part.data;
    t12 *o = mk12(T_RS, "ID3D12RootSignature", "ID3D12Object ID3D12DeviceChild"); const uint32_t *h = (uint32_t *)r; uint32_t np = h[1], ns = h[3]; uint32_t off = 0; const uint32_t *q = (uint32_t *)(r + h[2]);
    for (uint32_t i = 0; i < np; i++, q += 3) { rparam *x = &o->rp[i]; x->type = q[0]; if (q[0] == 1) { x->n = ((uint32_t *)(r + q[2]))[2]; off = (off + 3) & ~3u; x->off = off; off += 4 * x->n; } else { off = (off + 7) & ~7u; x->off = off; off += 8; } }
    o->nrp = np; o->sampoff = ~0u; const uint32_t *s = (uint32_t *)(r + h[4]);
    if (ns) { off = (off + 7) & ~7u; o->sampoff = off; off += 8; o->samp = [g_dev newBufferWithLength:24 * ns options:MTLResourceStorageModeShared]; uint64_t *e = o->samp.contents; resident(o->samp, 1);
        for (uint32_t i = 0; i < ns; i++, s += (part.version == 3 ? 14 : 13)) { uint32_t bc = s[7]; float lo, hi; memcpy(&lo, s + 8, 4); memcpy(&hi, s + 9, 4); id<MTLSamplerState> ss = samp12(s[0], s[1], s[2], s[3], s[5], s[6], bc == 2, bc >= 1, lo, hi); MTLResourceID id_ = ss.gpuResourceID; memcpy(e + 3 * i, &id_, 8); e[3 * i + 1] = 0; e[3 * i + 2] = s[4]; } }
    o->rsize = off; if (off > 768) once12("root signature too large"); o->hash = fnv(p, n); o->blob = malloc(n); memcpy(o->blob, p, n); o->blobn = n; *out = o; return 0; } }
/* ---- device */
static void init12(void) {
    if (g12) return; init(); g12 = mk12(T_DEV, "ID3D12Device9", "ID3D12Object ID3D12Device ID3D12Device1 ID3D12Device2 ID3D12Device3 ID3D12Device4 ID3D12Device5 ID3D12Device6 ID3D12Device7 ID3D12Device8"); g12trace = getenv("W64_D3D12") != 0;
    for (int i = 0; i < 3; i++) { g12q[i] = [g_dev newCommandQueueWithMaxCommandBufferCount:1024]; g12f[i] = [g_dev newFence]; g12v[i] = [g_dev newFence]; g12w[i] = [g_dev newFence]; g12t[i] = [g_dev newFence]; } if (getenv("W64_OVERLAP")) g12overlap = atoi(getenv("W64_OVERLAP")); if (getenv("W64_NAMES")) g12names = atoi(getenv("W64_NAMES"));
    if (@available(macOS 15, *)) { MTLResidencySetDescriptor *d = [MTLResidencySetDescriptor new]; d.initialCapacity = 4096; NSError *e = nil; g12set = [g_dev newResidencySetWithDescriptor:d error:&e]; [d release]; if (g12set) for (int i = 0; i < 3; i++) [g12q[i] addResidencySet:g12set]; else fprintf(stderr, "d3d12: no residency set: %s\n", e.localizedDescription.UTF8String ?: "the GPU has none"); }
    if (!g12set) g12all = [[NSHashTable hashTableWithOptions:NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPointerPersonality] retain];
#if TARGET_OS_MACCATALYST
    /* Capture the original bytecode and root pairs for the next build.
       The writable data tree itself belongs to the game. */
    if (!getenv("W64_LEARN_DIR") && getenv("W64_ROOT")) {
        NSString *base = [NSString stringWithUTF8String:getenv("W64_ROOT")];
        NSString *learn = [base.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"learn/d3d12"];
        NSError *error = nil;
        if ([NSFileManager.defaultManager createDirectoryAtPath:learn withIntermediateDirectories:YES attributes:nil error:&error])
            setenv("W64_LEARN_DIR", learn.fileSystemRepresentation, 0);
        else fprintf(stderr, "d3d12: cannot record shaders: %s\n", error.localizedDescription.UTF8String);
    }
#endif
    const char *sc = getenv("W64_SC"); g12sc = [(sc ? [NSString stringWithUTF8String:sc] : [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"sc"]) retain];
    static const MTLTextureType ty[6] = {MTLTextureType2D, MTLTextureType2DArray, MTLTextureType3D, MTLTextureTypeCube, MTLTextureTypeCubeArray, MTLTextureType2D};
    for (int k = 0; k < 6; k++) {
#if TARGET_OS_SIMULATOR
        /* Simulator Metal aborts on cube arrays, even for an unused null descriptor. */
        if (ty[k] == MTLTextureTypeCubeArray) continue;
#endif
        MTLTextureDescriptor *d = [MTLTextureDescriptor new]; d.textureType = ty[k]; d.pixelFormat = k == 5 ? MTLPixelFormatR32Uint : MTLPixelFormatRGBA8Unorm; d.width = d.height = 4; d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite; d.storageMode = MTLStorageModePrivate; g12null[k] = [g_dev newTextureWithDescriptor:d]; [d release]; resident(g12null[k], 1); }
    fprintf(stderr, "d3d12: %s, converted shaders in %s\n", g_dev.name.UTF8String, g12sc.UTF8String); }
W64(d3d12, D3D12CreateDevice, uint32_t, void *ad, uint32_t lv, const void *iid, t12 **o) { @autoreleasepool { if (lv > 0xc100) { if (o) *o = 0; return 0x887a0004u; } init12(); if (!o) return 1; *o = g12; t_addref(g12); return 0; } }
/* A Direct3D 11 device beside a Direct3D 12 one, on one of its queues. Both use the same GPU here, so it is the one that every Direct3D 11 program gets.
   Unity's Direct3D 12 renderer makes it at its start, without a look whether the function is there. It has no ID3D11On12Device: resources cannot be wrapped. */
W64(d3d11, D3D11On12CreateDevice, uint32_t, t12 *d12, uint32_t fl, const uint32_t *lv, uint32_t nl, t12 *const *q, uint32_t nq, uint32_t node, obj **dev, obj **ctx, uint32_t *flo) {
    if (dev) *dev = 0; if (ctx) *ctx = 0;
    if (!d12 || d12->kind != T_DEV || !q || nq != 1 || !q[0] || q[0]->kind != T_QUEUE || node > 1) return E_INVALIDARG;
    return w_d3d11_D3D11CreateDevice(0, 0, 0, fl, lv, nl, 7, dev, flo, ctx); }
#define ORD12(n, f) __attribute__((used, section("__DATA,w64nat"))) static const w64_native ord12_##n = {"d3d12.dll", "#" #n, (void *)f};
ORD12(101, w_d3d12_D3D12CreateDevice) ORD12(102, w_d3d12_D3D12GetDebugInterface)
M(ID3D12Device, GetNodeCount, uint32_t, t12 *t) { return 1; }
M(ID3D12Device, GetAdapterLuid, uint64_t *, t12 *t, uint64_t *r) { *r = 0; return r; }
M(ID3D12Device, GetDeviceRemovedReason, uint32_t, t12 *t) { return 0; }
M(ID3D12Device, SetStablePowerState, uint32_t, t12 *t, int e) { return 0; }
M(ID3D12Device, GetDescriptorHandleIncrementSize, uint32_t, t12 *t, uint32_t ty) { return sizeof(slot); }
M(ID3D12Device, MakeResident, uint32_t, t12 *t, uint32_t n, void **p) { return 0; }
M(ID3D12Device, Evict, uint32_t, t12 *t, uint32_t n, void **p) { return 0; }
static WINAPI64 uint32_t signal_cpu(t12 *f, uint64_t v);
M(ID3D12Device3, EnqueueMakeResident, uint32_t, t12 *t, uint32_t fl, uint32_t n, void **p, t12 *f, uint64_t v) { return signal_cpu(f, v); }
M(ID3D12Device1, SetResidencyPriority, uint32_t, t12 *t, uint32_t n, void **p, void *q) { return 0; }
M(ID3D12Device1, CreatePipelineLibrary, uint32_t, t12 *t, const void *p, uint64_t n, const void *iid, t12 **o) { *o = 0; return 0x887a0004u; }
M(ID3D12Device1, SetEventOnMultipleFenceCompletion, uint32_t, t12 *t, t12 **f, const uint64_t *v, uint32_t n, uint32_t fl, void *h);
M(ID3D12Device6, SetBackgroundProcessingMode, uint32_t, t12 *t, uint32_t a, uint32_t b, void *h, int *x) { if (x) *x = 0; return 0; }
M(ID3D12Device5, CreateStateObject, uint32_t, t12 *t, const void *d, const void *iid, void **o) { *o = 0; once12("ray tracing pipeline refused"); return E_FAIL; }
M(ID3D12Device5, RemoveDevice, void, t12 *t) {}
M(ID3D12Device5, EnumerateMetaCommands, uint32_t, t12 *t, uint32_t *n, void *d) { *n = 0; return 0; }
/* shared names, memory a program already owns and tiled memory have no Metal counterpart here; a program that asks gets a plain refusal and goes on without */
M(ID3D12Device, OpenSharedHandleByName, uint32_t, t12 *t, const uint16_t *nm, uint32_t ac, void **h) { *h = 0; return 0x80004001u; }
M(ID3D12Device4, OpenExistingHeapFromAddress, uint32_t, t12 *t, const void *p, const void *iid, void **o) { *o = 0; return 0x80004001u; }
M(ID3D12Device4, OpenExistingHeapFromFileMapping, uint32_t, t12 *t, void *f, const void *iid, void **o) { *o = 0; return 0x80004001u; }
M(ID3D12Device4, CreateReservedResource1, uint32_t, t12 *t, const uint8_t *d, uint32_t st, const void *cv, void *ps, const void *iid, t12 **o) { *o = 0; once12("tiled resource refused"); return E_INVALIDARG; }
M(ID3D12Device4, CreateProtectedResourceSession, uint32_t, t12 *t, const void *d, const void *iid, void **o) { *o = 0; return E_FAIL; }
M(ID3D12Device, CreateSharedHandle, uint32_t, t12 *t, void *o, void *a, uint32_t ac, void *n, void **h) { *h = 0; return E_FAIL; }
M(ID3D12Device, OpenSharedHandle, uint32_t, t12 *t, void *h, const void *iid, void **o) { *o = 0; return E_FAIL; }
M(ID3D12Device, CheckFeatureSupport, uint32_t, t12 *t, uint32_t f, uint32_t *d, uint32_t n) {
    if (g12trace) fprintf(stderr, "d3d12: feature %u (%u bytes)\n", f, n);
    /* Win64 sizeof(D3D12_FEATURE_DATA_*) by D3D12_FEATURE. A zero is unsupported.
       In particular, FEATURE_LEVELS has an aligned pointer and trailing padding. */
    static const uint8_t sizes[] = {
        [0]=60, [1]=16, [2]=24, [3]=12, [4]=16, [5]=8, [6]=8, [7]=4, [8]=24,
        [12]=4, [16]=20, [18]=8, [19]=4, [20]=12, [21]=20, [22]=4, [23]=12,
        [24]=8, [25]=8, [27]=12, [28]=8, [30]=20, [32]=8, [36]=4, [37]=24,
        [39]=8, [40]=4, [41]=12, [42]=24, [43]=12, [44]=8, [45]=8, [46]=8,
        [47]=4, [48]=40, [49]=8, [50]=4, [51]=32, [52]=4, [53]=16, [54]=4,
        [55]=24, [56]=4, [57]=4, [59]=16
    };
    if (!d || f >= sizeof sizes || !sizes[f] || n != sizes[f]) return E_INVALIDARG;
    switch (f) {
    case 0: { uint32_t v[15] = {0, 1, 0, 0, 3, 1, 1, 0, 0, 40, 0, 0, 0, 1, 2}; memcpy(d, v, sizeof v); return 0; }
    case 1: d[1] = 0; d[2] = 0; d[3] = 0; return 0;
    case 16: d[1] = 0; d[2] = 0; d[3] = 0; d[4] = 0; return 0;
    case 2: {
        const uint32_t *levels;
        memcpy(&levels, d + 2, sizeof levels);
        if (!d[0] || !levels) return E_INVALIDARG;
        uint32_t best = 0;
        for (uint32_t i = 0; i < d[0]; i++)
            if (levels[i] <= 0xc100 && levels[i] > best) best = levels[i];
        d[4] = best;
        return best ? 0 : E_INVALIDARG;
    }
    case 3: { fmtinfo q = fi(d[0], 0), z = fi(d[0], 1);
        if (q.blk == 4 && !g_dev.supportsBCTextureCompression) { d[1] = d[2] = 0; return 0; }
        if (q.pf == MTLPixelFormatInvalid && z.pf == MTLPixelFormatInvalid && d[0] != 0) { d[1] = d[2] = 0; return E_FAIL; } d[1] = q.blk == 4 ? 0x00c3c7f0 & 0x7f0 : 0xfffff7ff; d[2] = q.blk == 4 ? 0 : 0x3ff; if (d[0] == 0) d[1] = 1; return 0; }
    case 4: d[3] = [g_dev supportsTextureSampleCount:d[1]] ? 1 : 0; return 0;
    case 5: ((uint8_t *)d)[4] = (d[0] >= 19 && d[0] <= 22) || (d[0] >= 44 && d[0] <= 47) ? 2 : 1; return 0;   /* depth and stencil, also the formats of a view of one. Unity makes no view of the stencil otherwise */
    case 6: d[0] = d[1] = 40; return 0;
    case 7: if (d[0] > 0x66) d[0] = 0x66; return 0;
    case 12: if (d[0] > 2) d[0] = 2; return 0;
    case 8: { uint32_t L = [g_dev.name containsString:@"AMD"] ? 64 : 32, v[6] = {1, L, L, 4096, 0, 1}; memcpy(d, v, 24); return 0; }
    case 19: d[0] = 0; return 0;
    case 20: d[2] = 1; return 0;
    case 37: memset(d, 0, n); d[2] = 1; d[3] = 1; return 0; /* options 9: 64-bit atomics */
    case 48: /* OPTIONS19: shader-visible descriptor counts. Static samplers have a separate buffer. */
        memset(d, 0, n);
        d[6] = d[7] = 2048; /* MaxSamplerDescriptorHeapSize, also with static samplers */
        d[8] = 1000000;     /* MaxViewDescriptorHeapSize */
        return 0;
    /* Keep the input fields intact when reporting no optional capabilities. */
    case 24: d[1] = 0; return 0; /* serialization */
    case 51: d[7] = 0; return 0; /* placed resource support */
    case 55: case 59: memset(d + 2, 0, n - 8); return 0; /* texture layout, fence barriers */
    default: memset(d, 0, n); return 0; } }
/* ---- resources */
#define RD32(d, o) (*(const uint32_t *)((const uint8_t *)(d) + (o)))
#define RD64(d, o) (*(const uint64_t *)((const uint8_t *)(d) + (o)))
#define RD16(d, o) (*(const uint16_t *)((const uint8_t *)(d) + (o)))
static uint32_t mips12(const uint8_t *d) { uint32_t m = RD16(d, 30); if (m) return m; uint32_t w = RD64(d, 16), h = RD32(d, 24), z = RD32(d, 0) == 4 ? RD16(d, 28) : 1, x = w > h ? w : h; if (z > x) x = z; return 32 - __builtin_clz(x ? x : 1); }
/* Metal compresses a texture only if no view of it may have another format (MTLTextureUsagePixelFormatView). In Direct3D that takes a typeless one: recast (d3d11.m).
   With and without sRGB are one format to Metal here (alike12) */
static int alike12(MTLPixelFormat a, MTLPixelFormat b) { if (a == b) return 1; if ((a ^ b) != 1) return 0;
    switch (a | 1) { case MTLPixelFormatR8Unorm_sRGB: case MTLPixelFormatRG8Unorm_sRGB: case MTLPixelFormatRGBA8Unorm_sRGB: case MTLPixelFormatBGRA8Unorm_sRGB: case MTLPixelFormatBC1_RGBA_sRGB: case MTLPixelFormatBC2_RGBA_sRGB: case MTLPixelFormatBC3_RGBA_sRGB: case MTLPixelFormatBC7_RGBAUnorm_sRGB: return 1; } return 0; }
static MTLTextureDescriptor *tdesc(const uint8_t *d) { uint32_t dim = RD32(d, 0), w = RD64(d, 16), h = RD32(d, 24), dz = RD16(d, 28), sm = RD32(d, 36), fl = RD32(d, 48), fm = RD32(d, 32); fmtinfo f = fi(fm, fl & 2); if (f.pf == MTLPixelFormatInvalid) f = fi(fm, 1); if (f.pf == MTLPixelFormatInvalid) return nil;
    /* Even a heap size query with an unsupported BC format aborts in Metal. */
    if (f.blk == 4 && !g_dev.supportsBCTextureCompression) { once12("BC textures are unavailable on this GPU"); return nil; }
    MTLTextureDescriptor *t = [[MTLTextureDescriptor new] autorelease]; t.pixelFormat = f.pf; t.width = w; t.height = dim == 2 ? 1 : h; t.mipmapLevelCount = sm > 1 ? 1 : mips12(d); t.storageMode = MTLStorageModePrivate; t.hazardTrackingMode = MTLHazardTrackingModeUntracked; t.usage = MTLTextureUsageShaderRead | (recast(fm, fl & 4 ? 0x80 : 0) ? MTLTextureUsagePixelFormatView : 0) | (fl & 3 ? MTLTextureUsageRenderTarget : 0) | (fl & 4 ? MTLTextureUsageShaderWrite : 0);
    if (@available(macOS 14, *)) if (fl & 4 && (f.pf == MTLPixelFormatR32Uint || f.pf == MTLPixelFormatR32Sint || f.pf == MTLPixelFormatRG32Uint)) t.usage |= MTLTextureUsageShaderAtomic;
    if (dim == 4) { t.textureType = MTLTextureType3D; t.depth = dz; } else if (sm > 1) { t.textureType = dz > 1 ? MTLTextureType2DMultisampleArray : MTLTextureType2DMultisample; t.sampleCount = sm; t.arrayLength = dz; } else { t.textureType = dz > 1 ? MTLTextureType2DArray : MTLTextureType2D; t.arrayLength = dz; } return t; }
static uint32_t planes12(const uint8_t *d); static void setcommit(void); static int drawn12(const t12 *o); static int makes_depth(const uint8_t *c, uint64_t n);
#include "d3d12_park.h"
#include "d3d12_views.h"
static struct { _Atomic int64_t n, b, heaps, bufs; } g12turns;   /* d3d12_heaps.h */
/* what the resources take, for the log: memory that nobody can name cannot be saved */
static struct { _Atomic int64_t n, b; } g12mem[6];
static void counted12(t12 *o) { if (o->mh || o->tiles) return; /* its heap is counted, or the log has it (tiles_say) */ uint32_t f = RD32(o->desc, 48); o->memk = o->buf ? (o->heap == 1 ? 0 : o->heap == 2 ? 1 : 2) : f & 7 ? 3 : 4; o->mem = o->pages ? o->size : o->lot ? o->size + LOT_GAP : o->buf ? o->buf.allocatedSize : o->tex.allocatedSize; g12mem[o->memk].n++; g12mem[o->memk].b += (int64_t)o->mem; if (o->mem <= 65536) { g12mem[5].n++; g12mem[5].b += (int64_t)o->mem; } }
static void uncounted12(t12 *o) { if (!o->mem) return; g12mem[o->memk].n--; g12mem[o->memk].b -= (int64_t)o->mem; if (o->mem <= 65536) { g12mem[5].n--; g12mem[5].b -= (int64_t)o->mem; } }
static void memlog12(void) {
    static uint64_t at; static int64_t was; uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); if (at && t - at < 5000000000ull) return;
    int64_t all = 0; for (int i = 0; i < 5; i++) all += g12mem[i].b; int64_t d = all > was ? all - was : was - all; if (at && d < 128 << 20 && t - at < 60000000000ull) return; at = t; was = all;
    static const char *nm[6] = {"buffers", "upload buffers", "readback buffers", "drawn textures", "other textures", "of all these 64 KB or less"}; char s[500]; int k = 0;
    for (int i = 0; i < 6; i++) k += snprintf(s + k, sizeof s - k, "%s%s %lld MB in %lld", i ? ", " : "", nm[i], g12mem[i].b >> 20, g12mem[i].n);
    fprintf(stderr, "d3d12: memory: %s; Metal counts %llu MB\n", s, (unsigned long long)g_dev.currentAllocatedSize >> 20);
    fprintf(stderr, "d3d12: %llu MB in %u textures and buffers could leave the memory when nothing uses them; %llu MB in %u are unused now, %llu MB in files\n", (unsigned long long)g12pks.b >> 20, g12pks.n, (unsigned long long)g12pks.idleb >> 20, g12pks.idle, (unsigned long long)g_parked >> 20);
    fprintf(stderr, "d3d12: %llu MB of the buffers are in %u lots of %llu MB, %llu MB of them in files\n", (unsigned long long)g12lotn.used >> 20, g12lotn.n, (unsigned long long)g12lotn.all >> 20, (unsigned long long)g12lotn.filed >> 20); if (g12nlarge) fprintf(stderr, "d3d12: %lld MB in %lld large buffers have memory of their own\n", (long long)g12largen.b >> 20, (long long)g12largen.n);
    if (g12turns.n || g12turns.bufs || g12partn) fprintf(stderr, "d3d12: %lld MB in %lld drawn textures take turns in %lld MB of heaps; buffers of %lld MB lie where another does; %u typed views of buffers\n", (long long)g12turns.b >> 20, (long long)g12turns.n, (long long)g12turns.heaps >> 20, (long long)g12turns.bufs >> 20, g12partn); }
#include "d3d12_heaps.h"
/* a very large texture that only shaders read: with memory for what is copied into it (d3d11_tiles.h) */
static void tile_queues_once12(void) { for (int i = 0; i < 3; i++) tiles_queue(g12q[i]); }
static void tile_queues12(void) { static pthread_once_t once = PTHREAD_ONCE_INIT; pthread_once(&once, tile_queues_once12); }
static id<MTLTexture> tiles12(t12 *o, MTLTextureDescriptor *t) { if (o->heap != 1 || RD32(o->desc, 48) || t.sampleCount > 1) return nil; id<MTLTexture> x = tiles_new(t, fi(RD32(o->desc, 32), 0), &o->tiles); if (x) tile_queues12(); return x; }
/* a list is about to write this part of a level, or all of it (w 0) */
static void written12(t12 *o, uint32_t m, uint32_t a, uint32_t x, uint32_t y, uint32_t w, uint32_t h) { if (o->tiles) tiles_give(o->tiles, o->tex, m, a, x, y, w ? w : mipd(o->tex.width, m), h ? h : mipd(o->tex.height, m)); }
/* On an iPhone or iPad with little memory a detailed texture is kept without its largest level, as in Direct3D 11 (halved in d3d11.m). The program sees all of its levels. */
static int half12(const uint8_t *d, uint32_t heap) { fmtinfo f = fi(RD32(d, 32), 0); return heap == 1 && RD32(d, 0) == 3 && !RD32(d, 48) && RD32(d, 36) < 2 && f.blk > 1 && half_size((uint32_t)RD64(d, 16), RD32(d, 24), mips12(d), f.blk); }
/* level m of the program is this one of Metal's. 0: it is not kept */
static int level12(const t12 *o, uint32_t *m) { if (*m < o->skip) return 0; *m -= o->skip; return 1; }
static uint32_t mkres_in(t12 *h, uint64_t off, uint32_t heap, uint32_t cpu, const uint8_t *d, t12 **out) { @autoreleasepool {
    t12 *o = mk12(T_RES, "ID3D12Resource2", "ID3D12Object ID3D12DeviceChild ID3D12Pageable ID3D12Resource ID3D12Resource1"); memcpy(o->desc, d, 52); if (RD16(d, 30) == 0 && RD32(d, 0) != 1) *(uint16_t *)(o->desc + 30) = mips12(d); o->heap = heap == 4 ? (cpu == 1 ? 1 : cpu == 2 ? 2 : 3) : heap;
    if (RD32(d, 0) == 1) { uint64_t n = (RD64(d, 16) + 65535) & ~65535ull; /* Windows hands out 64 KB steps, and programs read into the tail */ for (int i = 0; !o->buf && i < 5; i++) { if (i && !w64_make_room(n)) break; if ((o->lot = o->heap == 1)) o->buf = lot_take(RD64(d, 16), &o->at, &o->size, &o->pages); else { enum { HOW = MTLResourceStorageModeShared | MTLResourceHazardTrackingModeUntracked }; /* iOS does not count what is in a file (disk_memory.h) */ if (!(o->buf = in_file(n, HOW))) o->buf = [g_dev newBufferWithLength:n options:HOW]; o->size = n; } }
        if (!o->buf) { w64_refused("a Direct3D 12 buffer", n); free(o); return 0x8007000eu; } o->va = o->buf.gpuAddress + o->at; if (!o->lot) { vaadd(o->buf, o->va, n); resident(o->buf, 1); } else if (o->pages) { press12(); large12(o); } }
    else { press12(); MTLTextureDescriptor *t = tdesc(d); if (!t) { fprintf(stderr, "d3d12: texture format %u not handled\n", RD32(d, 32)); free(o); return E_INVALIDARG; } if (RD32(d, 48) & 0x20) g12simul = 1; if (h) shared12(h, off, o, t); if (!o->tex && half12(d, o->heap)) { o->skip = 1; t.width = mipd(t.width, 1); t.height = mipd(t.height, 1); t.mipmapLevelCount--; } if (!o->tex && (o->skip || !(o->tex = tiles12(o, t)))) { o->tex = [g_dev newTextureWithDescriptor:t]; for (int i = 0; !o->tex && i < 4 && w64_make_room([g_dev heapTextureSizeAndAlignWithDescriptor:t].size); i++) o->tex = [g_dev newTextureWithDescriptor:t]; if (!o->tex) { w64_refused("a Direct3D 12 texture", [g_dev heapTextureSizeAndAlignWithDescriptor:t].size); free(o); return 0x8007000eu; } } if (!o->mh) resident(o->tex, 1); o->views = [NSMutableDictionary new]; if (!o->tiles) movable12(o); }
    counted12(o); live12(o, 1); if (h) enter12(h, off, o); if (!out) { t_release(o); return 1; } *out = o; return 0; } }
static uint32_t timed12(t12 *h, uint64_t off, uint32_t heap, uint32_t cpu, const uint8_t *d, t12 **out) { double at = secs_now(); uint32_t e = mkres_in(h, off, heap, cpu, d, out); if (RD32(d, 0) != 1) g_did.textures++; t_making += secs_now() - at; return e; }
static uint32_t mkres(uint32_t heap, uint32_t cpu, const uint8_t *d, t12 **out) { return timed12(0, 0, heap, cpu, d, out); }
M(ID3D12Device, CreateCommittedResource, uint32_t, t12 *t, const uint32_t *hp, uint32_t fl, const uint8_t *d, uint32_t st, const void *cv, const void *iid, t12 **o) { return mkres(hp[0], hp[1], d, o); }
M(ID3D12Device4, CreateCommittedResource1, uint32_t, t12 *t, const uint32_t *hp, uint32_t fl, const uint8_t *d, uint32_t st, const void *cv, void *ps, const void *iid, t12 **o) { return mkres(hp[0], hp[1], d, o); }
M(ID3D12Device8, CreateCommittedResource2, uint32_t, t12 *t, const uint32_t *hp, uint32_t fl, const uint8_t *d, uint32_t st, const void *cv, void *ps, const void *iid, t12 **o) { return mkres(hp[0], hp[1], d, o); }
/* a heap is only a promise of memory: each resource placed in one gets its own, until they would need more than the heap (d3d12_heaps.h) */
M(ID3D12Device, CreateHeap, uint32_t, t12 *t, const uint8_t *d, const void *iid, t12 **o) { t12 *h = mk12(T_HEAP, "ID3D12Heap1", "ID3D12Object ID3D12DeviceChild ID3D12Pageable ID3D12Heap"); memcpy(h->desc, d, 48); if (!o) return 1; *o = h; return 0; }
M(ID3D12Device4, CreateHeap1, uint32_t, t12 *t, const uint8_t *d, void *ps, const void *iid, t12 **o) { return w_ID3D12Device_CreateHeap(t, d, iid, o); }
M(ID3D12Heap, GetDesc, uint8_t *, t12 *t, uint8_t *r) { memcpy(r, t->desc, 48); return r; }
static uint32_t mkplaced(t12 *h, uint64_t off, const uint8_t *d, t12 **o) { uint32_t e = timed12(h, off, RD32(h->desc, 8), RD32(h->desc, 12), d, o); if (e || !o || !(*o)->tex) return e; t12 *n = *o; uint32_t f = RD32(d, 32), dim = RD32(d, 0); fmtinfo a = fi(f, 0); if (dim != 3 || !(a.blk == 4 || f == 2 || f == 3 || f == 4 || f == 15 || f == 16 || f == 17 || f == 18 || f == 11 || f == 12)) return e;
    pthread_mutex_lock(&g12pmu); n->pheap = h; n->poff = off; for (int i = 0; i < g12npl; i++) { t12 *q = g12pl[i]; if (q->pheap != h || q->poff != off) continue; fmtinfo b = fi(RD32(q->desc, 32), 0); t12 *c = a.blk == 4 ? n : q, *u = a.blk == 4 ? q : n; if (a.blk == b.blk || a.bpp != b.bpp || c->tex.arrayLength != u->tex.arrayLength || RD64(u->desc, 16) != (RD64(c->desc, 16) + 3) / 4 || RD32(u->desc, 24) != (RD32(c->desc, 24) + 3) / 4) continue; if (q->twin) q->twin->twin = 0; n->twin = q; q->twin = n; use12(n->pk); use12(q->pk); /* these stay */ once12("compressed texture with a plain twin"); }
    if (g12npl == g12cpl) { g12cpl = g12cpl ? 2 * g12cpl : 256; g12pl = realloc(g12pl, g12cpl * sizeof *g12pl); } g12pl[g12npl++] = n; pthread_mutex_unlock(&g12pmu); return e; }
M(ID3D12Device, CreatePlacedResource, uint32_t, t12 *t, t12 *h, uint64_t off, const uint8_t *d, uint32_t st, const void *cv, const void *iid, t12 **o) { return mkplaced(h, off, d, o); }
M(ID3D12Device8, CreatePlacedResource1, uint32_t, t12 *t, t12 *h, uint64_t off, const uint8_t *d, uint32_t st, const void *cv, const void *iid, t12 **o) { return mkplaced(h, off, d, o); }
M(ID3D12Device, CreateReservedResource, uint32_t, t12 *t, const uint8_t *d, uint32_t st, const void *cv, const void *iid, t12 **o) { *o = 0; once12("tiled resource refused"); return E_INVALIDARG; }
static void allocinfo(const uint8_t *d, uint64_t *sz, uint64_t *al) { @autoreleasepool { if (RD32(d, 0) == 1) { *sz = (RD64(d, 16) + 65535) & ~65535ull; *al = 65536; return; } MTLTextureDescriptor *t = tdesc(d); if (!t) { *sz = ~0ull; *al = 65536; return; } MTLSizeAndAlign s = [g_dev heapTextureSizeAndAlignWithDescriptor:t]; uint64_t a = RD32(d, 36) > 1 ? 4194304 : 65536; *sz = (s.size + a - 1) & ~(a - 1); *al = a; } }
M(ID3D12Device, GetResourceAllocationInfo, uint64_t *, t12 *t, uint64_t *r, uint32_t mask, uint32_t n, const uint8_t *d) { uint64_t sz = 0, al = 65536; for (uint32_t i = 0; i < n; i++) { uint64_t s, a; allocinfo(d + 56 * i, &s, &a); if (s == ~0ull) { sz = s; break; } if (a > al) al = a; sz = ((sz + a - 1) & ~(a - 1)) + s; } r[0] = sz; r[1] = al; return r; }
M(ID3D12Device4, GetResourceAllocationInfo1, uint64_t *, t12 *t, uint64_t *r, uint32_t mask, uint32_t n, const uint8_t *d, uint64_t *inf) { uint64_t sz = 0, al = 65536; for (uint32_t i = 0; i < n; i++) { uint64_t s, a; allocinfo(d + 56 * i, &s, &a); if (a > al) al = a; sz = (sz + a - 1) & ~(a - 1); if (inf) { inf[3*i] = sz; inf[3*i+1] = a; inf[3*i+2] = s; } sz += s; } r[0] = sz; r[1] = al; return r; }
M(ID3D12Device8, GetResourceAllocationInfo2, uint64_t *, t12 *t, uint64_t *r, uint32_t mask, uint32_t n, const uint8_t *d, uint64_t *inf) { uint64_t sz = 0, al = 65536; for (uint32_t i = 0; i < n; i++) { uint64_t s, a; allocinfo(d + 64 * i, &s, &a); if (a > al) al = a; sz = (sz + a - 1) & ~(a - 1); if (inf) { inf[3*i] = sz; inf[3*i+1] = a; inf[3*i+2] = s; } sz += s; } r[0] = sz; r[1] = al; return r; }
M(ID3D12Device, GetCustomHeapProperties, uint32_t *, t12 *t, uint32_t *r, uint32_t mask, uint32_t ty) { uint32_t v[5] = {4, ty == 1 ? 1 : ty == 2 ? 3 : 2, ty == 1 ? 2 : 1, 1, 1}; memcpy(r, v, 20); return r; }
M(ID3D12Device, GetResourceTiling, void, t12 *t, void *r, uint32_t *n, void *a, void *b, uint32_t *ns, uint32_t f, void *o) { if (n) *n = 0; if (ns) *ns = 0; }
static uint32_t planes12(const uint8_t *d) { uint32_t f = RD32(d, 32); return f == 44 || f == 45 || f == 19 || f == 20 ? 2 : 1; }
M(ID3D12Device, GetCopyableFootprints, void, t12 *t, const uint8_t *d, uint32_t first, uint32_t n, uint64_t base, uint64_t *lay, uint32_t *rows, uint64_t *rsz, uint64_t *tot) { uint64_t off = base, end = base; uint32_t mips = RD32(d, 0) == 1 ? 1 : mips12(d), arr = RD32(d, 0) == 4 ? 1 : RD16(d, 28);
    for (uint32_t k = 0; k < n; k++) { uint32_t s = first + k, m = s % mips, plane = s / mips / (arr ? arr : 1); uint32_t w, h = 1, z = 1, bpp = 1, blk = 1, f = RD32(d, 32); if (RD32(d, 0) == 1) { w = RD64(d, 16); } else { w = mipd(RD64(d, 16), m); h = RD32(d, 0) == 2 ? 1 : mipd(RD32(d, 24), m); z = RD32(d, 0) == 4 ? mipd(RD16(d, 28), m) : 1; fmtinfo q = fi(f, 0); if (!q.bpp) q = fi(f, 1); bpp = q.bpp; blk = q.blk; if (planes12(d) == 2) { bpp = plane ? 1 : 4; f = plane ? 60 : 39; } }
        uint32_t bw = (w + blk - 1) / blk, bh = (h + blk - 1) / blk, row = bw * bpp, pit = (row + 255) & ~255u; off = (off + 511) & ~511ull; if (lay) { uint32_t *L = (uint32_t *)(lay + 4 * k); lay[4 * k] = off; L[2] = f; L[3] = bw * blk; L[4] = bh * blk; L[5] = z; L[6] = pit; } if (rows) rows[k] = bh; if (rsz) rsz[k] = row; end = off + (uint64_t)pit * (bh * z - 1) + row; off += (uint64_t)pit * bh * z; }
    if (tot) *tot = end - base; }
M(ID3D12Device8, GetCopyableFootprints1, void, t12 *t, const uint8_t *d, uint32_t first, uint32_t n, uint64_t base, uint64_t *lay, uint32_t *rows, uint64_t *rsz, uint64_t *tot) { w_ID3D12Device_GetCopyableFootprints(t, d, first, n, base, lay, rows, rsz, tot); }
M(ID3D12Resource, Map, uint32_t, t12 *t, uint32_t s, const void *r, void **p) { if (!t->buf) { if (p) *p = 0; return 0; } if (t->heap == 1) return E_INVALIDARG; if (p) *p = t->buf.contents; return 0; }
M(ID3D12Resource, Unmap, void, t12 *t, uint32_t s, const void *r) {}
M(ID3D12Resource, GetDesc, uint8_t *, t12 *t, uint8_t *r) { memcpy(r, t->desc, 56); return r; }
M(ID3D12Resource2, GetDesc1, uint8_t *, t12 *t, uint8_t *r) { memcpy(r, t->desc, 56); memset(r + 52, 0, 12); return r; }
M(ID3D12Resource, GetGPUVirtualAddress, uint64_t, t12 *t) { return t->va; }
M(ID3D12Resource, GetHeapProperties, uint32_t, t12 *t, uint32_t *h, uint32_t *f) { if (h) { uint32_t v[5] = {t->heap, 0, 0, 1, 1}; memcpy(h, v, 20); } if (f) *f = 0; return 0; }
/* CPU copies into or out of one subresource of a texture, through a staging buffer, finished before returning (the app orders them with its fences) */
/* Guest pitches are distances, not byte counts. There may be no padding after the last row.
   Keep the Metal buffer tightly packed even when copying a box from a much larger image. */
static void copyrows12(uint8_t *dst, uint64_t dstpitch, const uint8_t *src, uint64_t srcpitch, uint64_t bytes, uint64_t rows) {
    if (dstpitch == bytes && srcpitch == bytes) { memcpy(dst, src, bytes * rows); return; }
    for (uint64_t y = 0; y < rows; y++) memcpy(dst + y * dstpitch, src + y * srcpitch, bytes);
}
static uint32_t subres_here12(t12 *t, uint32_t s, const uint32_t *b, void *p, uint32_t rp, uint32_t dp, int wr) { @autoreleasepool {
    id<MTLTexture> x = t->tex;
    if (!x) return E_INVALIDARG;
    uint32_t mips = (uint32_t)x.mipmapLevelCount + t->skip, lv = s % mips, sl = s / mips, td = x.textureType == MTLTextureType3D;
    if (sl >= (td ? 1 : x.arrayLength)) return E_INVALIDARG;
    if (!level12(t, &lv)) return wr ? 0 : E_INVALIDARG;
    uint32_t W = mipd(x.width, lv), H = mipd(x.height, lv), Z = td ? mipd(x.depth, lv) : 1;
    uint32_t x0 = b ? b[0] : 0, y0 = b ? b[1] : 0, z0 = b ? b[2] : 0, x1 = b ? b[3] : W, y1 = b ? b[4] : H, z1 = b ? b[5] : Z;
    if (x1 <= x0 || y1 <= y0 || z1 <= z0) return 0;
    if (!p || x1 > W || y1 > H || z1 > Z) return E_INVALIDARG;
    fmtinfo f = fi(RD32(t->desc, 32), 0);
    uint32_t blk = f.blk ? f.blk : 1, bpp = f.bpp ? f.bpp : 4;
    uint64_t rows = (y1 - y0 + blk - 1) / blk, rb = (uint64_t)(x1 - x0 + blk - 1) / blk * bpp;
    uint64_t img = rb * rows, depth = z1 - z0;
    if (rp < rb || (depth > 1 && dp < (rows - 1) * rp + rb)) return E_INVALIDARG;
    id<MTLBuffer> g = [g_dev newBufferWithLength:img * depth options:MTLResourceStorageModeShared];
    if (!g) return 0x8007000eu;
    [g autorelease];
    uint8_t *stage = g.contents;
    if (wr) for (uint64_t z = 0; z < depth; z++)
        copyrows12(stage + z * img, rb, (const uint8_t *)p + z * dp, rp, rb, rows);
    id<MTLCommandBuffer> c = [g12q[0] commandBuffer];
    id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
    MTLOrigin o = {x0, y0, z0};
    MTLSize sz = {x1 - x0, y1 - y0, depth};
    if (wr) [e copyFromBuffer:g sourceOffset:0 sourceBytesPerRow:rb sourceBytesPerImage:img sourceSize:sz toTexture:x destinationSlice:sl destinationLevel:lv destinationOrigin:o];
    else [e copyFromTexture:x sourceSlice:sl sourceLevel:lv sourceOrigin:o sourceSize:sz toBuffer:g destinationOffset:0 destinationBytesPerRow:rb destinationBytesPerImage:img];
    [e endEncoding]; [c commit]; [c waitUntilCompleted];
    if (c.status != MTLCommandBufferStatusCompleted) return E_FAIL;
    if (!wr) for (uint64_t z = 0; z < depth; z++)
        copyrows12((uint8_t *)p + z * dp, rp, stage + z * img, rb, rb, rows);
    return 0;
} }
static uint32_t subres12(t12 *t, uint32_t s, const uint32_t *b, void *p, uint32_t rp, uint32_t dp, int wr) { use12(t->pk); before12(0); uint32_t e = subres_here12(t, s, b, p, rp, dp, wr); let12(t->pk); return e; }
M(ID3D12Resource, WriteToSubresource, uint32_t, t12 *t, uint32_t s, const uint32_t *b, const void *p, uint32_t r, uint32_t d) { return subres12(t, s, b, (void *)p, r, d, 1); }
M(ID3D12Resource, ReadFromSubresource, uint32_t, t12 *t, void *p, uint32_t r, uint32_t d, uint32_t s, const uint32_t *b) { return subres12(t, s, b, p, r, d, 0); }
M(ID3D12Resource1, GetProtectedResourceSession, uint32_t, t12 *t, const void *i, void **o) { *o = 0; return 0x887a0002u; }
/* ---- descriptors */
/* Where a descriptor of a heap that shaders see lies for the GPU. A program may ask for a million of them and fill few (Unreal does), so each finds
   out when it is first used: writing it into all of them took 80 MB. gpu is 0 until then, and SLOT_CPU in a heap that shaders do not see. */
#define SLOT_CPU ((uint64_t *)8)
static t12 **g12seen; static uint32_t g12nseen, g12cseen; static pthread_rwlock_t g12seenmu = PTHREAD_RWLOCK_INITIALIZER;
static void heap_seen(t12 *h, int is) { pthread_rwlock_wrlock(&g12seenmu); if (is) { if (g12nseen == g12cseen && !(g12seen = realloc(g12seen, sizeof *g12seen * (g12cseen = g12cseen ? 2 * g12cseen : 16)))) abort(); g12seen[g12nseen++] = h; }
    else for (uint32_t i = 0; i < g12nseen; i++) if (g12seen[i] == h) { g12seen[i] = g12seen[--g12nseen]; break; } pthread_rwlock_unlock(&g12seenmu); }
static uint64_t *place_slot(slot *s) { uint64_t *g = __atomic_load_n(&s->gpu, __ATOMIC_ACQUIRE), a = 0; if (g) return g; g = SLOT_CPU; pthread_rwlock_rdlock(&g12seenmu); for (uint32_t i = 0; i < g12nseen; i++) { t12 *h = g12seen[i]; if (s >= h->slots && s <= h->slots + h->nslots) { uint64_t k = s - h->slots; g = (uint64_t *)h->buf.contents + 3 * k; a = h->buf.gpuAddress + 24 * k; break; } }
    pthread_rwlock_unlock(&g12seenmu); s->gva = a; __atomic_store_n(&s->gpu, g, __ATOMIC_RELEASE); return g; }   /* threads that meet here write the same */
M(ID3D12Device, CreateDescriptorHeap, uint32_t, t12 *t, const uint32_t *d, const void *iid, t12 **out) { @autoreleasepool { t12 *o = mk12(T_DHEAP, "ID3D12DescriptorHeap", "ID3D12Object ID3D12DeviceChild ID3D12Pageable"); o->htype = d[0]; o->nslots = d[1]; o->hflags = d[2]; o->slots = calloc(d[1] + 1, sizeof(slot));
    if (d[0] < 2 && d[2] & 1) { o->buf = [g_dev newBufferWithLength:24 * (NSUInteger)(d[1] + 1) options:MTLResourceStorageModeShared | MTLResourceHazardTrackingModeUntracked]; memset(o->buf.contents, 0, o->buf.length); resident(o->buf, 1); heap_seen(o, 1); }
    *out = o; return 0; } }
M(ID3D12DescriptorHeap, GetDesc, uint32_t *, t12 *t, uint32_t *r) { uint32_t v[4] = {t->htype, t->nslots, t->hflags, 1}; memcpy(r, v, 16); return r; }
M(ID3D12DescriptorHeap, GetCPUDescriptorHandleForHeapStart, void *, t12 *t, slot **r) { *r = t->slots; return r; }
M(ID3D12DescriptorHeap, GetGPUDescriptorHandleForHeapStart, void *, t12 *t, slot **r) { *r = t->slots; return r; }
/* what of d3d12_park.h a descriptor that the GPU sees keeps in memory */
static uint32_t kept12(uint32_t i) { return i >> 31 ? part_of(i)->pk : i; }
static void setslot(slot *s, const slot *v) { uint64_t *g = place_slot(s); int seen = g != SLOT_CPU; uint32_t was = s->pk, is = v->pk; if (is >> 31 ? !part_known(is) : is >= g12npk) is = 0;   /* a table that is gone may hold anything */
    if (was != is) { if (is >> 31) use_part(is); if (seen) use12(kept12(is)); } memcpy(s->e, v->e, 24); memcpy(&s->tex, &v->tex, offsetof(slot, pk) - offsetof(slot, tex)); s->pk = is; if (seen) memcpy(g, v->e, 24); if (was != is) { if (seen) let12(kept12(was)); if (was >> 31) let_part(was); } }
/* a descriptor that was just made, with the use that bufview gave it */
static void newslot(slot *s, const slot *v) { setslot(s, v); if (v->pk >> 31) let_part(v->pk); }
static void cpslots(slot *d, const slot *s, uint32_t n) { for (uint32_t i = 0; i < n; i++) setslot(d + i, s + i); }
M(ID3D12Device, CopyDescriptorsSimple, void, t12 *t, uint32_t n, slot *d, const slot *s, uint32_t ty) { cpslots(d, s, n); }
M(ID3D12Device, CopyDescriptors, void, t12 *t, uint32_t nd, slot **ds, const uint32_t *dn, uint32_t ns, slot **ss, const uint32_t *sn, uint32_t ty) { uint32_t i = 0, j = 0, a = 0, b = 0; while (i < nd && j < ns) { uint32_t x = dn ? dn[i] : 1, y = sn ? sn[j] : 1, k = x - a < y - b ? x - a : y - b; cpslots(ds[i] + a, ss[j] + b, k); a += k; b += k; if (a == x) { i++; a = 0; } if (b == y) { j++; b = 0; } } }
static id<MTLTexture> view12(t12 *r, MTLPixelFormat pf, MTLTextureType ty, uint32_t m, uint32_t nm, uint32_t s, uint32_t ns, uint32_t sw) {
    if (pf == r->tex.pixelFormat && ty == r->tex.textureType && !m && nm == r->tex.mipmapLevelCount && !s && ns == r->tex.arrayLength && sw == 0x1688) return r->tex;
    uint64_t k[3] = {pf | (uint64_t)ty << 32, m | nm << 8 | (uint64_t)s << 16 | (uint64_t)ns << 40, sw}; NSData *key = [NSData dataWithBytes:k length:24]; pthread_mutex_lock(&r->mu); id<MTLTexture> v = r->views[key];
    if (!v) { if (!alike12(pf, r->tex.pixelFormat) && !(r->tex.usage & MTLTextureUsagePixelFormatView)) { static _Atomic int n; if (n++ < 40) fprintf(stderr, "d3d12: a texture of format %u is viewed in another one (Metal %lu, its own %lu, flags %u)\n", RD32(r->desc, 32), (unsigned long)pf, (unsigned long)r->tex.pixelFormat, RD32(r->desc, 48)); } if (sw == 0x1688) v = [r->tex newTextureViewWithPixelFormat:pf textureType:ty levels:NSMakeRange(m, nm) slices:NSMakeRange(s, ns)]; else { static const MTLTextureSwizzle W[8] = {MTLTextureSwizzleRed, MTLTextureSwizzleGreen, MTLTextureSwizzleBlue, MTLTextureSwizzleAlpha, MTLTextureSwizzleZero, MTLTextureSwizzleOne, 0, 0}; v = [r->tex newTextureViewWithPixelFormat:pf textureType:ty levels:NSMakeRange(m, nm) slices:NSMakeRange(s, ns) swizzle:MTLTextureSwizzleChannelsMake(W[sw & 7], W[sw >> 3 & 7], W[sw >> 6 & 7], W[sw >> 9 & 7])]; } if (v) { r->views[key] = v; [v release]; } else fprintf(stderr, "d3d12: view refused (format %lu of %lu, type %lu of %lu)\n", (unsigned long)pf, (unsigned long)r->tex.pixelFormat, (unsigned long)ty, (unsigned long)r->tex.textureType); }
    pthread_mutex_unlock(&r->mu); return v; }
/* Direct3D has the stencil in green, Metal in red (tview in d3d11.m): what each of the four channels that sw asks for is then */
static uint32_t stencil_sw(MTLPixelFormat pf, uint32_t sw) { if (pf != MTLPixelFormatX32_Stencil8) return sw; static const uint8_t is[8] = {4, 0, 4, 5, 4, 5, 4, 4}; uint32_t o = 0x1000; for (int i = 0; i < 12; i += 3) o |= (uint32_t)is[sw >> i & 7] << i; return o; }
static MTLPixelFormat vpf(t12 *r, uint32_t f) { MTLPixelFormat b = r->tex.pixelFormat; if (b == MTLPixelFormatDepth32Float_Stencil8) return f == 47 || f == 22 ? MTLPixelFormatX32_Stencil8 : b; if (b == MTLPixelFormatDepth32Float || b == MTLPixelFormatDepth16Unorm) return b; if (!f) return b; MTLPixelFormat p = fi(f, 0).pf; return p == MTLPixelFormatInvalid ? b : p; }
static void bufview(slot *v, t12 *r, uint64_t first, uint32_t n, uint32_t stride, uint32_t fmt, int raw, int uav) {
    uint32_t el = stride ? stride : raw ? 4 : fmt ? fi(fmt, 0).bpp : 4; if (!el) el = 4; uint64_t off = first * el, len = (uint64_t)n * el; if (off >= r->size) { off = 0; len = 0; } else if (off + len > r->size) len = r->size - off; v->e[0] = r->va + off; v->e[2] = len & 0xffffffff; v->res = r; v->pk = r->pk;
    if (fmt && !raw && !stride && len) { fmtinfo q = fi(fmt, 0); if (q.pf == MTLPixelFormatInvalid) return; uint64_t al = [g_dev minimumTextureBufferAlignmentForPixelFormat:q.pf]; if (al < 16) al = 16; uint64_t ao = off & ~(al - 1), pad = (off - ao) / el; uint64_t w = n + pad, mx = (r->size - ao) / el; if (w > mx) w = mx; if (w > (256u << 20)) w = 256u << 20;
        uint32_t part = part_view(r, ao, w, el, q.pf, uav); id<MTLTexture> tx = part ? part_of(part)->tex : nil; if (part) v->pk = part;
        if (tx) { MTLResourceID id_ = tx.gpuResourceID; memcpy(&v->e[1], &id_, 8); v->tex = tx; } v->e[2] |= (pad & 0xff) << 32 | 1ull << 63; } }
static void settex(slot *v, id<MTLTexture> tx, float clamp) { if (!tx) return; MTLResourceID id_ = tx.gpuResourceID; v->e[0] = 0; memcpy(&v->e[1], &id_, 8); uint32_t c; memcpy(&c, &clamp, 4); v->e[2] = c; v->tex = tx; }
M(ID3D12Device, CreateConstantBufferView, void, t12 *t, const uint64_t *d, slot *s) { slot v = {0}; if (d) { v.e[0] = d[0]; v.e[2] = (uint32_t)d[1]; v.pk = large_at(d[0]); } setslot(s, &v); }
M(ID3D12Device, CreateShaderResourceView, void, t12 *t, t12 *r, const uint8_t *d, slot *s) { @autoreleasepool { slot v = {0}; v.kind = 1; uint32_t dim = d ? RD32(d, 4) : 0, f = d ? RD32(d, 0) : 0;
    if (!r) { static const uint8_t nt[12] = {0, 9, 0, 1, 0, 1, 0, 1, 2, 3, 4, 9}; uint32_t k = nt[dim < 12 ? dim : 0]; if (k < 9) settex(&v, g12null[k], 0); setslot(s, &v); return; }
    if (r->buf) { if (d && dim == 1) bufview(&v, r, RD64(d, 16), RD32(d, 24), RD32(d, 28), f, RD32(d, 32) & 1, 0); else bufview(&v, r, 0, r->size / 4, 4, 0, 0, 0); newslot(s, &v); return; }
    uint32_t mips = r->tex.mipmapLevelCount + r->skip, arr = r->tex.arrayLength, m = 0, nm = mips, a = 0, na = arr; MTLTextureType ty = r->tex.textureType; float cl = 0; uint32_t sw = d ? RD32(d, 8) & 0xfff : 0x688; sw |= 0x1000;
    if (d) switch (dim) { case 2: case 4: m = RD32(d, 16); nm = RD32(d, 20); cl = *(float *)(d + (dim == 2 ? 24 : 28)); ty = MTLTextureType2D; na = 1; break; case 3: case 5: m = RD32(d, 16); nm = RD32(d, 20); a = RD32(d, 24); na = RD32(d, 28); cl = *(float *)(d + (dim == 3 ? 32 : 36)); ty = MTLTextureType2DArray; break; case 6: ty = MTLTextureType2DMultisample; nm = 1; na = 1; break; case 7: ty = MTLTextureType2DMultisampleArray; nm = 1; a = RD32(d, 16); na = RD32(d, 20); break;
        case 8: m = RD32(d, 16); nm = RD32(d, 20); cl = *(float *)(d + 24); na = 1; break; case 9: m = RD32(d, 16); nm = RD32(d, 20); cl = *(float *)(d + 24); ty = MTLTextureTypeCube; na = 6; break; case 10: m = RD32(d, 16); nm = RD32(d, 20); a = RD32(d, 24); na = RD32(d, 28) * 6; cl = *(float *)(d + 32); ty = MTLTextureTypeCubeArray; break; }
    if (nm == ~0u || m + nm > mips) nm = mips - m; if (r->skip) { uint32_t e = m + nm > r->skip ? m + nm - r->skip : 1; m = m > r->skip ? m - r->skip : 0; nm = e - m; cl = cl > r->skip ? cl - r->skip : 0; } if (ty != MTLTextureType3D && (na == ~0u || a + na > arr)) na = arr - a; v.res = r; v.pk = r->pk; MTLPixelFormat pf = vpf(r, f); settex(&v, view12(r, pf, ty, m, nm, a, na, stencil_sw(pf, sw)), cl); setslot(s, &v); } }
M(ID3D12Device, CreateUnorderedAccessView, void, t12 *t, t12 *r, t12 *ctr, const uint8_t *d, slot *s) { @autoreleasepool { slot v = {0}; v.kind = 2; uint32_t dim = d ? RD32(d, 4) : 0, f = d ? RD32(d, 0) : 0; v.fmt = f;
    if (!r) { if (dim >= 2 && dim < 9) settex(&v, g12null[dim == 8 ? 2 : dim == 3 || dim == 5 ? 1 : 0], 0); setslot(s, &v); return; }
    if (r->buf) { if (d) bufview(&v, r, RD64(d, 8), RD32(d, 16), RD32(d, 20), f, RD32(d, 32) & 1, 1); else bufview(&v, r, 0, r->buf.length / 4, 4, 0, 0, 1);
        if (ctr && ctr->buf) { slot c = {0}; uint64_t co = RD64(d, 24); bufview(&c, ctr, co / 4, 1, 0, 42, 0, 1); v.e[1] = c.e[1]; v.e[2] |= c.e[2] & (0xffull << 32); if (v.pk >> 31) let_part(v.pk); stays12(r); /* the descriptor has room for one number */ v.pk = c.pk; } v.count = v.e[2] & 0xffffffff; newslot(s, &v); return; }
    uint32_t m = 0, a = 0, na = r->tex.arrayLength; MTLTextureType ty = r->tex.textureType; if (d) { m = RD32(d, 8); if (dim == 2 || dim == 4) { ty = MTLTextureType2D; na = 1; } if (dim == 3 || dim == 5) { ty = MTLTextureType2DArray; a = RD32(d, 12); na = RD32(d, 16); if (na == ~0u) na = r->tex.arrayLength - a; } } if (ty == MTLTextureType3D) na = 1; v.res = r; v.pk = r->pk; v.level = m; v.slice = a; v.count = na; settex(&v, view12(r, vpf(r, f), ty, m, 1, a, na, 0x1688), 0); setslot(s, &v); } }
M(ID3D12Device, CreateRenderTargetView, void, t12 *t, t12 *r, const uint8_t *d, slot *s) { @autoreleasepool { slot v = {0}; v.kind = 3; if (!r || !r->tex) { v.fmt = d ? RD32(d, 0) : 0; setslot(s, &v); return; } uint32_t dim = d ? RD32(d, 4) : 0; v.fmt = d && RD32(d, 0) ? RD32(d, 0) : RD32(r->desc, 32); v.count = r->tex.textureType == MTLTextureType3D ? r->tex.depth : r->tex.arrayLength; if (d) switch (dim) { case 2: case 4: v.level = RD32(d, 8); v.count = 1; break; case 3: case 5: case 8: v.level = RD32(d, 8); v.slice = RD32(d, 12); v.count = RD32(d, 16); break; case 7: v.slice = RD32(d, 8); v.count = RD32(d, 12); break; }
    uint32_t mx = r->tex.textureType == MTLTextureType3D ? mipd(r->tex.depth, v.level) : r->tex.arrayLength; if (v.count == ~0u || v.slice + v.count > mx) v.count = mx - v.slice; v.res = r; v.tex = view12(r, vpf(r, v.fmt), r->tex.textureType, 0, r->tex.mipmapLevelCount, 0, r->tex.arrayLength, 0x1688); setslot(s, &v); } }
M(ID3D12Device, CreateDepthStencilView, void, t12 *t, t12 *r, const uint8_t *d, slot *s) { slot v = {0}; v.kind = 4; if (!r || !r->tex) { setslot(s, &v); return; } uint32_t dim = d ? RD32(d, 4) : 0; v.fmt = d && RD32(d, 0) ? RD32(d, 0) : RD32(r->desc, 32); v.count = r->tex.arrayLength; if (d) switch (dim) { case 1: case 3: v.level = RD32(d, 12); v.count = 1; break; case 2: case 4: v.level = RD32(d, 12); v.slice = RD32(d, 16); v.count = RD32(d, 20); break; case 6: v.slice = RD32(d, 12); v.count = RD32(d, 16); break; } if (v.count == ~0u) v.count = r->tex.arrayLength - v.slice; v.res = r; v.tex = r->tex; setslot(s, &v); }
M(ID3D12Device, CreateSampler, void, t12 *t, const uint32_t *d, slot *s) { @autoreleasepool { slot v = {0}; const float *f = (float *)d; id<MTLSamplerState> ss = samp12(d[0], d[1], d[2], d[3], d[5], d[6], f[7], f[10], f[11], f[12]); MTLResourceID id_ = ss.gpuResourceID; memcpy(v.e, &id_, 8); v.e[2] = d[4]; setslot(s, &v); } }
/* ---- fences and queues */
static void setcommit(void) { if (!g12set) return; pthread_mutex_lock(&g12mu); if (g12setdirty) { if (@available(macOS 15, *)) [g12set commit]; g12setdirty = 0; } pthread_mutex_unlock(&g12mu); }
#include "d3d12_queue.h"
static void set_event(void *h) { WINAPI64 int (*f)(void *) = w64_native_fn("kernel32.dll", "SetEvent"); if (f && h) f(h); }
static void fence_done(t12 *f, uint64_t v) { void *h[64]; int n = 0; pthread_mutex_lock(&f->mu); if (v > f->val) f->val = v; for (int i = 0; i < f->nwait;) if (f->wait[i].v <= f->val) { h[n++] = f->wait[i].h; f->wait[i] = f->wait[--f->nwait]; } else i++; pthread_cond_broadcast(&f->cv); pthread_mutex_unlock(&f->mu); for (int i = 0; i < n; i++) set_event(h[i]); }
M(ID3D12Device, CreateFence, uint32_t, t12 *t, uint64_t v, uint32_t fl, const void *iid, t12 **o) { t12 *f = mk12(T_FENCE, "ID3D12Fence1", "ID3D12Object ID3D12DeviceChild ID3D12Pageable ID3D12Fence"); f->val = f->given = v; f->ev = [g_dev newSharedEvent]; f->ev.signaledValue = v; pthread_cond_init(&f->cv, 0); *o = f; return 0; }
M(ID3D12Fence, GetCompletedValue, uint64_t, t12 *t) { if (g12nheld && ++g12asks > ASKS) asked12(t); return __atomic_load_n(&t->val, __ATOMIC_ACQUIRE); }
WINAPI64 uint32_t signal_cpu(t12 *f, uint64_t v) { pthread_mutex_lock(&g12qm); f->given = v; pthread_mutex_unlock(&g12qm); pthread_mutex_lock(&f->mu); f->val = v; pthread_mutex_unlock(&f->mu); f->ev.signaledValue = v; fence_done(f, v); return 0; }
W64ADDR(ID3D12Fence, Signal, signal_cpu)
M(ID3D12Fence1, GetCreationFlags, uint32_t, t12 *t) { return 0; }
M(ID3D12Fence, SetEventOnCompletion, uint32_t, t12 *f, uint64_t v, void *h) { if (f->val < v) { wanted12(f, v); asked12(f); } pthread_mutex_lock(&f->mu); if (f->val >= v) { pthread_mutex_unlock(&f->mu); set_event(h); return 0; } if (!h) { while (f->val < v) pthread_cond_wait(&f->cv, &f->mu); pthread_mutex_unlock(&f->mu); return 0; } if (f->nwait < 64) { f->wait[f->nwait].v = v; f->wait[f->nwait++].h = h; } else once12("too many waits on one fence"); pthread_mutex_unlock(&f->mu); return 0; }
WINAPI64 uint32_t w_ID3D12Device1_SetEventOnMultipleFenceCompletion(t12 *t, t12 **f, const uint64_t *v, uint32_t n, uint32_t fl, void *h) { if (fl & 1) { for (uint32_t i = 0; i < n; i++) w_ID3D12Fence_SetEventOnCompletion(f[i], v[i], h); return 0; } for (uint32_t i = 0; i + 1 < n; i++) w_ID3D12Fence_SetEventOnCompletion(f[i], v[i], 0); return n ? w_ID3D12Fence_SetEventOnCompletion(f[n - 1], v[n - 1], h) : 0; }
M(ID3D12Device, CreateCommandQueue, uint32_t, t12 *t, const uint32_t *d, const void *iid, t12 **o) { t12 *q = mk12(T_QUEUE, "ID3D12CommandQueue", "ID3D12Object ID3D12DeviceChild ID3D12Pageable"); memcpy(q->desc, d, 16); q->ltype = d[0]; *o = q; return 0; }
M(ID3D12Device9, CreateCommandQueue1, uint32_t, t12 *t, const uint32_t *d, const void *cr, const void *iid, t12 **o) { return w_ID3D12Device_CreateCommandQueue(t, d, iid, o); }
M(ID3D12CommandQueue, GetDesc, uint8_t *, t12 *q, uint8_t *r) { memcpy(r, q->desc, 16); return r; }
M(ID3D12CommandQueue, GetTimestampFrequency, uint32_t, t12 *q, uint64_t *f) { *f = 1000000000; return 0; }
M(ID3D12CommandQueue, GetClockCalibration, uint32_t, t12 *q, uint64_t *g, uint64_t *c) { *g = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); WINAPI64 int (*f)(uint64_t *) = w64_native_fn("kernel32.dll", "QueryPerformanceCounter"); if (f) f(c); else *c = *g; return 0; }
M(ID3D12CommandQueue, SetMarker, void, t12 *q, uint32_t m, const void *d, uint32_t n) {} M(ID3D12CommandQueue, BeginEvent, void, t12 *q, uint32_t m, const void *d, uint32_t n) {} M(ID3D12CommandQueue, EndEvent, void, t12 *q) {}
M(ID3D12CommandQueue, UpdateTileMappings, void, t12 *q) {} M(ID3D12CommandQueue, CopyTileMappings, void, t12 *q) {}
static int real12(t12 *l);
static void submit12(int k, id<MTLCommandBuffer> cb) { GPU_TIME(cb); [cb addCompletedHandler:^(id<MTLCommandBuffer> b) { if (b.status == MTLCommandBufferStatusError) { static int n; if (n++ < 12) fprintf(stderr, "d3d12: GPU error: %s\n", b.error.localizedDescription.UTF8String); } }]; keep_cb12(k, cb); }
M(ID3D12CommandQueue, ExecuteCommandLists, void, t12 *q, uint32_t n, t12 **l) { @autoreleasepool { double at = secs_now(); int k = qidx(q->ltype); press12(); before12(k); pthread_mutex_lock(&g12qm); if (k != 2) hand_others12(k); waits_in12(k); for (uint32_t i = 0; i < n; i++) { if (l[i]->L->noting && (g12rec || g12gpt)) real12(l[i]); if (l[i]->L->noting) { lst *L = l[i]->L; g_did.uploads += L->nup; g_did.bytes += L->upb; run_row(L->row, L->nrow); L->nrow = L->noting = 0; if (g12row.cb) ran12(L, g12row.cb); continue; } if (!l[i]->cb) { once12("a command list was run twice"); continue; } endl(l[i]); { lst *L = l[i]->L; g_did.draws += L->ndraw + L->ndisp; g_did.passes += L->npass; g_did.uploads += L->nup; g_did.bytes += L->upb; } if (g12gpt && g12frame == g12gpt) { lst *L = l[i]->L; char *nm = strdup(L->lab); uint32_t nd = L->ndraw, nc = L->ndisp; long fr = g12frame; [l[i]->cb addCompletedHandler:^(id<MTLCommandBuffer> b) { fprintf(stderr, "gputime %ld %.3f ms %u draws %u dispatches %s\n", fr, (b.GPUEndTime - b.GPUStartTime) * 1e3, nd, nc, nm); free(nm); }]; } rec12_ran(l[i]); ran12(l[i]->L, l[i]->cb); submit12(k, l[i]->cb); [l[i]->cb release]; l[i]->cb = nil; } if (k != 2) hand_over12(); pthread_mutex_unlock(&g12qm); t_encoding += secs_now() - at; } }
M(ID3D12CommandQueue, Signal, uint32_t, t12 *q, t12 *f, uint64_t v) { @autoreleasepool { int k = qidx(q->ltype); pthread_mutex_lock(&g12qm); waits_in12(k); f->given = v; if (k != 2 || !signal_row(f, v)) { if (k == 2) close_row(); int n = g12held[k].n; id<MTLCommandBuffer> cb = n ? g12held[k].cb[n - 1] : [g12q[k] commandBuffer]; t_addref(f); signal_in12(cb, f, v); if (!n) keep_cb12(k, cb); } if (f->asked > f->val) hand_over12(); pthread_mutex_unlock(&g12qm); return 0; } }
M(ID3D12CommandQueue, Wait, uint32_t, t12 *q, t12 *f, uint64_t v) { @autoreleasepool { pthread_mutex_lock(&g12qm); wait_on12(qidx(q->ltype), f, v); pthread_mutex_unlock(&g12qm); return 0; } }
/* ---- pipelines */
static __thread uint64_t g12fold; static __thread const void *g12gs; static __thread uint64_t g12gsn; /* a geometry shader folded into the vertex shader at build (tools/gsmerge.py) */
static __thread int g12x; static __thread char g12xt[4096]; static __thread uint64_t g12any; /* stages merged into one vertex shader (tools/stagemerge.py) */
static void keep12(const char *dir, const void *c, uint64_t n) { char p[1200]; FILE *f; snprintf(p, 1200, "%s/%016llx.dxc", dir, fnv(c, n)); if (access(p, F_OK) && (f = fopen(p, "wb"))) { fwrite(c, 1, n, f); fclose(f); } }
/* A URL-backed library can keep a descriptor for as long as its function
   lives. Thousands of stages share the process's file limit with the game.
   Give Metal an owned copy and close each file before opening the next. */
static NSDictionary *load12(NSString *b, id<MTLFunction> *fn) {
    NSError *error = nil;
    NSData *code = [[NSData alloc] initWithContentsOfFile:[b stringByAppendingPathExtension:@"metallib"] options:0 error:&error];
    if (!code && [error.domain isEqualToString:NSCocoaErrorDomain] && error.code == NSFileReadNoSuchFileError) return nil;
    id<MTLLibrary> lib = nil;
    if (code.length) {
        dispatch_data_t data = dispatch_data_create(code.bytes, code.length, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
        if (data) {
            lib = [g_dev newLibraryWithData:data error:&error];
            dispatch_release(data);
        }
    }
    [code release];
    NSData *json = lib ? [NSData dataWithContentsOfFile:[b stringByAppendingPathExtension:@"json"] options:0 error:&error] : nil;
    NSDictionary *info = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:&error] : nil;
    NSString *entry = [info isKindOfClass:NSDictionary.class] ? info[@"EntryPoint"] : nil;
    id<MTLFunction> function = nil;
    if ([entry isKindOfClass:NSString.class]) {
        function = [lib newFunctionWithName:entry];
        if (!function && lib.functionNames.count) function = [lib newFunctionWithName:lib.functionNames[0]];
    }
    [lib release];
    if (!function) {
        static _Atomic unsigned failures;
        if (failures++ < 20) fprintf(stderr, "d3d12: cannot load %s: %s\n", b.lastPathComponent.UTF8String,
                                    error.localizedDescription.UTF8String ?: "invalid library or entry point");
        return nil;
    }
    *fn = function;
    return info;
}
#include "d3d12_convert.h"
#include "d3d12_own.h"
#include "d3d12_made.h"
#include "d3d12_record.h"
static NSDictionary *lib12(const char *k, const void *code, uint64_t n, t12 *rs, int emu, id<MTLFunction> *fn, struct own12 **map) { /* converted function and what the converter said about it */
    uint64_t h0 = fnv(code, n), h = g12fold ? g12fold : h0; char nm[96]; snprintf(nm, 96, "%s_%016llx_%016llx%s", k, h, rs->hash, emu ? "_g" : ""); NSString *N = [NSString stringWithUTF8String:nm];
    NSDictionary *r0 = load12([g12sc stringByAppendingPathComponent:N], fn); if (r0) return r0;
    const char *dir = getenv("W64_LEARN_DIR"); NSString *lo = dir ? [[NSString stringWithUTF8String:dir] stringByAppendingPathComponent:@LIVE12] : nil;
    if (lo && (r0 = load12([lo stringByAppendingPathComponent:N], fn))) return r0;   /* converted on an earlier run */
    /* The file scan converts a self-contained stage once, with its own root. */
    if (!g12fold && !emu && h0 != rs->hash && rs_same(code, n, rs->blob, rs->blobn)) {
        NSString *own = [NSString stringWithFormat:@"%s_%016llx_%016llx", k, h0, h0];
        if ((r0 = load12([g12sc stringByAppendingPathComponent:own], fn))) return r0;
    }
    /* From the game's files, with a layout of its own (d3d12_own.h) */
    if (map && !g12fold && !g12x && !emu && (r0 = own_load(k, h0, rs, fn, map))) return [r0 autorelease];
    /* A folded vertex shader is optional. Report a miss only if the general
       merged form also fails, but record both choices for the converter. */
    if (dir && g12fold && !g12x) { char p[1200]; FILE *f; uint64_t gh = fnv(g12gs, g12gsn); snprintf(p, 1200, "%s/%016llx.dxc", dir, gh); if (access(p, F_OK) && (f = fopen(p, "wb"))) { fwrite(g12gs, 1, g12gsn, f); fclose(f); } snprintf(p, 1200, "%s/%016llx_%016llx_%016llx_%016llx.reqm", dir, h, h0, gh, rs->hash); if ((f = fopen(p, "wb"))) fclose(f); }
    if (dir) { char p[1200]; FILE *f; snprintf(p, 1200, "%s/%016llx.dxc", dir, h0); if (access(p, F_OK) && (f = fopen(p, "wb"))) { fwrite(code, 1, n, f); fclose(f); } snprintf(p, 1200, "%s/%016llx.rts", dir, rs->hash); if (access(p, F_OK) && (f = fopen(p, "wb"))) { fwrite(rs->blob, 1, rs->blobn, f); fclose(f); } if (!g12fold || g12x) { if (g12x) snprintf(p, 1200, "%s/%016llx_%016llx.reqx", dir, g12fold, rs->hash); else snprintf(p, 1200, "%s/%s_%016llx_%016llx.%s", dir, k, h, rs->hash, emu ? "reqg" : "req"); if ((f = fopen(p, "wb"))) { if (g12x) fputs(g12xt, f); fclose(f); } } }
    /* The request above lets the next build make these stages for this vertex layout. Until then, the ones for any layout do. */
    if (g12x && g12any && map) { if ((r0 = own_pair(g12any, rs, fn, map))) { g12fold = g12any; return r0; } }
    else if (g12x && g12any) { NSString *a = [NSString stringWithFormat:@"vx_%016llx_%016llx", g12any, rs->hash]; if ((r0 = load12([g12sc stringByAppendingPathComponent:a], fn))) { g12fold = g12any; return r0; } }
#if DAISY_MAKE12
    if (map && !g12fold && !g12x && !emu && make12_first() && (r0 = made12(k, code, n, h0, rs, fn, map))) return [r0 autorelease];
#endif
    if (dir && !g12fold && !g12x && conv12_now(dir, k, h0, rs->hash, emu, older12(code, n)) && (r0 = load12([lo stringByAppendingPathComponent:N], fn))) return r0;
#if DAISY_MAKE12
    if (map && !g12fold && !g12x && !emu && !make12_first() && (r0 = made12(k, code, n, h0, rs, fn, map))) return [r0 autorelease];
#endif
    if (!g12fold || g12x) { missing12(nm, code, n, g12x ? g12xt : ""); if (!g12x) none_ready12(); }
    return nil; }
typedef struct { t12 *rs; const void *c[8]; uint64_t n[8]; const uint32_t *blend; uint32_t mask; const uint32_t *rast, *ds; const uint8_t *il; uint32_t nil_, topo, nrt; const uint32_t *fmts; uint32_t dsv, samples; const uint32_t *so; int gsmesh; } pdesc; /* VS PS DS HS GS CS */
#include "d3d12_pipes.h"
#include "d3d12_order.h"
static id<MTLRenderPipelineState> vmake12(struct pso12 *p, const uint32_t *stride) { MTLRenderPipelineDescriptor *d = [[p->rd copy] autorelease];
    if (p->nel) { MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor]; for (int i = 0; i < p->nel; i++) { int b = 6 + p->el[i].slot; v.attributes[p->el[i].attr].format = vf(p->el[i].fmt); v.attributes[p->el[i].attr].offset = p->el[i].off; v.attributes[p->el[i].attr].bufferIndex = b; uint32_t st = stride[p->el[i].slot]; if (!st) { v.layouts[b].stepFunction = MTLVertexStepFunctionConstant; v.layouts[b].stepRate = 0; v.layouts[b].stride = (p->el[i].off + fsize(p->el[i].fmt) + 3) & ~3u; for (int q = 0; q < p->nel; q++) if (p->el[q].slot == p->el[i].slot) { uint32_t e = (p->el[q].off + fsize(p->el[q].fmt) + 3) & ~3u; if (e > v.layouts[b].stride) v.layouts[b].stride = e; } } else { v.layouts[b].stride = st; v.layouts[b].stepFunction = p->el[i].cls ? (p->el[i].step ? MTLVertexStepFunctionPerInstance : MTLVertexStepFunctionConstant) : MTLVertexStepFunctionPerVertex; v.layouts[b].stepRate = p->el[i].cls && !p->el[i].step ? 0 : p->el[i].cls ? p->el[i].step : 1; } } d.vertexDescriptor = v; }
    NSError *e = nil; id<MTLRenderPipelineState> r = [g_dev newRenderPipelineStateWithDescriptor:d error:&e]; if (!r) { static _Atomic int n; if (n++ < 20) fprintf(stderr, "d3d12: pipeline %s: %s\n", p->nm, e.localizedDescription.UTF8String); } return r; }
/* stand-ins for a geometry shader that passes each point, line or triangle on: the vertex shader then reads its own vertices
   (tools/gsmerge.py passgs writes it at build), for indirect commands that change vertex or index buffers */
static const char pass12[4][8] = {"", "daisyp1", "daisyp2", "daisyp3"};
static int ispass12(const void *c) { for (int i = 1; i < 4; i++) if (c == (const void *)pass12[i]) return i; return 0; }
/* The same stages as a mesh shader, made beside the vertex shader by tools/gsmerge.py: that one runs all stages again for each corner
   it draws. This one runs them once per input primitive, and it hands on only what the geometry shader emitted. For tessellation an
   amplification shader comes first. It runs the vertex and hull shaders once per patch, and the mesh shader makes the points that the
   patch's factors ask for (tools/tessellate.hlsl). */
static NSDictionary *form11(const pdesc *d, struct pso12 *p, uint64_t h, MTLFunctionType type, id<MTLFunction> *f, int n[3]) {     /* one of these shaders, if it takes what the vertex shader takes */
    const char *dir = getenv("W64_LEARN_DIR"); NSString *N = [NSString stringWithFormat:@"vx_%016llx_%016llx", h, d->rs->hash]; NSMutableArray *at = [NSMutableArray array];
    if (p->own[OWN_VS]) [at addObject:[g12sc stringByAppendingFormat:@"/own_%016llx", h]]; else { [at addObject:[g12sc stringByAppendingPathComponent:N]]; if (dir) [at addObject:[[[NSString stringWithUTF8String:dir] stringByAppendingPathComponent:@"out"] stringByAppendingPathComponent:N]]; }
    for (NSString *b in at) { *f = nil; NSDictionary *rv = load12(b, f); if (!rv || !*f) continue;
        int np = 0, off = -1; n[0] = n[1] = n[2] = 0; NSArray *l = [[NSString stringWithContentsOfFile:[b stringByAppendingString:@".pull"] encoding:4 error:nil] componentsSeparatedByString:@"\n"]; if (l.count > 1) { np = [l[0] intValue]; sscanf([l[1] UTF8String], "%d %d %d", n, n + 1, n + 2); }
        for (NSDictionary *x in rv[@"TopLevelArgumentBuffer"]) if ([x[@"Space"] intValue] == 2000) off = [x[@"EltOffset"] intValue] - 8 * [x[@"Slot"] intValue];
        if ((*f).functionType == type && np == p->np && off == p->voff && n[0] >= 1 && n[1] >= 1 && n[2] >= 0) return rv;
        fprintf(stderr, "d3d12: mesh form of merged stages %016llx does not fit\n", h); [*f release]; *f = nil; }
    return nil; }
static void mesh11(const pdesc *d, struct pso12 *p, uint64_t h) {
    if (!meshes12()) return; int n[3], m[3]; id<MTLFunction> ms, as = nil; if (!form11(d, p, h ^ 0x6d65736873686472ull, MTLFunctionTypeMesh, &ms, n)) return;
    if (n[2] && !form11(d, p, h ^ 0x616d706c69667921ull, MTLFunctionTypeObject, &as, m)) { [ms release]; return; }
    p->ms = ms; p->as = as; p->tg[0] = n[0]; p->inst = n[1]; p->tile = n[2] ? n[2] : n[0]; }
static int meshpso(struct pso12 *p, MTLRenderPipelineDescriptor *r) {
    MTLMeshRenderPipelineDescriptor *m = [[MTLMeshRenderPipelineDescriptor new] autorelease]; m.meshFunction = p->ms; m.objectFunction = p->as; if (p->as) m.maxTotalThreadgroupsPerMeshGrid = 1024; m.fragmentFunction = p->ps;
    if (!p->ps) { static id<MTLFunction> none; if (!none) none = [[g_dev newLibraryWithSource:@"fragment void none() {}" options:nil error:nil] newFunctionWithName:@"none"]; m.fragmentFunction = none; }   /* depth alone: a mesh pipeline must have one */
    m.rasterSampleCount = r.rasterSampleCount; m.alphaToCoverageEnabled = r.alphaToCoverageEnabled;
    for (int i = 0; i < 8; i++) m.colorAttachments[i] = r.colorAttachments[i]; m.depthAttachmentPixelFormat = r.depthAttachmentPixelFormat; m.stencilAttachmentPixelFormat = r.stencilAttachmentPixelFormat;
    NSError *e = nil; p->rps = [g_dev newRenderPipelineStateWithMeshDescriptor:m options:0 reflection:nil error:&e]; if (!p->rps) fprintf(stderr, "d3d12: merged stages as a mesh pipeline, %s: %s\n", p->nm, e.localizedDescription.UTF8String); return p->rps != nil; }
/* A vertex format as merged stages for any layout read it: bits | kind << 8 | components << 16 | BGRA << 24, the kinds of
   tools/stagemerge.py KIND (0 unsigned, 1 signed, 2 float, 3 unsigned and 4 signed fractions). 0: none of them. */
static uint32_t form12(uint32_t f) {
    static const uint8_t F[][4] = {{2, 32, 2, 4}, {3, 32, 0, 4}, {4, 32, 0, 4}, {6, 32, 2, 3}, {7, 32, 0, 3}, {8, 32, 0, 3}, {16, 32, 2, 2}, {17, 32, 0, 2}, {18, 32, 0, 2}, {41, 32, 2, 1}, {42, 32, 0, 1}, {43, 32, 0, 1},
        {10, 16, 2, 4}, {11, 16, 3, 4}, {12, 16, 0, 4}, {13, 16, 4, 4}, {14, 16, 1, 4}, {34, 16, 2, 2}, {35, 16, 3, 2}, {36, 16, 0, 2}, {37, 16, 4, 2}, {38, 16, 1, 2}, {54, 16, 2, 1}, {56, 16, 3, 1}, {57, 16, 0, 1}, {58, 16, 4, 1}, {59, 16, 1, 1},
        {28, 8, 3, 4}, {30, 8, 0, 4}, {31, 8, 4, 4}, {32, 8, 1, 4}, {87, 8, 3, 4}, {49, 8, 3, 2}, {50, 8, 0, 2}, {51, 8, 4, 2}, {52, 8, 1, 2}, {61, 8, 3, 1}, {62, 8, 0, 1}, {63, 8, 4, 1}, {64, 8, 1, 1}, {24, 10, 3, 4}, {25, 10, 0, 4}};
    for (size_t i = 0; i < sizeof F / sizeof *F; i++) if (F[i][0] == f) return F[i][1] | F[i][2] << 8 | F[i][3] << 16 | (f == 87) << 24;
    return 0; }
/* the vertex inputs that such stages name in their description ("* NAME index"), found in the layout of this pipeline */
static int inputs12(const pdesc *d, struct pso12 *p, NSArray *lines) { int k = 0;
    for (NSString *l in lines) { char nm[65]; uint32_t ix, run[32] = {0}; if (![l hasPrefix:@"* "]) continue; if (k >= 32 || sscanf(l.UTF8String, "* %64s %u", nm, &ix) != 2) return 0;
        p->in[k].slot = 0; p->in[k].off = p->in[k].step = 0; p->in[k].form = 32;   /* not in the layout: no components, so the shader takes 0, 0, 0, 1 */
        for (uint32_t i = 0; i < d->nil_; i++) { const uint8_t *e = d->il + 32 * i; uint32_t sl = RD32(e, 16) & 31, off = RD32(e, 20), fm = RD32(e, 12); if (off == ~0u) off = (run[sl] + 3) & ~3u; run[sl] = off + fsize(fm);
            if (RD32(e, 8) != ix || strcasecmp(*(char **)e, nm)) continue; if (!(p->in[k].form = form12(fm))) { fprintf(stderr, "d3d11: merged stages: vertex format %u not handled\n", fm); return 0; }
            p->in[k].slot = sl; p->in[k].off = off; p->in[k].step = RD32(e, 24) ? RD32(e, 28) ? RD32(e, 28) : ~0u : 0; break; }
        k++; }
    return k == p->np - 2; }
static NSDictionary *merged12(const pdesc *d, struct pso12 *p) { /* geometry or tessellation stages, as one vertex shader that reads its own vertices */
    char gh[20] = "-", hh[20] = "-", dh[20] = "-"; if (d->c[4]) { if (ispass12(d->c[4])) snprintf(gh, 20, "p%d", ispass12(d->c[4])); else snprintf(gh, 20, "%016llx", fnv(d->c[4], d->n[4])); } if (d->c[3]) snprintf(hh, 20, "%016llx", fnv(d->c[3], d->n[3])); if (d->c[2]) snprintf(dh, 20, "%016llx", fnv(d->c[2], d->n[2]));
    if (d->c[3] && (d->c[4] || !d->c[2])) { once12("tessellation together with a geometry shader"); return nil; }
    int w = snprintf(g12xt, sizeof g12xt, "%016llx %s %s %s 0\n", fnv(d->c[0], d->n[0]), gh, hh, dh); char any[128]; g12any = fnv(any, snprintf(any, sizeof any, "%.*s*\n", w, g12xt));   /* tools/geometry.py names it the same way */ uint32_t run[32] = {0};
    for (uint32_t i = 0; i < d->nil_ && w < 3900; i++) { const uint8_t *e = d->il + 32 * i; uint32_t sl = RD32(e, 16) & 31, off = RD32(e, 20), fm = RD32(e, 12); if (off == ~0u) off = (run[sl] + 3) & ~3u; run[sl] = off + fsize(fm); w += snprintf(g12xt + w, sizeof g12xt - w, "%.64s %u %u %u %u %u %u\n", *(char **)e, RD32(e, 8), fm, sl, off, RD32(e, 24), RD32(e, 28)); if (sl > 15) { once12("merged stages: vertex buffer slot above 15"); return nil; } }
    const char *dir = getenv("W64_LEARN_DIR"); if (dir) for (int i = 2; i < 5; i++) if (d->c[i] && !ispass12(d->c[i])) keep12(dir, d->c[i], d->n[i]);
    g12fold = fnv(g12xt, w); g12x = 1; NSDictionary *rv = lib12("vx", d->c[0], d->n[0], d->rs, 0, &p->vs, d->gsmesh ? 0 : &p->own[OWN_VS]);   /* a Direct3D 11 draw always has the same root signature */ uint64_t h = g12fold; p->any = g12any && h == g12any; g12any = 0; g12fold = 0; g12x = 0; if (!p->vs) return nil;
    NSString *t = [NSString stringWithContentsOfFile:p->own[OWN_VS] ? [g12sc stringByAppendingFormat:@"/own_%016llx.pull", h] : [g12sc stringByAppendingFormat:@"%svx_%016llx_%016llx.pull", [g12sc hasSuffix:@"/"] ? "" : "/", h, d->rs->hash] encoding:4 error:nil]; NSArray *l = [t componentsSeparatedByString:@"\n"], *a = [l.firstObject componentsSeparatedByString:@" "];
    int ok = a.count >= 4; if (ok) { p->np = [a[0] intValue]; p->nv = [a[1] intValue]; p->vpp = [a[2] intValue]; p->vout = [a[3] intValue]; ok = p->np >= 2 && p->np <= (p->any ? 34 : 18) && (int)a.count == 2 + p->np && p->nv > 0; if (ok && p->any) ok = inputs12(d, p, l); else if (ok) for (int i = 0; i < p->np - 2; i++) p->vsl[i] = [a[4 + i] intValue] & 15; }
    p->voff = -1; for (NSDictionary *x in rv[@"TopLevelArgumentBuffer"]) if ([x[@"Space"] intValue] == 2000) p->voff = [x[@"EltOffset"] intValue] - 8 * [x[@"Slot"] intValue];
    if (!ok || p->voff < 0 || p->voff > 768) { fprintf(stderr, "d3d12: merged stages %016llx: no vertex description\n", h); [p->vs release]; p->vs = nil; return nil; } p->vx = 1; mesh11(d, p, h); return rv; }
static const char *dual12(const pdesc *d) { const uint32_t *b = d->blend ? d->blend + 2 : 0; if (b && b[0]) for (int i = 2; i < 7; i++) if (i != 4 && b[i] >= 16 && b[i] <= 19) return "pd"; return "ps"; }
static pdesc *pdcopy(const pdesc *d) { pdesc *c = calloc(1, sizeof *c); *c = *d; for (int i = 0; i < 8; i++) if (d->c[i] && !ispass12(d->c[i])) c->c[i] = memcpy(malloc(d->n[i]), d->c[i], d->n[i]); static const uint32_t z[64]; c->so = z;
    if (d->blend) c->blend = memcpy(malloc(328), d->blend, 328); if (d->rast) c->rast = memcpy(malloc(44), d->rast, 44); if (d->ds) c->ds = memcpy(malloc(52), d->ds, 52); if (d->fmts) c->fmts = memcpy(malloc(32), d->fmts, 32);
    if (d->nil_) { uint8_t *il = malloc(32 * (size_t)d->nil_); memcpy(il, d->il, 32 * (size_t)d->nil_); for (uint32_t i = 0; i < d->nil_; i++) { char *n = strdup(*(char **)(il + 32 * i)); memcpy(il + 32 * i, &n, 8); } c->il = il; } return c; }
static void pdfree(void *v) { pdesc *c = v; if (!c) return; for (int i = 0; i < 8; i++) if (!ispass12(c->c[i])) free((void *)c->c[i]); free((void *)c->blend); free((void *)c->rast); free((void *)c->ds); free((void *)c->fmts); for (uint32_t i = 0; i < c->nil_; i++) free(*(char **)(c->il + 32 * i)); if (c->nil_) free((void *)c->il); free(c); }
/* color targets, blending, depth and stencil of a pipeline description (render and mesh pipelines alike) */
static void att12(const pdesc *d, MTLRenderPipelineDescriptor *r, struct pso12 *p) {
    for (uint32_t i = 0; i < d->nrt && i < 8; i++) { if (!d->fmts[i]) continue; MTLRenderPipelineColorAttachmentDescriptor *a = r.colorAttachments[i]; a.pixelFormat = fi(d->fmts[i], 0).pf; const uint32_t *b = d->blend ? d->blend + 2 + 10 * (d->blend[1] ? i : 0) : 0; if (!b) continue; uint32_t wm = b[9] & 0xff; a.writeMask = (wm & 1 ? MTLColorWriteMaskRed : 0) | (wm & 2 ? MTLColorWriteMaskGreen : 0) | (wm & 4 ? MTLColorWriteMaskBlue : 0) | (wm & 8 ? MTLColorWriteMaskAlpha : 0);
        if (b[0]) { static const uint8_t B[20] = {0, MTLBlendFactorZero, MTLBlendFactorOne, MTLBlendFactorSourceColor, MTLBlendFactorOneMinusSourceColor, MTLBlendFactorSourceAlpha, MTLBlendFactorOneMinusSourceAlpha, MTLBlendFactorDestinationAlpha, MTLBlendFactorOneMinusDestinationAlpha, MTLBlendFactorDestinationColor, MTLBlendFactorOneMinusDestinationColor, MTLBlendFactorSourceAlphaSaturated, 0, 0, MTLBlendFactorBlendColor, MTLBlendFactorOneMinusBlendColor, MTLBlendFactorSource1Color, MTLBlendFactorOneMinusSource1Color, MTLBlendFactorSource1Alpha, MTLBlendFactorOneMinusSource1Alpha}; static const uint8_t O[6] = {0, MTLBlendOperationAdd, MTLBlendOperationSubtract, MTLBlendOperationReverseSubtract, MTLBlendOperationMin, MTLBlendOperationMax};
            a.blendingEnabled = YES; a.sourceRGBBlendFactor = B[b[2] % 20]; a.destinationRGBBlendFactor = B[b[3] % 20]; a.rgbBlendOperation = O[b[4] % 6]; a.sourceAlphaBlendFactor = B[b[5] % 20]; a.destinationAlphaBlendFactor = B[b[6] % 20]; a.alphaBlendOperation = O[b[7] % 6]; } }
    if (!d->dsv && makes_depth(d->c[1], d->n[1])) { p->deep = 1; r.depthAttachmentPixelFormat = r.stencilAttachmentPixelFormat = MTLPixelFormatDepth32Float_Stencil8; }     /* d3d12_clear.h */
    if (d->dsv) { fmtinfo z = fi(d->dsv, 1); if (z.aspect & 1) r.depthAttachmentPixelFormat = z.pf; if (z.aspect & 2) r.stencilAttachmentPixelFormat = z.pf; }
    if (d->ds) { const uint8_t *s = (const uint8_t *)d->ds; MTLDepthStencilDescriptor *q = [[MTLDepthStencilDescriptor new] autorelease]; if (d->ds[0] && d->dsv) { q.depthCompareFunction = (MTLCompareFunction)(d->ds[2] ? d->ds[2] - 1 : 7); q.depthWriteEnabled = d->ds[1] != 0; }
        if (d->ds[3] && d->dsv) { static const uint8_t SO[9] = {0, MTLStencilOperationKeep, MTLStencilOperationZero, MTLStencilOperationReplace, MTLStencilOperationIncrementClamp, MTLStencilOperationDecrementClamp, MTLStencilOperationInvert, MTLStencilOperationIncrementWrap, MTLStencilOperationDecrementWrap}; for (int k = 0; k < 2; k++) { const uint32_t *f = d->ds + 5 + 4 * k; MTLStencilDescriptor *x = [[MTLStencilDescriptor new] autorelease]; x.readMask = s[16]; x.writeMask = s[17]; x.stencilFailureOperation = SO[f[0] % 9]; x.depthFailureOperation = SO[f[1] % 9]; x.depthStencilPassOperation = SO[f[2] % 9]; x.stencilCompareFunction = (MTLCompareFunction)(f[3] ? f[3] - 1 : 7); if (k) q.backFaceStencil = x; else q.frontFaceStencil = x; } } p->dss = [g_dev newDepthStencilStateWithDescriptor:q]; }
}
/* a pipeline object before anything is made: what a draw has to know while it is not ready is already in it */
static t12 *new12(const pdesc *d) { t12 *o = mk12(T_PSO, "ID3D12PipelineState", "ID3D12Object ID3D12DeviceChild ID3D12Pageable"); struct pso12 *p = o->P = calloc(1, sizeof *p); p->hold = 1; p->rs = d->rs; t_addref(d->rs); p->compute = d->c[5] != 0; p->mesh = d->c[6] || d->c[7];
    p->tested = d->ds && d->dsv && d->ds[0] && d->ds[2] && d->ds[2] != 8; /* 8: a depth test that always passes */ for (int i = 0; i < 8; i++) if (i != 5 && d->c[i] && !ispass12(d->c[i])) p->writes |= writes12(d->c[i], d->n[i]); for (int i = 0; i < 8; i++) if (i != 1 && i != 5 && d->c[i]) p->early |= ispass12(d->c[i]) || reads_early(d->c[i], d->n[i]); if (p->mesh) p->early = 1; p->over = over12(d); p->fed = d->nil_ != 0; return o; }
/* what tells one pipeline from another across launches */
static uint64_t key12(const pdesc *d, const struct pso12 *p) { uint64_t h = fnv(p->nm, strlen(p->nm)); h = h * 31 ^ fnv(p->el, sizeof *p->el * p->nel); if (d->fmts) h = h * 31 ^ fnv(d->fmts, 32); if (d->blend) h = h * 31 ^ fnv(d->blend, 328); uint32_t w[4] = {d->nrt, d->dsv, d->samples, d->topo}; h = h * 31 ^ fnv(w, 16); return h ? h : 1; }
static void gfx12(t12 *o, const pdesc *d) { @autoreleasepool { struct pso12 *p = o->P; p->topo = d->topo; memcpy(p->rast, d->rast, 44); snprintf(p->nm, 160, "vs_%016llx ps_%016llx rs_%016llx", d->c[0] ? fnv(d->c[0], d->n[0]) : 0, d->c[1] ? fnv(d->c[1], d->n[1]) : 0, d->rs->hash);
    int emu = d->c[3] != 0; NSDictionary *rv; static pthread_mutex_t fm = PTHREAD_MUTEX_INITIALIZER; int one = emu || d->c[4]; /* merged stages, one at a time */ if (one) pthread_mutex_lock(&fm); int pz = d->c[4] ? ispass12(d->c[4]) : 0; if (d->c[4] && d->n[4] && !emu && d->c[0] && !pz) { g12gs = d->c[4]; g12gsn = d->n[4]; g12fold = fnv(d->c[0], d->n[0]) * 31 ^ fnv(g12gs, g12gsn); } rv = d->c[0] && !emu && !pz ? lib12("vs", d->c[0], d->n[0], d->rs, 0, &p->vs, &p->own[OWN_VS]) : nil; g12fold = 0; if (d->c[0] && !p->vs && (d->c[4] || emu)) rv = merged12(d, p); if (one) pthread_mutex_unlock(&fm); if (!p->vs && (d->c[4] || emu)) { once12(emu ? "tessellation not merged yet" : "geometry shader not merged yet"); if (d->c[1] && d->n[1]) lib12(dual12(d), d->c[1], d->n[1], d->rs, 0, &p->ps, &p->own[OWN_PS]); return; } if (d->c[1] && d->n[1]) lib12(dual12(d), d->c[1], d->n[1], d->rs, 0, &p->ps, &p->own[OWN_PS]);
    if (!p->vs || (d->c[1] && d->n[1] && !p->ps)) return;
    MTLRenderPipelineDescriptor *r = p->rd = [MTLRenderPipelineDescriptor new]; p->var = [NSMutableDictionary new]; r.vertexFunction = p->vs; r.fragmentFunction = p->ps; r.rasterSampleCount = d->samples ? d->samples : 1; r.inputPrimitiveTopology = p->vx ? (p->vout == 1 ? MTLPrimitiveTopologyClassPoint : p->vout == 2 ? MTLPrimitiveTopologyClassLine : MTLPrimitiveTopologyClassTriangle) : d->topo == 1 ? MTLPrimitiveTopologyClassPoint : d->topo == 2 ? MTLPrimitiveTopologyClassLine : MTLPrimitiveTopologyClassTriangle; if (d->blend) r.alphaToCoverageEnabled = d->blend[0] != 0 && r.rasterSampleCount > 1;
    att12(d, r, p);
    uint32_t run[32] = {0}; NSArray *vi = rv[@"state"][@"vertex_inputs"]; for (uint32_t i = 0; i < d->nil_; i++) { const uint8_t *e = d->il + 32 * i; uint32_t sl = RD32(e, 16) & 31, off = RD32(e, 20), fm = RD32(e, 12); if (off == ~0u) off = (run[sl] + 3) & ~3u; run[sl] = off + fsize(fm);
        NSString *want = [NSString stringWithFormat:@"%s%u", *(char **)e, RD32(e, 8)].lowercaseString; for (NSDictionary *v in vi) if ([[v[@"name"] lowercaseString] isEqual:want]) { if (p->nel >= 31) break; p->el[p->nel].slot = sl; p->el[p->nel].off = off; p->el[p->nel].fmt = fm; p->el[p->nel].cls = RD32(e, 24); p->el[p->nel].step = RD32(e, 28); p->el[p->nel].attr = 11 + [v[@"index"] intValue]; p->nel++; p->slots |= 1u << sl; if (vf(fm) == MTLVertexFormatInvalid) fprintf(stderr, "d3d12: vertex format %u not handled\n", fm); } }
    for (int i = 0; i < 32; i++) p->packed[i] = p->stride0[i] = p->slots >> i & 1 ? (run[i] + 3) & ~3u : 0; if (p->want) { p->key = key12(d, p); stride_first(p); } p->ok = 1; if (p->ms && !d->gsmesh) p->gsm = meshpso(p, r); if (!p->gsm) p->rps = vmake12(p, p->stride0); } }
static uint32_t mkgfx(const pdesc *d, t12 **out) { t12 *o = *out = new12(d); gfx12(o, d); o->P->st = P12_DONE; return 0; }   /* at once: a Direct3D 11 draw needs it now */
static void comp12make(t12 *o, const pdesc *d) { struct pso12 *p = o->P; id<MTLFunction> fn = nil; NSDictionary *r = lib12("cs", d->c[5], d->n[5], d->rs, 0, &fn, &p->own[OWN_VS]); if (!fn) return; snprintf(p->nm, 160, "cs_%016llx %s", fnv(d->c[5], d->n[5]), [r[@"EntryPoint"] UTF8String]);
    NSArray *tg = r[@"state"][@"tg_size"]; for (int i = 0; i < 3; i++) p->tg[i] = [tg[i] intValue]; NSError *e = nil; p->cps = [g_dev newComputePipelineStateWithFunction:fn error:&e]; [fn release]; if (!p->cps) { fprintf(stderr, "d3d12: compute %s: %s\n", p->nm, e.localizedDescription.UTF8String); return; } if (!p->tg[0]) { static int s; if (!s++) fprintf(stderr, "d3d12: no thread count in %s: %s\n", p->nm, [[r[@"state"] description] UTF8String]); p->tg[0] = p->tg[1] = p->tg[2] = 1; } p->ok = 1; }
static uint32_t soon12(const pdesc *d, t12 **out) { t12 *o = *out = new12(d); o->P->want = pdcopy(d); own_kernels(); later12(o); return 0; }
M(ID3D12Device, CreateComputePipelineState, uint32_t, t12 *t, const uint64_t *d, const void *iid, t12 **o) { if (!d[0]) { once12("compute pipeline without a root signature"); return E_INVALIDARG; } pdesc p = {.rs = (t12 *)d[0]}; p.c[5] = (void *)d[1]; p.n[5] = d[2]; return soon12(&p, o); }
M(ID3D12Device, CreateGraphicsPipelineState, uint32_t, t12 *t, const uint8_t *d, const void *iid, t12 **o) { pdesc p = {.rs = *(t12 **)d}; for (int i = 0; i < 5; i++) { p.c[i] = *(void **)(d + 8 + 16 * i); p.n[i] = RD64(d, 16 + 16 * i); if (!p.n[i]) p.c[i] = 0; } p.so = (uint32_t *)(d + 88); p.blend = (uint32_t *)(d + 120); p.mask = RD32(d, 448); p.rast = (uint32_t *)(d + 452); p.ds = (uint32_t *)(d + 496); p.il = *(uint8_t **)(d + 552); p.nil_ = RD32(d, 560); p.topo = RD32(d, 572); p.nrt = RD32(d, 576); p.fmts = (uint32_t *)(d + 580); p.dsv = RD32(d, 612); p.samples = RD32(d, 616); if (!p.rs) { once12("pipeline without a root signature"); return E_INVALIDARG; } return soon12(&p, o); }
/* mesh shaders (and amplification shaders) become Metal object and mesh functions; the pipeline keeps their thread counts */
static void mesh12(t12 *o, const pdesc *d) { struct pso12 *p = o->P;
    snprintf(p->nm, 160, "ms_%016llx as_%016llx ps_%016llx", d->c[7] ? fnv(d->c[7], d->n[7]) : 0, d->c[6] ? fnv(d->c[6], d->n[6]) : 0, d->c[1] ? fnv(d->c[1], d->n[1]) : 0); id<MTLFunction> ms = nil, as = nil, ps = nil;
    NSDictionary *rm = d->c[7] ? lib12("ms", d->c[7], d->n[7], d->rs, 0, &ms, &p->own[OWN_VS]) : nil, *ra = d->c[6] ? lib12("as", d->c[6], d->n[6], d->rs, 0, &as, &p->own[OWN_AS]) : nil; if (d->c[1] && d->n[1]) lib12(dual12(d), d->c[1], d->n[1], d->rs, 0, &ps, &p->own[OWN_PS]);
    if (!ms || (d->c[6] && !as) || (d->c[1] && d->n[1] && !ps)) { [ms release]; [as release]; [ps release]; return; }
    NSArray *mt = rm[@"state"][@"num_threads"], *at = ra[@"state"][@"num_threads"]; for (int i = 0; i < 3; i++) { p->tg[i] = mt.count > (NSUInteger)i ? [mt[i] intValue] : 1; p->otg[i] = at.count > (NSUInteger)i ? [at[i] intValue] : 1; if (!p->tg[i]) p->tg[i] = 1; if (!p->otg[i]) p->otg[i] = 1; }
    MTLRenderPipelineDescriptor *r = [[MTLRenderPipelineDescriptor new] autorelease]; att12(d, r, p); MTLMeshRenderPipelineDescriptor *m = [[MTLMeshRenderPipelineDescriptor new] autorelease]; m.meshFunction = ms; m.objectFunction = as; m.fragmentFunction = ps; m.rasterSampleCount = d->samples ? d->samples : 1;
    if (d->blend) m.alphaToCoverageEnabled = d->blend[0] != 0 && m.rasterSampleCount > 1; for (int i = 0; i < 8; i++) m.colorAttachments[i] = r.colorAttachments[i]; m.depthAttachmentPixelFormat = r.depthAttachmentPixelFormat; m.stencilAttachmentPixelFormat = r.stencilAttachmentPixelFormat;
    NSError *e = nil; p->rps = [g_dev newRenderPipelineStateWithMeshDescriptor:m options:0 reflection:nil error:&e]; [ms release]; [as release]; [ps release]; if (!p->rps) { fprintf(stderr, "d3d12: mesh pipeline %s: %s\n", p->nm, e.localizedDescription.UTF8String); return; } p->ok = 1; }
void fill12(t12 *o) { struct pso12 *p = o->P; pdesc *d = p->want; if (p->compute) comp12make(o, d); else if (p->mesh) mesh12(o, d); else gfx12(o, d);
    p->want = 0; if (!p->compute && !p->mesh && !d->c[2] && !d->c[3] && !d->c[4] && d->c[0]) p->src = d; else pdfree(d); }   /* src: for pull12 */
M(ID3D12Device2, CreatePipelineState, uint32_t, t12 *t, const uint64_t *sd, const void *iid, t12 **o) { const uint8_t *b = (uint8_t *)sd[1], *e = b + sd[0]; pdesc p = {0}; static const uint32_t dr[11] = {3, 3, 0, 0, 0, 0, 1}, dd[13] = {1, 1, 2, 0, 0xffff, 1, 1, 1, 8, 1, 1, 1, 8}; static const uint32_t nofmt[8]; uint32_t db[82] = {0}; for (int i = 0; i < 8; i++) { uint32_t *q = db + 2 + 10 * i; q[2] = 2; q[3] = 1; q[4] = 1; q[5] = 2; q[6] = 1; q[7] = 1; q[9] = 15; } p.rast = dr; p.ds = dd; p.blend = db; p.fmts = nofmt; p.samples = 1; p.topo = 3; int ms = 0;
    static const uint8_t sz[26] = {8, 16, 16, 16, 16, 16, 16, 32, 0, 4, 44, 52, 16, 4, 4, 36, 4, 8, 4, 16, 4, 56, 24, 0, 16, 16}, al8[26] = {1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 1, 0, 0, 1, 0, 1, 1}; static const int8_t st[7] = {0, 0, 1, 2, 3, 4, 5}; /* 24 amplification -> 6, 25 mesh -> 7 */
    while (b + 8 <= e) { uint32_t ty = *(uint32_t *)b; if (ty >= 26 || ty == 23) { once12("unknown pipeline part"); break; } const uint8_t *q = b + (al8[ty] ? 8 : 4); uint32_t n = ty == 8 ? 328 : sz[ty];
        if (ty == 0) p.rs = *(t12 **)q; else if (ty <= 6) { int k = st[ty]; p.c[k] = *(void **)q; p.n[k] = RD64(q, 8); if (!p.n[k]) p.c[k] = 0; } else if (ty == 8) p.blend = (uint32_t *)q; else if (ty == 9) p.mask = RD32(q, 0); else if (ty == 10) p.rast = (uint32_t *)q; else if (ty == 11 || ty == 21) p.ds = (uint32_t *)q; else if (ty == 12) { p.il = *(uint8_t **)q; p.nil_ = RD32(q, 8); } else if (ty == 14) p.topo = RD32(q, 0); else if (ty == 15) { p.fmts = (uint32_t *)q; p.nrt = RD32(q, 32); } else if (ty == 16) p.dsv = RD32(q, 0); else if (ty == 17) p.samples = RD32(q, 0); else if (ty >= 24 && RD64(q, 8)) { int k = ty == 24 ? 6 : 7; p.c[k] = *(void **)q; p.n[k] = RD64(q, 8); ms = 1; }
        b = q + n; b = (uint8_t *)(((uintptr_t)b + 7) & ~7ull); }
    if (!p.rs) { once12("pipeline without a root signature"); return E_INVALIDARG; } if (ms) p.c[5] = 0; return soon12(&p, o); }
M(ID3D12PipelineState, GetCachedBlob, uint32_t, t12 *t, t12 **o) { *o = mkblob("DAISY", 5); return 0; }
/* ---- command lists */
M(ID3D12Device, CreateCommandAllocator, uint32_t, t12 *t, uint32_t ty, const void *iid, t12 **o) { t12 *a = mk12(T_ALLOC, "ID3D12CommandAllocator", "ID3D12Object ID3D12DeviceChild ID3D12Pageable"); a->ltype = ty; *o = a; return 0; }
M(ID3D12CommandAllocator, Reset, uint32_t, t12 *a) { return 0; }
static void flushclr(t12 *l); static id<MTLBlitCommandEncoder> blit12(t12 *l);
static void begin12(t12 *l) { l->cb = [[g12q[qidx(l->ltype)] commandBuffer] retain]; }
/* A list of the copy queue has a command buffer only for what is not a copy from buffer to buffer (d3d12_queue.h). 0: the list is not open */
static int real12(t12 *l) { lst *L = l->L; if (l->cb || !L->noting) return !!l->cb; L->noting = 0; begin12(l);
    for (uint32_t i = 0; i < L->nrow; i++) [blit12(l) copyFromBuffer:L->row[i].from sourceOffset:L->row[i].so toBuffer:L->row[i].to destinationOffset:L->row[i].dof size:L->row[i].n]; L->nrow = 0; return 1; }
static void copy_in12(t12 *l, t12 *d, uint64_t dof, t12 *s, uint64_t so, uint64_t n) { lst *L = l->L; if (!L->noting) { [blit12(l) copyFromBuffer:s->buf sourceOffset:s->at + so toBuffer:d->buf destinationOffset:d->at + dof size:n]; return; }
    if (L->nrow == L->maxrow) L->row = realloc(L->row, (L->maxrow = L->maxrow ? 2 * L->maxrow : 8) * sizeof *L->row); L->row[L->nrow++] = (copy12){s->buf, d->buf, s->at + so, d->at + dof, n}; }
static void lreset(t12 *l, t12 *ps) { endl(l); [l->cb release]; l->cb = nil; if (l->ltype != 1 && l->ltype != 3) begin12(l); drop_held12(l->L); copy12 *row = l->L->row; uint32_t most = l->L->maxrow, nh = l->L->nholds; uint64_t *holds = l->L->holds; memset(l->L, 0, sizeof *l->L); l->L->row = row; l->L->maxrow = most; l->L->holds = holds; l->L->nholds = nh; l->L->noting = l->ltype == 3; l->L->pso = ps; l->L->pdirty = l->L->sdirty = l->L->vbdirty = l->L->fresh = 1; l->L->seent = !g12simul; for (int i = 0; i < 4; i++) l->L->bf[i] = 1; }
static void **bvt12(void);
M(ID3D12Device4, CreateCommandList1, uint32_t, t12 *t, uint32_t node, uint32_t ty, uint32_t fl, const void *iid, t12 **o) { t12 *l = mk12(T_LIST, "ID3D12GraphicsCommandList6", "ID3D12Object ID3D12DeviceChild ID3D12CommandList ID3D12GraphicsCommandList ID3D12GraphicsCommandList1 ID3D12GraphicsCommandList2 ID3D12GraphicsCommandList3 ID3D12GraphicsCommandList4 ID3D12GraphicsCommandList5"); l->ltype = ty; l->L = calloc(1, sizeof(lst)); if (ty == 1) { l->vt = bvt12(); l->blog = [NSMutableData new]; } *o = l; return 0; }
M(ID3D12Device, CreateCommandList, uint32_t, t12 *t, uint32_t node, uint32_t ty, t12 *a, t12 *ps, const void *iid, t12 **o) { @autoreleasepool { w_ID3D12Device4_CreateCommandList1(t, node, ty, 0, iid, o); lreset(*o, ps); return 0; } }
#define G(n, ret, ...) M(ID3D12GraphicsCommandList, n, ret, t12 *l, ##__VA_ARGS__)

G(GetType, uint32_t) { return l->ltype; }
static void arm12(t12 *l);
G(Close, uint32_t) { @autoreleasepool { if (l->cb) arm12(l); l->L->narm = 0; flushclr(l); endl(l); if (l->cb && l->L->shown) { blit12(l); endl(l); } return 0; } }
G(Reset, uint32_t, t12 *a, t12 *ps) { @autoreleasepool { lreset(l, ps); return 0; } }
G(ClearState, void, t12 *ps) { l->L->pso = ps; l->L->pdirty = 1; }
static void attach12(MTLRenderPassDescriptor *p, int i, const slot *s, const float *c) { MTLRenderPassColorAttachmentDescriptor *a = p.colorAttachments[i]; a.texture = s->tex; a.level = s->level; if (s->tex.textureType == MTLTextureType3D) { a.depthPlane = s->count > 1 ? 0 : s->slice; } else a.slice = s->count > 1 ? 0 : s->slice; a.loadAction = c ? MTLLoadActionClear : MTLLoadActionLoad; if (c) a.clearColor = MTLClearColorMake(c[0], c[1], c[2], c[3]); a.storeAction = MTLStoreActionStore; }
static int same(const slot *a, const slot *b) { return a->tex == b->tex && a->level == b->level && a->slice == b->slice && a->count == b->count; }
static int dpf(id<MTLTexture> t) { return t.pixelFormat == MTLPixelFormatDepth32Float_Stencil8 ? 3 : 1; }
static void dattach(MTLRenderPassDescriptor *p, const slot *s, int fl, float d, uint32_t st) { int k = dpf(s->tex); MTLRenderPassDepthAttachmentDescriptor *a = p.depthAttachment; a.texture = s->tex; a.level = s->level; a.slice = s->count > 1 ? 0 : s->slice; a.loadAction = fl & 1 ? MTLLoadActionClear : MTLLoadActionLoad; a.clearDepth = d; a.storeAction = MTLStoreActionStore; if (k & 2) { MTLRenderPassStencilAttachmentDescriptor *q = p.stencilAttachment; q.texture = s->tex; q.level = s->level; q.slice = a.slice; q.loadAction = fl & 2 ? MTLLoadActionClear : MTLLoadActionLoad; q.clearStencil = st; q.storeAction = MTLStoreActionStore; } }
#include "d3d12_clear.h"
static void plen(MTLRenderPassDescriptor *p, const slot *s) { if (s->count > 1) p.renderTargetArrayLength = s->slice + s->count; }
static void clr1(t12 *l, int i) { lst *L = l->L; int n = L->clr[i].s.count ? L->clr[i].s.count : 1; for (int k = 0; k < n; k++) { slot s = L->clr[i].s; s.slice += k; s.count = 1; MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor]; if (L->clr[i].fl) dattach(p, &s, L->clr[i].fl, L->clr[i].d, L->clr[i].st); else attach12(p, 0, &s, L->clr[i].c); id<MTLRenderCommandEncoder> e = [l->cb renderCommandEncoderWithDescriptor:p]; [e waitForFence:g12f[qidx(l->ltype)] beforeStages:MTLRenderStageVertex]; [e updateFence:g12f[qidx(l->ltype)] afterStages:MTLRenderStageFragment]; [e endEncoding]; } }
void flushclr(t12 *l) { lst *L = l->L; if (!L->nclr || !l->cb) return; endl(l); for (int i = 0; i < L->nclr; i++) clr1(l, i); L->nclr = 0; }
static id<MTLBlitCommandEncoder> blit12(t12 *l) { flushclr(l); if (!l->be) { endl(l); l->be = [[l->cb blitCommandEncoder] retain]; [l->be waitForFence:g12f[qidx(l->ltype)]]; } return l->be; }
static id<MTLComputeCommandEncoder> comp12(t12 *l) { flushclr(l); if (!l->ce) { endl(l); l->ce = [[l->cb computeCommandEncoder] retain]; uses12(l->ce, 0); [l->ce waitForFence:g12f[qidx(l->ltype)]]; l->L->rdirty[1] = 1; for (int i = 0; i < 2; i++) if (l->L->hp[i]) [l->ce setBuffer:l->L->hp[i]->buf offset:0 atIndex:i]; } return l->ce; }
static int rend12(t12 *l) { lst *L = l->L; if (l->re) return 1; endl(l); MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor]; int any = 0; uint32_t W = 0, H = 0, done = 0; int deep = L->pso->P->deep, has = L->hasds && !deep;
    for (int pass = 0; pass < 2; pass++) { for (int i = 0; i < L->nclr; i++) { int hit = 0; for (int k = 0; k < L->nrt; k++) if (L->rt[k].tex && !L->clr[i].fl && same(&L->rt[k], &L->clr[i].s)) hit = 1; if (has && L->clr[i].fl && same(&L->ds, &L->clr[i].s)) hit = 1; if (!pass && !hit) clr1(l, i); if (pass && hit) done |= 1u << i; } }
    for (int k = 0; k < L->nrt; k++) if (L->rt[k].tex) { const float *c = 0; for (int i = 0; i < L->nclr; i++) if (done >> i & 1 && !L->clr[i].fl && same(&L->rt[k], &L->clr[i].s)) c = L->clr[i].c; attach12(p, k, &L->rt[k], c); plen(p, &L->rt[k]); any = 1; }
    if (has && L->ds.tex) { int fl = 0; float d = 0; uint32_t st = 0; for (int i = 0; i < L->nclr; i++) if (done >> i & 1 && L->clr[i].fl && same(&L->ds, &L->clr[i].s)) { if (L->clr[i].fl & 1) d = L->clr[i].d; if (L->clr[i].fl & 2) st = L->clr[i].st; fl |= L->clr[i].fl; } dattach(p, &L->ds, fl, d, st); plen(p, &L->ds); any = 1; } L->nclr = 0;
    if (!any) { W = L->nsc ? L->sc[0][2] : L->nvp ? L->vp[0][2] : 1; H = L->nsc ? L->sc[0][3] : L->nvp ? L->vp[0][3] : 1; if (W > 16384) W = 16384; if (H > 16384) H = 16384; p.renderTargetWidth = W ? W : 1; p.renderTargetHeight = H ? H : 1; p.defaultRasterSampleCount = 1; }
    if ((L->nodepth = deep)) attach_no_depth(p, W, H);
    if (L->vis) p.visibilityResultBuffer = L->vis;
    l->re = [[l->cb renderCommandEncoderWithDescriptor:p] retain]; if (!l->re) return 0; if (g12names) l->re.label = [NSString stringWithFormat:@"%s %lux%lu %d targets%s%s", L->pso->P->nm, (unsigned long)(L->nrt && L->rt[0].tex ? L->rt[0].tex.width : L->ds.tex.width), (unsigned long)(L->nrt && L->rt[0].tex ? L->rt[0].tex.height : L->ds.tex.height), L->nrt, L->hasds ? " depth" : "", done ? " clear" : ""]; L->npass++; uses12(l->re, 1); wait12(l); L->pdirty = L->sdirty = L->vbdirty = 1; L->rdirty[0] = 1; L->lastkey = 0; for (int i = 0; i < 2; i++) if (L->hp[i]) { [l->re setVertexBuffer:L->hp[i]->buf offset:0 atIndex:i]; [l->re setFragmentBuffer:L->hp[i]->buf offset:0 atIndex:i]; }
    if (L->vis && L->vismode) [l->re setVisibilityResultMode:L->vismode offset:L->visoff]; rec12_open(l); return 1; }
/* in the W64_GPUTIME frame: a GPU timestamp after every draw and dispatch; the time since the one before goes to that pipeline */
static id<MTLCounterSampleBuffer> g12csb; static uint32_t g12cs; static const char *g12csn[8192];
static void tstamp12(id e, const char *nm, int compute) { if (!g12gpt || g12frame != g12gpt || g12cs >= 8192) return;
    if (!g12csb) { MTLCounterSampleBufferDescriptor *d = [[MTLCounterSampleBufferDescriptor new] autorelease]; for (id<MTLCounterSet> c in g_dev.counterSets) if ([c.name isEqual:MTLCommonCounterSetTimestamp]) d.counterSet = c; d.sampleCount = 8192; d.storageMode = MTLStorageModeShared; NSError *er = nil; if (d.counterSet) g12csb = [g_dev newCounterSampleBufferWithDescriptor:d error:&er]; if (!g12csb) { fprintf(stderr, "gputime: no timestamps (%s)\n", er.localizedDescription.UTF8String); g12gpt = 0; return; } }
    g12csn[g12cs] = nm; if (compute) [(id<MTLComputeCommandEncoder>)e sampleCountersInBuffer:g12csb atSampleIndex:g12cs++ withBarrier:YES]; else [(id<MTLRenderCommandEncoder>)e sampleCountersInBuffer:g12csb atSampleIndex:g12cs++ withBarrier:YES]; }
static void tsreport12(void) { if (!g12csb || !g12cs) return; NSData *r = [g12csb resolveCounterRange:NSMakeRange(0, g12cs)]; const uint64_t *t = r.bytes; if (!t) return; NSMutableDictionary *by = [NSMutableDictionary dictionary], *cnt = [NSMutableDictionary dictionary]; double all = 0;
    for (uint32_t i = 1; i < g12cs; i++) { if (t[i] <= t[i - 1] || t[i] - t[i - 1] > 50000000ull) continue; double d = (t[i] - t[i - 1]) / 1e6; all += d; NSString *k = [NSString stringWithUTF8String:g12csn[i]]; by[k] = @([by[k] doubleValue] + d); NSString *c = [@"#" stringByAppendingString:k]; cnt[c] = @([cnt[c] intValue] + 1); }
    NSArray *ks = [by keysSortedByValueUsingComparator:^NSComparisonResult(id a, id b) { return [b compare:a]; }]; fprintf(stderr, "gputime by pipeline: %u samples, %.3f ms between them\n", g12cs, all);
    for (NSUInteger i = 0; i < ks.count && i < 20; i++) fprintf(stderr, "gputime  %7.3f ms  %4d x  %s\n", [by[ks[i]] doubleValue], [cnt[[@"#" stringByAppendingString:ks[i]]] intValue], [ks[i] UTF8String]); g12cs = 0; }
static id<MTLRenderPipelineState> have12(t12 *l, const uint32_t *st) { t12 *o = l->L->pso; struct pso12 *p = o->P; if (p->nel && !p->drawn && !atomic_exchange(&p->drawn, 1)) { stride_drawn(p, st); if (memcmp(st, p->packed, sizeof p->packed)) stride_remember(p, st); } if (p->rps && (p->mesh || !memcmp(st, p->stride0, sizeof p->stride0))) return p->rps; int why = why12(l); id<MTLRenderPipelineState> r = vary12(o, st, why); if (!r && !why) g12left++; return r; }
static int draw12(t12 *l) { lst *L = l->L; if (!l->cb || !L->pso || !L->pso->P || L->pso->P->compute || !L->rs[0]) return 0; count12(L); if (!need12(l) || !L->pso->P->ok) return 0; L->armuse = 1; struct pso12 *p = L->pso->P; if (!L->ndraw++ && !L->ndisp) snprintf(L->lab, 64, "%s", p->nm); if (l->re && (L->waited < needs12(L, p) || p->deep != L->nodepth || (g12names > 2 && L->pdirty))) endl(l); if (!rend12(l)) return 0; L->wrote |= p->writes; rec12_draw(l); id<MTLRenderCommandEncoder> e = l->re;
    if (L->pdirty || L->vbdirty) { uint32_t st[32] = {0}; for (int i = 0; i < 32; i++) if (p->slots >> i & 1) st[i] = L->vb[i].stride; id<MTLRenderPipelineState> r = have12(l, st); if (!r) return 0; [e setRenderPipelineState:r]; if (L->vbdirty || L->pdirty) for (int i = 0; i < 25; i++) if (p->slots >> i & 1) { uint64_t off = 0; id<MTLBuffer> b = L->vb[i].va ? vafind(L->vb[i].va, &off) : nil; [e setVertexBuffer:b offset:off atIndex:6 + i]; }
        if (L->pdirty) { if (p->dss) [e setDepthStencilState:p->dss]; const uint32_t *r0 = p->rast; const float *rf = (float *)r0; [e setCullMode:r0[1] == 2 ? MTLCullModeFront : r0[1] == 3 ? MTLCullModeBack : MTLCullModeNone]; [e setFrontFacingWinding:r0[2] ? MTLWindingCounterClockwise : MTLWindingClockwise]; [e setTriangleFillMode:r0[0] == 2 ? MTLTriangleFillModeLines : MTLTriangleFillModeFill]; [e setDepthClipMode:r0[6] ? MTLDepthClipModeClip : MTLDepthClipModeClamp]; [e setDepthBias:(int32_t)r0[3] slopeScale:rf[5] clamp:rf[4]]; } L->pdirty = L->vbdirty = 0; }
    if (L->sdirty) { L->sdirty = 0; MTLViewport v[16]; for (int i = 0; i < L->nvp; i++) { float *q = L->vp[i]; v[i] = (MTLViewport){q[0], q[1], q[2], q[3], q[4], q[5]}; } if (L->nvp) [e setViewports:v count:L->nvp]; id<MTLTexture> t = L->nrt && L->rt[0].tex ? L->rt[0].tex : L->ds.tex; uint32_t lv = L->nrt && L->rt[0].tex ? L->rt[0].level : L->ds.level; NSUInteger W = t ? mipd(t.width, lv) : 16384, H = t ? mipd(t.height, lv) : 16384; MTLScissorRect s[16]; int ns = L->nsc ? L->nsc : 0; for (int i = 0; i < ns; i++) { int32_t *q = L->sc[i]; int x0 = q[0] < 0 ? 0 : q[0], y0 = q[1] < 0 ? 0 : q[1], x1 = q[2] > (int)W ? (int)W : q[2], y1 = q[3] > (int)H ? (int)H : q[3]; if (x1 < x0) x1 = x0; if (y1 < y0) y1 = y0; if (x0 > (int)W) x0 = x1 = W; if (y0 > (int)H) y0 = y1 = H; s[i] = (MTLScissorRect){x0, y0, x1 - x0, y1 - y0}; } if (ns) [e setScissorRects:s count:ns]; [e setBlendColorRed:L->bf[0] green:L->bf[1] blue:L->bf[2] alpha:L->bf[3]]; [e setStencilReferenceValue:L->sref]; }
    own_turn(L, 0); if (L->rdirty[0]) { L->rdirty[0] = 0; uint32_t n; uint64_t own[96]; const void *b; if (!p->mesh) { b = own_root(l, 0, OWN_VS, own, &n); if (n) [e setVertexBytes:b length:n atIndex:2]; } b = own_root(l, 0, OWN_PS, own, &n); if (n) [e setFragmentBytes:b length:n atIndex:2]; }
    return 1; }
static MTLPrimitiveType prim12(uint32_t t) { switch (t) { case 1: return MTLPrimitiveTypePoint; case 2: return MTLPrimitiveTypeLine; case 3: return MTLPrimitiveTypeLineStrip; case 5: return MTLPrimitiveTypeTriangleStrip; default: return MTLPrimitiveTypeTriangle; } }
static void meshheaps(t12 *l) { for (int i = 0; i < 2; i++) if (l->L->hp[i]) { [l->re setMeshBuffer:l->L->hp[i]->buf offset:0 atIndex:i]; [l->re setObjectBuffer:l->L->hp[i]->buf offset:0 atIndex:i]; } }   /* for a shader that takes resources straight from the heap */
static int vxroot(t12 *l, int indexed, uint32_t *q, uint64_t qa, uint8_t *rt, uint32_t *len, uint32_t *mode) { lst *L = l->L; struct pso12 *p = L->pso->P; /* mode: 1 = this pointer is the record itself, 2 = its empty part */
    if (indexed) { if (!L->ib.va) return 0; q[0] = L->ib.fmt == 42 ? 4 : 2; q[5] = L->ib.va & 3; } q[4] = L->topo == 3 || L->topo == 5; memset(rt, 0, 1024); const struct own12 *own = p->own[OWN_VS]; if (own) own_bytes(L, 0, own, (uint64_t *)rt); else memcpy(rt, L->root[0], p->voff < 768 ? p->voff : 768); if (p->voff + 8 * p->np > 1024 - 8) return 0; uint64_t v[34]; v[0] = qa; v[1] = indexed ? L->ib.va & ~3ull : qa; if (mode) { mode[0] = 1; mode[1] = !indexed; }
    if (p->any) for (int i = 2; i < p->np; i++) { uint32_t *w = q + 64 + 4 * (i - 2), s = p->in[i - 2].slot; uint64_t va = p->in[i - 2].form >> 16 && L->vb[s].va ? L->vb[s].va + p->in[i - 2].off : 0; v[i] = va ? va & ~3ull : qa + 192; if (mode) mode[i] = va ? 0 : 2; if (va) { w[0] = L->vb[s].stride; w[1] = va & 3; } w[2] = p->in[i - 2].step; w[3] = p->in[i - 2].form; }
    else for (int i = 2; i < p->np; i++) { int s = p->vsl[i - 2]; uint64_t va = L->vb[s].va; v[i] = va ? va & ~3ull : qa + 192; if (mode) mode[i] = va ? 0 : 2; if (va) { q[8 + s] = L->vb[s].stride; q[24 + s] = va & 3; } }
    memcpy(rt + p->voff, v, 8 * p->np); *len = p->voff + 8 * p->np; if (L->rs[0]->samp && !own) { memcpy(rt + *len, L->root[0] + L->rs[0]->sampoff, 8); *len += 8; } return 1; }
static void vx12(t12 *l, int indexed, uint32_t n, uint32_t ni, uint32_t first, int32_t base, uint32_t si) { lst *L = l->L; struct pso12 *p = L->pso->P; uint32_t tp = L->topo;
    int strip = tp == 3 || tp == 5; if (tp == 11 || tp == 13) { once12("strip with neighbors into a geometry shader"); return; } uint64_t prims = strip ? n >= (uint32_t)p->nv ? n - p->nv + 1 : 0 : n / p->nv; if (!prims || (!p->gsm && prims * p->vpp > 0x7fffffff)) return;
    static id<MTLBuffer> ring; static _Atomic uint32_t at; static dispatch_once_t o1; dispatch_once(&o1, ^{ ring = [g_dev newBufferWithLength:(32 << 20) + 512 options:MTLResourceStorageModeShared]; }); int nq = p->any ? 3 : 1; /* the rows of the vertex inputs take two more */ uint32_t w = (__c11_atomic_fetch_add(&at, nq, 0) & 0x1ffff) * 256; uint32_t *q = (uint32_t *)((uint8_t *)ring.contents + w); memset(q, 0, 256 * nq);
    uint8_t rt[1024]; uint32_t len; if (!vxroot(l, indexed, q, ring.gpuAddress + w, rt, &len, 0)) return; if (indexed) { q[1] = first; q[2] = base; } else q[2] = first; q[3] = si;
    if (p->gsm) { q[6] = (uint32_t)prims; [l->re useResource:ring usage:MTLResourceUsageRead stages:MTLRenderStageObject | MTLRenderStageMesh]; [l->re setMeshBytes:rt length:len atIndex:2]; if (p->as) [l->re setObjectBytes:rt length:len atIndex:2]; meshheaps(l);
        [l->re drawMeshThreadgroups:MTLSizeMake((prims * p->inst + p->tile - 1) / p->tile, ni, 1) threadsPerObjectThreadgroup:MTLSizeMake(p->as ? p->tile : 1, 1, 1) threadsPerMeshThreadgroup:MTLSizeMake(p->tg[0], 1, 1)]; tstamp12(l->re, p->nm, 0); return; }
    [l->re useResource:ring usage:MTLResourceUsageRead stages:MTLRenderStageVertex]; [l->re setVertexBytes:rt length:len atIndex:2]; L->rdirty[0] = 1; uint32_t a[5] = {0}; uint16_t z = 0; [l->re setVertexBytes:a length:20 atIndex:4]; [l->re setVertexBytes:&z length:2 atIndex:5];
    [l->re drawPrimitives:p->vout == 1 ? MTLPrimitiveTypePoint : p->vout == 2 ? MTLPrimitiveTypeLine : MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:prims * p->vpp instanceCount:ni]; }
G(DrawInstanced, void, uint32_t nv, uint32_t ni, uint32_t fv, uint32_t f_i) { @autoreleasepool { if (!nv || !ni) return; l->L->few = nv <= 6 && ni == 1; if (!draw12(l)) return; if (l->L->pso->P->vx) { vx12(l, 0, nv, ni, fv, 0, f_i); return; } uint32_t a[5] = {nv, ni, fv, f_i, 0}; uint16_t z = 0; [l->re setVertexBytes:a length:20 atIndex:4]; [l->re setVertexBytes:&z length:2 atIndex:5]; [l->re drawPrimitives:prim12(l->L->topo) vertexStart:fv vertexCount:nv instanceCount:ni baseInstance:f_i]; tstamp12(l->re, l->L->pso->P->nm, 0); } }
G(DrawIndexedInstanced, void, uint32_t ni, uint32_t nin, uint32_t fi_, int32_t bv, uint32_t f_i) { @autoreleasepool { if (!ni || !nin) return; l->L->few = ni <= 6 && nin == 1; if (!draw12(l)) return; if (l->L->pso->P->vx) { vx12(l, 1, ni, nin, fi_, bv, f_i); return; } uint32_t a[5] = {ni, nin, fi_, bv, f_i}; int b32 = l->L->ib.fmt == 42; uint16_t z = b32 ? 2 : 1; uint64_t off; id<MTLBuffer> ib = vafind(l->L->ib.va, &off); if (!ib) return; [l->re setVertexBytes:a length:20 atIndex:4]; [l->re setVertexBytes:&z length:2 atIndex:5]; [l->re drawIndexedPrimitives:prim12(l->L->topo) indexCount:ni indexType:b32 ? MTLIndexTypeUInt32 : MTLIndexTypeUInt16 indexBuffer:ib indexBufferOffset:off + fi_ * (b32 ? 4 : 2) instanceCount:nin baseVertex:bv baseInstance:f_i]; tstamp12(l->re, l->L->pso->P->nm, 0); } }
static int disp12(t12 *l) { lst *L = l->L; if (!l->cb || !L->pso || !L->pso->P || !L->pso->P->compute || !L->rs[1]) return 0; await12_for(L->pso, W12_COMPUTE, 0); if (!L->pso->P->ok) return 0; L->armuse = 1; if (!L->ndisp++ && !L->ndraw) snprintf(L->lab, 64, "%s", L->pso->P->nm); if (g12names > 1 && l->ce) endl(l); id<MTLComputeCommandEncoder> e = comp12(l); if (g12names && !e.label) e.label = @(L->pso->P->nm); [e setComputePipelineState:L->pso->P->cps]; own_turn(L, 1); if (L->rdirty[1]) { L->rdirty[1] = 0; uint32_t n; uint64_t own[96]; const void *b = own_root(l, 1, OWN_VS, own, &n); if (n) [e setBytes:b length:n atIndex:2]; } return 1; }
static void meshroot(t12 *l) { meshheaps(l); uint32_t n; uint64_t own[96]; const void *b = own_root(l, 0, OWN_VS, own, &n); if (n) [l->re setMeshBytes:b length:n atIndex:2]; if (!l->L->pso->P->otg[0]) return; b = own_root(l, 0, OWN_AS, own, &n); if (n) [l->re setObjectBytes:b length:n atIndex:2]; }
static int g12wn; /* W64_WATCH=<frame>: after each compute pass of that frame, say how much of every output is not zero */
static void watch12(t12 *l) { if (!g12watch || g12frame != g12watch || !l->L->hp[0]) return; lst *L = l->L; t12 *H = L->hp[0], *R = L->rs[1]; int no = __sync_fetch_and_add(&g12wn, 1); char nm[160]; snprintf(nm, 160, "%s", L->pso->P->nm); const char *win = getenv("W64_WATCH_IN");
    { const slot *v[64]; int n = rec12_slots(l, 1, OWN_VS, 't', v, 64); for (int i = 0; i < n; i++) { void *res = 0; id<MTLTexture> t = rec12_tex(v[i], &res); if (!t) continue; MTLTextureSwizzleChannels w = t.swizzle; fprintf(stderr, "watch %d %s reads %llx fmt %lu type %lu %lux%lux%lu levels %lu from %u, channels %u %u %u %u\n", no, nm, (uint64_t)res, (unsigned long)t.pixelFormat, (unsigned long)t.textureType, (unsigned long)t.width, (unsigned long)t.height, (unsigned long)t.arrayLength, (unsigned long)t.mipmapLevelCount, v[i]->level, w.red, w.green, w.blue, w.alpha); [t release]; } }
    for (int i = 0; i < R->nrp; i++) { if (R->rp[i].type) continue; uint64_t a; memcpy(&a, L->root[1] + R->rp[i].off, 8); if (a < H->buf.gpuAddress || a >= H->buf.gpuAddress + 24ull * H->nslots) continue; slot *s = H->slots + (a - H->buf.gpuAddress) / 24; 
        for (int k = 0; k < 16 && s + k < H->slots + H->nslots && s[k].kind == s->kind && (s->kind == 2 || (s->kind == 1 && win && strstr(nm, win))); k++) { slot *v = s + k; uint64_t off = 0, len; if (!v->e[0]) continue;   /* a picture is for the recording (d3d12_record.h): what an old descriptor points at may be gone */
            id<MTLBuffer> q = vafind(v->e[0], &off), src; if (!q) continue; len = q.length - off; if (len > 65536) len = 65536; len &= ~3ull; src = [g_dev newBufferWithLength:len options:0]; [blit12(l) copyFromBuffer:q sourceOffset:off toBuffer:src destinationOffset:0 size:len];
            char *nn = strdup(nm), kd = s->kind == 2 ? 117 : 116; [l->cb addCompletedHandler:^(id<MTLCommandBuffer> c) { const uint32_t *q = src.contents; uint64_t nz = 0; for (uint64_t j = 0; j < len / 4; j++) nz += q[j] != 0; fprintf(stderr, "watch %d %s %c%d.%d %lu bytes nonzero %.3f first %08x %08x %08x %08x\n", no, nn, kd, i, k, (unsigned long)len, len ? (double)nz * 4 / len : 0, q[0], q[1], q[2], q[3]); free(nn); [src release]; }]; } } }
G(Dispatch, void, uint32_t x, uint32_t y, uint32_t z) { @autoreleasepool { if (!x || !y || !z || !disp12(l)) return; uint32_t *t = l->L->pso->P->tg; [l->ce dispatchThreadgroups:MTLSizeMake(x, y, z) threadsPerThreadgroup:MTLSizeMake(t[0], t[1], t[2])]; tstamp12(l->ce, l->L->pso->P->nm, 1); watch12(l); rec12_dispatch(l); } }
static id<MTLComputePipelineState> ind12ps(void);
M(ID3D12Device, CreateCommandSignature, uint32_t, t12 *t, const uint32_t *d, t12 *rs, const void *iid, t12 **o) { t12 *s = mk12(T_SIG, "ID3D12CommandSignature", "ID3D12Object ID3D12DeviceChild ID3D12Pageable"); s->stride = d[0]; s->nargs = d[1]; const uint32_t *a = *(uint32_t **)(d + 2); if (s->nargs > 16) { once12("command signature with more than 16 arguments"); s->nargs = 0; } for (uint32_t i = 0; i < s->nargs; i++) { memcpy(s->argt[i], a + 4 * i, 16); uint32_t g = a[4 * i]; if (g == 3 || g == 4 || (g > 5 && g < 9)) named12(); } if (!o) return 1; *o = s; work12(0, ^{ @autoreleasepool { ind12ps(); } }); return 0; }
static NSString *ind12src = @"#include <metal_stdlib>\nusing namespace metal;\nstruct P { ulong base; uint max, st, ao, kind, uc, rl, r0, rs, np, vx, nv, vpp, voff, nvp, nq, b; uint m[36]; uint pt[96]; uint vbat[16], vs[36], ibat, tile, inst; };\n"
    "kernel void ind(device const uint *a [[buffer(20)]], device const uint *cn [[buffer(21)]], device uint *o [[buffer(22)]], constant P &p [[buffer(23)]], constant uint *rt [[buffer(24)]], constant uint *q0 [[buffer(25)]], uint i [[thread_position_in_grid]]) {\n"
    "uint n = p.uc ? min(cn[0], p.max) : p.max; device const uint *c = a + i * p.st; device uint *w = o + i * 8; uint nd = p.kind == 1 ? 5 : p.kind == 0 ? 4 : 3; for (uint j = 0; j < 8; j++) w[j] = i < n && j < nd ? c[p.ao + j] : 0; if (!p.rl || i >= n) return;\n"
    "uint ri = p.r0 + i * p.rs; device uint *r = o + ri; for (uint j = 0; j < p.rl; j++) r[j] = rt[j]; for (uint k = 0; k < p.np; k++) for (uint j = 0; j < p.pt[3 * k + 2]; j++) r[p.pt[3 * k + 1] + j] = c[p.pt[3 * k] + j];\n"
    "if (p.vx) { device uint *q = r + 256; for (uint j = 0; j < p.nq; j++) q[j] = q0[j]; uint nv = w[0], ni = w[1]; if (p.kind == 1) { q[1] = w[2]; q[2] = w[3]; q[3] = w[4]; } else { q[2] = w[2]; q[3] = w[3]; }\n"
    "uint pr = q0[4] ? (nv >= p.nv ? nv - p.nv + 1 : 0) : nv / p.nv; q[6] = pr; w[0] = p.tile ? (pr * p.inst + p.tile - 1) / p.tile : pr * p.vpp; w[1] = ni; w[2] = p.tile != 0; w[3] = w[4] = 0; ulong A = p.base + ulong(ri) * 4 + 1024; for (uint j = 0; j < p.nvp; j++) if (p.m[j]) { ulong x = A + (p.m[j] == 2 ? 192 : 0); r[p.voff + 2 * j] = uint(x); r[p.voff + 2 * j + 1] = uint(x >> 32); }\n"
    "for (uint j = 2; j < p.nvp; j++) { uint s = p.vs[j], a = p.vbat[s]; if (!a) continue; a--; ulong va = ulong(c[a]) | ulong(c[a + 1]) << 32; r[p.voff + 2 * j] = uint(va) & ~3u; r[p.voff + 2 * j + 1] = uint(va >> 32); q[8 + s] = c[a + 3]; q[24 + s] = uint(va) & 3; }\n"
    "if (p.ibat) { uint a = p.ibat - 1; ulong va = ulong(c[a]) | ulong(c[a + 1]) << 32; r[p.voff + 2] = uint(va) & ~3u; r[p.voff + 3] = uint(va >> 32); q[0] = c[a + 3] == 42 ? 4 : 2; q[5] = uint(va) & 3; } } }\n";
typedef struct { uint64_t base; uint32_t max, st, ao, kind, uc, rl, r0, rs, np, vx, nv, vpp, voff, nvp, nq, b, m[36], pt[96]; uint32_t vbat[16], vs[36], ibat, tile, inst; } ind12;   /* nq: words of draw numbers */
static id<MTLComputePipelineState> ind12ps(void) { static id<MTLComputePipelineState> ps; static dispatch_once_t o1; dispatch_once(&o1, ^{ NSError *e = nil; id<MTLLibrary> lb = [g_dev newLibraryWithSource:ind12src options:nil error:&e]; id<MTLFunction> f = [lb newFunctionWithName:@"ind"]; if (f) ps = [g_dev newComputePipelineStateWithFunction:f error:&e]; if (!ps) fprintf(stderr, "d3d12: indirect pass: %s\n", e.description.UTF8String); }); return ps; }
static void ei12(t12 *l, t12 *s, uint32_t max, t12 *ab, uint64_t ao, t12 *cbuf, uint64_t co) { @autoreleasepool { lst *L = l->L; if (!s || !s->nargs || !max || !ab || !ab->buf || !l->cb) return; uint32_t ty = s->argt[s->nargs - 1][0]; if (ty > 2 && ty != 10) { once12("indirect argument kind not handled"); return; } /* 10: mesh dispatch, three numbers like a compute dispatch */ if (max > 65536) { once12("indirect draw limited to 65536 commands"); max = 65536; } int k = ty == 2;
    if (!L->pso || !L->pso->P || L->pso->P->compute != k || !L->rs[k]) return; L->few = !L->pso->P->fed; /* how many vertices is not known here; a pass over the screen makes its own */ if (k) await12_for(L->pso, W12_COMPUTE, 0); else if (!need12(l)) return; if (!L->pso->P->ok) return; struct pso12 *p = L->pso->P; int vx = !k && p->vx; uint16_t z = 0; ao += ab->at; if (cbuf) co += cbuf->at; id<MTLBuffer> db = ab->buf, rec = nil; uint64_t dof = ao, dst = s->stride, r0 = 0, rs = 0; int ns = 1; /* the stages that have root arguments of their own */
    if (s->nargs > 1 || (cbuf && cbuf->buf) || vx) { /* a small compute pass writes the draws that count, with each one's root arguments */
        id<MTLComputePipelineState> ps = ind12ps(); if (!ps) return;
        ind12 q = {0}; uint32_t at = 0; uint8_t rt[1024] = {0}; uint32_t q0[192] = {0}, opt[3][96] = {{0}}, onp[3] = {0}, len = L->rs[k]->rsize; if (len > 768) len = 768; memcpy(rt, L->root[k], len); uint8_t plain[1024]; memcpy(plain, rt, 1024); uint32_t nplain = len, vxlen = 0; q.nq = 64;
        for (uint32_t i = 0; i + 1 < s->nargs; i++) { const uint32_t *g = s->argt[i]; uint32_t n = g[0] == 5 ? g[3] : 2; if (g[0] == 3 || g[0] == 4) { if (!vx || (p->any && g[0] == 3)) { once12("indirect vertex or index buffer change without a converted vertex shader"); return; } if (g[0] == 3 && g[1] < 16) q.vbat[g[1]] = at + 1; if (g[0] == 4) q.ibat = at + 1; at += 4; continue; } if (g[0] < 3 || g[0] > 8) { once12("indirect argument kind not handled"); return; } if (g[1] >= (uint32_t)L->rs[k]->nrp) return; uint32_t d = L->rs[k]->rp[g[1]].off / 4 + (g[0] == 5 ? g[2] : 0); if (4 * (d + n) > 768) return; for (int j = 0; j < 3; j++) if (p->own[j] && !own_indirect(p->own[j], g[1], at, n, opt[j], &onp[j])) { once12("an indirect command changes root constants or a root buffer view of a shader from the game's files"); return; } q.pt[3 * q.np] = at; q.pt[3 * q.np + 1] = d; q.pt[3 * q.np++ + 2] = n; at += n; }
        if (vx) { if (L->topo == 11 || L->topo == 13) { once12("strip with neighbors into a geometry shader"); return; } if (!vxroot(l, ty == 1 && !q.ibat, q0, 0, rt, &len, q.m)) return; if (!p->any) for (int j = 2; j < p->np && j < 20; j++) q.vs[j] = p->vsl[j - 2]; vxlen = len; if (p->any) q.nq = 192; q.vx = 1; if (p->gsm) { q.tile = p->tile; q.inst = p->inst; } q.nv = p->nv; q.vpp = p->vpp; q.voff = p->voff / 4; q.nvp = p->np; }
        r0 = (32ull * max + 255) & ~255ull; rs = q.np || vx ? 1024 + 4 * q.nq : 0; ns = rs && own_any(p) ? k ? 1 : 3 : 1; rec = [g_dev newBufferWithLength:r0 + rs * max * ns options:MTLResourceStorageModePrivate]; if (!rec) return; q.base = rec.gpuAddress; q.max = max; q.st = s->stride / 4; q.ao = at; q.kind = ty; q.uc = cbuf && cbuf->buf; q.rl = rs ? (len + 3) / 4 : 0; q.r0 = r0 / 4; q.rs = rs / 4;
        id<MTLComputeCommandEncoder> e = comp12(l); [e memoryBarrierWithScope:MTLBarrierScopeBuffers]; [e setComputePipelineState:ps]; [e setBuffer:ab->buf offset:ao atIndex:20]; [e setBuffer:q.uc ? cbuf->buf : ab->buf offset:q.uc ? co : 0 atIndex:21]; [e setBuffer:rec offset:0 atIndex:22]; [e setBytes:q0 length:sizeof q0 atIndex:25];
        /* the first stage last: with merged stages it also writes the draws */
        for (int j = ns; j--;) { ind12 g = q; uint8_t own[1024] = {0}; const uint8_t *b = rt; if (vx && p->own[OWN_VS]) { /* rt is what the merged stages get, in their own order */ if (!j) { g.np = onp[0]; memcpy(g.pt, opt[0], sizeof g.pt); g.rl = (vxlen + 3) / 4; } else if (!p->own[j]) { b = plain; g.rl = (nplain + 3) / 4; } }
                if (rs && p->own[j] && !(vx && !j)) { len = own_bytes(L, k, p->own[j], (uint64_t *)own); b = own; g.rl = len / 4; g.np = onp[j]; memcpy(g.pt, opt[j], sizeof g.pt); } if (j) g.vx = 0; g.r0 = (r0 + rs * max * j) / 4;
            [e setBytes:&g length:sizeof g atIndex:23]; [e setBytes:b length:1024 atIndex:24]; [e dispatchThreads:MTLSizeMake(max, 1, 1) threadsPerThreadgroup:MTLSizeMake(max < 32 ? max : 32, 1, 1)]; [e memoryBarrierWithScope:MTLBarrierScopeBuffers]; }
        db = rec; dof = 0; dst = 32; L->seenb = 0; }
    uint64_t rp = ns > 1 ? rs * max : 0;     /* from one stage's root arguments to the next one's */
    for (uint32_t i = 0; i < max; i++, dof += dst) { if (k) { if (!disp12(l)) break; if (rs) { [l->ce setBuffer:rec offset:r0 + rs * i atIndex:2]; L->rdirty[1] = 1; } uint32_t *t = p->tg; [l->ce dispatchThreadgroupsWithIndirectBuffer:db indirectBufferOffset:dof threadsPerThreadgroup:MTLSizeMake(t[0], t[1], t[2])]; watch12(l); rec12_dispatch(l); continue; }
        if (ty == 10) { if (!p->mesh || !draw12(l)) break; if (rs) { [l->re setMeshBuffer:rec offset:r0 + rs * i atIndex:2]; [l->re setObjectBuffer:rec offset:r0 + 2 * rp + rs * i atIndex:2]; [l->re setFragmentBuffer:rec offset:r0 + rp + rs * i atIndex:2]; L->rdirty[0] = 1; } else meshroot(l);
            [l->re drawMeshThreadgroupsWithIndirectBuffer:db indirectBufferOffset:dof threadsPerObjectThreadgroup:MTLSizeMake(p->otg[0], p->otg[1], p->otg[2]) threadsPerMeshThreadgroup:MTLSizeMake(p->tg[0], p->tg[1], p->tg[2])]; continue; }
        if (!draw12(l)) break; if (p->gsm) { [l->re useResource:rec usage:MTLResourceUsageRead stages:MTLRenderStageObject | MTLRenderStageMesh]; [l->re setMeshBuffer:rec offset:r0 + rs * i atIndex:2]; [l->re setObjectBuffer:rec offset:r0 + rs * i atIndex:2]; [l->re setFragmentBuffer:rec offset:r0 + rp + rs * i atIndex:2]; L->rdirty[0] = 1; meshheaps(l);
            [l->re drawMeshThreadgroupsWithIndirectBuffer:db indirectBufferOffset:dof threadsPerObjectThreadgroup:MTLSizeMake(p->as ? p->tile : 1, 1, 1) threadsPerMeshThreadgroup:MTLSizeMake(p->tg[0], 1, 1)]; continue; }
        if (rs) { [l->re setVertexBuffer:rec offset:r0 + rs * i atIndex:2]; [l->re setFragmentBuffer:rec offset:r0 + rp + rs * i atIndex:2]; L->rdirty[0] = 1; }
        if (vx) { uint32_t a[5] = {0}; z = 0; [l->re useResource:rec usage:MTLResourceUsageRead stages:MTLRenderStageVertex]; [l->re setVertexBytes:a length:20 atIndex:4]; [l->re setVertexBytes:&z length:2 atIndex:5]; [l->re drawPrimitives:p->vout == 1 ? MTLPrimitiveTypePoint : p->vout == 2 ? MTLPrimitiveTypeLine : MTLPrimitiveTypeTriangle indirectBuffer:db indirectBufferOffset:dof]; continue; }
        int b32 = L->ib.fmt == 42; z = ty ? b32 ? 2 : 1 : 0; [l->re setVertexBuffer:db offset:dof atIndex:4]; [l->re setVertexBytes:&z length:2 atIndex:5]; if (!ty) { [l->re drawPrimitives:prim12(L->topo) indirectBuffer:db indirectBufferOffset:dof]; continue; }
        uint64_t off; id<MTLBuffer> ib = vafind(L->ib.va, &off); if (!ib) break; [l->re drawIndexedPrimitives:prim12(L->topo) indexType:b32 ? MTLIndexTypeUInt32 : MTLIndexTypeUInt16 indexBuffer:ib indexBufferOffset:off indirectBuffer:db indirectBufferOffset:dof]; }
    bury(rec, 0); } }
static t12 *pull12(struct pso12 *p, uint32_t nv) { static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER; if (nv < 1 || nv > 3 || !p->src) return 0;
    pthread_mutex_lock(&m); if (!p->pull[nv]) { pdesc d = *(pdesc *)p->src; d.c[4] = pass12[nv]; d.n[4] = 8; soon12(&d, &p->pull[nv]); } t12 *o = p->pull[nv]; pthread_mutex_unlock(&m); return o; }
G(ExecuteIndirect, void, t12 *s, uint32_t max, t12 *ab, uint64_t ao, t12 *cbuf, uint64_t co) { lst *L = l->L; int vb = 0; if (ab) draws12(l, ab->va); if (cbuf) draws12(l, cbuf->va); for (uint32_t i = 0; s && i + 1 < s->nargs; i++) vb |= s->argt[i][0] == 3 || s->argt[i][0] == 4;
    /* commands that change vertex or index buffers run the pipeline's form that reads its own vertices, then the list's own pipeline comes back */
    if (vb && L->pso && L->pso->P && !L->pso->P->compute && !L->pso->P->vx) { uint32_t tp = L->topo, nv = tp == 1 ? 1 : tp == 2 || tp == 3 ? 2 : 3; t12 *o = L->pso; L->few = !o->P->fed; if (!need12(l)) return; t12 *pv = pull12(o->P, nv); if (!pv) return; L->pso = pv; L->pdirty = 1; ei12(l, s, max, ab, ao, cbuf, co); L->pso = o; L->pdirty = 1; return; }
    ei12(l, s, max, ab, ao, cbuf, co); }
G(SetPipelineState, void, t12 *p) { if (l->L->pso != p) { l->L->pso = p; l->L->pdirty = 1; } }
/* 64-bit copy atomics and acceleration structure copies: no Metal form, so recorded as nothing and said once */
M(ID3D12GraphicsCommandList6, AtomicCopyBufferUINT, void, t12 *l, t12 *d, uint64_t dof, t12 *s, uint64_t sof, uint32_t n, void *a, void *b) { once12("atomic buffer copy ignored"); }
M(ID3D12GraphicsCommandList6, AtomicCopyBufferUINT64, void, t12 *l, t12 *d, uint64_t dof, t12 *s, uint64_t sof, uint32_t n, void *a, void *b) { once12("atomic buffer copy ignored"); }
M(ID3D12GraphicsCommandList4, EmitRaytracingAccelerationStructurePostbuildInfo, void, t12 *l, void *d, uint32_t n, const uint64_t *p) { once12("ray tracing build info ignored"); }
M(ID3D12GraphicsCommandList4, CopyRaytracingAccelerationStructure, void, t12 *l, uint64_t d, uint64_t s, uint32_t m) { once12("ray tracing copy ignored"); }
M(ID3D12GraphicsCommandList4, SetPipelineState1, void, t12 *l, t12 *p) { once12("ray tracing state ignored"); }
M(ID3D12GraphicsCommandList4, DispatchRays, void, t12 *l, void *d) { once12("ray dispatch ignored"); }
M(ID3D12GraphicsCommandList4, BuildRaytracingAccelerationStructure, void, t12 *l, void *d, uint32_t n, void *p) { once12("ray tracing build ignored"); }
static void setrs(t12 *l, int k, t12 *r) { lst *L = l->L; if (L->rs[k] == r) return; L->rs[k] = r; L->rdirty[k] = 1; memset(L->root[k], 0, sizeof L->root[k]); if (r && r->samp) { uint64_t a = r->samp.gpuAddress; memcpy(L->root[k] + r->sampoff, &a, 8); } }
G(SetGraphicsRootSignature, void, t12 *r) { setrs(l, 0, r); } G(SetComputeRootSignature, void, t12 *r) { setrs(l, 1, r); }
static void put(t12 *l, int k, uint32_t i, uint32_t off, const void *p, uint32_t n) { lst *L = l->L; if (!L->rs[k] || i >= (uint32_t)L->rs[k]->nrp) return; uint32_t o = L->rs[k]->rp[i].off + off; if (o + n <= 768) { memcpy(L->root[k] + o, p, n); L->rdirty[k] = 1; } }
static void ptab(t12 *l, int k, uint32_t i, const slot *s) { uint64_t a = s ? (place_slot((slot *)s), s->gva) : 0; put(l, k, i, 0, &a, 8); }
G(SetGraphicsRootDescriptorTable, void, uint32_t i, const slot *s) { ptab(l, 0, i, s); } G(SetComputeRootDescriptorTable, void, uint32_t i, const slot *s) { ptab(l, 1, i, s); }
G(SetGraphicsRoot32BitConstant, void, uint32_t i, uint32_t v, uint32_t o) { put(l, 0, i, 4 * o, &v, 4); } G(SetComputeRoot32BitConstant, void, uint32_t i, uint32_t v, uint32_t o) { put(l, 1, i, 4 * o, &v, 4); }
G(SetGraphicsRoot32BitConstants, void, uint32_t i, uint32_t n, const void *p, uint32_t o) { put(l, 0, i, 4 * o, p, 4 * n); } G(SetComputeRoot32BitConstants, void, uint32_t i, uint32_t n, const void *p, uint32_t o) { put(l, 1, i, 4 * o, p, 4 * n); }
#define RV(N, k) G(N, void, uint32_t i, uint64_t va) { put(l, k, i, 0, &va, 8); draws12(l, va); }
RV(SetGraphicsRootConstantBufferView, 0) RV(SetComputeRootConstantBufferView, 1) RV(SetGraphicsRootShaderResourceView, 0) RV(SetComputeRootShaderResourceView, 1) RV(SetGraphicsRootUnorderedAccessView, 0) RV(SetComputeRootUnorderedAccessView, 1)
G(SetDescriptorHeaps, void, uint32_t n, t12 **h) { for (uint32_t i = 0; i < n; i++) { int k = h[i]->htype == 1; if (l->L->hp[k] == h[i]) continue; l->L->hp[k] = h[i]; if (l->re) { [l->re setVertexBuffer:h[i]->buf offset:0 atIndex:k]; [l->re setFragmentBuffer:h[i]->buf offset:0 atIndex:k]; } if (l->ce) [l->ce setBuffer:h[i]->buf offset:0 atIndex:k]; } }
G(IASetPrimitiveTopology, void, uint32_t t) { l->L->topo = t; }
G(IASetIndexBuffer, void, const uint32_t *v) { if (v) memcpy(&l->L->ib, v, 16), draws12(l, l->L->ib.va); else memset(&l->L->ib, 0, 16); }
G(IASetVertexBuffers, void, uint32_t s, uint32_t n, const uint8_t *v) { for (uint32_t i = 0; i < n && s + i < 32; i++) { if (v) memcpy(&l->L->vb[s + i], v + 16 * i, 16), draws12(l, l->L->vb[s + i].va); else memset(&l->L->vb[s + i], 0, 16); } l->L->vbdirty = 1; }
G(RSSetViewports, void, uint32_t n, const float *v) { if (n > 16) n = 16; l->L->nvp = n; memcpy(l->L->vp, v, 24 * n); l->L->sdirty = 1; }
G(RSSetScissorRects, void, uint32_t n, const int32_t *v) { if (n > 16) n = 16; l->L->nsc = n; memcpy(l->L->sc, v, 16 * n); l->L->sdirty = 1; }
G(OMSetBlendFactor, void, const float *f) { for (int i = 0; i < 4; i++) l->L->bf[i] = f ? f[i] : 1; l->L->sdirty = 1; }
G(OMSetStencilRef, void, uint32_t r) { l->L->sref = r; l->L->sdirty = 1; }
M(ID3D12GraphicsCommandList1, OMSetDepthBounds, void, t12 *l, float a, float b) {} M(ID3D12GraphicsCommandList1, SetSamplePositions, void, t12 *l, uint32_t a, uint32_t b, void *p) {} M(ID3D12GraphicsCommandList1, SetViewInstanceMask, void, t12 *l, uint32_t m) {} M(ID3D12GraphicsCommandList1, SetProtectedResourceSession_, void, t12 *l, void *p) {}
M(ID3D12GraphicsCommandList5, RSSetShadingRate, void, t12 *l, uint32_t r, void *c) {} M(ID3D12GraphicsCommandList5, RSSetShadingRateImage, void, t12 *l, void *r) {}
static void setrt(t12 *l, int n, const slot *rt, const slot *ds) { lst *L = l->L; int ch = n != L->nrt || !!ds != L->hasds || (ds && !same(ds, &L->ds)); for (int i = 0; i < n && !ch; i++) if (!same(&rt[i], &L->rt[i])) ch = 1; if (!ch && l->re) return; if (l->re) endl(l); L->counted = 0; L->nrt = n; memset(L->rt, 0, sizeof L->rt); for (int i = 0; i < n; i++) L->rt[i] = rt[i], copies12(l, rt[i].res); L->hasds = ds && ds->tex; if (ds) L->ds = *ds; else memset(&L->ds, 0, sizeof L->ds); }
G(OMSetRenderTargets, void, uint32_t n, slot **h, int single, slot **d) { @autoreleasepool { slot r[8]; if (n > 8) n = 8; for (uint32_t i = 0; i < n; i++) r[i] = single ? h[0][i] : *h[i]; slot ds; int hd = d && *d; if (hd) ds = **d; setrt(l, n, r, hd ? &ds : 0); } }
static void addclr(t12 *l, const slot *s, const float *c, uint32_t fl, float d, uint32_t st) { lst *L = l->L; if (!s->tex || !l->cb) return; copies12(l, s->res); if (l->re) endl(l); if (L->nclr == 16) flushclr(l); if (l->ce || l->be) endl(l); int i = L->nclr++; L->clr[i].s = *s; L->clr[i].fl = fl; L->clr[i].d = d; L->clr[i].st = st; if (!fl && s->res) s->res->cleared = g12frame + 1; if (c) memcpy(L->clr[i].c, c, 16); }
/* not the whole target: more than one rectangle counts as that too, since together they may not cover it */
static int part(const slot *s, uint32_t n, const int32_t *r) { if (!n || !r) return 0; for (uint32_t i = 0; i < n; i++, r += 4) if (r[0] <= 0 && r[1] <= 0 && r[2] >= (int)mipd(s->tex.width, s->level) && r[3] >= (int)mipd(s->tex.height, s->level)) return 0; return 1; }
G(ClearRenderTargetView, void, slot *s, const float *c, uint32_t n, const int32_t *r) { @autoreleasepool { if (s->tex && part(s, n, r)) { clear_part(l, s, c, 0, 0, 0, n, r); return; } addclr(l, s, c, 0, 0, 0); } }
G(ClearDepthStencilView, void, slot *s, uint32_t fl, float d, uint8_t st, uint32_t n, const int32_t *r) { @autoreleasepool { if (s->tex && part(s, n, r)) { if (fl & 3) clear_part(l, s, 0, fl & 3, d, st, n, r); return; } addclr(l, s, 0, fl & 3, d, st); } }
/* clearing through a writable view: the value is laid out as memory and copied */
static void clearuav(t12 *l, slot *s, const uint32_t *v, int isf) { if (!s || !s->res || !l->cb) return; t12 *r = s->res; copies12(l, r); const float *f = (float *)v;
    if (r->buf) { uint64_t off = s->e[0] - r->va, n = s->count; uint32_t w = v[0]; if (!n) return; uint32_t bpp = s->fmt ? fi(s->fmt, 0).bpp : 4; id<MTLBlitCommandEncoder> e = blit12(l); if (bpp == 2) w = (isf ? 0 : v[0] & 0xffff) * 0x10001u; else if (bpp == 1) w = (v[0] & 0xff) * 0x01010101u; uint8_t b = w; if ((w & 0xff) * 0x01010101u == w && (bpp <= 4 || (v[1] == w && (bpp == 8 || (v[2] == w && v[3] == w))))) { [e fillBuffer:r->buf range:NSMakeRange(r->at + off, n & ~3ull) value:b]; return; }
        id<MTLBuffer> t = [g_dev newBufferWithLength:n options:MTLResourceStorageModeShared]; uint32_t *q = t.contents; for (uint64_t i = 0; i < n / 4; i++) q[i] = bpp > 4 ? v[i % (bpp / 4)] : w; [e copyFromBuffer:t sourceOffset:0 toBuffer:r->buf destinationOffset:r->at + off size:n & ~3ull]; [t release]; return; }
    id<MTLTexture> x = s->tex; MTLPixelFormat pf = x.pixelFormat; uint32_t px[4] = {0}, bpp = fi(s->fmt ? s->fmt : RD32(r->desc, 32), 0).bpp, fm = s->fmt ? s->fmt : RD32(r->desc, 32); int comp = 0, bits_ = 0; switch (fm) { case 1: case 2: case 3: case 4: comp = 4; bits_ = 32; break; case 15: case 16: case 17: case 18: comp = 2; bits_ = 32; break; case 39: case 41: case 42: case 43: comp = 1; bits_ = 32; break; case 9: case 10: case 11: case 12: case 13: case 14: comp = 4; bits_ = 16; break; case 33: case 34: case 35: case 36: case 37: case 38: comp = 2; bits_ = 16; break; case 53: case 54: case 56: case 57: case 58: case 59: comp = 1; bits_ = 16; break; case 27: case 28: case 29: case 30: case 31: case 32: case 87: case 88: comp = 4; bits_ = 8; break; case 48: case 49: case 50: case 51: case 52: comp = 2; bits_ = 8; break; case 60: case 61: case 62: case 63: case 64: comp = 1; bits_ = 8; break; }
    for (int c = 0; c < comp; c++) { if (bits_ == 32) px[c] = v[c]; else if (bits_ == 16) { uint16_t h = v[c]; if (isf) { if (fm == 10 || fm == 34 || fm == 54) { __fp16 g = f[c]; memcpy(&h, &g, 2); } else h = f[c] <= 0 ? 0 : f[c] >= 1 ? 65535 : f[c] * 65535 + .5f; } ((uint16_t *)px)[c] = h; } else ((uint8_t *)px)[c] = isf ? (f[c] <= 0 ? 0 : f[c] >= 1 ? 255 : f[c] * 255 + .5f) : v[c]; }
    if (!comp) { int nz = 0; for (int i = 0; i < 4; i++) nz |= v[i]; if (nz) once12("writable view cleared to zero instead (packed format)"); }
    uint32_t w = x.width, h = x.height, d = x.textureType == MTLTextureType3D ? x.depth : 1; uint64_t row = (uint64_t)w * bpp, n = row * h * d; id<MTLBuffer> t = [g_dev newBufferWithLength:n options:MTLResourceStorageModeShared]; uint8_t *q = t.contents; int z = !px[0] && !px[1] && !px[2] && !px[3]; if (!z) for (uint64_t i = 0; i < n; i += bpp) memcpy(q + i, px, bpp); id<MTLBlitCommandEncoder> e = blit12(l); for (uint32_t a = 0; a < (x.textureType == MTLTextureType2DArray ? x.arrayLength : 1); a++) [e copyFromBuffer:t sourceOffset:0 sourceBytesPerRow:row sourceBytesPerImage:row * h sourceSize:MTLSizeMake(w, h, d) toTexture:x destinationSlice:a destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)]; [t release]; }
G(ClearUnorderedAccessViewUint, void, const slot *g, slot *c, t12 *r, const uint32_t *v, uint32_t n, const int32_t *rc) { @autoreleasepool { clearuav(l, c, v, 0); } }
G(ClearUnorderedAccessViewFloat, void, const slot *g, slot *c, t12 *r, const uint32_t *v, uint32_t n, const int32_t *rc) { @autoreleasepool { clearuav(l, c, v, 1); } }
G(DiscardResource, void, t12 *r, const void *d) {}
static void sent12(t12 *l, const t12 *from, uint64_t n) { if (from->heap == 2) l->L->nup++, l->L->upb += n; }     /* out of the program's upload memory */
G(CopyBufferRegion, void, t12 *d, uint64_t dof, t12 *s, uint64_t so, uint64_t n) { @autoreleasepool { if (n && (l->cb || l->L->noting)) sent12(l, s, n), copies12(l, d), copies12(l, s), copy_in12(l, d, dof, s, so, n); } }
/* 0: the level is not kept */
static int sub12(t12 *r, uint32_t s, uint32_t *m, uint32_t *a, uint32_t *pl) { uint32_t mips = r->tex.mipmapLevelCount + r->skip, arr = r->tex.textureType == MTLTextureType3D ? 1 : r->tex.arrayLength; *m = s % mips; *a = s / mips % arr; *pl = s / mips / arr; return level12(r, m); }
static MTLBlitOption opt12(t12 *r, uint32_t pl) { return r->tex.pixelFormat == MTLPixelFormatDepth32Float_Stencil8 ? (pl ? MTLBlitOptionStencilFromDepthStencil : MTLBlitOptionDepthFromDepthStencil) : MTLBlitOptionNone; }
/* A copy between two formats copies bits. A view of the source in the other format does it, if Metal makes one: not of a texture that has a format of its own (tdesc), nor of depth */
static int deep12(MTLPixelFormat f) { return f == MTLPixelFormatDepth32Float || f == MTLPixelFormatDepth16Unorm || f == MTLPixelFormatDepth32Float_Stencil8; }
static int apart12(const t12 *s, const t12 *d) { return s->tex.sampleCount < 2 && !alike12(s->tex.pixelFormat, d->tex.pixelFormat) && (!(s->tex.usage & MTLTextureUsagePixelFormatView) || deep12(s->tex.pixelFormat) || deep12(d->tex.pixelFormat)); }
/* through a buffer, block by block: also uncompressed texels written as compressed blocks, or the reverse */
static void thru12(id<MTLBlitCommandEncoder> e, t12 *s, uint32_t sm, uint32_t sa, MTLOrigin so, MTLSize z, t12 *d, uint32_t m, uint32_t a, MTLOrigin o) {
    fmtinfo fs = fi(RD32(s->desc, 32), 0), fd = fi(RD32(d->desc, 32), 0); uint32_t sb = planes12(s->desc) == 2 ? 4 : fs.bpp, db = planes12(d->desc) == 2 ? 4 : fd.bpp; if (!fs.blk || !fd.blk || !sb || sb != db) { once12("texture copy between formats of different sizes skipped"); return; }
    NSUInteger bw = (z.width + fs.blk - 1) / fs.blk, bh = (z.height + fs.blk - 1) / fs.blk, dw = bw * fd.blk, dh = bh * fd.blk, mw = mipd(d->tex.width, m), mh = mipd(d->tex.height, m); if (o.x >= mw || o.y >= mh) return; if (o.x + dw > mw) dw = mw - o.x; if (o.y + dh > mh) dh = mh - o.y;
    NSUInteger row = bw * sb, img = row * bh; id<MTLBuffer> t = [g_dev newBufferWithLength:img * z.depth options:MTLResourceStorageModePrivate]; if (!t) return;
    [e copyFromTexture:s->tex sourceSlice:sa sourceLevel:sm sourceOrigin:so sourceSize:z toBuffer:t destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:img options:opt12(s, 0)];
    [e copyFromBuffer:t sourceOffset:0 sourceBytesPerRow:row sourceBytesPerImage:img sourceSize:MTLSizeMake(dw, dh, z.depth) toTexture:d->tex destinationSlice:a destinationLevel:m destinationOrigin:o options:opt12(d, 0)]; bury(t, 0); }
G(CopyTextureRegion, void, const uint8_t *D, uint32_t dx, uint32_t dy, uint32_t dz, const uint8_t *S, const uint32_t *b) { @autoreleasepool { if (!real12(l)) return; t12 *d = *(t12 **)D, *s = *(t12 **)S; copies12(l, d); copies12(l, s); uint32_t dt = RD32(D, 8), st = RD32(S, 8); id<MTLBlitCommandEncoder> e = blit12(l); uint32_t m, a, p, m2, a2, p2;
    if (d->buf && s->buf) { once12("texture copy between buffers skipped"); return; }
    if (dt == 0 && st == 1) { if (!sub12(d, RD32(D, 16), &m, &a, &p)) return; uint32_t w = RD32(S, 28), h = RD32(S, 32), z = RD32(S, 36), pit = RD32(S, 40); uint64_t off = RD64(S, 16); fmtinfo f = fi(RD32(S, 24), 0); if (!f.bpp) f = fi(RD32(S, 24), 1); if (planes12(d->desc) == 2) f.bpp = p ? 1 : 4; uint32_t x0 = 0, y0 = 0, z0 = 0; if (b) { x0 = b[0]; y0 = b[1]; z0 = b[2]; w = b[3] - b[0]; h = b[4] - b[1]; z = b[5] - b[2]; } uint32_t bh = (RD32(S, 32) + f.blk - 1) / f.blk; off += (uint64_t)z0 * pit * bh + (uint64_t)(y0 / f.blk) * pit + (x0 / f.blk) * f.bpp; uint32_t mw = mipd(d->tex.width, m), mh = mipd(d->tex.height, m); if (dx + w > mw) w = mw - dx; if (dy + h > mh) h = mh - dy; if (!w || !h) return;
        written12(d, m, a, dx, dy, w, h); sent12(l, s, (uint64_t)pit * bh * (z ? z : 1)); [e copyFromBuffer:s->buf sourceOffset:s->at + off sourceBytesPerRow:pit sourceBytesPerImage:(uint64_t)pit * bh sourceSize:MTLSizeMake(w, h, z ? z : 1) toTexture:d->tex destinationSlice:a destinationLevel:m destinationOrigin:MTLOriginMake(dx, dy, dz) options:opt12(d, p)]; return; }
    if (dt == 1 && st == 0) { if (!sub12(s, RD32(S, 16), &m, &a, &p)) { once12("the largest level of a texture kept at half its size is not copied to a buffer"); return; } uint32_t pit = RD32(D, 40); uint64_t off = RD64(D, 16); fmtinfo f = fi(RD32(D, 24), 0); if (!f.bpp) f = fi(RD32(D, 24), 1); if (planes12(s->desc) == 2) f.bpp = p ? 1 : 4; uint32_t x0 = 0, y0 = 0, z0 = 0, w = mipd(s->tex.width, m), h = mipd(s->tex.height, m), z = s->tex.textureType == MTLTextureType3D ? mipd(s->tex.depth, m) : 1; if (b) { x0 = b[0]; y0 = b[1]; z0 = b[2]; w = b[3] - b[0]; h = b[4] - b[1]; z = b[5] - b[2]; } uint32_t bh = (RD32(D, 32) + f.blk - 1) / f.blk; off += (uint64_t)dz * pit * bh + (uint64_t)(dy / f.blk) * pit + (dx / f.blk) * f.bpp;
        [e copyFromTexture:s->tex sourceSlice:a sourceLevel:m sourceOrigin:MTLOriginMake(x0, y0, z0) sourceSize:MTLSizeMake(w, h, z) toBuffer:d->buf destinationOffset:d->at + off destinationBytesPerRow:pit destinationBytesPerImage:(uint64_t)pit * bh options:opt12(s, p)]; return; }
    if (dt == 0 && st == 0) { if (!sub12(d, RD32(D, 16), &m, &a, &p)) return; if (!sub12(s, RD32(S, 16), &m2, &a2, &p2)) { once12("the largest level of a texture kept at half its size is not copied to another"); return; } if (p || p2) { once12("stencil plane copy skipped"); return; } uint32_t x0 = 0, y0 = 0, z0 = 0, w = mipd(s->tex.width, m2), h = mipd(s->tex.height, m2), z = s->tex.textureType == MTLTextureType3D ? mipd(s->tex.depth, m2) : 1; if (b) { x0 = b[0]; y0 = b[1]; z0 = b[2]; w = b[3] - b[0]; h = b[4] - b[1]; z = b[5] - b[2]; } fmtinfo fs = fi(RD32(s->desc, 32), 0), fd = fi(RD32(d->desc, 32), 0);
        if (fs.blk && fd.blk) written12(d, m, a, dx, dy, (w + fs.blk - 1) / fs.blk * fd.blk, (h + fs.blk - 1) / fs.blk * fd.blk);
        if (fs.blk && fd.blk && (fs.blk != fd.blk || apart12(s, d))) { thru12(e, s, m2, a2, MTLOriginMake(x0, y0, z0), MTLSizeMake(w, h, z), d, m, a, MTLOriginMake(dx, dy, dz)); return; }
        id<MTLTexture> src = s->tex; if (src.pixelFormat != d->tex.pixelFormat && fi(RD32(s->desc, 32), 0).blk == fi(RD32(d->desc, 32), 0).blk) { id<MTLTexture> v = view12(s, d->tex.pixelFormat, src.textureType, 0, src.mipmapLevelCount, 0, src.arrayLength, 0x1688); if (v) src = v; }
        [e copyFromTexture:src sourceSlice:a2 sourceLevel:m2 sourceOrigin:MTLOriginMake(x0, y0, z0) sourceSize:MTLSizeMake(w, h, z) toTexture:d->tex destinationSlice:a destinationLevel:m destinationOrigin:MTLOriginMake(dx, dy, dz)]; } } }
G(CopyResource, void, t12 *d, t12 *s) { @autoreleasepool { if (!(l->L->noting && d->buf && s->buf) && !real12(l)) return; copies12(l, d); copies12(l, s); id<MTLBlitCommandEncoder> e = l->cb ? blit12(l) : nil; if (d->buf && s->buf) { uint64_t n = RD64(d->desc, 16) < RD64(s->desc, 16) ? RD64(d->desc, 16) : RD64(s->desc, 16); sent12(l, s, n); copy_in12(l, d, 0, s, 0, n); } else if (d->tex && s->tex) { id<MTLTexture> src = s->tex; if (d->tiles) for (uint32_t m = 0; m < d->tex.mipmapLevelCount; m++) for (uint32_t a = 0; a < d->tex.arrayLength; a++) written12(d, m, a, 0, 0, 0, 0);
        if (s->skip != d->skip) { if (s->skip) once12("the largest level of a texture kept at half its size is not copied to another"); uint32_t mips = MIN(src.mipmapLevelCount + s->skip, d->tex.mipmapLevelCount + d->skip), arr = MIN(src.arrayLength, d->tex.arrayLength);   /* the levels that both have */
            for (uint32_t m = MAX(s->skip, d->skip); m < mips; m++) for (uint32_t a = 0; a < arr; a++) thru12(e, s, m - s->skip, a, MTLOriginMake(0, 0, 0), MTLSizeMake(mipd(src.width, m - s->skip), mipd(src.height, m - s->skip), 1), d, m - d->skip, a, MTLOriginMake(0, 0, 0)); return; }
        if (apart12(s, d)) { int deep = src.textureType == MTLTextureType3D; for (uint32_t m = 0; m < src.mipmapLevelCount && m < d->tex.mipmapLevelCount; m++) for (uint32_t a = 0; a < (deep ? 1 : src.arrayLength) && a < (deep ? 1 : d->tex.arrayLength); a++) thru12(e, s, m, a, MTLOriginMake(0, 0, 0), MTLSizeMake(mipd(src.width, m), mipd(src.height, m), deep ? mipd(src.depth, m) : 1), d, m, a, MTLOriginMake(0, 0, 0)); return; }
        if (src.pixelFormat != d->tex.pixelFormat) src = view12(s, d->tex.pixelFormat, src.textureType, 0, src.mipmapLevelCount, 0, src.arrayLength, 0x1688); if (src) [e copyFromTexture:src toTexture:d->tex]; } } }
G(CopyTiles, void, void *a, void *b, void *c, void *d, uint64_t o, uint32_t f) { once12("tile copy ignored"); }
static void resolve12(t12 *l, t12 *d, uint32_t ds, t12 *s, uint32_t ss, uint32_t f) { copies12(l, d); copies12(l, s); uint32_t m, a, p, m2, a2, p2; sub12(d, ds, &m, &a, &p); sub12(s, ss, &m2, &a2, &p2); written12(d, m, a, 0, 0, 0, 0); flushclr(l); endl(l); MTLRenderPassDescriptor *r = [MTLRenderPassDescriptor renderPassDescriptor]; MTLPixelFormat pf = vpf(s, f); r.colorAttachments[0].texture = view12(s, pf, s->tex.textureType, 0, 1, 0, s->tex.arrayLength, 0x1688); r.colorAttachments[0].slice = a2; r.colorAttachments[0].resolveTexture = view12(d, pf, d->tex.textureType, 0, d->tex.mipmapLevelCount, 0, d->tex.arrayLength, 0x1688); r.colorAttachments[0].resolveSlice = a; r.colorAttachments[0].resolveLevel = m; r.colorAttachments[0].loadAction = MTLLoadActionLoad; r.colorAttachments[0].storeAction = MTLStoreActionStoreAndMultisampleResolve; id<MTLRenderCommandEncoder> e = [l->cb renderCommandEncoderWithDescriptor:r]; [e waitForFence:g12f[qidx(l->ltype)] beforeStages:MTLRenderStageVertex]; [e updateFence:g12f[qidx(l->ltype)] afterStages:MTLRenderStageFragment]; [e endEncoding]; }
G(ResolveSubresource, void, t12 *d, uint32_t ds, t12 *s, uint32_t ss, uint32_t f) { @autoreleasepool { if (l->cb && s->tex.sampleCount > 1) resolve12(l, d, ds, s, ss, f); } }
M(ID3D12GraphicsCommandList1, ResolveSubresourceRegion, void, t12 *l, t12 *d, uint32_t ds, uint32_t x, uint32_t y, t12 *s, uint32_t ss, void *r, uint32_t f, uint32_t mode) { @autoreleasepool { if (l->cb && s->tex.sampleCount > 1) resolve12(l, d, ds, s, ss, f); } }
static void barr12(t12 *l, uint32_t n, const uint8_t *b) { order12(l, n, b); for (uint32_t i = 0; i < n; i++) if (RD32(b + 32 * i, 0) == 1) { flushclr(l); endl(l); return; }   /* other textures in the same memory */
    if (l->ce) [l->ce memoryBarrierWithScope:MTLBarrierScopeBuffers | MTLBarrierScopeTextures]; else if (l->re) { for (uint32_t i = 0; i < n; i++) if (RD32(b + 32 * i, 0) == 2) { [l->re memoryBarrierWithScope:MTLBarrierScopeBuffers | MTLBarrierScopeTextures afterStages:MTLRenderStageFragment beforeStages:MTLRenderStageVertex]; return; } endl(l); } }
static void twin12(t12 *l, t12 *c) { t12 *u = c->twin; if (!u || !c->tex || !u->tex) return; uint32_t bpp = fi(RD32(c->desc, 32), 0).bpp; NSUInteger k = c->skip, ms = MIN(u->tex.mipmapLevelCount, c->tex.mipmapLevelCount + k); for (NSUInteger m = 0; m + k < ms; m++) for (NSUInteger a = 0; a < c->tex.arrayLength; a++) { NSUInteger w = mipd(u->tex.width, m + k), h = mipd(u->tex.height, m + k), cw = mipd(c->tex.width, m), ch = mipd(c->tex.height, m); written12(c, (uint32_t)m, (uint32_t)a, 0, 0, 0, 0); id<MTLBuffer> t = [g_dev newBufferWithLength:w * h * bpp options:MTLResourceStorageModePrivate]; if (!t) continue; id<MTLBlitCommandEncoder> e = blit12(l);
    [e copyFromTexture:u->tex sourceSlice:a sourceLevel:m + k sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1) toBuffer:t destinationOffset:0 destinationBytesPerRow:w * bpp destinationBytesPerImage:w * h * bpp]; [e copyFromBuffer:t sourceOffset:0 sourceBytesPerRow:w * bpp sourceBytesPerImage:w * h * bpp sourceSize:MTLSizeMake(cw, ch, 1) toTexture:c->tex destinationSlice:a destinationLevel:m destinationOrigin:MTLOriginMake(0, 0, 0)]; bury(t, 0); } }
/* a game that writes compressed blocks through a plain texture on the same memory says so once, before the write; the blocks are carried over when the work after that has been recorded */
static void arm12(t12 *l) { lst *L = l->L; if (!L->narm || !L->armuse) return; L->armuse = 0; for (int i = 0; i < L->narm; i++) twin12(l, L->arm[i]); if (--L->armleft <= 0) L->narm = 0; }
G(ResourceBarrier, void, uint32_t n, const uint8_t *b) { @autoreleasepool { if (l->cb && l->L->narm) arm12(l); barr12(l, n, b); if (!l->cb) return; lst *L = l->L;
    for (uint32_t i = 0; i < n; i++) { const uint8_t *q = b + 32 * i; if (RD32(q, 0) != 1) continue; t12 *x = (t12 *)RD64(q, 8), *y = (t12 *)RD64(q, 16), *c = 0; if (y && y->twin && fi(RD32(y->desc, 32), 0).blk == 4) twin12(l, y); else if (y && y->twin) c = y->twin; else if (x && x->twin && !y) c = fi(RD32(x->desc, 32), 0).blk == 4 ? x : x->twin; if (!c) continue; int k = 0; while (k < L->narm && L->arm[k] != c) k++; if (k == L->narm && k < 8) L->arm[L->narm++] = c; L->armleft = 1; L->armuse = 0; } } }
M(ID3D12GraphicsCommandList2, WriteBufferImmediate, void, t12 *l, uint32_t n, const uint64_t *p, const uint32_t *m) { @autoreleasepool { for (uint32_t i = 0; i < n; i++) { uint64_t off; id<MTLBuffer> b = vafind(p[2 * i], &off); if (!b || !real12(l)) continue; draws12(l, p[2 * i]); id<MTLBuffer> t = [g_dev newBufferWithBytes:&p[2 * i + 1] length:4 options:MTLResourceStorageModeShared]; [blit12(l) copyFromBuffer:t sourceOffset:0 toBuffer:b destinationOffset:off size:4]; [t release]; } } }
/* a bundle records the calls a bundle may make (pointed-to data copied) and they are made again on each list that runs it */
#define BUNDLE12(X) X(0, DrawInstanced) X(1, DrawIndexedInstanced) X(2, Dispatch) X(3, SetPipelineState) X(4, SetDescriptorHeaps) X(5, SetComputeRootSignature) X(6, SetGraphicsRootSignature) \
    X(7, SetComputeRootDescriptorTable) X(8, SetGraphicsRootDescriptorTable) X(9, SetComputeRoot32BitConstant) X(10, SetGraphicsRoot32BitConstant) X(11, SetComputeRoot32BitConstants) X(12, SetGraphicsRoot32BitConstants) \
    X(13, SetComputeRootConstantBufferView) X(14, SetGraphicsRootConstantBufferView) X(15, SetComputeRootShaderResourceView) X(16, SetGraphicsRootShaderResourceView) X(17, SetComputeRootUnorderedAccessView) \
    X(18, SetGraphicsRootUnorderedAccessView) X(19, IASetPrimitiveTopology) X(20, IASetIndexBuffer) X(21, IASetVertexBuffers) X(22, OMSetBlendFactor) X(23, OMSetStencilRef) X(24, ExecuteIndirect) X(25, DispatchMesh)
typedef WINAPI64 uint64_t (*bfn12)(t12 *, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t);
static const char *bname12[] = {
#define BN(i, n) #n,
BUNDLE12(BN) };
static bfn12 breal12[26];
typedef struct { uint32_t k, dl, ds, pad; uint64_t a[6]; } brec12;
static uint64_t brec(t12 *l, uint32_t k, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) { brec12 r = {k, 0, 0, 0, {a, b, c, d, e, f}}; const void *src = 0;
    switch (k) { case 11: case 12: src = (void *)c; r.dl = 4 * (uint32_t)b; r.ds = 2; break; case 21: src = (void *)c; r.dl = 16 * (uint32_t)b; r.ds = 2; break; case 20: src = (void *)a; r.dl = 16; r.ds = 0; break; case 4: src = (void *)b; r.dl = 8 * (uint32_t)a; r.ds = 1; break; case 22: src = (void *)a; r.dl = 16; r.ds = 0; break; }
    if (!src) r.dl = 0; r.dl = (r.dl + 7) & ~7u; [l->blog appendBytes:&r length:sizeof r]; if (r.dl) [l->blog appendBytes:src length:r.dl]; return 0; }
#define BT(i, n) static WINAPI64 uint64_t bt12_##n(t12 *l, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) { return brec(l, i, a, b, c, d, e, f); }
BUNDLE12(BT)
static WINAPI64 uint32_t bclose12(t12 *l) { return 0; }
static WINAPI64 uint32_t breset12(t12 *l, t12 *a, t12 *ps) { [l->blog setLength:0]; if (ps) brec(l, 3, (uint64_t)ps, 0, 0, 0, 0, 0); return 0; }
static void **bvt12(void) { static void **v; if (v) return v; const char *I = "ID3D12GraphicsCommandList6"; void **base = vtfor(I); int n = 0, at = -1; for (size_t k = 0; k < sizeof vt_all / sizeof *vt_all; k++) if (!strcmp(vt_all[k].iface, I)) at = (int)k; if (at < 0) return base;
    while (vt_all[at].m[n]) n++; void **w = calloc(n, 8); memcpy(w, base, 8 * n); void *th[] = {
#define BP(i, n) (void *)bt12_##n,
BUNDLE12(BP) };
    for (int j = 0; j < n; j++) { const char *m = vt_all[at].m[j]; if (!strcmp(m, "Close")) w[j] = (void *)bclose12; else if (!strcmp(m, "Reset")) w[j] = (void *)breset12; else for (int i = 0; i < 26; i++) if (!strcmp(m, bname12[i])) { breal12[i] = (bfn12)base[j]; w[j] = th[i]; } }
    return v = w; }
G(ExecuteBundle, void, t12 *b) { if (!b || !b->blog) return; const uint8_t *p = b->blog.bytes, *e = p + b->blog.length;
    while (p + sizeof(brec12) <= e) { brec12 r; memcpy(&r, p, sizeof r); p += sizeof r; uint64_t a[6]; memcpy(a, r.a, sizeof a); if (r.dl) a[r.ds] = (uint64_t)p; p += r.dl; if (r.k < 26 && breal12[r.k]) breal12[r.k](l, a[0], a[1], a[2], a[3], a[4], a[5]); } }
G(SOSetTargets, void, uint32_t s, uint32_t n, void *v) { once12("stream output ignored"); }
G(SetPredication, void, t12 *b, uint64_t o, uint32_t op) { if (b) once12("predication ignored"); }
G(SetMarker, void, uint32_t m, const void *d, uint32_t n) {} G(BeginEvent, void, uint32_t m, const void *d, uint32_t n) {} G(EndEvent, void) {}
M(ID3D12GraphicsCommandList4, InitializeMetaCommand, void, t12 *l, void *a, void *b, uint64_t n) {} M(ID3D12GraphicsCommandList4, ExecuteMetaCommand, void, t12 *l, void *a, void *b, uint64_t n) {}
M(ID3D12GraphicsCommandList3, SetProtectedResourceSession, void, t12 *l, void *p) {}
M(ID3D12GraphicsCommandList6, DispatchMesh, void, t12 *l, uint32_t x, uint32_t y, uint32_t z) { @autoreleasepool { lst *L = l->L; if (!x || !y || !z || !L->pso || !L->pso->P || !L->pso->P->mesh) return; L->few = 1; if (!draw12(l)) return; struct pso12 *p = L->pso->P; id<MTLRenderCommandEncoder> e = l->re;
    meshroot(l);
    [e drawMeshThreadgroups:MTLSizeMake(x, y, z) threadsPerObjectThreadgroup:MTLSizeMake(p->otg[0], p->otg[1], p->otg[2]) threadsPerMeshThreadgroup:MTLSizeMake(p->tg[0], p->tg[1], p->tg[2])]; } }
M(ID3D12GraphicsCommandList4, BeginRenderPass, void, t12 *l, uint32_t n, const uint8_t *rt, const uint8_t *ds, uint32_t fl) { @autoreleasepool { slot r[8], d; if (n > 8) n = 8; for (uint32_t i = 0; i < n; i++) r[i] = **(slot **)(rt + 80 * i); if (ds) d = **(slot **)ds; if (l->re) endl(l); for (uint32_t i = 0; i < n; i++) { const uint8_t *q = rt + 80 * i; if (RD32(q, 8) == 2) addclr(l, &r[i], (float *)(q + 16), 0, 0, 0); } if (ds) { uint32_t f = (RD32(ds, 8) == 2 ? 1 : 0) | (RD32(ds, 32) == 2 ? 2 : 0); if (f) addclr(l, &d, 0, f, *(float *)(ds + 16), ds[44]); } setrt(l, n, r, ds ? &d : 0); } }
M(ID3D12GraphicsCommandList4, EndRenderPass, void, t12 *l) { @autoreleasepool { if (l->L->nclr) flushclr(l); endl(l); } }
/* ---- queries */
M(ID3D12Device, CreateQueryHeap, uint32_t, t12 *t, const uint32_t *d, const void *iid, t12 **o) { t12 *q = mk12(T_QH, "ID3D12QueryHeap", "ID3D12Object ID3D12DeviceChild ID3D12Pageable"); q->htype = d[0]; q->nslots = d[1]; q->buf = [g_dev newBufferWithLength:(d[1] + 1) * (d[0] == 2 ? 88 : 8) options:MTLResourceStorageModeShared]; resident(q->buf, 1); *o = q; return 0; }
G(BeginQuery, void, t12 *h, uint32_t ty, uint32_t i) { @autoreleasepool { if (ty > 1) return; lst *L = l->L; if (L->vis != h->buf) { endl(l); L->vis = h->buf; } L->vismode = ty ? MTLVisibilityResultModeBoolean : MTLVisibilityResultModeCounting; L->visoff = 8 * i; if (l->re) [l->re setVisibilityResultMode:L->vismode offset:L->visoff]; } }
G(EndQuery, void, t12 *h, uint32_t ty, uint32_t i) { @autoreleasepool { if (ty == 2) { ((uint64_t *)h->buf.contents)[i] = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); return; } if (ty > 1) return; l->L->vismode = 0; if (l->re) [l->re setVisibilityResultMode:MTLVisibilityResultModeDisabled offset:0]; } }
G(ResolveQueryData, void, t12 *h, uint32_t ty, uint32_t s, uint32_t n, t12 *d, uint64_t off) { @autoreleasepool { if (!n || !real12(l)) return; uint32_t z = h->htype == 2 ? 88 : 8; copies12(l, d); [blit12(l) copyFromBuffer:h->buf sourceOffset:s * z toBuffer:d->buf destinationOffset:d->at + off size:n * z]; } }
/* ---- presenting */
typedef struct { t12 *q, *b[8]; uint32_t n, cur; } sw12;
static void sw12_count(obj *s, uint32_t n) { if (n) ((sw12 *)s->priv)->n = n > 8 ? 8 : n; }
static void swbufs(obj *s) { sw12 *w = s->priv; for (uint32_t i = w->n; i < 8; i++) if (w->b[i]) { let12(w->b[i]->pk); t_release(w->b[i]); w->b[i] = 0; } for (uint32_t i = 0; i < w->n; i++) { if (w->b[i]) let12(w->b[i]->pk), t_release(w->b[i]); uint8_t d[56] = {0}; *(uint32_t *)d = 3; *(uint64_t *)(d + 16) = s->st[0]; *(uint32_t *)(d + 24) = s->st[1]; *(uint16_t *)(d + 28) = 1; *(uint16_t *)(d + 30) = 1; *(uint32_t *)(d + 32) = s->st[4]; *(uint32_t *)(d + 36) = 1; *(uint32_t *)(d + 48) = 1; mkres(1, 0, d, &w->b[i]); g12screen[0] = s->st[0]; g12screen[1] = s->st[1]; if (w->b[i]) w->b[i]->shown = 1, use12(w->b[i]->pk);      /* never leaves */ } w->cur = 0; }
static void sw12_make(obj *s, t12 *q, uint32_t n) { sw12 *w = calloc(1, sizeof *w); w->q = q; w->n = n < 1 ? 1 : n > 8 ? 8 : n; s->priv = w; swbufs(s); }
/* DISCARD and FLIP_DISCARD let us discard the picture after presenting it.
   Give the next use a defined background even if the game only draws its
   cursor and other overlays. Sequential swap chains retain their pixels. */
static void discard_presented12(id<MTLCommandBuffer> cb, id<MTLTexture> texture, id<MTLFence> fence, uint32_t effect) {
    if (effect != 0 && effect != 4) return;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> clear = [cb renderCommandEncoderWithDescriptor:pass];
    [clear waitForFence:fence beforeStages:MTLRenderStageVertex];
    [clear updateFence:fence afterStages:MTLRenderStageFragment];
    [clear endEncoding];
}
static uint32_t present12(obj *s, uint32_t sync, uint32_t fl) { @autoreleasepool { if (fl & 1) return 0; exhume(); rec12_present(); park12(); sweep_parts(); memlog12(); tiles_say("d3d12"); if (g12gpt && g12frame == g12gpt + 3) tsreport12(); if (!g12frame++) { if (getenv("W64_WATCH")) g12watch = atol(getenv("W64_WATCH")); if (getenv("W64_GPUTIME")) g12gpt = atol(getenv("W64_GPUTIME")); } if (g12frame % 300 == 0) { uint32_t n = atomic_exchange(&g12left, 0); if (n) fprintf(stderr, "d3d12: %u draws left out in the last 300 frames, until their pipelines were ready\n", n); waits12(); } sw12 *w = s->priv; t12 *b = w->b[w->cur]; int qi = qidx(w->q->ltype);
#if !TARGET_OS_IOS
    s->layer.displaySyncEnabled = sync != 0;
#endif
    MTLPixelFormat p = b->tex.pixelFormat; if (s->layer.pixelFormat != p) { s->layer.pixelFormat = p; layer_changed(); } id<CAMetalDrawable> dr = nil; static uint64_t n, t0; n++; if (n == 60) fprintf(stderr, "d3d12: 60 frames presented\n"); if (n % 600 == 1) { uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); if (n > 1) fprintf(stderr, "d3d12: %.1f fps (600 frames)\n", 600e9 / (t - t0)); t0 = t; }
    id<MTLCommandBuffer> cb = [g12q[qi] commandBuffer];
    id<MTLBlitCommandEncoder> e = [cb blitCommandEncoder];
    [e waitForFence:g12f[qi]]; lot_clean(cb, e);
    const char *sd = getenv("W64_SHOT"); static uint64_t at; if (!at) at = getenv("W64_SHOT_AT") ? strtoull(getenv("W64_SHOT_AT"), 0, 0) : 30; id<MTLBuffer> sb = nil; if (sd && n % at == 0) { uint32_t bp = fi(s->st[4], 0).bpp; sb = [g_dev newBufferWithLength:s->st[0] * s->st[1] * bp options:MTLResourceStorageModeShared]; [e copyFromTexture:b->tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(s->st[0], s->st[1], 1) toBuffer:sb destinationOffset:0 destinationBytesPerRow:s->st[0] * bp destinationBytesPerImage:s->st[0] * s->st[1] * bp]; }
    [e updateFence:g12f[qi]]; [e endEncoding];
    /* frames reach the window as IOSurfaces (d9glue.m); the drawable is the fallback */
    pe2_present_fence = g12f[qi]; g_pcb = cb; int shown = pe2_present_surface(s->layer, b->tex, cb, present_draw); g_pcb = nil; pe2_present_fence = nil;
    if (!shown && (dr = NEXT_DRAWABLE(s->layer))) {
        id<MTLBlitCommandEncoder> copy = [cb blitCommandEncoder];
        [copy waitForFence:g12f[qi]];
        if (dr.texture.pixelFormat == p && dr.texture.width == b->tex.width && dr.texture.height == b->tex.height) {
            [copy copyFromTexture:b->tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                       sourceSize:MTLSizeMake(b->tex.width, b->tex.height, 1) toTexture:dr.texture
                 destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
            shown = 1;
        }
        [copy updateFence:g12f[qi]];
        [copy endEncoding];
    }
    if (shown) discard_presented12(cb, b->tex, g12f[qi], s->st[15]);
    if (dr) SHOW(cb, dr);
    latency_shown(s, cb); tiles_free(cb); pthread_mutex_lock(&g12qm); waits_in12(qi); submit12(qi, cb); hand_over12(); pthread_mutex_unlock(&g12qm); if (sb) { [cb waitUntilCompleted]; fprintf(stderr, "d3d12: shot format %u\n", s->st[4]); FILE *f = fopen(sd, "wb"); if (f) { fwrite(sb.contents, 1, sb.length, f); fclose(f); } [sb release]; } w->cur = (w->cur + 1) % w->n; uint32_t made = atomic_exchange(&g12waitn, 0); uint64_t slept = atomic_exchange(&g12waitf, 0); frame_parts(slept / 1e9, made); FRAME_SHOWN(); return 0; } }
M(IDXGISwapChain3, GetCurrentBackBufferIndex, uint32_t, obj *s) { return s->priv ? ((sw12 *)s->priv)->cur : 0; }
M(IDXGISwapChain3, CheckColorSpaceSupport, uint32_t, obj *s, uint32_t c, uint32_t *f) { *f = c == 0; return 0; }
M(IDXGISwapChain3, SetColorSpace1, uint32_t, obj *s, uint32_t c) { return 0; }
M(IDXGISwapChain2, SetSourceSize, uint32_t, obj *s, uint32_t w, uint32_t h) { return 0; } M(IDXGISwapChain2, GetSourceSize, uint32_t, obj *s, uint32_t *w, uint32_t *h) { *w = s->st[0]; *h = s->st[1]; return 0; }
M(IDXGISwapChain4, SetHDRMetaData, uint32_t, obj *s, uint32_t t, uint32_t n, void *d) { return 0; }
M(IDXGISwapChain3, ResizeBuffers1, uint32_t, obj *s, uint32_t n, uint32_t w, uint32_t h, uint32_t f, uint32_t fl, const uint32_t *m, void **q) { WINAPI64 uint32_t (*r)(obj *, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t) = (void *)s->vt[13]; return r(s, n, w, h, f, fl); }
/* newer DXGI */
/* IDXGIObject and the older DXGI methods a Direct3D 12 program reaches for: private data is accepted and forgotten (as for the other objects),
   parents are the factory and adapter that exist, and what needs a compositor or a display mode switch is refused the way a headless adapter would */
#define DXGI_BAD 0x887a0001u
#define DXGI_UNSUPPORTED 0x887a0004u
static WINAPI64 uint32_t qi_of(obj *o, const void *iid, void **out) { return ((WINAPI64 uint32_t (*)(void *, const void *, void **))o->vt[0])(o, iid, out); }
static WINAPI64 uint32_t x_unsupported(void *t) { return DXGI_UNSUPPORTED; }
static WINAPI64 uint32_t x_badcall(void *t) { return DXGI_BAD; }
static WINAPI64 uint32_t x_cookie(void *t, void *h, uint32_t *c) { if (c) *c = 1; return 0; }
static WINAPI64 uint32_t x_parent_adapter(obj *t, const void *iid, void **o) { obj *f = fac(); c_release(f); return qi_of(g_ada, iid, o); }
static WINAPI64 uint32_t x_parent_factory(obj *t, const void *iid, void **o) { obj *f = fac(); uint32_t r = qi_of(f, iid, o); c_release(f); return r; }
#define PRIV(I) W64ADDR(I, GetPrivateData, c_getpriv) W64ADDR(I, SetPrivateData, c_setpriv) W64ADDR(I, SetPrivateDataInterface, c_setobj)
PRIV(IDXGIFactory1) PRIV(IDXGIAdapter1) PRIV(IDXGIOutput) PRIV(IDXGISwapChain) PRIV(IDXGIDevice1)
W64ADDR(IDXGIFactory1, GetParent, x_badcall) W64ADDR(IDXGIOutput, GetParent, x_parent_adapter) W64ADDR(IDXGIDevice1, GetParent, x_parent_adapter) W64ADDR(IDXGISwapChain, GetParent, x_parent_factory)
/* the swap chain's device is the queue it presents on (Direct3D 12) or the device (Direct3D 11) */
M(IDXGISwapChain, GetDevice, uint32_t, obj *s, const void *iid, void **o) { sw12 *w = s->priv; if (w) return t_qi(w->q, iid, o); return qi_of(g_device, iid, o); }
M(IDXGISwapChain1, GetCoreWindow, uint32_t, obj *s, const void *iid, void **o) { *o = 0; return DXGI_BAD; }
M(IDXGISwapChain1, GetRestrictToOutput, uint32_t, obj *s, obj **o) { *o = 0; return 0; }
M(IDXGISwapChain1, SetBackgroundColor, uint32_t, obj *s, const float *c) { return 0; }
M(IDXGISwapChain1, GetBackgroundColor, uint32_t, obj *s, float *c) { memset(c, 0, 16); return 0; }
M(IDXGISwapChain1, GetRotation, uint32_t, obj *s, uint32_t *r) { *r = 1; return 0; }
M(IDXGISwapChain2, SetMatrixTransform, uint32_t, obj *s, const float *m) { return DXGI_BAD; }
M(IDXGISwapChain2, GetMatrixTransform, uint32_t, obj *s, float *m) { return DXGI_BAD; }
M(IDXGIFactory2, CreateSwapChainForCoreWindow, uint32_t, obj *t, void *d, void *w, const void *c, void *r, obj **o) { *o = 0; return DXGI_UNSUPPORTED; }
M(IDXGIFactory2, CreateSwapChainForComposition, uint32_t, obj *t, void *d, const void *c, void *r, obj **o) { *o = 0; return DXGI_UNSUPPORTED; }
W64ADDR(IDXGIFactory2, RegisterStereoStatusWindow, x_cookie) W64ADDR(IDXGIFactory2, RegisterStereoStatusEvent, x_cookie) W64ADDR(IDXGIFactory2, RegisterOcclusionStatusEvent, x_cookie)
W64ADDR(IDXGIOutput, GetGammaControl, x_unsupported) W64ADDR(IDXGIOutput, SetDisplaySurface, x_unsupported) W64ADDR(IDXGIOutput, GetDisplaySurfaceData, x_unsupported)
W64ADDR(IDXGIDevice1, CreateSurface, x_unsupported)
M(IDXGIDevice1, QueryResourceResidency, uint32_t, obj *t, void **r, uint32_t *st, uint32_t n) { for (uint32_t i = 0; i < n; i++) st[i] = 1; return 0; }
M(IDXGIFactory4, EnumAdapterByLuid, uint32_t, obj *t, uint64_t l, const void *iid, obj **o) { return f_enum(t, 0, o); }
M(IDXGIFactory4, EnumWarpAdapter, uint32_t, obj *t, const void *iid, obj **o) { *o = 0; return 0x887a0002u; }
M(IDXGIFactory3, GetCreationFlags, uint32_t, obj *t) { return 0; }
M(IDXGIFactory5, CheckFeatureSupport, uint32_t, obj *t, uint32_t f, uint32_t *d, uint32_t n) { if (f == 0 && n >= 4) { d[0] = 1; return 0; } return E_INVALIDARG; }
M(IDXGIFactory6, EnumAdapterByGpuPreference, uint32_t, obj *t, uint32_t i, uint32_t p, const void *iid, obj **o) { return f_enum(t, i, o); }
M(IDXGIFactory2, GetSharedResourceAdapterLuid, uint32_t, obj *t, void *h, uint64_t *l) { *l = 0; return 0; }
M(IDXGIAdapter2, GetDesc2, uint32_t, obj *t, uint8_t *d) { a_desc1(t, d); memset(d + 312, 0, 8); return 0; }
M(IDXGIAdapter4, GetDesc3, uint32_t, obj *t, uint8_t *d) { a_desc1(t, d); memset(d + 312, 0, 8); return 0; }
M(IDXGIAdapter3, QueryVideoMemoryInfo, uint32_t, obj *t, uint32_t node, uint32_t seg, uint64_t *o) { void w64_memory_now(uint64_t *, uint64_t *, uint64_t *); uint64_t d[40], left, used = g_dev.currentAllocatedSize; a_desc(t, (uint8_t *)d); /* Unity asks in every frame, and the system takes 0.3 ms to say */ static _Atomic uint64_t at, was; uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); if (!at || now - at > 100000000) { w64_memory_now(0, &left, 0); was = left; at = now; } else left = was; o[0] = seg ? 4ull << 30 : d[34]; if (!seg && o[0] > used + left) o[0] = used + left; /* as GetDesc says, less what others hold: Windows lowers the budget too when memory runs out */ o[1] = seg ? 0 : used; o[2] = o[0] / 2; o[3] = 0; return 0; }
M(IDXGIAdapter3, SetVideoMemoryReservation, uint32_t, obj *t, uint32_t n, uint32_t s, uint64_t v) { return 0; }
M(IDXGIAdapter3, RegisterVideoMemoryBudgetChangeNotificationEvent, uint32_t, obj *t, void *h, uint32_t *c) { *c = 1; return 0; } M(IDXGIAdapter3, UnregisterVideoMemoryBudgetChangeNotification, void, obj *t, uint32_t c) {}
M(IDXGIAdapter3, RegisterHardwareContentProtectionTeardownStatusEvent, uint32_t, obj *t, void *h, uint32_t *c) { *c = 1; return 0; } M(IDXGIAdapter3, UnregisterHardwareContentProtectionTeardownStatus, void, obj *t, uint32_t c) {}
W64_LINK WINAPI64 uint32_t w_IDXGIOutput_GetDesc(obj *, uint8_t *);
M(IDXGIOutput6, GetDesc1, uint32_t, obj *t, uint8_t *d) { w_IDXGIOutput_GetDesc(t, d); memset(d + 96, 0, 56); uint32_t v = 8; memcpy(d + 96, &v, 4); float L[] = {0.64f, 0.33f, 0.3f, 0.6f, 0.15f, 0.06f, 0.3127f, 0.329f, 0.1f, 270, 270}; memcpy(d + 104, L, 44); return 0; }
M(IDXGIOutput6, CheckHardwareCompositionSupport, uint32_t, obj *t, uint32_t *f) { *f = 0; return 0; }
M(IDXGIOutput1, GetDisplayModeList1, uint32_t, obj *t, uint32_t f, uint32_t fl, uint32_t *n, uint32_t *o) { int k = nmodes(); if (o) { uint32_t m = *n; for (uint32_t i = 0; i < m && i < (uint32_t)k; i++) { uint32_t v[8] = {g_modes[i][0], g_modes[i][1], (uint32_t)daisy_refresh(), 1, f ? f : 28, 1, 0, 0}; memcpy(o + 8 * i, v, 32); } if (m < (uint32_t)k) return 0x887a0003u; } *n = k; return 0; }
/* ---- Direct3D 11 draws with tessellation, or with a geometry shader that makes new vertices, go through the Direct3D 12 path above.
   Their DXBC is learned like Direct3D 12 shaders and becomes DXIL at build (tools/gsmerge.py), every stage's registers moved to
   its own space (d11sp), so the stages merge into one vertex shader without one stage's b0 or t0 standing in for another's.
   One root signature: per stage a table of 14 constant buffers then 128 resources, and a table of 16 samplers. */
static const uint32_t d11sp[6] = {1, 0, 5, 2, 3, 4}; static const int d11st[5] = {VS, PS, GS, HS, DS};   /* VS PS CS GS HS DS -> space */
static t12 *d11rs(void) { static t12 *rs; if (rs) return rs; init12(); uint8_t c[2048] = {0}; uint8_t *r = c + 44; uint32_t *w = (uint32_t *)r, at = 24 + 12 * 10;
    w[0] = 1; w[1] = 10; w[2] = 24; w[5] = 1; /* version 1.0, input layout allowed */
    for (int j = 0; j < 5; j++) for (int k = 0; k < 2; k++) { uint32_t *q = (uint32_t *)(r + 24 + 12 * (2 * j + k)), *t = (uint32_t *)(r + at), sp = d11sp[d11st[j]], nr = k ? 1 : 2; q[2] = at; t[0] = nr; t[1] = at + 8; uint32_t *g = t + 2;
        if (k) { g[0] = 3; g[1] = 16; g[3] = sp; } else { g[0] = 2; g[1] = 14; g[3] = sp; g[5] = 0; g[6] = 128; g[8] = sp; g[9] = 14; } at += 8 + 20 * nr; }
    w[4] = at; memcpy(c, "DXBC", 4); uint32_t h[5] = {1, 44 + at, 1, 36, 0}; memcpy(c + 20, h, 16); memcpy(c + 36, "RTS0", 4); memcpy(c + 40, &at, 4);
    if (w_ID3D12Device_CreateRootSignature(g12, 0, c, 44 + at, 0, &rs) || !rs) { fprintf(stderr, "d3d11: stage root signature refused\n"); rs = 0; } return rs; }
static t12 *d11pso(void) { static NSMutableDictionary *cache; if (!cache) cache = [NSMutableDictionary new]; t12 *rs = d11rs(); if (!rs) return 0;
    struct { uint64_t sh[5], il; uint32_t bl[66], topo, f[9], smp; } k; memset(&k, 0, sizeof k); for (int j = 0; j < 5; j++) k.sh[j] = ID(C.s[d11st[j]].sh); k.il = ID(C.il); if (C.blend) memcpy(k.bl, C.blend->st, 264);
    k.topo = C.topo >= 33 ? 4 : C.topo >= 12 || C.topo == 4 || C.topo == 5 ? 3 : C.topo >= 2 ? 2 : 1; k.smp = 1;
    for (int i = 0; i < 8; i++) if (C.rtv[i]) { k.f[i] = C.rtv[i]->vfmt ? C.rtv[i]->vfmt : C.rtv[i]->res->fmt; k.smp = (uint32_t)C.rtv[i]->tex.sampleCount; } if (C.dsv) { k.f[8] = C.dsv->vfmt ? C.dsv->vfmt : C.dsv->res->fmt; k.smp = (uint32_t)C.dsv->tex.sampleCount; }
    NSData *key = [NSData dataWithBytes:&k length:sizeof k]; NSValue *hit = cache[key]; if (hit) return hit.pointerValue;
    pdesc d = {.rs = rs}; static const int ord[5] = {VS, PS, DS, HS, GS}; for (int i = 0; i < 5; i++) { obj *s = C.s[ord[i]].sh; if (s) { d.c[i] = s->code; d.n[i] = s->ncode; } }
    uint32_t bl[82] = {0}; bl[1] = 1; for (int i = 0; i < 8; i++) { const uint32_t *b = k.bl + 2 + 8 * (k.bl[1] ? i : 0); uint32_t *o = bl + 2 + 10 * i; if (C.blend) { o[0] = b[0]; memcpy(o + 2, b + 1, 24); o[9] = b[7]; } else o[9] = 15; } bl[0] = k.bl[0];
    static const uint32_t z[64]; uint8_t il[32 * 32] = {0}; uint32_t ne = C.il ? C.il->nel : 0; for (uint32_t i = 0; i < ne; i++) { uint8_t *e = il + 32 * i; const char *s = C.il->el[i].sem; memcpy(e, &s, 8); uint32_t v[6] = {C.il->el[i].idx, C.il->el[i].fmt, C.il->el[i].slot, C.il->el[i].off, C.il->el[i].cls, C.il->el[i].step}; memcpy(e + 8, v, 24); }
    d.blend = bl; d.mask = C.smask; d.rast = z; d.ds = 0; d.il = il; d.nil_ = ne; d.topo = k.topo; d.gsmesh = 1; d.nrt = 8; d.fmts = k.f; d.dsv = k.f[8]; d.samples = k.smp; d.so = z;
    t12 *o = 0; mkgfx(&d, &o); struct pso12 *p = o ? o->P : 0;
    if (p && p->ok) { MTLRenderPipelineDescriptor *r = p->rd; for (int i = 0; i < 8; i++) if (C.rtv[i]) r.colorAttachments[i].pixelFormat = C.rtv[i]->tex.pixelFormat; else r.colorAttachments[i].pixelFormat = MTLPixelFormatInvalid;
        if (C.dsv) { MTLPixelFormat pf = C.dsv->tex.pixelFormat; r.depthAttachmentPixelFormat = pf; r.stencilAttachmentPixelFormat = pf == MTLPixelFormatDepth32Float_Stencil8 ? pf : MTLPixelFormatInvalid; } [p->rps release]; p->rps = nil; [p->var removeAllObjects]; p->gsm = p->ms && meshpso(p, r); if (!p->gsm) p->rps = vmake12(p, p->stride0); if (!p->rps) p->ok = 0; }
    if (!p || !p->ok) { static int n; if (n++ < 10) fprintf(stderr, "d3d11: geometry or tessellation stages not converted yet (%s)\n", p ? p->nm : "-"); o = 0; } cache[key] = [NSValue valueWithPointer:o]; return o; }
static MTLRenderStages d11stages; static void d11use(id<MTLRenderCommandEncoder> e, id r) { if (r) [e useResource:r usage:MTLResourceUsageRead stages:d11stages]; }
static void d11x(int indexed, uint32_t n, uint32_t ni, uint32_t first, int32_t base, uint32_t si) { @autoreleasepool {
    if (indexed && !C.ib) return; t12 *po = d11pso(); if (!po) return; struct pso12 *p = po->P; t12 *rs = d11rs(); id<MTLRenderCommandEncoder> e = renc(); if (!e) return;
    uint32_t st[32] = {0}; for (int i = 0; i < 16; i++) if (p->slots >> i & 1) st[i] = C.vbs[i]; id<MTLRenderPipelineState> r = p->vx ? p->rps : variant(po, st); if (!r) return; [e setRenderPipelineState:r]; if (!d11state(e)) return; d11stages = (p->gsm ? MTLRenderStageMesh : MTLRenderStageVertex) | MTLRenderStageFragment;
    /* tables live in a ring; 20 KB per draw covers five stages at their largest, 64 MB is thousands of draws before it comes round */
    static id<MTLBuffer> ring; static uint64_t at; if (!ring) ring = [g_dev newBufferWithLength:64 << 20 options:MTLResourceStorageModeShared | MTLResourceHazardTrackingModeUntracked]; if (at + 20480 > ring.length) at = 0;
    uint8_t *m = (uint8_t *)ring.contents + at; uint64_t ga = ring.gpuAddress + at; at += 20480; memset(m, 0, 20480); d11use(e, ring); /* draw numbers, a row for each vertex input at 256, the tables */ uint64_t *ent = (uint64_t *)(m + 768); uint32_t ne = 0; uint8_t rt[1024] = {0};
    for (int j = 0; j < 5; j++) { stage *g = &C.s[d11st[j]]; uint64_t ta = ga + 768 + 24 * ne; memcpy(rt + rs->rp[2 * j].off, &ta, 8); int ms = 0; for (int i = 0; i < 128; i++) if (g->srv[i]) ms = i + 1;
        for (int i = 0; i < 14; i++) { obj *o = g->cb[i]; if (!o || !o->buf) continue; uint64_t off = (uint64_t)g->cbo[i] * 16, *v = ent + 3 * (ne + i); v[0] = o->buf.gpuAddress + off; v[2] = o->buf.length > off ? o->buf.length - off : 0; d11use(e, o->buf); }
        for (int i = 0; i < ms; i++) { obj *o = g->srv[i], *rr = o ? o->res : 0; uint64_t *v = ent + 3 * (ne + 14 + i); if (!o) continue; viewtex(o);
            if (rr && rr->kind == K_BUF) { uint32_t el = o->tex ? fi(o->vfmt, 0).bpp : rr->misc & 0x40 ? rr->stride : 4; if (!el) el = 4; uint64_t off = (uint64_t)o->first * el; v[0] = rr->buf.gpuAddress + off; v[2] = ((uint64_t)o->num * el) & 0xffffffff; d11use(e, rr->buf); if (o->tex) { MTLResourceID id_ = o->tex.gpuResourceID; memcpy(&v[1], &id_, 8); v[2] |= 1ull << 63; d11use(e, o->tex); } }
            else if (o->tex) { MTLResourceID id_ = o->tex.gpuResourceID; memcpy(&v[1], &id_, 8); d11use(e, o->tex); } }
        ne += 14 + ms; ta = ga + 768 + 24 * ne; memcpy(rt + rs->rp[2 * j + 1].off, &ta, 8);
        for (int i = 0; i < 16; i++) { obj *o = g->samp[i]; const uint32_t *sd = o ? o->st : (const uint32_t[13]){0x15, 3, 3, 3, 0, 1, 0, 0, 0, 0, 0, 0, 0x7f7fffff}; const float *f = (const float *)sd;
            id<MTLSamplerState> ss = samp12(sd[0], sd[1], sd[2], sd[3], sd[5], sd[6], f[7], f[10], f[11], f[12]); MTLResourceID id_ = ss.gpuResourceID; memcpy(ent + 3 * (ne + i), &id_, 8); ent[3 * (ne + i) + 2] = sd[4]; }
        ne += 16; }
    uint32_t a[5] = {n, ni, first, si, 0}; uint16_t zi = 0; uint64_t ibva = indexed ? C.ib->buf.gpuAddress + C.ibo : 0; if (indexed) d11use(e, C.ib->buf); for (int i = 0; i < 16; i++) if (C.vb[i]) d11use(e, C.vb[i]->buf);
    if (!p->vx) { [e setVertexBytes:rt length:rs->rsize atIndex:2]; [e setFragmentBytes:rt length:rs->rsize atIndex:2]; for (int i = 0; i < 16; i++) if (p->slots >> i & 1) [e setVertexBuffer:C.vb[i] ? C.vb[i]->buf : nil offset:C.vbo[i] atIndex:6 + i];
        if (indexed) { int b32 = C.ibf == 42; uint32_t ai[5] = {n, ni, first, (uint32_t)base, si}; zi = b32 ? 2 : 1; [e setVertexBytes:ai length:20 atIndex:4]; [e setVertexBytes:&zi length:2 atIndex:5]; [e drawIndexedPrimitives:prim12(C.topo) indexCount:n indexType:b32 ? MTLIndexTypeUInt32 : MTLIndexTypeUInt16 indexBuffer:C.ib->buf indexBufferOffset:C.ibo + first * (b32 ? 4 : 2) instanceCount:ni baseVertex:base baseInstance:si]; }
        else { [e setVertexBytes:a length:20 atIndex:4]; [e setVertexBytes:&zi length:2 atIndex:5]; [e drawPrimitives:prim12(C.topo) vertexStart:first vertexCount:n instanceCount:ni baseInstance:si]; } return; }
    /* stages merged into one vertex shader that reads its own vertices: the draw numbers and buffer addresses follow the root (vxroot) */
    uint32_t tp = C.topo, *q = (uint32_t *)m; int strip = tp == 3 || tp == 5; uint64_t prims = strip ? n >= (uint32_t)p->nv ? n - p->nv + 1 : 0 : n / p->nv; if (!prims || prims * p->vpp > 0x7fffffff) return;
    if (indexed) { q[0] = C.ibf == 42 ? 4 : 2; q[5] = ibva & 3; q[1] = first; q[2] = base; } else q[2] = first; q[3] = si; q[4] = strip; uint64_t v[34]; v[0] = ga; v[1] = indexed ? ibva & ~3ull : ga;
    if (p->any) for (int i = 0; i < p->np - 2; i++) { uint32_t *w = q + 64 + 4 * i, s = p->in[i].slot; uint64_t va = p->in[i].form >> 16 && C.vb[s] ? C.vb[s]->buf.gpuAddress + C.vbo[s] + p->in[i].off : 0; v[2 + i] = va ? va & ~3ull : ga + 192; if (va) { w[0] = C.vbs[s]; w[1] = va & 3; } w[2] = p->in[i].step; w[3] = p->in[i].form; }
    else for (int i = 2; i < p->np; i++) { int s = p->vsl[i - 2]; uint64_t va = C.vb[s] ? C.vb[s]->buf.gpuAddress + C.vbo[s] : 0; v[i] = va ? va & ~3ull : ga + 192; if (va) { q[8 + s] = C.vbs[s]; q[24 + s] = va & 3; } }
    uint32_t len = p->voff + 8 * p->np; if (p->voff > 768 || len > sizeof rt) return; memcpy(rt + p->voff, v, 8 * p->np); [e setFragmentBytes:rt length:rs->rsize atIndex:2];
    if (p->gsm) { q[6] = (uint32_t)prims; [e setMeshBytes:rt length:len atIndex:2]; [e drawMeshThreadgroups:MTLSizeMake((prims * p->inst + p->tg[0] - 1) / p->tg[0], ni, 1) threadsPerObjectThreadgroup:MTLSizeMake(1, 1, 1) threadsPerMeshThreadgroup:MTLSizeMake(p->tg[0], 1, 1)]; return; }
    [e setVertexBytes:rt length:len atIndex:2]; uint32_t a0[5] = {0}; [e setVertexBytes:a0 length:20 atIndex:4]; [e setVertexBytes:&zi length:2 atIndex:5];
    [e drawPrimitives:p->vout == 1 ? MTLPrimitiveTypePoint : p->vout == 2 ? MTLPrimitiveTypeLine : MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:prims * p->vpp instanceCount:ni]; } }
