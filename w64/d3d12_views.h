/* What a shader reads or writes as a typed part of a buffer is a texture for Metal, one for each part, and a descriptor holds its number. A program that
   gives out parts of a few large buffers in every frame (Unreal) asks for new ones all the time: kept for as long as the buffer, there were 400,000 after
   ten minutes of Satisfactory, in 600 MB. So the descriptors that name one are counted, whoever can see them, and one that none has named for
   some seconds goes. Its number in a descriptor's `pk` has the highest bit set, unlike those of d3d12_park.h. Included by d3d12.h. */
#define PART 0x80000000u
typedef struct { _Atomic uint32_t used, seen; uint32_t pk; /* its buffer's number in d3d12_park.h, which a table that the GPU sees uses too */ id<MTLTexture> tex; t12 *r; uint64_t at, w, how; uint32_t next, up, down; } part12;   /* next: with the same hash, or free. up, down: of the same buffer */
#define PARTS 1024
static part12 *g12part[4096]; static _Atomic uint32_t g12nparts = 1; static uint32_t g12partfree, g12partat, g12parthash[1 << 14]; static _Atomic uint32_t g12partn; static pthread_mutex_t g12partmu = PTHREAD_MUTEX_INITIALIZER;
static part12 *part_of(uint32_t i) { i &= ~PART; return &g12part[i / PARTS][i % PARTS]; }
static uint32_t *parts_like(uint64_t at, uint64_t w, uint64_t how) { uint64_t h = (at ^ w << 20 ^ how << 7) * 0x9e3779b97f4a7c15ull; return &g12parthash[h >> 50]; }
static int part_known(uint32_t i) { return (i & ~PART) && (i & ~PART) < g12nparts; }
static void use_part(uint32_t i) { atomic_fetch_add(&part_of(i)->used, 1); }
static void let_part(uint32_t i) { part12 *p = part_of(i); p->seen = g_sec; atomic_fetch_sub(&p->used, 1); }
/* the view, with one use for the caller, who gives it back when the descriptor has it. 0: none could be made */
static uint32_t part_view(t12 *r, uint64_t off, uint64_t w, uint32_t el, MTLPixelFormat pf, int uav) { uint64_t at = r->va + off, how = pf | (uint64_t)uav << 32; pthread_mutex_lock(&g12partmu); uint32_t *h = parts_like(at, w, how), i = *h;
    for (; i; i = part_of(i)->next) { part12 *p = part_of(i); if (p->r == r && p->at == at && p->w == w && p->how == how) { use_part(i); pthread_mutex_unlock(&g12partmu); return i | PART; } }
    MTLTextureDescriptor *td = [MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:pf width:w resourceOptions:r->buf.resourceOptions usage:MTLTextureUsageShaderRead | (uav ? MTLTextureUsageShaderWrite : 0)]; if (r->lot && large_lot(r->buf)) pages_seen(td); id<MTLTexture> t = [r->buf newTextureWithDescriptor:td offset:r->at + off bytesPerRow:w * el];
    if (t) { if (g12partfree) { i = g12partfree; g12partfree = part_of(i)->next; } else if (g12nparts < 4096 * PARTS && (g12part[g12nparts / PARTS] || (g12part[g12nparts / PARTS] = calloc(PARTS, sizeof(part12))))) i = g12nparts++; }
    if (!i) { [t release]; pthread_mutex_unlock(&g12partmu); once12("no typed view of a buffer"); return 0; }
    part12 *p = part_of(i); p->tex = t; p->pk = r->pk; p->r = r; p->at = at; p->w = w; p->how = how; use_part(i); p->next = *h; *h = i; p->up = 0; if ((p->down = r->parts)) part_of(p->down)->up = i; r->parts = i; g12partn++; pthread_mutex_unlock(&g12partmu); return i | PART; }
/* With the lock. Its texture goes to the caller; the number waits for the descriptors that still have it */
static id<MTLTexture> part_out(uint32_t i) { part12 *p = part_of(i); uint32_t *h = parts_like(p->at, p->w, p->how); while (*h != i) h = &part_of(*h)->next; *h = p->next; if (p->up) part_of(p->up)->down = p->down; else p->r->parts = p->down; if (p->down) part_of(p->down)->up = p->up;
    id<MTLTexture> t = p->tex; p->tex = nil; p->r = 0; g12partn--; if (!p->used) { p->next = g12partfree; g12partfree = i; } else p->next = ~0u; return t; }
static void parts_gone(t12 *r) { if (!r->parts) return; pthread_mutex_lock(&g12partmu); while (r->parts) bury(part_out(r->parts), 0); pthread_mutex_unlock(&g12partmu); }
/* once a frame, some of them */
static void sweep_parts(void) { pthread_mutex_lock(&g12partmu); uint32_t n = g12nparts; for (uint32_t k = 0; k < 4096 && k < n; k++) { if (++g12partat >= n) g12partat = 1; uint32_t i = g12partat; if (i >= n) break; part12 *p = part_of(i); if (p->used) continue;
        if (p->tex) { if (g_sec - p->seen > 2) bury(part_out(i), 0); } else if (p->next == ~0u) { p->next = g12partfree; g12partfree = i; } } pthread_mutex_unlock(&g12partmu); }
