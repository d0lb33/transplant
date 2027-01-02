/* Where the buffers lie that only the GPU can write, which are most of a game's: meshes, and what compute shaders fill. Part of d3d12.h.
   Each was a Metal heap of its own, rounded up to 64 KB and with 64 KB in front and behind, because a read just before a buffer gives zero on Windows.
   In a game with 6,700 of them that made 1,650 MB of less than 500, and each was one more thing that the GPU keeps resident. Now they are cut from large
   Metal buffers. One starts at a step of 4 KB, and at least LOT_GAP zeros follow it: they are also what lies in front of the next. To make one
   takes no call into Metal unless a new lot is needed.
   A lot is in a file (disk_memory.h), as those of Direct3D 11 are, so that iOS does not count it. That takes addresses, which a private buffer does
   not, and an iPhone has some 7 GB: with less than LOT_SPARE free it is an ordinary one. The next one is made ahead on another
   thread, which also looks how many addresses are left.
   One that goes waits four presented frames, as everything that goes (bury). Then it is cleared, because a new buffer is zero on Windows, and when the
   GPU is done with that its place is free. A lot with nothing in it goes, unless it is the only one.
   An ordinary lot keeps its 32 MB for as long as one buffer is in it: Lawn Mowing Simulator 2 had 1,110 MB of buffers in 1,370. So where there is no
   room for a file, a buffer of LARGE or more lies in a lot that is only addresses for the GPU (pages_new), with a step of 16 KB. It has
   memory of its own, which goes with it, or to a file while nothing uses it (d3d12_park.h). The gap behind it has none and reads as zeros.
   Needs macOS or iOS 26.4; W64_LARGE_BUFFERS=0 turns it off. */
enum { LOT_STEP = 4096, LOT = 32 << 20, LOT_STEPS = LOT / LOT_STEP, LARGE = 64 << 10, LARGE_LOT = 256 << 20, LARGE_LOTS = 64 };
#define LOT_GAP ((uint64_t)LOT_STEP)     /* a step, in both kinds */
#define LOT_SPARE (1536ull << 20)
typedef struct lot { id<MTLBuffer> b; uint64_t n; uint32_t step, steps, left, most; /* no more than that lie together */ int filed; uint8_t *has; _Atomic uint32_t *who; /* of each step of a lot for large ones, the buffer's number in d3d12_park.h */ struct lot *next; } lot;
typedef struct { id<MTLBuffer> b; uint64_t at, size; id pages; } lot_place;
static lot *g12lots; static pthread_mutex_t g12lotmu = PTHREAD_MUTEX_INITIALIZER; static struct { uint64_t all, used, filed; uint32_t n; } g12lotn;
static struct { lot_place *p; uint32_t n, c; } g12went[5], g12wash; static int g12lotage;      /* with this lock, not that of bury: one that goes meanwhile waits its whole time */
static _Atomic int64_t g12lotroom = INT64_MIN;      /* addresses that more of them may take. To count them can take long, so those of a large lot are only taken off until the other thread has counted */
static void lot_look(void) { vmf_use u; vmf_count(&u); g12lotroom = (int64_t)(u.free - LOT_SPARE); }
static id<MTLBuffer> lot_filed(uint64_t n) { if (g12lotroom == INT64_MIN) lot_look(); if (g12lotroom < (int64_t)n) return nil; void *p = w64_disk_filled(n); if (!p) return nil; g12lotroom -= (int64_t)n;
    id<MTLBuffer> b = [g_dev newBufferWithBytesNoCopy:p length:n options:MTLResourceStorageModeShared | MTLResourceHazardTrackingModeUntracked deallocator:^(void *q, NSUInteger l) { munmap(q, l); }]; if (!b) munmap(p, n); return b; }
static lot *lot_new(uint32_t steps) { uint64_t n = (((uint64_t)steps + 1) * LOT_STEP + 16383) & ~16383ull; id<MTLBuffer> b = lot_filed(n); int filed = b != nil; if (!b) b = [g_dev newBufferWithLength:n options:MTLResourceStorageModePrivate | MTLResourceHazardTrackingModeUntracked]; if (!b) return 0;
    lot *l = calloc(1, sizeof *l); if (!l || !(l->has = calloc(1, steps))) abort(); l->b = b; l->n = n; l->step = LOT_STEP; l->filed = filed; l->steps = l->left = l->most = steps; return l; }
static lot *g12lotnext; static int g12lotmaking;     /* with the lock */
static void lot_ahead(void) { if (g12lotmaking) return; g12lotmaking = 1; int more = !g12lotnext; dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ @autoreleasepool { lot_look(); lot *l = more ? lot_new(LOT_STEPS) : 0;
    pthread_mutex_lock(&g12lotmu); if (l) g12lotnext = l; g12lotmaking = 0; pthread_mutex_unlock(&g12lotmu); } }); }
static lot *lot_more(uint32_t steps) { lot *l = steps == LOT_STEPS ? g12lotnext : 0; if (l) g12lotnext = 0; else if (!(l = lot_new(steps))) return 0; vaadd(l->b, l->b.gpuAddress, l->n); resident(l->b, 1); lot_ahead(); return l; }
/* k steps that lie together. 0: it has none */
static int lot_find(lot *l, uint32_t k, uint32_t *at) { if (l->most < k) return 0; uint32_t best = 0, run = 0, i = 0; for (; i < l->steps && run < k; i++) { run = l->has[i] ? 0 : run + 1; if (run > best) best = run; } if (run == k) { *at = i - k; return 1; } l->most = best; return 0; }
static uint32_t lot_steps(uint64_t n, uint32_t step) { return (uint32_t)((n + 2ull * step - 1) / step); }
/* ---- large ones */
static lot *_Atomic g12large[LARGE_LOTS]; static _Atomic uint32_t g12nlarge; static _Atomic uint64_t g12largelo = UINT64_MAX, g12largehi; static struct { _Atomic int64_t n, b; } g12largen;     /* what has memory now */
static int g12largeon = -1; static uint64_t g12largesum; static void tile_queues12(void);
static int large_on(void) { if (g12largeon < 0) { const char *e = getenv("W64_LARGE_BUFFERS"); g12largeon = !e || atoi(e); } return g12largeon; }
static lot *large_more(uint32_t steps) { if (steps >= LARGE_LOT / PAGE || g12nlarge == LARGE_LOTS) return 0; id<MTLBuffer> b = pages_new(LARGE_LOT); if (!b) { g12largeon = 0; return 0; } tile_queues12(); lot *l = calloc(1, sizeof *l); uint32_t k = (uint32_t)(LARGE_LOT / PAGE) - 1; if (!l || !(l->has = calloc(1, k)) || !(l->who = calloc(k, 4))) abort();
    l->b = b; l->n = LARGE_LOT; l->step = (uint32_t)PAGE; l->steps = l->left = l->most = k; uint64_t a = b.gpuAddress; vaadd(b, a, l->n); if (a < g12largelo) g12largelo = a; if (a + l->n > g12largehi) g12largehi = a + l->n; g12large[g12nlarge] = l; g12nlarge++; return l; }
/* the large buffer at this address: 0, or its number in d3d12_park.h. Most addresses that a program names are not in such a lot */
static _Atomic uint32_t *large_who(uint64_t a) { if (a < g12largelo || a >= g12largehi) return 0; for (uint32_t i = 0, n = g12nlarge; i < n; i++) { lot *l = g12large[i]; uint64_t at = a - l->b.gpuAddress; if (at >= PAGE && at < l->n) return l->who + (at / PAGE - 1); } return 0; }
static uint32_t large_at(uint64_t a) { _Atomic uint32_t *w = large_who(a); return w ? *w : 0; }
static id large_give(id<MTLBuffer> b, uint64_t at, uint64_t size) { id p = pages_give(b, at / PAGE, size / PAGE); if (p) g12largen.n++, g12largen.b += (int64_t)size; return p; }
static void large_drop(id<MTLBuffer> b, uint64_t at, uint64_t size, id pages) { pages_leave(b, at / PAGE, size / PAGE, pages); g12largen.n--; g12largen.b -= (int64_t)size; }
/* room for n bytes: the buffer it is in and where, or nil. *pages: its own memory, if it has that */
static id<MTLBuffer> lot_take(uint64_t n, uint64_t *at, uint64_t *size, id *pages) { *pages = nil; if (n > UINT32_MAX) return nil; uint32_t k = lot_steps(n, LOT_STEP), i = 0; pthread_mutex_lock(&g12lotmu); lot *l = 0;
    if (n >= LARGE && large_on()) { if (g12lotroom == INT64_MIN) lot_look(); for (l = g12lots; l; l = l->next) if (l->filed && lot_find(l, k, &i)) break;
        if (!l && !(g12lotnext && k <= LOT_STEPS / 2 ? g12lotnext->filed : g12lotroom >= (int64_t)MAX(n + 2 * LOT_STEP, LOT))) { k = lot_steps(n, (uint32_t)PAGE); for (uint32_t j = 0; j < g12nlarge && !l; j++) if (lot_find(g12large[j], k, &i)) l = g12large[j]; if (!l) i = 0, l = large_more(k); if (!l) k = lot_steps(n, LOT_STEP); } }
    if (l && l->who) { memset(l->has + i, 1, k); l->left -= k; *at = ((uint64_t)i + 1) * PAGE; *size = (uint64_t)k * PAGE - PAGE; id<MTLBuffer> b = l->b; if ((g12largesum += n) >= LOT) { g12largesum = 0; lot_ahead(); }     /* which looks how many addresses are left */
        pthread_mutex_unlock(&g12lotmu); if ((*pages = large_give(b, *at, *size))) return b; pthread_mutex_lock(&g12lotmu); memset(l->has + i, 0, k); l->left += k; l->most = l->steps; l = 0; k = lot_steps(n, LOT_STEP); }
    if (!l) for (l = g12lots; l; l = l->next) if (lot_find(l, k, &i)) break;
    if (!l) { i = 0; if (!(l = lot_more(k > LOT_STEPS / 2 ? k : LOT_STEPS))) { pthread_mutex_unlock(&g12lotmu); return nil; } l->next = g12lots; g12lots = l; g12lotn.n++; g12lotn.all += l->n; if (l->filed) g12lotn.filed += l->n; }      /* a very large one has a lot of its own */
    memset(l->has + i, 1, k); l->left -= k; g12lotn.used += (uint64_t)k * LOT_STEP; *at = ((uint64_t)i + 1) * LOT_STEP; *size = (uint64_t)k * LOT_STEP - LOT_GAP; id<MTLBuffer> b = l->b; pthread_mutex_unlock(&g12lotmu); return b; }
static void lot_add(typeof(&g12wash) w, lot_place p) { if (w->n == w->c && !(w->p = realloc(w->p, sizeof p * (w->c = w->c ? 2 * w->c : 64)))) abort(); w->p[w->n++] = p; }
/* instead of bury. Its views still have to go after this */
static void lot_leave(id<MTLBuffer> b, uint64_t at, uint64_t size, id pages) { pthread_mutex_lock(&g12lotmu); lot_add(&g12went[g12lotage], (lot_place){b, at, size, pages}); pthread_mutex_unlock(&g12lotmu); }
/* once a frame, from exhume: those that went four frames ago are to be cleared */
static void lot_turn(void) { pthread_mutex_lock(&g12lotmu); int age = g12lotage = (g12lotage + 1) % 5; for (uint32_t i = 0; i < g12went[age].n; i++) lot_add(&g12wash, g12went[age].p[i]); g12went[age].n = 0; pthread_mutex_unlock(&g12lotmu); pages_sweep(); }
static lot *large_lot(id<MTLBuffer> b) { for (uint32_t i = 0; i < g12nlarge; i++) if (g12large[i]->b == b) return g12large[i]; return 0; }
static void lot_back(const lot_place *p, uint32_t n) { pthread_mutex_lock(&g12lotmu);
    for (uint32_t j = 0; j < n; j++) { lot *o = large_lot(p[j].b); if (o) { if (p[j].pages) large_drop(p[j].b, p[j].at, p[j].size, p[j].pages); uint32_t k = (uint32_t)(p[j].size / PAGE) + 1; memset(o->has + p[j].at / PAGE - 1, 0, k); o->left += k; o->most = o->steps; continue; }
        lot **w = &g12lots, *l; while ((l = *w) && l->b != p[j].b) w = &l->next; if (!l) continue; uint32_t k = (uint32_t)((p[j].size + LOT_GAP) / LOT_STEP); memset(l->has + p[j].at / LOT_STEP - 1, 0, k); l->left += k; l->most = l->steps; g12lotn.used -= (uint64_t)k * LOT_STEP;
        if (l->left == l->steps && (l->steps != LOT_STEPS || g12lotn.n > 1)) { *w = l->next; g12lotn.n--; g12lotn.all -= l->n; if (l->filed) g12lotn.filed -= l->n; vadel(l->b.gpuAddress); resident(l->b, 0); [l->b release]; free(l->has); free(l); } } pthread_mutex_unlock(&g12lotmu); }
/* in the command buffer of the picture. If the GPU fails, what it was to clear is not used again */
static void lot_clean(id<MTLCommandBuffer> cb, id<MTLBlitCommandEncoder> e) { pthread_mutex_lock(&g12lotmu); uint32_t n = g12wash.n; lot_place *p = g12wash.p; g12wash.p = 0; g12wash.n = g12wash.c = 0; pthread_mutex_unlock(&g12lotmu); if (!n) { free(p); return; }
    for (uint32_t i = 0; i < n; i++) if (!large_lot(p[i].b)) [e fillBuffer:p[i].b range:NSMakeRange(p[i].at, p[i].size + LOT_GAP) value:0];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> c) { if (c.status == MTLCommandBufferStatusCompleted) lot_back(p, n); free(p); }]; }
