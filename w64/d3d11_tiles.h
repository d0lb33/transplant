/* A very large texture that starts with nothing in it is a cache: the program fills parts of it as it needs them (virtual texturing).
   Metal gives an ordinary texture all of its memory at the first write: a city builder's two caches took 980 MB for the first tile. Here
   such a texture gets memory for the parts that were written, from heaps of 16 MB. What was not written reads as zeros, as before.
   Needs macOS or iOS 26.4 (placement sparse textures). A sparse heap of the older kind takes its full size at once and saves nothing.
   Only textures that shaders read and nothing draws into, so every write is an update, a copy or a resolve, and each of those calls
   written() before its encoder starts. In Direct3D 12 (written12) a write gets its memory when a list notes it, and every queue waits for what
   was given so far before it runs more lists (before12). W64_TILES=0 turns it off. Included by d3d11.m. */
#define TILES_MIN (128u << 20)
#define TILES_HEAP 1024u   /* tiles of 16 KB in one heap */
#if defined(__MAC_26_4) && defined(__IPHONE_26_4) && !TARGET_OS_SIMULATOR   /* the simulator's Metal does not have them */
#define TILES_OK @available(macOS 26.4, iOS 26.4, macCatalyst 26.4, *)
struct tiles { NSMutableArray *heaps; uint32_t w, h, mips, arr, used, first[16], across[16], down[16], slice; struct tiles *next; uint8_t have[]; };
static id g_tileq, g_tileev, g_tileset; static _Atomic uint64_t g_tilev; static uint64_t g_tileall, g_tileused; static struct tiles *g_tilegone; static pthread_mutex_t g_tilem = PTHREAD_MUTEX_INITIALIZER;
static int tiles_ready(void) { static int on = -1; if (on >= 0) return on; const char *e = getenv("W64_TILES"); on = 0; if (e && !atoi(e)) return 0;
    if (TILES_OK) { if (![g_dev supportsPlacementSparse]) return 0; g_tileq = [g_dev newMTL4CommandQueue]; g_tileev = [g_dev newSharedEvent]; MTLResidencySetDescriptor *d = [MTLResidencySetDescriptor new]; g_tileset = [g_dev newResidencySetWithDescriptor:d error:nil]; [d release];
        if (g_tileq && g_tileev && g_tileset) { [g_tileq addResidencySet:g_tileset]; [g_q addResidencySet:g_tileset]; on = 1; } }
    return on; }
static void tiles_queue(id<MTLCommandQueue> q) { if (TILES_OK) if (g_tileset) [q addResidencySet:g_tileset]; }
/* the texture that d describes, one that only shaders read, if it is large enough; nil: an ordinary one */
static id<MTLTexture> tiles_new(MTLTextureDescriptor *d, fmtinfo f, struct tiles **out) {
    if (TILES_OK) { uint32_t mips = (uint32_t)d.mipmapLevelCount, arr = (uint32_t)d.arrayLength, w = (uint32_t)d.width, h = (uint32_t)d.height; if (mips > 16 || !f.blk || (d.textureType != MTLTextureType2D && d.textureType != MTLTextureType2DArray)) return nil;
        uint64_t n = 0; for (uint32_t m = 0; m < mips; m++) n += (uint64_t)((mipd(w, m) + f.blk - 1) / f.blk) * f.bpp * ((mipd(h, m) + f.blk - 1) / f.blk) * arr; if (n < TILES_MIN) return nil;
        pthread_mutex_lock(&g_tilem); int ok = tiles_ready(); pthread_mutex_unlock(&g_tilem); if (!ok) return nil;
        MTLSize t = [g_dev sparseTileSizeWithTextureType:d.textureType pixelFormat:d.pixelFormat sampleCount:1 sparsePageSize:MTLSparsePageSize16]; if (!t.width || !t.height) return nil;
        d.placementSparsePageSize = MTLSparsePageSize16; id<MTLTexture> x = [g_dev newTextureWithDescriptor:d]; d.placementSparsePageSize = 0;
        if (!x || (mips > 1 && x.firstMipmapInTail < mips)) { [x release]; return nil; }   /* the smallest levels would share tiles */
        uint32_t all = 0, first[16], across[16], down[16]; for (uint32_t m = 0; m < mips; m++) { first[m] = all; across[m] = (uint32_t)((mipd(w, m) + t.width - 1) / t.width); down[m] = (uint32_t)((mipd(h, m) + t.height - 1) / t.height); all += across[m] * down[m]; }
        struct tiles *s = calloc(1, sizeof *s + (size_t)all * arr); if (!s) { [x release]; return nil; }
        memcpy(s->first, first, sizeof first); memcpy(s->across, across, sizeof across); memcpy(s->down, down, sizeof down); s->slice = all; s->w = (uint32_t)t.width; s->h = (uint32_t)t.height; s->mips = mips; s->arr = arr; s->heaps = [NSMutableArray new]; *out = s;
        pthread_mutex_lock(&g_tilem); g_tileall += (uint64_t)all * arr; pthread_mutex_unlock(&g_tilem); return x; }
    return nil; }
static id<MTLTexture> tiles_make(obj *o, MTLTextureDescriptor *d) { return o->usage || o->bind != 8 || o->misc || o->samples != 1 || o->dim != 2 || o->skip ? nil : tiles_new(d, fi(o->fmt, 0), &o->tiles); }
/* Gives memory to the tiles in this part of a level that have none. 1: there were some, and the GPU has to wait for g_tilev before it writes there */
static int tiles_give(struct tiles *s, id<MTLTexture> t, uint32_t m, uint32_t a, uint32_t x, uint32_t y, uint32_t w, uint32_t h) { int given = 0; if (!w || !h || a >= s->arr || m >= s->mips) return 0;
    if (TILES_OK) { uint32_t x0 = x / s->w, y0 = y / s->h, x1 = MIN((x + w - 1) / s->w + 1, s->across[m]), y1 = MIN((y + h - 1) / s->h + 1, s->down[m]); int any = 0;
        pthread_mutex_lock(&g_tilem);
        for (uint32_t j = y0; j < y1; j++) { uint8_t *have = s->have + (size_t)a * s->slice + s->first[m] + j * s->across[m];
            for (uint32_t i = x0; i < x1;) { if (have[i]) { i++; continue; } uint32_t at = s->used % TILES_HEAP, n = 1;
                if (at == 0 && s->used / TILES_HEAP == s->heaps.count) { MTLHeapDescriptor *d = [MTLHeapDescriptor new]; d.type = MTLHeapTypePlacement; d.storageMode = MTLStorageModePrivate; d.size = (NSUInteger)TILES_HEAP << 14; d.maxCompatiblePlacementSparsePageSize = MTLSparsePageSize16; id<MTLHeap> p = [g_dev newHeapWithDescriptor:d]; [d release];
                    if (!p) { static int said; if (!said++) fprintf(stderr, "graphics: no memory for a part of a large texture\n"); goto out; } [s->heaps addObject:p]; [g_tileset addAllocation:p]; [g_tileset commit]; [p release]; }
                while (i + n < x1 && !have[i + n] && at + n < TILES_HEAP) n++;
                MTL4UpdateSparseTextureMappingOperation op = {.mode = MTLSparseTextureMappingModeMap, .textureRegion = MTLRegionMake2D(i, j, n, 1), .textureLevel = m, .textureSlice = a, .heapOffset = at};
                [g_tileq updateTextureMappings:t heap:s->heaps.lastObject operations:&op count:1]; memset(have + i, 1, n); s->used += n; g_tileused += n; i += n; any = 1; } }
    out: if (any) { [g_tileq signalEvent:g_tileev value:g_tilev + 1]; g_tilev++; given = 1; }
        pthread_mutex_unlock(&g_tilem); } return given; }
/* The GPU is about to write this part of a level. It ends the open encoder, so the caller starts its own after it. */
static void written(obj *o, uint32_t sub, uint32_t x, uint32_t y, uint32_t w, uint32_t h) { if (o->tiles && tiles_give(o->tiles, o->tex, sub % o->mips, sub / o->mips, x, y, w, h)) { end_enc(); [cb() encodeWaitForEvent:g_tileev value:g_tilev]; } }
/* The texture is gone, but jobs that are recorded or running may still use its heaps: they go when the next job to be handed over is done. */
static void tiles_end(struct tiles *s) { if (!s) return; pthread_mutex_lock(&g_tilem); g_tileall -= (uint64_t)s->slice * s->arr; g_tileused -= s->used; s->next = g_tilegone; g_tilegone = s; pthread_mutex_unlock(&g_tilem); }
static void tiles_drop(obj *o) { if (o->kind == K_TEX) { tiles_end(o->tiles); o->tiles = 0; } }
static void tiles_free(id<MTLCommandBuffer> c) { if (!g_tilegone) return; pthread_mutex_lock(&g_tilem); struct tiles *l = g_tilegone; g_tilegone = 0; pthread_mutex_unlock(&g_tilem);
    [c addCompletedHandler:^(id<MTLCommandBuffer> b) { @autoreleasepool { if (TILES_OK) { pthread_mutex_lock(&g_tilem); for (struct tiles *s = l, *n; s; s = n) { n = s->next; for (id<MTLHeap> p in s->heaps) [g_tileset removeAllocation:p]; [s->heaps release]; free(s); } [g_tileset commit]; pthread_mutex_unlock(&g_tilem); } } }]; }
/* The same for buffers (d3d12_lots.h): one of these has addresses for the GPU and no memory, and takes none of the process's. Each part of it that is
   in use has a heap of its own, which is zero when it is new and goes back to the system as a whole. Parts are counted in pages of 16 KB. */
#define PAGE ((uint64_t)16 << 10)
static id<MTLBuffer> pages_new(uint64_t n) { if (TILES_OK) { pthread_mutex_lock(&g_tilem); id<MTLBuffer> b = tiles_ready() ? [g_dev newBufferWithLength:n options:MTLResourceStorageModePrivate | MTLResourceHazardTrackingModeUntracked placementSparsePageSize:MTLSparsePageSize16] : nil;
        if (b) { [g_tileset addAllocation:b]; [g_tileset commit]; } pthread_mutex_unlock(&g_tilem); return b; } return nil; }
/* memory for n pages from `at`. What the GPU runs next has to wait for it (tiles_wait). nil: there is none */
static id pages_give(id<MTLBuffer> b, uint64_t at, uint64_t n) { if (TILES_OK) { MTLHeapDescriptor *d = [MTLHeapDescriptor new]; d.type = MTLHeapTypePlacement; d.storageMode = MTLStorageModePrivate; d.size = n * PAGE; d.maxCompatiblePlacementSparsePageSize = MTLSparsePageSize16; id<MTLHeap> h = [g_dev newHeapWithDescriptor:d]; [d release]; if (!h) return nil;
        MTL4UpdateSparseBufferMappingOperation op = {.mode = MTLSparseTextureMappingModeMap, .bufferRange = NSMakeRange(at, n)}; pthread_mutex_lock(&g_tilem); [g_tileset addAllocation:h]; [g_tileset commit]; [g_tileq updateBufferMappings:b heap:h operations:&op count:1]; [g_tileq signalEvent:g_tileev value:g_tilev + 1]; g_tilev++; pthread_mutex_unlock(&g_tilem); return h; }
    return nil; }
/* Nothing on the GPU uses these pages any more. Their memory goes when the GPU no longer has them at this place, and the place can have other memory at once */
static struct { id h; uint64_t v; } *g_pageout; static uint32_t g_npageout, g_maxpageout;
static void pages_leave(id<MTLBuffer> b, uint64_t at, uint64_t n, id h) { if (TILES_OK) { MTL4UpdateSparseBufferMappingOperation op = {.mode = MTLSparseTextureMappingModeUnmap, .bufferRange = NSMakeRange(at, n)}; pthread_mutex_lock(&g_tilem); [g_tileq updateBufferMappings:b heap:nil operations:&op count:1]; [g_tileq signalEvent:g_tileev value:g_tilev + 1]; g_tilev++;
        if (g_npageout == g_maxpageout && !(g_pageout = realloc(g_pageout, sizeof *g_pageout * (g_maxpageout = g_maxpageout ? 2 * g_maxpageout : 256)))) abort(); g_pageout[g_npageout].h = h; g_pageout[g_npageout++].v = g_tilev; pthread_mutex_unlock(&g_tilem); } }
static void pages_sweep(void) { if (TILES_OK) { if (!g_npageout) return; pthread_mutex_lock(&g_tilem); uint64_t v = [g_tileev signaledValue]; uint32_t n = 0; while (n < g_npageout && g_pageout[n].v <= v) n++;
        if (n) { for (uint32_t i = 0; i < n; i++) [g_tileset removeAllocation:g_pageout[i].h]; [g_tileset commit]; for (uint32_t i = 0; i < n; i++) [g_pageout[i].h release]; memmove(g_pageout, g_pageout + n, sizeof *g_pageout * (g_npageout -= n)); } pthread_mutex_unlock(&g_tilem); } }
static void pages_seen(MTLTextureDescriptor *d) { if (TILES_OK) d.placementSparsePageSize = MTLSparsePageSize16; }   /* of a typed view of such a buffer */
/* what is handed to q from now on waits until all memory given so far is in its place */
static void tiles_wait(id<MTLCommandQueue> q, _Atomic uint64_t *had) { uint64_t v = g_tilev; if (*had == v) return; if ([g_tileev signaledValue] < v) { id<MTLCommandBuffer> c = [q commandBuffer]; [c encodeWaitForEvent:g_tileev value:v]; [c commit]; } *had = v; }
/* once a frame: the log says how much of them has memory, when that changed, every ten seconds at most */
static void tiles_say(const char *who) { static uint64_t said, at; if (g_tileused == said) return; uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); if (t - at < 10000000000ull) return; at = t; said = g_tileused; fprintf(stderr, "%s: %llu MB of %llu MB of very large textures were written and have memory\n", who, (unsigned long long)(g_tileused >> 6), (unsigned long long)(g_tileall >> 6)); }
#else
struct tiles;
#define PAGE ((uint64_t)16 << 10)
static id<MTLBuffer> pages_new(uint64_t n) { return nil; }
static id pages_give(id<MTLBuffer> b, uint64_t at, uint64_t n) { return nil; }
static void pages_leave(id<MTLBuffer> b, uint64_t at, uint64_t n, id h) {}
static void pages_sweep(void) {}
static void pages_seen(MTLTextureDescriptor *d) {}
static void tiles_wait(id<MTLCommandQueue> q, _Atomic uint64_t *had) {}
static void tiles_queue(id<MTLCommandQueue> q) {}
static id<MTLTexture> tiles_new(MTLTextureDescriptor *d, fmtinfo f, struct tiles **out) { return nil; }
static int tiles_give(struct tiles *s, id<MTLTexture> t, uint32_t m, uint32_t a, uint32_t x, uint32_t y, uint32_t w, uint32_t h) { return 0; }
static void tiles_end(struct tiles *s) {}
static id<MTLTexture> tiles_make(obj *o, MTLTextureDescriptor *d) { return nil; }
static void written(obj *o, uint32_t sub, uint32_t x, uint32_t y, uint32_t w, uint32_t h) {}
static void tiles_drop(obj *o) {}
static void tiles_free(id<MTLCommandBuffer> c) {}
static void tiles_say(const char *who) {}
#endif
