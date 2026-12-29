/* Direct3D 11 deferred contexts (a part of d3d11.m). A program records on one in any thread, FinishCommandList makes a list of it,
   and ExecuteCommandList runs the list on the immediate context. Every call on a deferred context is kept as a function and its
   arguments, with a copy of whatever they point to; running a list calls the immediate context's own functions in that order.
   What is set on a deferred context is also kept in a state of its own (ST), which its Get functions answer from.

   A list holds a reference to every object in it, because a program may release one as soon as it has recorded it. */
typedef struct chunk { struct chunk *next; size_t used, size; uint64_t mem[]; } chunk;
typedef struct rec { struct rec *next; void (*play)(const uint64_t *a); uint64_t a[]; } rec;
typedef struct { obj *r; uint32_t sub; uint8_t *mem; } mapped;
struct tape { chunk *chunks; rec *first, **last; obj **held; uint32_t nheld, maxheld; mapped *maps; uint32_t nmaps, maxmaps; obj *seen[256]; };

static void *room(struct tape *t, size_t n) { n = (n + 15) & ~(size_t)15; chunk *c = t->chunks;
    if (!c || c->size - c->used < n) { size_t z = n > 65536 - sizeof *c ? n : 65536 - sizeof *c; c = malloc(sizeof *c + z); if (!c) abort(); c->used = 0; c->size = z;
        if (z == n && t->chunks) { c->next = t->chunks->next; t->chunks->next = c; } else { c->next = t->chunks; t->chunks = c; } }   /* a large one goes behind the one that still has room */
    void *p = (uint8_t *)c->mem + c->used; c->used += n; return p; }
static uint64_t *note(obj *t, void (*play)(const uint64_t *), int n) { struct tape *k = t->tape; rec *r = room(k, sizeof *r + 8 * (size_t)n); r->next = 0; r->play = play; if (k->last) *k->last = r; else k->first = r; k->last = &r->next; return r->a; }
static uint64_t hold(obj *t, obj *o) { struct tape *k = t->tape; if (!o) return 0; obj **s = &k->seen[((uint64_t)o >> 4 ^ (uint64_t)o >> 12) & 255]; if (*s == o) return (uint64_t)o; *s = o;
    if (k->nheld == k->maxheld) { k->held = realloc(k->held, sizeof *k->held * (k->maxheld = k->maxheld ? k->maxheld * 2 : 64)); if (!k->held) abort(); }
    c_addref(o); k->held[k->nheld++] = o; return (uint64_t)o; }
static uint64_t copy(obj *t, const void *p, size_t n) { if (!p) return 0; void *q = room(t->tape, n); memcpy(q, p, n); return (uint64_t)q; }
static uint64_t objs(obj *t, obj *const *b, uint32_t n) { if (!b) return 0; obj **q = room(t->tape, 8 * (size_t)n); for (uint32_t i = 0; i < n; i++) q[i] = (obj *)hold(t, b[i]); return (uint64_t)q; }
static void tape_free(struct tape *k) { if (!k) return; for (uint32_t i = 0; i < k->nheld; i++) c_release(k->held[i]); for (chunk *c = k->chunks, *n; c; c = n) { n = c->next; free(c); } free(k->held); free(k->maps); free(k); }
static struct tape *tape_new(void) { struct tape *k = calloc(1, sizeof *k); if (!k) abort(); return k; }

#define NOW(n) w_ID3D11DeviceContext_##n
#define DO(n, ...) static void p_##n(const uint64_t *a) __VA_ARGS__
#define D(n, ret, ...) static WINAPI64 ret d_##n(obj *t, ##__VA_ARGS__)
#define U(i) (uint32_t)a[i]
#define O(i) (obj *)a[i]
#define P(i) (void *)a[i]
/* the arguments are put into a[] one after the other */
#define NOTE(n, ...) do { uint64_t v_[] = {__VA_ARGS__}; uint64_t *a_ = note(t, p_##n, sizeof v_ / 8); memcpy(a_, v_, sizeof v_); } while (0)
static uint32_t upto(uint32_t f, uint32_t n, uint32_t max) { return f >= max ? 0 : n > max - f ? max - f : n; }
#define DSTAGE(X) \
 DO(X##SetShader, { NOW(X##SetShader)(g_ctx, O(0), 0, 0); }) \
 D(X##SetShader, void, obj *s, void *ci, uint32_t n) { NOW(X##SetShader)(t, s, ci, n); NOTE(X##SetShader, hold(t, s)); } \
 DO(X##SetConstantBuffers, { NOW(X##SetConstantBuffers1)(g_ctx, U(0), U(1), P(2), P(3), 0); }) \
 D(X##SetConstantBuffers1, void, uint32_t f, uint32_t n, obj *const *b, const uint32_t *fc, const uint32_t *nc) { n = upto(f, n, 14); NOW(X##SetConstantBuffers1)(t, f, n, b, fc, nc); NOTE(X##SetConstantBuffers, f, n, objs(t, b, n), copy(t, fc, 4 * n)); } \
 D(X##SetConstantBuffers, void, uint32_t f, uint32_t n, obj *const *b) { d_##X##SetConstantBuffers1(t, f, n, b, 0, 0); } \
 DO(X##SetShaderResources, { NOW(X##SetShaderResources)(g_ctx, U(0), U(1), P(2)); }) \
 D(X##SetShaderResources, void, uint32_t f, uint32_t n, obj *const *b) { n = upto(f, n, 128); NOW(X##SetShaderResources)(t, f, n, b); NOTE(X##SetShaderResources, f, n, objs(t, b, n)); } \
 DO(X##SetSamplers, { NOW(X##SetSamplers)(g_ctx, U(0), U(1), P(2)); }) \
 D(X##SetSamplers, void, uint32_t f, uint32_t n, obj *const *b) { n = upto(f, n, 16); NOW(X##SetSamplers)(t, f, n, b); NOTE(X##SetSamplers, f, n, objs(t, b, n)); }
DSTAGE(VS) DSTAGE(PS) DSTAGE(CS) DSTAGE(GS) DSTAGE(HS) DSTAGE(DS)
DO(IASetInputLayout, { NOW(IASetInputLayout)(g_ctx, O(0)); })
D(IASetInputLayout, void, obj *l) { NOW(IASetInputLayout)(t, l); NOTE(IASetInputLayout, hold(t, l)); }
DO(IASetVertexBuffers, { NOW(IASetVertexBuffers)(g_ctx, U(0), U(1), P(2), P(3), P(4)); })
D(IASetVertexBuffers, void, uint32_t f, uint32_t n, obj *const *b, const uint32_t *s, const uint32_t *o) { n = upto(f, n, 16); NOW(IASetVertexBuffers)(t, f, n, b, s, o); NOTE(IASetVertexBuffers, f, n, objs(t, b, n), copy(t, s, 4 * n), copy(t, o, 4 * n)); }
DO(IASetIndexBuffer, { NOW(IASetIndexBuffer)(g_ctx, O(0), U(1), U(2)); })
D(IASetIndexBuffer, void, obj *b, uint32_t f, uint32_t o) { NOW(IASetIndexBuffer)(t, b, f, o); NOTE(IASetIndexBuffer, hold(t, b), f, o); }
DO(IASetPrimitiveTopology, { NOW(IASetPrimitiveTopology)(g_ctx, U(0)); })
D(IASetPrimitiveTopology, void, uint32_t p) { NOW(IASetPrimitiveTopology)(t, p); NOTE(IASetPrimitiveTopology, p); }
DO(RSSetState, { NOW(RSSetState)(g_ctx, O(0)); })
D(RSSetState, void, obj *s) { NOW(RSSetState)(t, s); NOTE(RSSetState, hold(t, s)); }
DO(RSSetViewports, { NOW(RSSetViewports)(g_ctx, U(0), P(1)); })
D(RSSetViewports, void, uint32_t n, const float *v) { n = upto(0, n, 16); NOW(RSSetViewports)(t, n, v); NOTE(RSSetViewports, n, copy(t, v, 24 * n)); }
DO(RSSetScissorRects, { NOW(RSSetScissorRects)(g_ctx, U(0), P(1)); })
D(RSSetScissorRects, void, uint32_t n, const int32_t *v) { n = upto(0, n, 16); NOW(RSSetScissorRects)(t, n, v); NOTE(RSSetScissorRects, n, copy(t, v, 16 * n)); }
DO(OMSetRenderTargets, { NOW(OMSetRenderTargets)(g_ctx, U(0), P(1), O(2)); })
D(OMSetRenderTargets, void, uint32_t n, obj *const *r, obj *d) { n = upto(0, n, 8); NOW(OMSetRenderTargets)(t, n, r, d); NOTE(OMSetRenderTargets, n, objs(t, r, n), hold(t, d)); }
DO(OMSetRenderTargetsAndUnorderedAccessViews, { NOW(OMSetRenderTargetsAndUnorderedAccessViews)(g_ctx, U(0), P(1), O(2), U(3), U(4), P(5), P(6)); })
D(OMSetRenderTargetsAndUnorderedAccessViews, void, uint32_t n, obj *const *r, obj *d, uint32_t us, uint32_t un, obj *const *u, const uint32_t *c) {      /* ~0 of either means that they stay */
    if (n != ~0u) n = upto(0, n, 8); if (un != ~0u) un = upto(us, un, 8); NOW(OMSetRenderTargetsAndUnorderedAccessViews)(t, n, r, d, us, un, u, c);
    uint32_t rn = n == ~0u ? 0 : n, uu = un == ~0u ? 0 : un; NOTE(OMSetRenderTargetsAndUnorderedAccessViews, n, objs(t, r, rn), n == ~0u ? 0 : hold(t, d), us, un, objs(t, u, uu), copy(t, c, 4 * uu)); }
DO(OMSetBlendState, { NOW(OMSetBlendState)(g_ctx, O(0), P(1), U(2)); })
D(OMSetBlendState, void, obj *b, const float *f, uint32_t m) { NOW(OMSetBlendState)(t, b, f, m); NOTE(OMSetBlendState, hold(t, b), copy(t, f, 16), m); }
DO(OMSetDepthStencilState, { NOW(OMSetDepthStencilState)(g_ctx, O(0), U(1)); })
D(OMSetDepthStencilState, void, obj *d, uint32_t r) { NOW(OMSetDepthStencilState)(t, d, r); NOTE(OMSetDepthStencilState, hold(t, d), r); }
DO(CSSetUnorderedAccessViews, { NOW(CSSetUnorderedAccessViews)(g_ctx, U(0), U(1), P(2), P(3)); })
D(CSSetUnorderedAccessViews, void, uint32_t f, uint32_t n, obj *const *u, const uint32_t *c) { n = upto(f, n, 8); NOW(CSSetUnorderedAccessViews)(t, f, n, u, c); NOTE(CSSetUnorderedAccessViews, f, n, objs(t, u, n), copy(t, c, 4 * n)); }
DO(SetPredication, { NOW(SetPredication)(g_ctx, O(0), (int)a[1]); })
D(SetPredication, void, obj *p, int v) { NOTE(SetPredication, hold(t, p), (uint64_t)v); }
DO(ClearState, { NOW(ClearState)(g_ctx); })
D(ClearState, void) { NOW(ClearState)(t); NOTE(ClearState, 0); }

DO(Draw, { NOW(Draw)(g_ctx, U(0), U(1)); })
D(Draw, void, uint32_t n, uint32_t f) { NOTE(Draw, n, f); }
DO(DrawIndexed, { NOW(DrawIndexed)(g_ctx, U(0), U(1), (int32_t)a[2]); })
D(DrawIndexed, void, uint32_t n, uint32_t f, int32_t b) { NOTE(DrawIndexed, n, f, (uint64_t)b); }
DO(DrawInstanced, { NOW(DrawInstanced)(g_ctx, U(0), U(1), U(2), U(3)); })
D(DrawInstanced, void, uint32_t n, uint32_t i, uint32_t f, uint32_t fi_) { NOTE(DrawInstanced, n, i, f, fi_); }
DO(DrawIndexedInstanced, { NOW(DrawIndexedInstanced)(g_ctx, U(0), U(1), U(2), (int32_t)a[3], U(4)); })
D(DrawIndexedInstanced, void, uint32_t n, uint32_t i, uint32_t f, int32_t b, uint32_t fi_) { NOTE(DrawIndexedInstanced, n, i, f, (uint64_t)b, fi_); }
DO(DrawInstancedIndirect, { NOW(DrawInstancedIndirect)(g_ctx, O(0), U(1)); })
D(DrawInstancedIndirect, void, obj *b, uint32_t o) { NOTE(DrawInstancedIndirect, hold(t, b), o); }
DO(DrawIndexedInstancedIndirect, { NOW(DrawIndexedInstancedIndirect)(g_ctx, O(0), U(1)); })
D(DrawIndexedInstancedIndirect, void, obj *b, uint32_t o) { NOTE(DrawIndexedInstancedIndirect, hold(t, b), o); }
DO(Dispatch, { NOW(Dispatch)(g_ctx, U(0), U(1), U(2)); })
D(Dispatch, void, uint32_t x, uint32_t y, uint32_t z) { NOTE(Dispatch, x, y, z); }
DO(DispatchIndirect, { NOW(DispatchIndirect)(g_ctx, O(0), U(1)); })
D(DispatchIndirect, void, obj *b, uint32_t o) { NOTE(DispatchIndirect, hold(t, b), o); }

DO(ClearRenderTargetView, { NOW(ClearRenderTargetView)(g_ctx, O(0), P(1)); })
D(ClearRenderTargetView, void, obj *v, const float *c) { NOTE(ClearRenderTargetView, hold(t, v), copy(t, c, 16)); }
DO(ClearDepthStencilView, { float d; memcpy(&d, a + 2, 4); NOW(ClearDepthStencilView)(g_ctx, O(0), U(1), d, (uint8_t)a[3]); })
D(ClearDepthStencilView, void, obj *v, uint32_t f, float d, uint8_t s) { uint32_t w; memcpy(&w, &d, 4); NOTE(ClearDepthStencilView, hold(t, v), f, w, s); }
DO(ClearUnorderedAccessViewUint, { NOW(ClearUnorderedAccessViewUint)(g_ctx, O(0), P(1)); })
D(ClearUnorderedAccessViewUint, void, obj *v, const uint32_t *c) { NOTE(ClearUnorderedAccessViewUint, hold(t, v), copy(t, c, 16)); }
DO(ClearUnorderedAccessViewFloat, { NOW(ClearUnorderedAccessViewFloat)(g_ctx, O(0), P(1)); })
D(ClearUnorderedAccessViewFloat, void, obj *v, const float *c) { NOTE(ClearUnorderedAccessViewFloat, hold(t, v), copy(t, c, 16)); }
DO(CopyStructureCount, { NOW(CopyStructureCount)(g_ctx, O(0), U(1), O(2)); })
D(CopyStructureCount, void, obj *d, uint32_t at, obj *v) { NOTE(CopyStructureCount, hold(t, d), at, hold(t, v)); }
DO(CopyResource, { NOW(CopyResource)(g_ctx, O(0), O(1)); })
D(CopyResource, void, obj *d, obj *s) { NOTE(CopyResource, hold(t, d), hold(t, s)); }
DO(CopySubresourceRegion, { NOW(CopySubresourceRegion)(g_ctx, O(0), U(1), U(2), U(3), U(4), O(5), U(6), P(7)); })
D(CopySubresourceRegion, void, obj *d, uint32_t ds, uint32_t x, uint32_t y, uint32_t z, obj *s, uint32_t ss, const uint32_t *box) { NOTE(CopySubresourceRegion, hold(t, d), ds, x, y, z, hold(t, s), ss, copy(t, box, 24)); }
D(CopySubresourceRegion1, void, obj *d, uint32_t ds, uint32_t x, uint32_t y, uint32_t z, obj *s, uint32_t ss, const uint32_t *box, uint32_t fl) { d_CopySubresourceRegion(t, d, ds, x, y, z, s, ss, box); }
DO(GenerateMips, { NOW(GenerateMips)(g_ctx, O(0)); })
D(GenerateMips, void, obj *v) { NOTE(GenerateMips, hold(t, v)); }
DO(ResolveSubresource, { NOW(ResolveSubresource)(g_ctx, O(0), U(1), O(2), U(3), U(4)); })
D(ResolveSubresource, void, obj *d, uint32_t ds, obj *s, uint32_t ss, uint32_t f) { NOTE(ResolveSubresource, hold(t, d), ds, hold(t, s), ss, f); }
DO(Begin, { NOW(Begin)(g_ctx, O(0)); })
D(Begin, void, obj *q) { NOTE(Begin, hold(t, q)); }
DO(End, { NOW(End)(g_ctx, O(0)); })
D(End, void, obj *q) { NOTE(End, hold(t, q)); }
D(GetData, uint32_t, obj *q, void *d, uint32_t n, uint32_t fl) { return 0x887a0001u; }   /* only the immediate context has answers */
D(Flush, void) {}

/* the program's data is only there during the call: its rows are kept without what lies between them */
DO(UpdateSubresource, { NOW(UpdateSubresource)(g_ctx, O(0), U(1), P(2), P(3), U(4), U(5)); })
D(UpdateSubresource, void, obj *r, uint32_t sub, const uint32_t *box, const void *p, uint32_t rp, uint32_t dp) {
    if (!r || !p || (box && (box[3] <= box[0] || box[4] <= box[1] || box[5] <= box[2]))) return;
    if (r->kind == K_BUF) { NOTE(UpdateSubresource, hold(t, r), sub, copy(t, box, 24), copy(t, p, box ? box[3] - box[0] : r->size), 0, 0); return; }
    uint32_t m = sub % r->mips, row, rows, deep = box ? box[5] - box[2] : r->dim == 3 ? mipd(r->d, m) : 1; pitch(r, m, &row, &rows);
    if (box) { fmtinfo f = fi(r->fmt, r->bind & 0x40); row = (box[3] - box[0] + f.blk - 1) / f.blk * f.bpp; rows = (box[4] - box[1] + f.blk - 1) / f.blk; }
    uint8_t *q = room(t->tape, (size_t)row * rows * deep); for (uint32_t z = 0; z < deep; z++) for (uint32_t y = 0; y < rows; y++) memcpy(q + ((size_t)z * rows + y) * row, (const uint8_t *)p + (size_t)z * dp + (size_t)y * rp, row);
    NOTE(UpdateSubresource, hold(t, r), sub, copy(t, box, 24), (uint64_t)q, row, row * rows); }
D(UpdateSubresource1, void, obj *r, uint32_t sub, const uint32_t *box, const void *p, uint32_t rp, uint32_t dp, uint32_t fl) { d_UpdateSubresource(t, r, sub, box, p, rp, dp); }
/* Map: DISCARD gives memory of the list's own, which goes to the resource at this place when the list runs. NO_OVERWRITE after it
   gives the same memory again: the program promises not to change what a draw before it uses, so all of it can go there at once. */
static void mapsize(obj *r, uint32_t sub, uint32_t *row, uint32_t *all, uint64_t *n) { if (r->kind == K_BUF) { *row = *all = r->size; *n = r->size; return; }
    uint32_t m = sub % r->mips, w, rows; pitch(r, m, &w, &rows); *row = r->stgpitch[m]; *all = *row * rows; *n = (uint64_t)*all * (r->dim == 3 ? mipd(r->d, m) : 1); }
DO(Map, { obj *r = O(0); uint32_t row, all; uint64_t n, m[2]; mapsize(r, U(1), &row, &all, &n); if (NOW(Map)(g_ctx, r, U(1), 4, 0, m)) return; memcpy((void *)m[0], P(2), n); NOW(Unmap)(g_ctx, r, U(1)); })
D(Map, uint32_t, obj *r, uint32_t sub, uint32_t type, uint32_t fl, uint64_t *m) { struct tape *k = t->tape; uint32_t row, all; uint64_t n; uint8_t *mem = 0;
    if (!r || !m || r->usage != 2 || (r->kind != K_BUF && !r->stg)) return E_INVALIDARG; mapsize(r, sub, &row, &all, &n);
    if (type == 5) { for (uint32_t i = k->nmaps; i-- && !mem;) if (k->maps[i].r == r && k->maps[i].sub == sub) mem = k->maps[i].mem; }
    else if (type == 4) { mem = room(k, n); NOTE(Map, hold(t, r), sub, (uint64_t)mem);
        if (k->nmaps == k->maxmaps) { k->maps = realloc(k->maps, sizeof *k->maps * (k->maxmaps = k->maxmaps ? k->maxmaps * 2 : 64)); if (!k->maps) abort(); }
        k->maps[k->nmaps++] = (mapped){r, sub, mem}; }
    if (!mem) { m[0] = m[1] = 0; return E_INVALIDARG; }   /* its first Map in a list has to be DISCARD */
    m[0] = (uint64_t)mem; m[1] = (uint64_t)all << 32 | row; return 0; }
D(Unmap, void, obj *r, uint32_t sub) {}

/* ---- lists */
static void each(cstate *c, uint32_t (WINAPI64 *f)(obj *)) {
#define ONE(x) if (x) f(x)
    for (int s = 0; s < 6; s++) { stage *g = &c->s[s]; ONE(g->sh); for (int i = 0; i < 14; i++) ONE(g->cb[i]); for (int i = 0; i < 128; i++) ONE(g->srv[i]); for (int i = 0; i < 16; i++) ONE(g->samp[i]); }
    for (int i = 0; i < 16; i++) ONE(c->vb[i]); for (int i = 0; i < 8; i++) { ONE(c->rtv[i]); ONE(c->uav[i]); ONE(c->ouav[i]); }
    ONE(c->il); ONE(c->ib); ONE(c->dsv); ONE(c->blend); ONE(c->ds); ONE(c->rs); }
CHILD(ID3D11CommandList)
M(ID3D11CommandList, GetContextFlags, uint32_t, obj *t) { return 0; }
/* a list starts from a context with nothing set, whatever the immediate one has. Afterwards that has what it had, or nothing */
X(ExecuteCommandList, void, obj *l, int restore) { if (!l || l->kind != K_LIST) return; cstate was = C; if (restore) each(&was, c_addref);
    NOW(ClearState)(g_ctx); for (rec *r = l->tape->first; r; r = r->next) r->play(r->a);
    NOW(ClearState)(g_ctx); if (restore) { obj *q = C.q; C = was; C.q = q; each(&was, c_release); } }
DO(ExecuteCommandList, { NOW(ExecuteCommandList)(g_ctx, O(0), (int)a[1]); })
D(ExecuteCommandList, void, obj *l, int restore) { if (!l || l->kind != K_LIST) return; NOTE(ExecuteCommandList, hold(t, l), (uint64_t)restore); if (!restore) NOW(ClearState)(t); }
X(FinishCommandList, uint32_t, int restore, obj **o) { if (o) *o = 0; return 0x887a0001u; }   /* the immediate context has no list */
/* what the context has set, recorded again at the start of its next list */
static void again(obj *t, const cstate *c) {
#define SAME(X, S) do { const stage *g = &c->s[S]; if (g->sh) d_##X##SetShader(t, g->sh, 0, 0); d_##X##SetConstantBuffers1(t, 0, 14, g->cb, g->cbo, 0); d_##X##SetShaderResources(t, 0, 128, g->srv); d_##X##SetSamplers(t, 0, 16, g->samp); } while (0)
    SAME(VS, VS); SAME(PS, PS); SAME(CS, CS); SAME(GS, GS); SAME(HS, HS); SAME(DS, DS);
    d_IASetInputLayout(t, c->il); d_IASetVertexBuffers(t, 0, 16, c->vb, c->vbs, c->vbo); d_IASetIndexBuffer(t, c->ib, c->ibf, c->ibo); d_IASetPrimitiveTopology(t, c->topo);
    d_RSSetState(t, c->rs); d_RSSetViewports(t, c->nvp, (const float *)c->vp); d_RSSetScissorRects(t, c->nsc, (const int32_t *)c->sc);
    d_OMSetRenderTargetsAndUnorderedAccessViews(t, 8, c->rtv, c->dsv, 0, 8, c->ouav, 0); d_OMSetBlendState(t, c->blend, c->bf, c->smask); d_OMSetDepthStencilState(t, c->ds, c->sref); d_CSSetUnorderedAccessViews(t, 0, 8, c->uav, 0); }
D(FinishCommandList, uint32_t, int restore, obj **o) { struct tape *k = t->tape; t->tape = tape_new(); if (restore) { cstate was = ST(t); again(t, &was); } else NOW(ClearState)(t);
    if (o) { obj *l = mk(K_LIST, "ID3D11CommandList", "ID3D11DeviceChild"); l->tape = k; *o = l; } else tape_free(k);
    return 0; }

#define ALLSTAGES(F) F(VS) F(PS) F(CS) F(GS) F(HS) F(DS)
#define ENTRY(n) {#n, (void *)d_##n},
#define ENTRIES(X) ENTRY(X##SetShader) ENTRY(X##SetConstantBuffers) ENTRY(X##SetConstantBuffers1) ENTRY(X##SetShaderResources) ENTRY(X##SetSamplers)
static void **deferred_vt(void) {
    static const struct { const char *n; void *f; } own[] = {ALLSTAGES(ENTRIES)
        ENTRY(IASetInputLayout) ENTRY(IASetVertexBuffers) ENTRY(IASetIndexBuffer) ENTRY(IASetPrimitiveTopology) ENTRY(RSSetState) ENTRY(RSSetViewports) ENTRY(RSSetScissorRects)
        ENTRY(OMSetRenderTargets) ENTRY(OMSetRenderTargetsAndUnorderedAccessViews) ENTRY(OMSetBlendState) ENTRY(OMSetDepthStencilState) ENTRY(CSSetUnorderedAccessViews) ENTRY(SetPredication) ENTRY(ClearState)
        ENTRY(Draw) ENTRY(DrawIndexed) ENTRY(DrawInstanced) ENTRY(DrawIndexedInstanced) ENTRY(DrawInstancedIndirect) ENTRY(DrawIndexedInstancedIndirect) ENTRY(Dispatch) ENTRY(DispatchIndirect)
        ENTRY(ClearRenderTargetView) ENTRY(ClearDepthStencilView) ENTRY(ClearUnorderedAccessViewUint) ENTRY(ClearUnorderedAccessViewFloat) ENTRY(CopyResource) ENTRY(CopyStructureCount) ENTRY(CopySubresourceRegion) ENTRY(CopySubresourceRegion1)
        ENTRY(GenerateMips) ENTRY(ResolveSubresource) ENTRY(Begin) ENTRY(End) ENTRY(GetData) ENTRY(Flush) ENTRY(UpdateSubresource) ENTRY(UpdateSubresource1) ENTRY(Map) ENTRY(Unmap) ENTRY(ExecuteCommandList) ENTRY(FinishCommandList)};
    static void **made; static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER; void **base = vtfor("ID3D11DeviceContext1"); pthread_mutex_lock(&mu);
    if (!made) for (size_t k = 0; k < sizeof vt_all / sizeof *vt_all; k++) if (!strcmp(vt_all[k].iface, "ID3D11DeviceContext1")) { int n = 0; while (vt_all[k].m[n]) n++; void **v = calloc(n, 8); memcpy(v, base, 8 * (size_t)n);
        for (int j = 0; j < n; j++) for (size_t i = 0; i < sizeof own / sizeof *own; i++) if (!strcmp(own[i].n, vt_all[k].m[j])) v[j] = own[i].f; made = v; break; }
    pthread_mutex_unlock(&mu); return made; }
M(ID3D11Device, CreateDeferredContext, uint32_t, obj *t, uint32_t f, obj **o) { if (f) return E_INVALIDARG; if (!o) return 1; obj *d = mk(K_DEFER, "ID3D11DeviceContext1", "ID3D11DeviceChild ID3D11DeviceContext"); d->tape = tape_new(); d->own = calloc(1, sizeof(cstate)); if (!d->own) abort(); d->own->smask = ~0u; d->vt = deferred_vt(); *o = d; return 0; }
M(ID3D11Device1, CreateDeferredContext1, uint32_t, obj *t, uint32_t f, obj **o) { return w_ID3D11Device_CreateDeferredContext(t, f, o); }
#undef DO
#undef D
#undef U
#undef O
#undef P
