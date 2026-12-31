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
struct shelf { id<MTLBuffer> b; id<MTLCommandBuffer> last; /* the last job that read or wrote it */ uint32_t places, left; uint8_t taken[]; };
static struct shelf **g_shelf; static uint32_t g_nshelf; static _Atomic int g_making; static int g_nofile, g_parkon; static obj **g_mov; static uint32_t g_nmov, g_maxmov, g_parkat; static uint32_t g_sec; static pthread_mutex_t g_parkm = PTHREAD_MUTEX_INITIALIZER;
static id<MTLSharedEvent> g_wakeev; static _Atomic uint64_t g_wakeval; /* for the queues of Direct3D 12 */ static id<MTLCommandBuffer> g_wakecb; static id<MTLBlitCommandEncoder> g_wakee; static uint32_t g_nparked, g_nwoken; static uint64_t g_parked;

/* the bytes of a texture, and where each level of each slice lies */
static uint64_t each_level(obj *o, id<MTLBlitCommandEncoder> e, int back) { uint64_t at = (uint64_t)o->place * PLACE, from = at; 
    for (uint32_t a = 0; a < o->arr; a++) for (uint32_t m = o->skip; m < o->mips; m++) { uint32_t row, rows, d = o->dim == 3 ? mipd(o->d, m) : 1; pitch(o, m, &row, &rows);
        MTLSize s = MTLSizeMake(mipd(o->w, m), mipd(o->h, m), d); MTLOrigin z = MTLOriginMake(0, 0, 0); NSUInteger img = (NSUInteger)row * rows;
        if (e && back) [e copyFromBuffer:o->shelf->b sourceOffset:at sourceBytesPerRow:row sourceBytesPerImage:img sourceSize:s toTexture:o->tex destinationSlice:a destinationLevel:m - o->skip destinationOrigin:z];
        else if (e) [e copyFromTexture:o->tex sourceSlice:a sourceLevel:m - o->skip sourceOrigin:z sourceSize:s toBuffer:o->shelf->b destinationOffset:at destinationBytesPerRow:row destinationBytesPerImage:img];
        at += (img * d + 255) & ~255ull; }
    return at - from; }
/* A place is free as soon as the texture has left it: what the GPU writes there next is written by a later job of the same queue. The processor
   may only write where no job is at work, so `quiet` asks for a shelf without one. */
static int busy(struct shelf *s) { return s->last && s->last.status < MTLCommandBufferStatusCompleted; }
static void at_work(struct shelf *s, id<MTLCommandBuffer> c) { if (s->last != c) { [s->last release]; s->last = [c retain]; } }
static int find_place(uint64_t n, int quiet, struct shelf **shelf, uint32_t *place) { uint32_t need = (uint32_t)((n + PLACE - 1) / PLACE);
    for (uint32_t i = 0; i < g_nshelf; i++) { struct shelf *s = g_shelf[i]; if (s->left < need || (quiet && busy(s))) continue;
        for (uint32_t k = 0, run = 0; k < s->places; k++) if (s->taken[k]) run = 0; else if (++run == need) { *shelf = s; *place = k + 1 - need; memset(s->taken + *place, 1, need); s->left -= need; g_parked += n; g_nparked++; return 1; } }
    return 0; }
static void add_shelf(uint64_t n) { uint64_t size = (MAX(n, SHELF) + PLACE - 1) & ~(uint64_t)(PLACE - 1); void *p = w64_disk_memory(0, size); struct shelf *s = p ? calloc(1, sizeof *s + size / PLACE) : 0;   /* without the lock: 2 ms */
    if (s && !(s->b = [g_dev newBufferWithBytesNoCopy:p length:size options:MTLResourceStorageModeShared deallocator:^(void *q, NSUInteger l) { munmap(q, l); }])) { free(s); s = 0; munmap(p, size); }
    pthread_mutex_lock(&g_parkm); if (s) { s->places = s->left = (uint32_t)(size / PLACE); struct shelf **l = realloc(g_shelf, sizeof *l * (g_nshelf + 1)); if (!l) abort(); g_shelf = l; g_shelf[g_nshelf++] = s; }
    else if (!g_nofile++) fprintf(stderr, "d3d11: no file for textures: they stay in memory\n"); pthread_mutex_unlock(&g_parkm); }
/* 0: no room yet, a file is being made */
static int shelve(uint64_t n, struct shelf **shelf, uint32_t *place) { if (find_place(n, 0, shelf, place)) return 1; if (g_making) return 0; g_making = 1;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ @autoreleasepool { add_shelf(n); g_making = 0; } }); return 0; }
static void give_place(struct shelf *s, uint32_t place, uint64_t n) { uint32_t need = (uint32_t)((n + PLACE - 1) / PLACE); memset(s->taken + place, 0, need); s->left += need; g_parked -= n; g_nparked--;
    if (s->left == s->places) for (uint32_t i = 0; i < g_nshelf; i++) if (g_shelf[i] == s) { g_shelf[i] = g_shelf[--g_nshelf]; [s->b release]; [s->last release]; free(s); break; } }
static void unshelve(obj *o) { struct shelf *s = o->shelf; o->shelf = 0; give_place(s, o->place, each_level(o, nil, 0)); }

/* Called with the lock. What brings textures back is a job of its own, handed over before the one that draws with them. */
static void woken(void) { if (!g_wakecb) return; [g_wakee endEncoding]; [g_wakee release]; if (g_wakeev) [g_wakecb encodeSignalEvent:g_wakeev value:g_wakeval + 1]; [g_wakecb commit]; if (g_wakeev) g_wakeval++; [g_wakecb release]; g_wakee = nil; g_wakecb = nil; }
enum { Drawn, Written, Copied }; static uint32_t g_why[3];   /* what brought them back */
static void wake_locked(obj *r, int why) { r->seen = g_sec; if (!r->shelf) return;
    @autoreleasepool { r->tex = newtex(r, 0); if (!r->tex) { static int said; if (!said++) fprintf(stderr, "d3d11: no memory to bring a texture back\n"); return; }
        if (!g_wakecb) { g_wakecb = [[g_q commandBuffer] retain]; g_wakee = [[g_wakecb blitCommandEncoder] retain]; }
        at_work(r->shelf, g_wakecb); each_level(r, g_wakee, 1); unshelve(r); [r->wcb release]; r->wcb = nil; g_nwoken++; g_why[why]++;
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
static int can_move(obj *o) { return o->usage < 2 && o->bind & 8 && !(o->bind & ~0xa8u) && !(o->misc & ~5u) && o->samples == 1 && each_level(o, nil, 0) >= PARK_MIN; }
/* While memory is short a new texture starts in a file, without a copy in the graphics memory and another to fill that one from: a level that
   loads makes hundreds of them at once (Halo: Reach went from 1.2 to 3.2 GB for ten seconds). The first use brings it in. */
static int start_in_file(obj *o, const uint64_t *init) { if (!g_parkon || g_nofile || o->bind != 8 || !can_move(o)) return 0; uint64_t n = each_level(o, nil, 0);
    for (int again = 0;; again++) { pthread_mutex_lock(&g_parkm); int ok = find_place(n, 1, &o->shelf, &o->place); pthread_mutex_unlock(&g_parkm); if (ok) break; if (again > 1 || g_nofile) return 0; add_shelf(n); }
    if (!init) memset((uint8_t *)o->shelf->b.contents + (uint64_t)o->place * PLACE, 0, n);
    else for (uint32_t s = 0; s < o->arr * o->mips; s++) if (init[2 * s]) write_file(o, s, (void *)init[2 * s], (uint32_t)init[2 * s + 1], init[2 * s + 1] >> 32, 0);
    return 1; }
/* The processor may write a texture's place unless the job that moved it there is still to run. Other jobs of the shelf use other places. */
static int leaving(obj *o) { return o->wcb && o->wcb.status < MTLCommandBufferStatusCompleted; }
static int update_file(obj *o, uint32_t sub, const uint8_t *p, uint32_t rowp, uint32_t slp, const uint32_t *box) { if (o->kind != K_TEX || !o->moves) return 0;
    pthread_mutex_lock(&g_parkm); int in = o->shelf && !leaving(o); if (in) write_file(o, sub, p, rowp, slp, box); else wake_locked(o, Written); pthread_mutex_unlock(&g_parkm); return in; }
/* a copy from a staging texture, which the processor can read as soon as no job writes it. 0: the GPU has to copy */
static int copy_to_file(obj *d, uint32_t ds, uint32_t x, uint32_t y, uint32_t z, obj *s, uint32_t ss, const uint32_t *b) {
    if (d->kind != K_TEX || !d->moves || s->kind != K_TEX || s->usage != 3 || !s->stg || (s->wcb && s->wcb.status < MTLCommandBufferStatusCompleted)) return 0;
    uint32_t m = ss % s->mips, row, rows, all[6] = {0, 0, 0, mipd(s->w, m), mipd(s->h, m), s->dim == 3 ? mipd(s->d, m) : 1}; if (!b) b = all; fmtinfo f = fi(s->fmt, 0); pitch(s, m, &row, &rows); uint32_t line = s->stgpitch[m], to[6] = {x, y, z, x + b[3] - b[0], y + b[4] - b[1], z + b[5] - b[2]};
    pthread_mutex_lock(&g_parkm); int in = d->shelf && !leaving(d); if (in) write_file(d, ds, (uint8_t *)s->stg.contents + s->stgoff[ss] + (uint64_t)b[2] * line * rows + (uint64_t)(b[1] / f.blk) * line + b[0] / f.blk * f.bpp, line, line * rows, to); pthread_mutex_unlock(&g_parkm); return in; }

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
    static int mode = -1; static uint32_t wait = 10, looked; if (mode < 0) { const char *e = getenv("W64_PARK_TEXTURES"), *a = getenv("W64_PARK_AFTER"); mode = e ? atoi(e) != 0 : 2; if (a) wait = (uint32_t)atoi(a); }
    *after = wait; uint32_t real = (uint32_t)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000000); if (looked == real) return 0; looked = real; g_sec++;
    if (mode < 2) g_parkon = mode; else { uint64_t most = w64_memory_limit(); task_vm_info_data_t v = {0}; mach_msg_type_number_t n = TASK_VM_INFO_COUNT; g_parkon = most && !task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&v, &n) && v.phys_footprint > most / 2; if (!most) mode = 0; }
    static uint32_t told, last; if (g_sec >= told && g_nparked + g_nwoken != last) { told = g_sec + 10; last = g_nparked + g_nwoken; fprintf(stderr, "%s: %llu MB of textures that nothing uses are in files (%u); %u came back so far", who, (unsigned long long)(g_parked >> 20), g_nparked, g_nwoken); if (g_nmov) fprintf(stderr, " (%u to be drawn with, %u to be written, %u to be copied)", g_why[Drawn], g_why[Written], g_why[Copied]); fputc('\n', stderr); }
    return 1; }
/* after a frame was handed over, so nothing that is not yet handed over uses what leaves */
static void park(void) { uint32_t after; park_tick(&after, "d3d11");
    if (!g_parkon || g_nofile) return;
    pthread_mutex_lock(&g_parkm); id<MTLCommandBuffer> cb = nil; id<MTLBlitCommandEncoder> e = nil; uint64_t moved = 0; uint32_t look = MIN(g_nmov, 256);
    while (look-- && moved < PARK_FRAME) { if (g_parkat >= g_nmov) g_parkat = 0; obj *o = g_mov[g_parkat++]; if (o->shelf || !o->tex || g_sec - o->seen <= after) continue;
        uint64_t n = each_level(o, nil, 0); if (!shelve(n, &o->shelf, &o->place)) { g_parkat--; break; }
        if (!cb) { woken(); cb = [g_q commandBuffer]; e = [cb blitCommandEncoder]; }
        at_work(o->shelf, cb); o->wcb = [cb retain]; each_level(o, e, 0); for (obj *v = o->views; v; v = v->views) { [v->tex release]; v->tex = nil; } [o->tex release]; o->tex = nil; moved += n; }
    [e endEncoding]; [cb commit]; pthread_mutex_unlock(&g_parkm); }
