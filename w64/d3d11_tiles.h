/* A very large texture that starts with nothing in it is a cache: the program fills parts of it as it needs them (virtual texturing).
   Metal gives an ordinary texture all of its memory at the first write: a city builder's two caches took 980 MB for the first tile. Here
   such a texture gets memory for the parts that were written, from heaps of 16 MB. What was not written reads as zeros, as before.
   Needs macOS or iOS 26.4 (placement sparse textures). A sparse heap of the older kind takes its full size at once and saves nothing.
   Only textures that shaders read and nothing draws into, so every write is an update, a copy or a resolve, and each of those calls
   written() before its encoder starts. W64_TILES=0 turns it off. Included by d3d11.m. */
#define TILES_MIN (128u << 20)
#define TILES_HEAP 1024u   /* tiles of 16 KB in one heap */
#if defined(__MAC_26_4) && defined(__IPHONE_26_4) && !TARGET_OS_SIMULATOR   /* the simulator's Metal does not have them */
#define TILES_OK @available(macOS 26.4, iOS 26.4, macCatalyst 26.4, *)
struct tiles { NSMutableArray *heaps; uint32_t w, h, used, first[16], across[16], down[16], slice; struct tiles *next; uint8_t have[]; };
static id g_tileq, g_tileev, g_tileset; static uint64_t g_tilev, g_tileall, g_tileused; static struct tiles *g_tilegone; static pthread_mutex_t g_tilem = PTHREAD_MUTEX_INITIALIZER;
static int tiles_ready(void) { static int on = -1; if (on >= 0) return on; const char *e = getenv("W64_TILES"); on = 0; if (e && !atoi(e)) return 0;
    if (TILES_OK) { if (![g_dev supportsPlacementSparse]) return 0; g_tileq = [g_dev newMTL4CommandQueue]; g_tileev = [g_dev newSharedEvent]; MTLResidencySetDescriptor *d = [MTLResidencySetDescriptor new]; g_tileset = [g_dev newResidencySetWithDescriptor:d error:nil]; [d release];
        if (g_tileq && g_tileev && g_tileset) { [g_tileq addResidencySet:g_tileset]; [g_q addResidencySet:g_tileset]; on = 1; } }
    return on; }
static void tiles_queue(id<MTLCommandQueue> q) { if (TILES_OK) if (g_tileset) [q addResidencySet:g_tileset]; }
/* the texture that d describes, if it is one of these; nil: an ordinary one */
static id<MTLTexture> tiles_make(obj *o, MTLTextureDescriptor *d) {
    if (TILES_OK) { if (o->usage || o->bind != 8 || o->misc || o->samples != 1 || o->dim != 2 || o->skip || o->mips > 16) return nil;
        uint64_t n = 0; for (uint32_t m = 0; m < o->mips; m++) { uint32_t row, rows; pitch(o, m, &row, &rows); n += (uint64_t)row * rows * o->arr; } if (n < TILES_MIN) return nil;
        pthread_mutex_lock(&g_tilem); int ok = tiles_ready(); pthread_mutex_unlock(&g_tilem); if (!ok) return nil;
        MTLSize t = [g_dev sparseTileSizeWithTextureType:d.textureType pixelFormat:d.pixelFormat sampleCount:1 sparsePageSize:MTLSparsePageSize16]; if (!t.width || !t.height) return nil;
        d.placementSparsePageSize = MTLSparsePageSize16; id<MTLTexture> x = [g_dev newTextureWithDescriptor:d]; d.placementSparsePageSize = 0;
        if (!x || (o->mips > 1 && x.firstMipmapInTail < o->mips)) { [x release]; return nil; }   /* the smallest levels would share tiles */
        uint32_t all = 0, first[16], across[16], down[16]; for (uint32_t m = 0; m < o->mips; m++) { first[m] = all; across[m] = (uint32_t)((mipd(o->w, m) + t.width - 1) / t.width); down[m] = (uint32_t)((mipd(o->h, m) + t.height - 1) / t.height); all += across[m] * down[m]; }
        struct tiles *s = calloc(1, sizeof *s + (size_t)all * o->arr); if (!s) { [x release]; return nil; }
        memcpy(s->first, first, sizeof first); memcpy(s->across, across, sizeof across); memcpy(s->down, down, sizeof down); s->slice = all; s->w = (uint32_t)t.width; s->h = (uint32_t)t.height; s->heaps = [NSMutableArray new]; o->tiles = s;
        pthread_mutex_lock(&g_tilem); g_tileall += (uint64_t)all * o->arr; pthread_mutex_unlock(&g_tilem); return x; }
    return nil; }
/* The GPU is about to write this part of a level: give memory to the tiles in it that have none. It ends the open encoder, so the caller starts its own after it. */
static void written(obj *o, uint32_t sub, uint32_t x, uint32_t y, uint32_t w, uint32_t h) {
    struct tiles *s = o->tiles; if (!s || !w || !h) return;
    if (TILES_OK) { uint32_t m = sub % o->mips, a = sub / o->mips; if (a >= o->arr) return; uint32_t x0 = x / s->w, y0 = y / s->h, x1 = MIN((x + w - 1) / s->w + 1, s->across[m]), y1 = MIN((y + h - 1) / s->h + 1, s->down[m]); int any = 0;
        pthread_mutex_lock(&g_tilem);
        for (uint32_t j = y0; j < y1; j++) { uint8_t *have = s->have + (size_t)a * s->slice + s->first[m] + j * s->across[m];
            for (uint32_t i = x0; i < x1;) { if (have[i]) { i++; continue; } uint32_t at = s->used % TILES_HEAP, n = 1;
                if (at == 0 && s->used / TILES_HEAP == s->heaps.count) { MTLHeapDescriptor *d = [MTLHeapDescriptor new]; d.type = MTLHeapTypePlacement; d.storageMode = MTLStorageModePrivate; d.size = (NSUInteger)TILES_HEAP << 14; d.maxCompatiblePlacementSparsePageSize = MTLSparsePageSize16; id<MTLHeap> p = [g_dev newHeapWithDescriptor:d]; [d release];
                    if (!p) { static int said; if (!said++) fprintf(stderr, "d3d11: no memory for a part of a large texture\n"); goto out; } [s->heaps addObject:p]; [g_tileset addAllocation:p]; [g_tileset commit]; [p release]; }
                while (i + n < x1 && !have[i + n] && at + n < TILES_HEAP) n++;
                MTL4UpdateSparseTextureMappingOperation op = {.mode = MTLSparseTextureMappingModeMap, .textureRegion = MTLRegionMake2D(i, j, n, 1), .textureLevel = m, .textureSlice = a, .heapOffset = at};
                [g_tileq updateTextureMappings:o->tex heap:s->heaps.lastObject operations:&op count:1]; memset(have + i, 1, n); s->used += n; g_tileused += n; i += n; any = 1; } }
    out: if (any) { [g_tileq signalEvent:g_tileev value:++g_tilev]; end_enc(); [cb() encodeWaitForEvent:g_tileev value:g_tilev]; }
        pthread_mutex_unlock(&g_tilem); } }
/* The texture is gone, but jobs that are recorded or running may still use its heaps: they go when the next job to be handed over is done. */
static void tiles_drop(obj *o) { struct tiles *s = o->kind == K_TEX ? o->tiles : 0; if (!s) return; o->tiles = 0; pthread_mutex_lock(&g_tilem); g_tileall -= (uint64_t)s->slice * o->arr; g_tileused -= s->used; s->next = g_tilegone; g_tilegone = s; pthread_mutex_unlock(&g_tilem); }
static void tiles_free(id<MTLCommandBuffer> c) { if (!g_tilegone) return; pthread_mutex_lock(&g_tilem); struct tiles *l = g_tilegone; g_tilegone = 0; pthread_mutex_unlock(&g_tilem);
    [c addCompletedHandler:^(id<MTLCommandBuffer> b) { @autoreleasepool { if (TILES_OK) { pthread_mutex_lock(&g_tilem); for (struct tiles *s = l, *n; s; s = n) { n = s->next; for (id<MTLHeap> p in s->heaps) [g_tileset removeAllocation:p]; [s->heaps release]; free(s); } [g_tileset commit]; pthread_mutex_unlock(&g_tilem); } } }]; }
/* once a frame: the log says how much of them has memory, when that changed, every ten seconds at most */
static void tiles_say(void) { static uint64_t said, at; if (g_tileused == said) return; uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); if (t - at < 10000000000ull) return; at = t; said = g_tileused; fprintf(stderr, "d3d11: %llu MB of %llu MB of very large textures were written and have memory\n", (unsigned long long)(g_tileused >> 6), (unsigned long long)(g_tileall >> 6)); }
#else
static void tiles_queue(id<MTLCommandQueue> q) {}
static id<MTLTexture> tiles_make(obj *o, MTLTextureDescriptor *d) { return nil; }
static void written(obj *o, uint32_t sub, uint32_t x, uint32_t y, uint32_t w, uint32_t h) {}
static void tiles_drop(obj *o) {}
static void tiles_free(id<MTLCommandBuffer> c) {}
static void tiles_say(void) {}
#endif
