/* Where the buffers lie that only the GPU can write, which are most of a game's: meshes, and what compute shaders fill. Part of d3d12.h.
   Each was a Metal heap of its own, rounded up to 64 KB and with 64 KB in front and behind, because a read just before a buffer gives zero on Windows.
   In a game with 6,700 of them that made 1,650 MB of less than 500, and each was one more thing that the GPU keeps resident. Now they are cut from large
   Metal buffers. One starts at a step of 4 KB, and at least LOT_GAP zeros follow it: they are also what lies in front of the next. To make one
   takes no call into Metal unless a new lot is needed.
   A lot is in a file (disk_memory.h), as those of Direct3D 11 are, so that iOS does not count it. That takes addresses, which a private buffer does
   not, and an iPhone has some 7 GB: with less than LOT_SPARE free it is an ordinary one. The system takes 10 ms to find the pages of a new
   one, so the next is made ahead on another thread, which also looks how many addresses are left.
   One that goes waits four presented frames, as everything that goes (bury). Then it is cleared, because a new buffer is zero on Windows, and when the
   GPU is done with that its place is free. A lot with nothing in it goes, unless it is the only one. */
enum { LOT_STEP = 4096, LOT_GAP = 4096, LOT = 32 << 20, LOT_STEPS = LOT / LOT_STEP };
#define LOT_SPARE (1536ull << 20)
typedef struct lot { id<MTLBuffer> b; uint64_t n; uint32_t steps, left, most; /* no more than that lie together */ uint8_t *has; struct lot *next; } lot;
typedef struct { id<MTLBuffer> b; uint64_t at, size; } lot_place;
static lot *g12lots; static pthread_mutex_t g12lotmu = PTHREAD_MUTEX_INITIALIZER; static struct { uint64_t all, used; uint32_t n; } g12lotn;
static struct { lot_place *p; uint32_t n, c; } g12went[5], g12wash; static int g12lotage;      /* with this lock, not that of bury: one that goes meanwhile waits its whole time */
static _Atomic int g12lotfile = -1;   /* whether there are addresses for more in files */
static void lot_look(void) { vmf_use u; vmf_count(&u); g12lotfile = u.free > LOT_SPARE; }
static id<MTLBuffer> lot_filed(uint64_t n) { if (g12lotfile < 0) lot_look(); if (!g12lotfile) return nil; void *p = w64_disk_memory(0, n); if (!p) return nil;
    id<MTLBuffer> b = [g_dev newBufferWithBytesNoCopy:p length:n options:MTLResourceStorageModeShared | MTLResourceHazardTrackingModeUntracked deallocator:^(void *q, NSUInteger l) { munmap(q, l); }]; if (!b) munmap(p, n); return b; }
static lot *lot_new(uint32_t steps) { uint64_t n = (((uint64_t)steps + 1) * LOT_STEP + 16383) & ~16383ull; id<MTLBuffer> b = lot_filed(n); if (!b) b = [g_dev newBufferWithLength:n options:MTLResourceStorageModePrivate | MTLResourceHazardTrackingModeUntracked]; if (!b) return 0;
    lot *l = calloc(1, sizeof *l); if (!l || !(l->has = calloc(1, steps))) abort(); l->b = b; l->n = n; l->steps = l->left = l->most = steps; return l; }
static lot *g12lotnext; static int g12lotmaking;     /* with the lock */
static void lot_ahead(void) { if (g12lotnext || g12lotmaking || !g12lotfile) return; g12lotmaking = 1; dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ @autoreleasepool { lot_look(); lot *l = g12lotfile ? lot_new(LOT_STEPS) : 0;
    if (l) for (uint64_t i = 0; l->b.storageMode == MTLStorageModeShared && i < l->n; i += 16384) ((volatile char *)l->b.contents)[i] = 0;
    pthread_mutex_lock(&g12lotmu); g12lotnext = l; g12lotmaking = 0; pthread_mutex_unlock(&g12lotmu); } }); }
static lot *lot_more(uint32_t steps) { lot *l = steps == LOT_STEPS ? g12lotnext : 0; if (l) g12lotnext = 0; else if (!(l = lot_new(steps))) return 0; vaadd(l->b, l->b.gpuAddress, l->n); resident(l->b, 1); if (steps == LOT_STEPS) lot_ahead(); return l; }
/* room for n bytes: the buffer it is in and where, or nil */
static id<MTLBuffer> lot_take(uint64_t n, uint64_t *at, uint64_t *size) { if (n > UINT32_MAX) return nil; uint32_t k = (uint32_t)((n + LOT_GAP + LOT_STEP - 1) / LOT_STEP); pthread_mutex_lock(&g12lotmu); lot *l = g12lots; uint32_t i = 0, run = 0;
    for (; l; l = l->next) if (l->most >= k) { uint32_t best = 0; for (i = run = 0; i < l->steps && run < k; i++) { run = l->has[i] ? 0 : run + 1; if (run > best) best = run; } if (run == k) { i -= k; break; } l->most = best; }
    if (!l) { i = 0; if (!(l = lot_more(k > LOT_STEPS / 2 ? k : LOT_STEPS))) { pthread_mutex_unlock(&g12lotmu); return nil; } l->next = g12lots; g12lots = l; g12lotn.n++; g12lotn.all += l->n; }      /* a large one has a lot of its own */
    memset(l->has + i, 1, k); l->left -= k; g12lotn.used += (uint64_t)k * LOT_STEP; *at = ((uint64_t)i + 1) * LOT_STEP; *size = (uint64_t)k * LOT_STEP - LOT_GAP; id<MTLBuffer> b = l->b; pthread_mutex_unlock(&g12lotmu); return b; }
static void lot_add(typeof(&g12wash) w, lot_place p) { if (w->n == w->c && !(w->p = realloc(w->p, sizeof p * (w->c = w->c ? 2 * w->c : 64)))) abort(); w->p[w->n++] = p; }
/* instead of bury. Its views still have to go after this */
static void lot_leave(id<MTLBuffer> b, uint64_t at, uint64_t size) { pthread_mutex_lock(&g12lotmu); lot_add(&g12went[g12lotage], (lot_place){b, at, size}); pthread_mutex_unlock(&g12lotmu); }
/* once a frame, from exhume: those that went four frames ago are to be cleared */
static void lot_turn(void) { pthread_mutex_lock(&g12lotmu); int age = g12lotage = (g12lotage + 1) % 5; for (uint32_t i = 0; i < g12went[age].n; i++) lot_add(&g12wash, g12went[age].p[i]); g12went[age].n = 0; pthread_mutex_unlock(&g12lotmu); }
static void lot_back(const lot_place *p, uint32_t n) { pthread_mutex_lock(&g12lotmu);
    for (uint32_t j = 0; j < n; j++) { lot **w = &g12lots, *l; while ((l = *w) && l->b != p[j].b) w = &l->next; if (!l) continue; uint32_t k = (uint32_t)((p[j].size + LOT_GAP) / LOT_STEP); memset(l->has + p[j].at / LOT_STEP - 1, 0, k); l->left += k; l->most = l->steps; g12lotn.used -= (uint64_t)k * LOT_STEP;
        if (l->left == l->steps && (l->steps != LOT_STEPS || g12lotn.n > 1)) { *w = l->next; g12lotn.n--; g12lotn.all -= l->n; vadel(l->b.gpuAddress); resident(l->b, 0); [l->b release]; free(l->has); free(l); } } pthread_mutex_unlock(&g12lotmu); }
/* in the command buffer of the picture. If the GPU fails, what it was to clear is not used again */
static void lot_clean(id<MTLCommandBuffer> cb, id<MTLBlitCommandEncoder> e) { pthread_mutex_lock(&g12lotmu); uint32_t n = g12wash.n; lot_place *p = g12wash.p; g12wash.p = 0; g12wash.n = g12wash.c = 0; pthread_mutex_unlock(&g12lotmu); if (!n) { free(p); return; }
    for (uint32_t i = 0; i < n; i++) [e fillBuffer:p[i].b range:NSMakeRange(p[i].at, p[i].size + LOT_GAP) value:0];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> c) { if (c.status == MTLCommandBufferStatusCompleted) lot_back(p, n); free(p); }]; }
