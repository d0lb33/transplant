/* Direct3D 12's part of d3d11_park.h: textures that nothing uses leave the graphics memory for its files. A program hands its textures over in
   tables that the GPU reads by itself, so a texture that leaves has to stay the same object for Metal, with the same number in every table: only
   its memory goes (MTLPurgeableStateEmpty), and the contents are copied back before the next job that can read it.
   It may leave when no descriptor that the GPU can see names it, and no job that copies it or draws into it is unfinished. Both are counted as they are written, not
   looked for later, so a program that keeps every texture in one table for good (bindless) never has one that may leave.
   Large buffers that have memory of their own (d3d12_lots.h) leave in the same way, and keep their address. Besides tables and copies, a list names
   them by address: as vertices, indices, root arguments and what an indirect command reads. Those are held like what it copies (keeps12).
   Where commands that the GPU reads can hold addresses, nobody can know what they name, so no buffer leaves (named12). Included by d3d12.h. */
enum { HERE, LEAVING, AWAY };
typedef struct { _Atomic uint32_t used, st, seen; _Atomic uint64_t when; /* the last copy that it was in was done, if nothing but copies had it since it came */ t12 *o; struct shelf *shelf; uint32_t place, drawn; _Atomic uint32_t stays; uint64_t n; id<MTLCommandBuffer> job; } pk12;
#define PKS 1024
static pk12 *g12pk[256]; static uint32_t g12npk = 1, g12pkfree = 1, g12pkat; static _Atomic uint64_t g12waited[3];   /* 0: a texture that stays */
static pk12 *pk(uint32_t i) { return &g12pk[i / PKS][i % PKS]; }

static uint64_t levels12(t12 *o, id<MTLBlitCommandEncoder> e, int back, id<MTLBuffer> b) { id<MTLTexture> t = o->tex; fmtinfo f = fi(RD32(o->desc, 32), 0); int vol = t.textureType == MTLTextureType3D; uint64_t at = 0;
    for (NSUInteger a = 0; a < t.arrayLength; a++) for (NSUInteger m = 0; m < t.mipmapLevelCount; m++) { uint32_t w = mipd(t.width, m), h = mipd(t.height, m), d = vol ? mipd(t.depth, m) : 1; NSUInteger row = (NSUInteger)(w + f.blk - 1) / f.blk * f.bpp, img = row * ((h + f.blk - 1) / f.blk);
        MTLSize s = MTLSizeMake(w, h, d); MTLOrigin z = MTLOriginMake(0, 0, 0);
        if (e && back) [e copyFromBuffer:b sourceOffset:at sourceBytesPerRow:row sourceBytesPerImage:img sourceSize:s toTexture:t destinationSlice:a destinationLevel:m destinationOrigin:z];
        else if (e) [e copyFromTexture:t sourceSlice:a sourceLevel:m sourceOrigin:z sourceSize:s toBuffer:b destinationOffset:at destinationBytesPerRow:row destinationBytesPerImage:img];
        at += (img * d + 255) & ~255ull; }
    return at; }
/* the same for what o is */
static void contents12(t12 *o, uint64_t n, id<MTLBlitCommandEncoder> e, int back, id<MTLBuffer> b) { if (!o->buf) levels12(o, e, back, b); else if (back) [e copyFromBuffer:b sourceOffset:0 toBuffer:o->buf destinationOffset:o->at size:n]; else [e copyFromBuffer:o->buf sourceOffset:o->at toBuffer:b destinationOffset:0 size:n]; }
/* a number for o, which has n bytes that may leave. 0: there is none */
static uint32_t number12(t12 *o, uint64_t n, uint32_t drawn) {
    pthread_mutex_lock(&g_parkm); uint32_t i = 0; for (uint32_t k = 1; k < g12npk && !i; k++) { if (g12pkfree >= g12npk) g12pkfree = 1; pk12 *p = pk(g12pkfree); if (!p->o && !p->used) i = g12pkfree; g12pkfree++; }
    if (!i && g12npk < PKS * 256) { if (g12pk[g12npk / PKS] || (g12pk[g12npk / PKS] = calloc(PKS, sizeof(pk12)))) i = g12npk++; }
    if (i) { pk12 *p = pk(i); p->st = HERE; p->seen = g_sec; p->when = 0; p->n = n; p->drawn = drawn; p->stays = 0; p->o = o; o->pk = i; } pthread_mutex_unlock(&g_parkm); return i; }
static void who12(t12 *o, uint32_t i) { _Atomic uint32_t *w = large_who(o->va); if (w) for (uint64_t k = 0; k < o->size / PAGE; k++) w[k] = i; }
/* a texture that shaders read and copies write, or that the program draws into, but not depth; before the program has it. One that shares its memory stays */
static void movable12(t12 *o) { @autoreleasepool { uint32_t dim = RD32(o->desc, 0); fmtinfo f = fi(RD32(o->desc, 32), 0); if (!o->tex || o->mh || RD32(o->desc, 48) & ~13u || dim < 3 || o->tex.sampleCount > 1 || !f.bpp || !f.blk || f.pf != o->tex.pixelFormat || planes12(o->desc) > 1) return;
    uint64_t n = levels12(o, nil, 0, nil); if (n >= PARK_MIN) number12(o, n, drawn12(o)); } }
static _Atomic int g12named; static void stays12(t12 *o);
static void large12(t12 *o) { if (!o->pages || g12named) return; uint32_t i = number12(o, o->size, 0); if (!i) return; who12(o, i); if (g12named) stays12(o); }
static void place_back(pk12 *p) { give_place(p->shelf, p->place, p->n); p->shelf = 0; [p->job release]; p->job = nil; }
static void gone12(t12 *o) { if (!o->pk) return; if (o->buf) who12(o, 0); pthread_mutex_lock(&g_parkm); pk12 *p = pk(o->pk); if (p->shelf) place_back(p); p->st = HERE; p->o = 0; if (atomic_exchange(&p->stays, 0)) p->used--; pthread_mutex_unlock(&g_parkm); }   /* its number is free again when no descriptor has it */

/* The counts. use12: first the count, then where the texture is; park12: first where it is, then the count. So one of the two always sees the other. */
static int large_back(t12 *o) { for (int i = 0; i < 3; i++) { pages_sweep(); if ((o->pages = large_give(o->buf, o->at, o->size))) return 1; if (!w64_make_room(o->size)) break; } static int said; if (said++ < 4) fprintf(stderr, "d3d12: no memory for a buffer that comes back\n"); return 0; }
static void back12(pk12 *p) { pthread_mutex_lock(&g_parkm); if (p->o && p->st != HERE) @autoreleasepool { id<MTLBuffer> b = p->st == AWAY ? shelf_part(p->shelf, p->place, p->n) : nil; if (b && p->o->buf && !large_back(p->o)) b = nil;
        if (p->st != AWAY || b) { if (b) { t12 *o = p->o; if (!g_wakeev) g_wakeev = [g_dev newSharedEvent]; if (o->tex) { resident(o->tex, 1); [o->tex setPurgeableState:MTLPurgeableStateNonVolatile]; } if (!g_wakecb) { g_wakecb = [[g_q commandBuffer] retain]; g_wakee = [shelf_pass(g_wakecb) retain]; }
            at_work(p->shelf, g_wakecb); contents12(o, p->n, g_wakee, 1, b); g_nwoken++; }
        place_back(p); p->st = HERE; } } pthread_mutex_unlock(&g_parkm); }
static void use12(uint32_t i) { if (!i) return; pk12 *p = pk(i); atomic_fetch_add(&p->used, 1); p->when = 0; if (p->st != HERE) back12(p); }
static void let12(uint32_t i) { if (!i) return; pk12 *p = pk(i); p->seen = g_sec; atomic_fetch_sub(&p->used, 1); }
/* it stays from now on */
static void stays12(t12 *o) { if (o->pk && !atomic_exchange(&pk(o->pk)->stays, 1)) use12(o->pk); }
static void named12(void) { if (atomic_exchange(&g12named, 1)) return; for (uint32_t i = 1; i < g12npk; i++) { pk12 *p = pk(i); pthread_mutex_lock(&g_parkm); int is = p->o && p->o->buf && !atomic_exchange(&p->stays, 1); if (is) p->used++; pthread_mutex_unlock(&g_parkm); if (is && p->st != HERE) back12(p); } }
/* what a command list copies, draws into or clears is held until the GPU is done with the list, or until the list is recorded anew without having run */
static void keeps12(t12 *l, uint32_t i) { if (!i) return; lst *L = l->L; uint32_t w = i / 64; uint64_t bit = 1ull << i % 64; if (w >= L->nholds) { uint32_t n = MAX(w + 1, (g12npk + 1023) / 64); if (!(L->holds = realloc(L->holds, 8 * n))) abort(); memset(L->holds + L->nholds, 0, 8 * (n - L->nholds)); L->nholds = n; }
    if (L->holds[w] & bit) return; L->holds[w] |= bit; if (L->nheld == L->maxheld && !(L->held = realloc(L->held, 4 * (L->maxheld = L->maxheld ? 2 * L->maxheld : 16)))) abort(); L->held[L->nheld++] = i; use12(i); }
static void copies12(t12 *l, t12 *r) { if (r && r->pk) keeps12(l, r->pk); }
/* what it draws or computes with, by its address. After that it leaves only when nothing used it for some seconds, not at the end of a copy (press12) */
static void draws12(t12 *l, uint64_t va) { uint32_t i = large_at(va); if (!i) return; if (!pk(i)->drawn) pk(i)->drawn = 1; keeps12(l, i); }
static void clear_holds12(lst *L) { for (uint32_t i = 0; i < L->nheld; i++) L->holds[L->held[i] / 64] = 0; }
static void letall12(uint32_t *h, uint32_t n) { uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); for (uint32_t i = 0; i < n; i++) { pk(h[i])->when = t; let12(h[i]); } free(h); }
static void drop_held12(lst *L) { full_room12(L); clear_holds12(L); spare_all(L->rooms, L->nrooms); L->rooms = 0; L->nrooms = 0; if (L->held) letall12(L->held, L->nheld); L->held = 0; L->nheld = L->maxheld = 0; }
static void ran12(lst *L, id<MTLCommandBuffer> cb) { full_room12(L); if (L->nrooms) { id<MTLBuffer> *r = L->rooms; uint32_t m = L->nrooms; L->rooms = 0; L->nrooms = 0; [cb addCompletedHandler:^(id<MTLCommandBuffer> b) { spare_all(r, m); }]; }
    uint32_t *h = L->held, n = L->nheld; if (!h) return; clear_holds12(L); L->held = 0; L->nheld = L->maxheld = 0; [cb addCompletedHandler:^(id<MTLCommandBuffer> b) { letall12(h, n); }]; }
/* before a job is handed to queue k: what comes back is handed over first, and the queue waits for it */
static _Atomic uint64_t g12tiled[3];   /* and for the memory of the parts that its lists write (written12), and of large buffers */
static void before12(int k) { tiles_wait(g12q[k], &g12tiled[k]);
    if (!g_wakecb && g12waited[k] == g_wakeval) return; pthread_mutex_lock(&g_parkm); woken();
    if (g12waited[k] != g_wakeval) { id<MTLCommandBuffer> c = [g12q[k] commandBuffer]; [c encodeWaitForEvent:g_wakeev value:g_wakeval]; [c commit]; g12waited[k] = g_wakeval; } pthread_mutex_unlock(&g_parkm); }

static struct { uint32_t n, idle; uint64_t b, idleb; } g12pks;   /* for the log */
static pk12 *g12out[256]; static uint32_t g12nout;   /* on their way out */
/* with the lock: those whose job is done give up their memory */
static void left12(void) { pages_sweep(); id<MTLTexture> go[256]; uint32_t ngo = 0;
    for (uint32_t i = 0; i < g12nout;) { pk12 *p = g12out[i]; if (p->st == LEAVING && p->job.status < MTLCommandBufferStatusCompleted) { i++; continue; }
        g12out[i] = g12out[--g12nout]; if (p->st != LEAVING) continue;   /* used again, or destroyed, on its way out */
        if (p->job.status == MTLCommandBufferStatusError) { place_back(p); p->st = HERE; p->seen = g_sec; continue; }
        p->st = AWAY; if (p->used) { place_back(p); p->st = HERE; continue; } if (p->o->buf) { large_drop(p->o->buf, p->o->at, p->o->size, p->o->pages); p->o->pages = nil; continue; } resident(p->o->tex, 0); go[ngo++] = p->o->tex; }
    if (ngo) { setcommit(); for (uint32_t i = 0; i < ngo; i++) [go[i] setPurgeableState:MTLPurgeableStateEmpty]; } }   /* what Metal keeps resident would keep its memory */
/* with the lock: starts moving those of the next `look` for which ok is true, `most` bytes in all. The job, or nil. *full: there was no room for the last */
static id<MTLCommandBuffer> leave_some12(uint32_t look, uint64_t most, uint64_t *full, int (^ok)(pk12 *)) { id<MTLCommandBuffer> cb = nil; id<MTLBlitCommandEncoder> e = nil; uint64_t moved = 0;
    while (look-- && moved < most && g12nout < 256) { if (g12pkat >= g12npk) g12pkat = 0; uint32_t i = g12pkat++; if (!i) continue; pk12 *p = pk(i); if (!p->o || p->st != HERE || p->used || !ok(p)) continue;
        if (!(full ? find_place(p->n, 0, &p->shelf, &p->place) : shelve(p->n, &p->shelf, &p->place))) { g12pkat--; if (full) *full = p->n; break; }
        id<MTLBuffer> b = shelf_part(p->shelf, p->place, p->n); if (!b) { place_back(p); break; }
        if (!cb) { woken(); cb = [g_q commandBuffer]; e = shelf_pass(cb); }
        at_work(p->shelf, cb); p->job = [cb retain]; contents12(p->o, p->n, e, 0, b); moved += p->n; p->st = LEAVING; if (p->used) { place_back(p); p->st = HERE; shelf_done(e); e = shelf_pass(cb); continue; } int k = 0;  /* (the next one may get its place) */ for (uint32_t j = 0; j < g12nout; j++) k |= g12out[j] == p; if (!k) g12out[g12nout++] = p; }
    shelf_done(e); [cb commit]; return cb; }
static void park12(void) { uint32_t after; int tick = park_tick(&after, "d3d12");
    if (tick) { pthread_mutex_lock(&g_parkm); memset(&g12pks, 0, sizeof g12pks); for (uint32_t i = 1; i < g12npk; i++) { pk12 *p = pk(i); if (!p->o) continue; g12pks.n++; g12pks.b += p->n; if (!p->used && g_sec - p->seen > after) { g12pks.idle++; g12pks.idleb += p->n; } } pthread_mutex_unlock(&g_parkm); }
    if (!g12nout && (!g_parkon || g_nofile)) return;
    pthread_mutex_lock(&g_parkm); left12(); if (g_parkon && !g_nofile) leave_some12(MIN(g12npk, 256), PARK_FRAME, 0, ^(pk12 *p) { return g_sec - p->seen > after; }); pthread_mutex_unlock(&g_parkm); }
/* A game that loads fills thousands of textures and draws no frame, or few: Lawn Mowing Simulator 2 had 5.7 GB in the graphics memory for twelve seconds,
   where an iPhone allows 3.4. So while memory is short, every new texture and every job takes some along that only copies have touched, a tenth of a
   second after the last one. Above three quarters of the limit the program waits for that: then it can not fill them faster than they leave. */
static void press12(void) { static _Atomic uint64_t at; if (g_nofile || g12npk < 2 || !short_of_memory(0)) return; uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), was = at, lim = w64_memory_limit(); int full = lim && g_foot > lim / 4 * 3; if (t - was < (full ? 1000000 : 5000000) || !atomic_compare_exchange_strong(&at, &was, t)) return;
    @autoreleasepool { for (int i = 0; i < 2; i++) { uint64_t none = 0; pthread_mutex_lock(&g_parkm); left12(); id<MTLCommandBuffer> c = [leave_some12(g12npk, 64 << 20, &none, ^(pk12 *p) { uint64_t w = p->when; return w && !p->drawn && t > w && t - w > 100000000 && (full || !p->o->buf); }) retain]; pthread_mutex_unlock(&g_parkm);
        if (c && full) { [c waitUntilCompleted]; pthread_mutex_lock(&g_parkm); left12(); pthread_mutex_unlock(&g_parkm); } [c release]; if (!none) return; add_shelf(none); } } }
