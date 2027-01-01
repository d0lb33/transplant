/* Direct3D 12's part of d3d11_park.h: textures that nothing uses leave the graphics memory for its files. A program hands its textures over in
   tables that the GPU reads by itself, so a texture that leaves has to stay the same object for Metal, with the same number in every table: only
   its memory goes (MTLPurgeableStateEmpty), and the contents are copied back before the next job that can read it.
   It may leave when no descriptor that the GPU can see names it, and no job that copies it is unfinished. Both are counted as they are written, not
   looked for later, so a program that keeps every texture in one table for good (bindless) never has one that may leave. Included by d3d12.h. */
enum { HERE, LEAVING, AWAY };
typedef struct { _Atomic uint32_t used, st, seen; t12 *o; struct shelf *shelf; uint32_t place; uint64_t n; id<MTLCommandBuffer> job; } pk12;
#define PKS 1024
static pk12 *g12pk[256]; static uint32_t g12npk = 1, g12pkfree = 1, g12pkat; static _Atomic uint64_t g12waited[3];   /* 0: a texture that stays */
static pk12 *pk(uint32_t i) { return &g12pk[i / PKS][i % PKS]; }

static uint64_t levels12(t12 *o, pk12 *p, id<MTLBlitCommandEncoder> e, int back) { id<MTLTexture> t = o->tex; fmtinfo f = fi(RD32(o->desc, 32), 0); int vol = t.textureType == MTLTextureType3D; uint64_t at = e ? (uint64_t)p->place * PLACE : 0, from = at;
    for (NSUInteger a = 0; a < t.arrayLength; a++) for (NSUInteger m = 0; m < t.mipmapLevelCount; m++) { uint32_t w = mipd(t.width, m), h = mipd(t.height, m), d = vol ? mipd(t.depth, m) : 1; NSUInteger row = (NSUInteger)(w + f.blk - 1) / f.blk * f.bpp, img = row * ((h + f.blk - 1) / f.blk);
        MTLSize s = MTLSizeMake(w, h, d); MTLOrigin z = MTLOriginMake(0, 0, 0);
        if (e && back) [e copyFromBuffer:p->shelf->b sourceOffset:at sourceBytesPerRow:row sourceBytesPerImage:img sourceSize:s toTexture:t destinationSlice:a destinationLevel:m destinationOrigin:z];
        else if (e) [e copyFromTexture:t sourceSlice:a sourceLevel:m sourceOrigin:z sourceSize:s toBuffer:p->shelf->b destinationOffset:at destinationBytesPerRow:row destinationBytesPerImage:img];
        at += (img * d + 255) & ~255ull; }
    return at - from; }
/* a texture that only shaders read and copies write; before the program has it */
static void movable12(t12 *o) { @autoreleasepool { uint32_t dim = RD32(o->desc, 0); fmtinfo f = fi(RD32(o->desc, 32), 0); if (!o->tex || RD32(o->desc, 48) || dim < 3 || o->tex.sampleCount > 1 || !f.bpp || !f.blk || f.pf != o->tex.pixelFormat || planes12(o->desc) > 1) return;
    uint64_t n = levels12(o, 0, nil, 0); if (n < PARK_MIN) return;
    pthread_mutex_lock(&g_parkm); uint32_t i = 0; for (uint32_t k = 1; k < g12npk && !i; k++) { if (g12pkfree >= g12npk) g12pkfree = 1; pk12 *p = pk(g12pkfree); if (!p->o && !p->used) i = g12pkfree; g12pkfree++; }
    if (!i && g12npk < PKS * 256) { if (g12pk[g12npk / PKS] || (g12pk[g12npk / PKS] = calloc(PKS, sizeof(pk12)))) i = g12npk++; }
    if (i) { pk12 *p = pk(i); p->st = HERE; p->seen = g_sec; p->n = n; p->o = o; o->pk = i; } pthread_mutex_unlock(&g_parkm); } }
static void place_back(pk12 *p) { give_place(p->shelf, p->place, p->n); p->shelf = 0; [p->job release]; p->job = nil; }
static void gone12(t12 *o) { if (!o->pk) return; pthread_mutex_lock(&g_parkm); pk12 *p = pk(o->pk); if (p->shelf) place_back(p); p->st = HERE; p->o = 0; pthread_mutex_unlock(&g_parkm); }   /* its number is free again when no descriptor has it */

/* The counts. use12: first the count, then where the texture is; park12: first where it is, then the count. So one of the two always sees the other. */
static void back12(pk12 *p) { pthread_mutex_lock(&g_parkm); if (p->o && p->st != HERE && (p->st != AWAY || on_hand(p->shelf))) @autoreleasepool {
        if (p->st == AWAY) { t12 *o = p->o; if (!g_wakeev) g_wakeev = [g_dev newSharedEvent]; resident(o->tex, 1); [o->tex setPurgeableState:MTLPurgeableStateNonVolatile]; if (!g_wakecb) { g_wakecb = [[g_q commandBuffer] retain]; g_wakee = [[g_wakecb blitCommandEncoder] retain]; }
            at_work(p->shelf, g_wakecb); levels12(o, p, g_wakee, 1); g_nwoken++; }
        place_back(p); p->st = HERE; } pthread_mutex_unlock(&g_parkm); }
static void use12(uint32_t i) { if (!i) return; pk12 *p = pk(i); atomic_fetch_add(&p->used, 1); if (p->st != HERE) back12(p); }
static void let12(uint32_t i) { if (!i) return; pk12 *p = pk(i); p->seen = g_sec; atomic_fetch_sub(&p->used, 1); }
/* what a command list copies is held until the GPU is done with the list, or until the list is recorded anew without having run */
static void copies12(t12 *l, t12 *r) { if (!r || !r->pk) return; lst *L = l->L; for (uint32_t i = 0; i < L->nheld; i++) if (L->held[i] == r->pk) return;
    if (L->nheld == L->maxheld && !(L->held = realloc(L->held, 4 * (L->maxheld = L->maxheld ? 2 * L->maxheld : 16)))) abort(); L->held[L->nheld++] = r->pk; use12(r->pk); }
static void letall12(uint32_t *h, uint32_t n) { for (uint32_t i = 0; i < n; i++) let12(h[i]); free(h); }
static void drop_held12(lst *L) { bury(L->room, 1); L->room = nil; if (L->held) letall12(L->held, L->nheld); L->held = 0; L->nheld = L->maxheld = 0; }
static void ran12(lst *L, id<MTLCommandBuffer> cb) { uint32_t *h = L->held, n = L->nheld; if (!h) return; L->held = 0; L->nheld = L->maxheld = 0; [cb addCompletedHandler:^(id<MTLCommandBuffer> b) { letall12(h, n); }]; }
/* before a job is handed to queue k: what comes back is handed over first, and the queue waits for it */
static void before12(int k) { if (!g_wakecb && g12waited[k] == g_wakeval) return; pthread_mutex_lock(&g_parkm); woken();
    if (g12waited[k] != g_wakeval) { id<MTLCommandBuffer> c = [g12q[k] commandBuffer]; [c encodeWaitForEvent:g_wakeev value:g_wakeval]; [c commit]; g12waited[k] = g_wakeval; } pthread_mutex_unlock(&g_parkm); }

static struct { uint32_t n, idle; uint64_t b, idleb; } g12pks;   /* for the log */
static void park12(void) { static pk12 *out[256]; static uint32_t nout; uint32_t after; int tick = park_tick(&after, "d3d12");
    if (tick) { pthread_mutex_lock(&g_parkm); memset(&g12pks, 0, sizeof g12pks); for (uint32_t i = 1; i < g12npk; i++) { pk12 *p = pk(i); if (!p->o) continue; g12pks.n++; g12pks.b += p->n; if (!p->used && g_sec - p->seen > after) { g12pks.idle++; g12pks.idleb += p->n; } } pthread_mutex_unlock(&g_parkm); }
    if (!nout && (!g_parkon || g_nofile)) return;
    pthread_mutex_lock(&g_parkm); id<MTLTexture> go[256]; uint32_t ngo = 0;
    for (uint32_t i = 0; i < nout;) { pk12 *p = out[i]; if (p->st == LEAVING && p->job.status < MTLCommandBufferStatusCompleted) { i++; continue; }
        out[i] = out[--nout]; if (p->st != LEAVING) continue;   /* used again, or destroyed, on its way out */
        if (p->job.status == MTLCommandBufferStatusError) { place_back(p); p->st = HERE; p->seen = g_sec; continue; }
        p->st = AWAY; if (p->used) { place_back(p); p->st = HERE; continue; } resident(p->o->tex, 0); go[ngo++] = p->o->tex; }
    if (ngo) { setcommit(); for (uint32_t i = 0; i < ngo; i++) [go[i] setPurgeableState:MTLPurgeableStateEmpty]; }   /* what Metal keeps resident would keep its memory */
    id<MTLCommandBuffer> cb = nil; id<MTLBlitCommandEncoder> e = nil; uint64_t moved = 0; uint32_t look = g_parkon && !g_nofile ? MIN(g12npk, 256) : 0;
    while (look-- && moved < PARK_FRAME && nout < 256) { if (g12pkat >= g12npk) g12pkat = 0; uint32_t i = g12pkat++; if (!i) continue; pk12 *p = pk(i); if (!p->o || p->st != HERE || p->used || g_sec - p->seen <= after) continue;
        if (!shelve(p->n, &p->shelf, &p->place)) { g12pkat--; break; }
        if (!on_hand(p->shelf)) { place_back(p); break; }
        if (!cb) { woken(); cb = [g_q commandBuffer]; e = [cb blitCommandEncoder]; }
        at_work(p->shelf, cb); p->job = [cb retain]; levels12(p->o, p, e, 0); moved += p->n; p->st = LEAVING; if (p->used) { place_back(p); p->st = HERE; continue; } int k = 0; for (uint32_t j = 0; j < nout; j++) k |= out[j] == p; if (!k) out[nout++] = p; }
    [e endEncoding]; [cb commit]; pthread_mutex_unlock(&g_parkm); }
