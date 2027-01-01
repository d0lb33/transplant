/* Which passes of a queue may overlap on the GPU.
   All work of a queue goes through one fence (g12f), in the order the program gave it. A render pass has two parts: the vertex stage finds out
   where the triangles are, then the fragment stage draws them. The vertex stage of one pass can run beside the fragment stage of the one before,
   and the GPU is much faster if it does. So only the fragment stage always waits for all earlier work. What the vertex stage waits for:
     W_ALL     all earlier work, if the pipeline's vertex stage reads textures or writes (reads_early), and a texture may have changed for it
     W_BUFFERS the last work that can have written to a buffer (g12w: compute, copies and passes whose shaders write), if a buffer has changed for
               it. The program has to say so with a barrier. A new command list does not know what came before: it begins with this, and with
               the last barrier that gave a texture to these stages, or that let a shader write (g12t)
     W_SEEN    else, the last vertex stage in this list that waited for one of these (g12v), and so for all that one waited for
   g12t: the pass that is open at such a barrier, or else the next one, updates it when it is done, and every pass is done after all before it. A list
   without one gets an empty pass for it. Without this fence, the first pass of a list that drew with a shader that reads textures had to begin again
   to wait for everything: 20 of 79 passes of Lawn Mowing Simulator 2, with six full targets to store and load. A texture that several lists may
   use without a barrier (simultaneous access) turns it off.
   W64_OVERLAP=0 lets every pass wait for all earlier work. */
enum { W_SEEN, W_BUFFERS, W_ALL };

/* Does a stage before the fragment stage read a texture, or write? From the container, as writes12 (d3d12_pipes.h). What it does not say counts as yes. */
static int reads_early(const uint8_t *c, uint64_t n) {
    if (writes12(c, n)) return 1;       /* also one that takes resources from the heap, or that can't be read; so the parts below are whole */
    uint32_t parts = RD32(c, 28);
    for (uint32_t i = 0; i < parts; i++) {
        const uint8_t *p = c + RD32(c, 32 + 4 * i) + 8; uint64_t m = RD32(p, -4);
        if (!memcmp(p - 8, "PSV0", 4)) {
            uint64_t q = 4 + (uint64_t)RD32(p, 0); uint32_t k = RD32(p, q), sz; if (!k) continue;
            for (sz = RD32(p, q + 4), q += 8; k--; q += sz) if (RD32(p, q) == 3 && (sz < 24 || RD32(p, q + 16) != 10)) return 1; }      /* 3: a typed view, 10: of a buffer */
        if (!memcmp(p - 8, "SHEX", 4) || !memcmp(p - 8, "SHDR", 4))
            for (uint64_t q = 8; q + 4 <= m;) { uint32_t t = RD32(p, q), op = t & 0x7ff; if (op == 88 && (t >> 11 & 31) != 1) return 1; q += 4ull * (op == 53 ? RD32(p, q + 4) : t >> 24 & 0x7f); } }      /* dcl_resource, 1: a buffer */
    return 0; }
/* seenb, seent: no buffer, and no texture, has changed for the vertex stage since the last one that waited for it */
static void order12(t12 *l, uint32_t n, const uint8_t *b) { lst *L = l->L; if (!L) return;
    for (uint32_t i = 0; i < n; i++) { const uint8_t *q = b + 32 * i; uint32_t type = RD32(q, 0), after = RD32(q, 24); t12 *r = (t12 *)RD64(q, 8);
        if (type) L->seent = 0, L->shown = 1;                                   /* 1: another resource in the same memory, 2: after writes to a UAV. Only for a vertex stage that writes: to be read, either needs a transition too */
        else if (!r) L->seenb = L->seent = 0, L->shown = 1;
        else if (r->tex) { if (!after || after & (0x40 | 8)) L->seent = 0, L->shown = 1; }                                /* 0: any use, 0x40: read by all stages but the fragment stage, 8: a UAV */
        else { if (!after || after & ~(8 | 0x80 | 0x400 | 0x800)) L->seenb = 0; if (after & 8) L->seent = 0, L->shown = 1; } } }      /* 0x80: read by the fragment stage, 0x400, 0x800: copied */
static int needs12(const lst *L, const struct pso12 *p) { return !g12overlap || p->mesh || (!L->seent && p->early) ? W_ALL : !L->seenb ? W_BUFFERS : W_SEEN; }
static void wait12(t12 *l) { lst *L = l->L; int q = qidx(l->ltype); L->waited = needs12(L, L->pso->P);
    [l->re waitForFence:(L->waited == W_ALL ? g12f : L->waited == W_BUFFERS ? g12w : g12v)[q] beforeStages:first12()];
    if (L->waited == W_BUFFERS) [l->re waitForFence:g12v[q] beforeStages:first12()];      /* so that its own update keeps what was waited for before */
    if (L->waited != W_ALL && L->fresh) [l->re waitForFence:g12t[q] beforeStages:first12()];
    L->fresh = 0; if (L->waited != W_ALL) { [l->re waitForFence:g12f[q] beforeStages:MTLRenderStageFragment]; }
    if (L->waited != W_SEEN) { [l->re updateFence:g12v[q] afterStages:first12()]; L->seenb = 1; } if (L->waited == W_ALL) L->seent = 1; }
