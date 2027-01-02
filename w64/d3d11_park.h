/* Textures that nothing has used for some seconds leave the graphics memory, and come back when something uses them. A game that was made
   for a computer keeps far more loaded than it shows: Halo: Reach has 1180 MB of textures, and one view of it uses 115. The contents go to
   temporary files (disk_memory.c), which iOS does not count against an app's limit. What uses one is a view of it (viewtex), a copy, an
   update or a new view, and each of those asks for it back (wake). Those that a game draws into leave too: Lawn Mowing Simulator 2 has 185,
   and 49 of them, 258 MB, are from another screen of the game. Depth and more than one sample stay, as their contents fit no buffer.
   It is done when the app has a memory limit and is past half of it. W64_PARK_TEXTURES=1 does it always, 0 never; W64_PARK_AFTER is the
   number of seconds. Included by d3d11.m. */
#include "disk_memory.h"
#include <mach/mach.h>
#define SHELF (32u << 20)    /* one file */
#define PLACE (16u << 10)    /* its unit */
#define PARK_MIN (64u << 10) /* smaller ones are not worth the work */
#define PARK_FRAME (8u << 20) /* the most that leaves in one frame */
struct shelf { id<MTLBuffer> b; /* for the processor; nil while it does not use it (on_hand) */ int fd; uint64_t size; uint32_t used, pins; /* the second of its last use, and who writes there without the lock */ id<MTLCommandBuffer> last; /* the last job that read or wrote it */ uint32_t places, left; uint8_t taken[]; };
static struct shelf **g_shelf; static uint32_t g_nshelf; static _Atomic int g_making; static int g_nofile; static _Atomic int g_parkon; static obj **g_mov; static uint32_t g_nmov, g_maxmov, g_parkat; static uint32_t g_sec; static pthread_mutex_t g_parkm = PTHREAD_MUTEX_INITIALIZER;
static id<MTLFence> g_shelff; static id<MTLSharedEvent> g_wakeev; static _Atomic uint64_t g_wakeval; /* for the queues of Direct3D 12 */ static id<MTLCommandBuffer> g_wakecb; static id<MTLBlitCommandEncoder> g_wakee; static uint32_t g_nparked, g_nwoken, g_onhand; static uint64_t g_parked;

/* the bytes of a texture, and where each level of each slice lies in its place, which b is a map of */
static uint64_t each_level(obj *o, id<MTLBlitCommandEncoder> e, int back, id<MTLBuffer> b) { uint64_t at = 0;
    for (uint32_t a = 0; a < o->arr; a++) for (uint32_t m = o->skip; m < o->mips; m++) { uint32_t row, rows, d = o->dim == 3 ? mipd(o->d, m) : 1; pitch(o, m, &row, &rows);
        MTLSize s = MTLSizeMake(mipd(o->w, m), mipd(o->h, m), d); MTLOrigin z = MTLOriginMake(0, 0, 0); NSUInteger img = (NSUInteger)row * rows;
        if (e && back) [e copyFromBuffer:b sourceOffset:at sourceBytesPerRow:row sourceBytesPerImage:img sourceSize:s toTexture:o->tex destinationSlice:a destinationLevel:m - o->skip destinationOrigin:z];
        else if (e) [e copyFromTexture:o->tex sourceSlice:a sourceLevel:m - o->skip sourceOrigin:z sourceSize:s toBuffer:b destinationOffset:at destinationBytesPerRow:row destinationBytesPerImage:img];
        at += (img * d + 255) & ~255ull; }
    return at; }
/* A place is free as soon as the texture has left it: what the GPU writes there next is written by a later job. Each copy has a map of its own of the
   place (shelf_part), so Metal does not see that two are at the same one, and may let them overlap: a fence keeps the passes in order. The processor may only write where no job is at work, so `quiet` asks for a shelf without one. */
static id<MTLBlitCommandEncoder> shelf_pass(id<MTLCommandBuffer> c) { if (!g_shelff) g_shelff = [g_dev newFence]; id<MTLBlitCommandEncoder> e = [c blitCommandEncoder]; [e waitForFence:g_shelff]; return e; }
static void shelf_done(id<MTLBlitCommandEncoder> e) { [e updateFence:g_shelff]; [e endEncoding]; }
static int busy(struct shelf *s) { return s->last && s->last.status < MTLCommandBufferStatusCompleted; }
static void at_work(struct shelf *s, id<MTLCommandBuffer> c) { if (s->last != c) { [s->last release]; s->last = [c retain]; } }
/* A file takes addresses only while it is mapped, and an iPhone has few GB of them: Lawn Mowing Simulator 2 has 5 GB of textures in files. So a
   shelf is mapped only when the processor writes to it, no more once it was not used for some seconds, and never more than ON_HAND of them but for
   those that another thread is at. */
#define ON_HAND 8
static void put_away(uint32_t idle, uint32_t keep, struct shelf *but) {   /* with the lock */
    id<MTLBuffer> *b = 0; uint32_t n = 0; for (uint32_t i = 0; i < g_nshelf && g_onhand > keep; i++) { struct shelf *s = g_shelf[i]; if (!s->b || s == but || s->pins || g_sec - s->used < idle) continue;
        if (!b && !(b = malloc(sizeof *b * g_nshelf))) return; b[n++] = s->b; s->b = nil; g_onhand--; }
    if (n) dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ for (uint32_t i = 0; i < n; i++) [b[i] release]; free(b); }); }
static id<MTLBuffer> shelf_map(struct shelf *s, uint64_t at, uint64_t n, void (^gone)(void *, NSUInteger)) {   /* 0: there are no addresses for it */
    for (int i = 0; i < 5; i++) { void *p = mmap(0, n, PROT_READ | PROT_WRITE, MAP_SHARED, s->fd, (off_t)at);
        if (p != MAP_FAILED) { id<MTLBuffer> b = [g_dev newBufferWithBytesNoCopy:p length:n options:MTLResourceStorageModeShared deallocator:gone]; if (b) return b; munmap(p, n); }
        if (!w64_make_room(n)) break; }
    static int said; if (said++ < 4) fprintf(stderr, "d3d11: no addresses for a file of textures\n"); return nil; }
static int on_hand(struct shelf *s) { s->used = g_sec; if (s->b) return 1;   /* with the lock */
    if (g_onhand >= ON_HAND) put_away(0, ON_HAND - 1, s);
    if (!(s->b = shelf_map(s, 0, s->size, ^(void *q, NSUInteger l) { munmap(q, l); }))) return 0; g_onhand++; return 1; }
/* The GPU gets a map of the one texture that it copies. Before a job runs, the system reads in all of every buffer that the job uses: for a texture of
   1 MB it read a whole shelf of 32 MB, and a frame that brought back twelve took 170 ms on an iPhone. The job keeps the map until it is done. When a
   new scene brings back hundreds of textures in one frame, those so far are handed over and waited for at AT_MOST. */
#define AT_MOST (256u << 20)
static void woken(void); static _Atomic uint64_t g_mapped;   /* bytes that jobs have mapped */ static id<MTLCommandBuffer> g_wokecb;   /* the last job that brought textures back */
static id<MTLBuffer> shelf_part(struct shelf *s, uint32_t place, uint64_t n) {   /* with the lock */
    n = (n + PLACE - 1) & ~(uint64_t)(PLACE - 1);
    if (g_mapped && g_mapped + n > AT_MOST) @autoreleasepool { woken(); [g_wokecb waitUntilCompleted]; [g_wokecb release]; g_wokecb = nil;
        for (int i = 0; i < 100 && g_mapped + n > AT_MOST; i++) usleep(100); }   /* Metal lets go of them just after the job */
    id<MTLBuffer> b = shelf_map(s, (uint64_t)place * PLACE, n, ^(void *q, NSUInteger l) { munmap(q, l); g_mapped -= l; }); if (b) g_mapped += n; return [b autorelease]; }
static int find_place(uint64_t n, int quiet, struct shelf **shelf, uint32_t *place) { uint32_t need = (uint32_t)((n + PLACE - 1) / PLACE);
    for (uint32_t i = 0; i < g_nshelf; i++) { struct shelf *s = g_shelf[i]; if (s->left < need || (quiet && busy(s))) continue;
        for (uint32_t k = 0, run = 0; k < s->places; k++) if (s->taken[k]) run = 0; else if (++run == need) { *shelf = s; *place = k + 1 - need; memset(s->taken + *place, 1, need); s->left -= need; g_parked += n; g_nparked++; return 1; } }
    return 0; }
static void add_shelf(uint64_t n) { uint64_t size = (MAX(n, SHELF) + PLACE - 1) & ~(uint64_t)(PLACE - 1); int fd = w64_disk_file(size); struct shelf *s = fd < 0 ? 0 : calloc(1, sizeof *s + size / PLACE); if (s) { s->fd = fd; s->size = size; } else if (fd >= 0) close(fd);   /* without the lock: 2 ms */
    pthread_mutex_lock(&g_parkm); if (s) { s->places = s->left = (uint32_t)(size / PLACE); struct shelf **l = realloc(g_shelf, sizeof *l * (g_nshelf + 1)); if (!l) abort(); g_shelf = l; g_shelf[g_nshelf++] = s; }
    else if (!g_nofile++) fprintf(stderr, "d3d11: no file for textures: they stay in memory\n"); pthread_mutex_unlock(&g_parkm); }
/* 0: no room yet, a file is being made */
static int shelve(uint64_t n, struct shelf **shelf, uint32_t *place) { if (find_place(n, 0, shelf, place)) return 1; if (g_making) return 0; g_making = 1;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ @autoreleasepool { add_shelf(n); g_making = 0; } }); return 0; }
static void give_place(struct shelf *s, uint32_t place, uint64_t n) { uint32_t need = (uint32_t)((n + PLACE - 1) / PLACE); memset(s->taken + place, 0, need); s->left += need; g_parked -= n; g_nparked--;
    if (s->left == s->places) for (uint32_t i = 0; i < g_nshelf; i++) if (g_shelf[i] == s) { g_shelf[i] = g_shelf[--g_nshelf]; if (s->b) g_onhand--; [s->b release]; close(s->fd); [s->last release]; free(s); break; } }
static void unshelve(obj *o) { struct shelf *s = o->shelf; o->shelf = 0; give_place(s, o->place, each_level(o, nil, 0, nil)); }

/* Called with the lock. What brings textures back is a job of its own, handed over before the one that draws with them. */
static void woken(void) { if (!g_wakecb) return; static _Atomic uint64_t had; tiles_wait(g_q, &had); /* of what has pages (d3d12_lots.h) */ shelf_done(g_wakee); [g_wakee release]; if (g_wakeev) [g_wakecb encodeSignalEvent:g_wakeev value:g_wakeval + 1]; [g_wakecb commit]; if (g_wakeev) g_wakeval++; [g_wokecb release]; g_wokecb = g_wakecb; g_wakee = nil; g_wakecb = nil; }
enum { Drawn, Written, Copied }; static uint32_t g_why[3];   /* what brought them back */
static void wake_locked(obj *r, int why) { r->seen = g_sec; if (!r->shelf) return;
    @autoreleasepool { id<MTLBuffer> b = shelf_part(r->shelf, r->place, each_level(r, nil, 0, nil)); if (!b) return; r->tex = newtex(r, 0); if (!r->tex) { static int said; if (!said++) fprintf(stderr, "d3d11: no memory to bring a texture back\n"); return; }
        if (!g_wakecb) { g_wakecb = [[g_q commandBuffer] retain]; g_wakee = [shelf_pass(g_wakecb) retain]; }
        at_work(r->shelf, g_wakecb); each_level(r, g_wakee, 1, b); unshelve(r); [r->wcb release]; r->wcb = nil; g_nwoken++; g_why[why]++;
        for (obj *v = r->views; v; v = v->views) v->tex = tview(r, v->vfmt, v->look[0], v->look[1], v->look[2], v->look[3], v->look[4]); } }
static void hand_woken(void) { if (!g_wakecb) return; pthread_mutex_lock(&g_parkm); woken(); pthread_mutex_unlock(&g_parkm); }
static void wake(obj *r, int why) { if (r->kind != K_TEX || !r->moves) return; pthread_mutex_lock(&g_parkm); wake_locked(r, why); pthread_mutex_unlock(&g_parkm); }

/* What the program gives for a level of a texture that is in a file goes there too. With the lock, or before anything else knows the texture. */
static void write_file(obj *o, uint32_t sub, const uint8_t *p, uint32_t rowp, uint32_t slp, const uint32_t *box) {
    uint32_t m = sub % o->mips, a = sub / o->mips, row, rows; if (m < o->skip) return; fmtinfo f = fi(o->fmt, 0); uint8_t *to = (uint8_t *)o->shelf->b.contents + (uint64_t)o->place * PLACE;
    for (uint32_t b = 0; b <= a; b++) for (uint32_t l = o->skip; l < o->mips && !(b == a && l == m); l++) { pitch(o, l, &row, &rows); to += ((uint64_t)row * rows * (o->dim == 3 ? mipd(o->d, l) : 1) + 255) & ~255ull; }
    pitch(o, m, &row, &rows); uint32_t x = 0, y = 0, z = 0, n = row, h = rows, d = o->dim == 3 ? mipd(o->d, m) : 1;
    if (box) { x = box[0] / f.blk * f.bpp; y = box[1] / f.blk; z = box[2]; n = MIN((box[3] + f.blk - 1) / f.blk * f.bpp, row) - x; h = MIN((box[4] + f.blk - 1) / f.blk, rows) - y; d = box[5] - z; }
    for (uint32_t k = 0; k < d; k++) for (uint32_t r = 0; r < h; r++) memcpy(to + ((uint64_t)(z + k) * rows + y + r) * row + x, p + (size_t)k * slp + (size_t)r * rowp, n); }
static int can_move(obj *o) { return o->usage < 2 && o->bind & 8 && !(o->bind & ~0xa8u) && !(o->misc & ~5u) && o->samples == 1 && each_level(o, nil, 0, nil) >= PARK_MIN; }
/* Whether textures leave now: always, never, or when the app has a limit and is past half of it. A game that loads draws no frame for seconds and makes
   thousands of textures (Lawn Mowing Simulator 2: 5 GB of them), so a new one asks too, and every 10 ms it is looked at anew. */
static _Atomic uint64_t g_foot;     /* what the app had when it was looked at last */
static int short_of_memory(int now) {
    static _Atomic int mode = -1; static _Atomic uint64_t at; if (mode < 0) { const char *e = getenv("W64_PARK_TEXTURES"); mode = e ? atoi(e) != 0 : w64_memory_limit() ? 2 : 0; }
    if (mode < 2) return now ? g_parkon = mode : g_parkon;
    uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), was = at; if (!now && t - was < 10000000) return g_parkon;
    if (!atomic_compare_exchange_strong(&at, &was, t)) return g_parkon;
    task_vm_info_data_t v = {0}; mach_msg_type_number_t n = TASK_VM_INFO_COUNT; return g_parkon = !task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&v, &n) && (g_foot = v.phys_footprint) > w64_memory_limit() / 2; }
/* While memory is short a new texture starts in a file, without a copy in the graphics memory and another to fill that one from: a level that
   loads makes hundreds of them at once (Halo: Reach went from 1.2 to 3.2 GB for ten seconds). The first use brings it in. */
static int start_in_file(obj *o, const uint64_t *init) { if (g_nofile || o->bind != 8 || !can_move(o) || !short_of_memory(0)) return 0; uint64_t n = each_level(o, nil, 0, nil);
    for (int again = 0;; again++) { pthread_mutex_lock(&g_parkm); int ok = find_place(n, 1, &o->shelf, &o->place), none = ok && !on_hand(o->shelf); if (none) { give_place(o->shelf, o->place, n); o->shelf = 0; } else if (ok) o->shelf->pins++; pthread_mutex_unlock(&g_parkm); if (none) return 0; if (ok) break; if (again > 1 || g_nofile) return 0; add_shelf(n); }
    if (!init) memset((uint8_t *)o->shelf->b.contents + (uint64_t)o->place * PLACE, 0, n);
    else for (uint32_t s = 0; s < o->arr * o->mips; s++) if (init[2 * s]) write_file(o, s, (void *)init[2 * s], (uint32_t)init[2 * s + 1], init[2 * s + 1] >> 32, 0);
    pthread_mutex_lock(&g_parkm); o->shelf->pins--; pthread_mutex_unlock(&g_parkm); return 1; }
/* The processor may write a texture's place unless the job that moved it there is still to run. Other jobs of the shelf use other places. */
static int leaving(obj *o) { return o->wcb && o->wcb.status < MTLCommandBufferStatusCompleted; }
static int update_file(obj *o, uint32_t sub, const uint8_t *p, uint32_t rowp, uint32_t slp, const uint32_t *box) { if (o->kind != K_TEX || !o->moves) return 0;
    pthread_mutex_lock(&g_parkm); int in = o->shelf && !leaving(o) && on_hand(o->shelf); if (in) write_file(o, sub, p, rowp, slp, box); else wake_locked(o, Written); pthread_mutex_unlock(&g_parkm); return in; }
/* a copy from a staging texture, which the processor can read as soon as no job writes it. 0: the GPU has to copy */
static int copy_to_file(obj *d, uint32_t ds, uint32_t x, uint32_t y, uint32_t z, obj *s, uint32_t ss, const uint32_t *b) {
    if (d->kind != K_TEX || !d->moves || s->kind != K_TEX || s->usage != 3 || !s->stg || (s->wcb && s->wcb.status < MTLCommandBufferStatusCompleted)) return 0;
    uint32_t m = ss % s->mips, row, rows, all[6] = {0, 0, 0, mipd(s->w, m), mipd(s->h, m), s->dim == 3 ? mipd(s->d, m) : 1}; if (!b) b = all; fmtinfo f = fi(s->fmt, 0); pitch(s, m, &row, &rows); uint32_t line = s->stgpitch[m], to[6] = {x, y, z, x + b[3] - b[0], y + b[4] - b[1], z + b[5] - b[2]};
    pthread_mutex_lock(&g_parkm); int in = d->shelf && !leaving(d) && on_hand(d->shelf); if (in) write_file(d, ds, (uint8_t *)s->stg.contents + s->stgoff[ss] + (uint64_t)b[2] * line * rows + (uint64_t)(b[1] / f.blk) * line + b[0] / f.blk * f.bpp, line, line * rows, to); pthread_mutex_unlock(&g_parkm); return in; }

/* a texture that may leave: known from here on, until it is destroyed */
static void movable(obj *o) { if (!can_move(o)) return;
    pthread_mutex_lock(&g_parkm); if (g_nmov == g_maxmov && !(g_mov = realloc(g_mov, sizeof *g_mov * (g_maxmov = g_maxmov ? 2 * g_maxmov : 1024)))) abort(); o->moves = 1; o->seen = g_sec; o->at = g_nmov; g_mov[g_nmov++] = o; pthread_mutex_unlock(&g_parkm); }
static void park_forget(obj *o) { obj *r = o->kind == K_TEX ? o : o->res; if (!r || r->kind != K_TEX || !r->moves) return;
    pthread_mutex_lock(&g_parkm);
    if (o == r) { if (r->shelf) unshelve(r); g_mov[r->at] = g_mov[--g_nmov]; g_mov[r->at]->at = r->at; }
    else if (o->from) { *o->from = o->views; if (o->views) o->views->from = o->from; }
    pthread_mutex_unlock(&g_parkm); }

/* once a frame: the clock, and whether textures leave now. 1: another second. Only seconds with frames in them count: after a long pause everything would look unused */
static int park_tick(uint32_t *after, const char *who) {
    static uint32_t wait, looked; if (!wait) { const char *a = getenv("W64_PARK_AFTER"); wait = a ? (uint32_t)atoi(a) : 10; if (!wait) wait = 1; }
    *after = wait; uint32_t real = (uint32_t)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000000); if (looked == real) return 0; looked = real; g_sec++; pthread_mutex_lock(&g_parkm); put_away(3, 0, 0); pthread_mutex_unlock(&g_parkm);
    short_of_memory(1);
    static uint32_t told, last; if (g_sec >= told && g_nparked + g_nwoken != last) { told = g_sec + 10; last = g_nparked + g_nwoken; fprintf(stderr, "%s: %llu MB of textures and buffers that nothing uses are in files (%u); %u came back so far; %u of %u files have addresses", who, (unsigned long long)(g_parked >> 20), g_nparked, g_nwoken, g_onhand, g_nshelf); if (g_nmov) fprintf(stderr, " (%u to be drawn with, %u to be written, %u to be copied)", g_why[Drawn], g_why[Written], g_why[Copied]); fputc('\n', stderr); }
    return 1; }
/* after a frame was handed over, so nothing that is not yet handed over uses what leaves */
static void park(void) { uint32_t after; park_tick(&after, "d3d11");
    if (!g_parkon || g_nofile) return;
    pthread_mutex_lock(&g_parkm); id<MTLCommandBuffer> cb = nil; id<MTLBlitCommandEncoder> e = nil; uint64_t moved = 0; uint32_t look = MIN(g_nmov, 256);
    while (look-- && moved < PARK_FRAME) { if (g_parkat >= g_nmov) g_parkat = 0; obj *o = g_mov[g_parkat++]; if (o->shelf || !o->tex || g_sec - o->seen <= after) continue;
        uint64_t n = each_level(o, nil, 0, nil); if (!shelve(n, &o->shelf, &o->place)) { g_parkat--; break; }
        id<MTLBuffer> b = shelf_part(o->shelf, o->place, n); if (!b) { unshelve(o); break; }
        if (!cb) { woken(); cb = [g_q commandBuffer]; e = shelf_pass(cb); }
        at_work(o->shelf, cb); o->wcb = [cb retain]; each_level(o, e, 0, b); for (obj *v = o->views; v; v = v->views) { [v->tex release]; v->tex = nil; } [o->tex release]; o->tex = nil; moved += n; }
    shelf_done(e); [cb commit]; pthread_mutex_unlock(&g_parkm); }
