/* Textures that take turns in the same memory. A program may place several resources in the same part of a heap and use one after the other: Unreal does
   that with nearly all it draws into in a frame. While each had memory of its own, they needed far more than the heap the program had asked for.
   A Metal heap takes all of its size as soon as anything in it is used, and the parts nobody uses would be a waste. So textures that are drawn into have
   their own memory until those in a heap overlap and come to more than its size. From then on new ones lie in one Metal heap, where the program put
   them. Those that were there before keep their own. Buffers and textures that are only read always have their own. The program says when another
   takes over (an aliasing barrier, barr12). Included by d3d12.h. */
static pthread_mutex_t g12inmu = PTHREAD_MUTEX_INITIALIZER;
static int drawn12(const t12 *o) { return RD32(o->desc, 0) != 1 && RD32(o->desc, 48) & 7; }
/* another of its kind lies there. With the lock */
static int overlaps12(t12 *h, uint64_t a, uint64_t b, int tex) { for (uint32_t i = 0; i < h->nhas; i++) { t12 *q = h->has[i]; if ((q->tex != nil) == tex && q->from < b && a < q->till) return 1; } return 0; }
static void shared12(t12 *h, uint64_t off, t12 *o, MTLTextureDescriptor *t) { uint64_t size = RD64(h->desc, 0); if (!drawn12(o) || RD32(h->desc, 8) != 1) return;
    MTLSizeAndAlign z = [g_dev heapTextureSizeAndAlignWithDescriptor:t]; o->from = off; o->till = off + z.size; if (!z.size || off % z.align || o->till > size) return;
    pthread_mutex_lock(&g12inmu); if (!h->mh && h->alone + z.size > size && overlaps12(h, o->from, o->till, 1)) { MTLHeapDescriptor *d = [[MTLHeapDescriptor new] autorelease]; d.type = MTLHeapTypePlacement; d.storageMode = MTLStorageModePrivate; d.hazardTrackingMode = MTLHazardTrackingModeUntracked; d.size = size;
        h->mh = [g_dev newHeapWithDescriptor:d]; for (int i = 0; !h->mh && i < 4 && w64_make_room(size); i++) h->mh = [g_dev newHeapWithDescriptor:d];
        if (h->mh) { resident(h->mh, 1); h->memk = 3; h->mem = size; g12mem[3].n++; g12mem[3].b += (int64_t)size; g12turns.heaps += (int64_t)size; } }
    id<MTLHeap> m = [h->mh retain]; pthread_mutex_unlock(&g12inmu); if (m && (o->tex = [m newTextureWithDescriptor:t offset:off])) o->mh = m; else [m release]; }
static void enter12(t12 *h, uint64_t off, t12 *o) { if (!o->buf && !drawn12(o)) return; if (o->buf) { o->from = off; o->till = off + o->buf.length; } pthread_mutex_lock(&g12inmu);
    if (o->buf) { if ((o->turns = overlaps12(h, o->from, o->till, 0))) g12turns.bufs += (int64_t)o->mem; } else if (o->mh) { t_addref(h); g12turns.n++; g12turns.b += (int64_t)(o->till - o->from); } else h->alone += o->till - o->from;
    if (h->nhas == h->chas && !(h->has = realloc(h->has, sizeof *h->has * (h->chas = h->chas ? 2 * h->chas : 16)))) abort(); h->has[h->nhas++] = o; o->in = h; pthread_mutex_unlock(&g12inmu); }
static void leave12(t12 *o) { t12 *last = o->mh ? o->in : 0; pthread_mutex_lock(&g12inmu); if (o->turns) g12turns.bufs -= (int64_t)o->mem; if (o->mh) { g12turns.n--; g12turns.b -= (int64_t)(o->till - o->from); }
    t12 *h = o->in; if (h) { if (o->tex && !o->mh) h->alone -= o->till - o->from; for (uint32_t i = 0; i < h->nhas; i++) if (h->has[i] == o) { h->has[i] = h->has[--h->nhas]; break; } o->in = 0; } pthread_mutex_unlock(&g12inmu); if (last) t_release(last); }
/* only once no texture shares its memory: each of those holds it */
static void heap_gone12(t12 *h) { pthread_mutex_lock(&g12inmu); for (uint32_t i = 0; i < h->nhas; i++) h->has[i]->in = 0; free(h->has); h->has = 0; h->nhas = 0; pthread_mutex_unlock(&g12inmu); if (h->mh) { g12turns.heaps -= (int64_t)h->mem; uncounted12(h); } }
