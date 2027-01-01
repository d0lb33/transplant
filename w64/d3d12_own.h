/* Shaders that fit any root signature (part of d3d12.h). tools/dx12_library.py finds every Direct3D 12 shader in the game's files and converts it once, with
   a root signature made from the shader's own list of what it uses: 8 bytes for each resource, in the order of that list (tools/dx12_own.py). Here the
   program's root arguments are put in that order. The library is one file, <sc>/dx12.own: an index sorted by the shader's hash, and Metal libraries packed
   in blocks. Only the index stays in memory, and a block is read when a pipeline asks for it: mapped, the 580 MB of Satisfactory's took a tenth of
   the addresses that an iPhone has. */
#include <compression.h>
#include "root_signature.h"
__asm__(".linker_option \"-lcompression\"");
/* where the 8 bytes of a place come from */
enum { OWN_SAME,     /* the root argument, and `add` further on: a table, a root CBV, the static samplers */
       OWN_WORDS,    /* root constants, `add` of them: a copy, and where it is */
       OWN_VIEW,     /* a root SRV or UAV where the shader reads a table: a descriptor made for it */
       OWN_TABLE };  /* a constant buffer in a table: its address, read from the descriptor when the table is set */
struct own12 { int n; struct { uint8_t from, param; uint16_t off; uint32_t add; } at[96]; };
typedef struct { char magic[8]; uint32_t version, os, n, blocks, start, pad; } own_head;
typedef struct { uint64_t key; char kind[4]; uint32_t block, off, lib, note, pad; } own_entry;
typedef struct { uint64_t at; uint32_t packed, size; } own_place;
_Static_assert(sizeof(own_head) == 32 && sizeof(own_entry) == 32 && sizeof(own_place) == 16, "tools/dx12_library.py");
static const uint8_t *g12ownf; static int g12ownfd = -1; static _Atomic uint32_t g12owned;
static const own_entry *own_index(void) { return (const own_entry *)(g12ownf + sizeof(own_head)); }
static int own_read(int fd, void *to, uint64_t n, uint64_t at) { for (uint64_t k = 0; k < n; ) { ssize_t r = pread(fd, (char *)to + k, n - k, at + k); if (r < 0 && errno == EINTR) continue; if (r <= 0) return 0; k += r; } return 1; }
static const own_head *own_file(void) {
    static dispatch_once_t once; dispatch_once(&once, ^{
        NSString *p = [g12sc stringByAppendingPathComponent:@"dx12.own"]; int fd = open(p.fileSystemRepresentation, O_RDONLY | O_CLOEXEC); if (fd < 0) return; struct stat st; own_head t = {0}; uint64_t n = fstat(fd, &st) ? 0 : st.st_size; void *m = 0;
        if (n >= sizeof t && own_read(fd, &t, sizeof t, 0) && t.start >= sizeof t && t.start <= n) { m = malloc(t.start); if (m && !own_read(fd, m, t.start, 0)) { free(m); m = 0; } } const own_head *h = m ? m : &t;
        uint64_t start = sizeof *h + (uint64_t)h->n * sizeof(own_entry) + (uint64_t)h->blocks * sizeof(own_place); int ok = m && !memcmp(h->magic, "D12OWN1", 8) && h->version == 1 && start == h->start && start <= n;
        const own_place *b = (void *)((char *)m + (ok ? start - h->blocks * sizeof *b : 0)); for (uint32_t i = 0; ok && i < h->blocks; i++) ok = b[i].at >= start && b[i].at <= n && b[i].packed <= n - b[i].at && b[i].size <= 64u << 20;
        if (!ok) { fprintf(stderr, "d3d12: the shaders of the game's files (dx12.own) are damaged or from another version\n"); free(m); close(fd); return; }
        g12ownfd = fd; g12ownf = m; fprintf(stderr, "d3d12: %u shaders from the game's files are ready for any root signature\n", h->n); });
    return (const own_head *)g12ownf; }
static NSData *own_unpack(uint32_t i) {
    const own_head *h = own_file(); if (i >= h->blocks) return nil;
    const own_place *b = (const own_place *)(g12ownf + h->start - h->blocks * sizeof *b) + i; uint8_t *out = malloc(b->size ? b->size : 1); if (!out) return nil;
    uint8_t *in = b->packed == b->size ? out : malloc(b->packed ? b->packed : 1); int ok = in && own_read(g12ownfd, in, b->packed, b->at); if (ok && in != out) ok = compression_decode_buffer(out, b->size, in, b->packed, 0, COMPRESSION_LZFSE) == b->size; if (in != out) free(in);
    if (!ok) { free(out); once12("a block of the game's shaders is damaged"); return nil; }
    return [NSData dataWithBytesNoCopy:out length:b->size freeWhenDone:YES]; }
static NSData *own_block(uint32_t i) {   /* the last few are kept, because shaders used together lie together */
    static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER; static struct { uint32_t i; NSData *d; } kept[8]; static int turn;
    NSData *d = nil; pthread_mutex_lock(&m); for (int k = 0; k < 8; k++) if (kept[k].d && kept[k].i == i) d = [[kept[k].d retain] autorelease]; pthread_mutex_unlock(&m); if (d) return d;
    if (!(d = own_unpack(i))) return nil; pthread_mutex_lock(&m); [kept[turn].d release]; kept[turn].d = [d retain]; kept[turn].i = i; turn = (turn + 1) % 8; pthread_mutex_unlock(&m); return d; }
/* A shader is missing, and the build prepared none of the game's. So it was made before the program could draw with Direct3D 12, and every picture will
   lack something. The player is told once, after a few of them (ios/TouchController.m), and tools/port_setup.py reads the line in the log. */
extern void daisy_needs_build(const char *title, const char *text) __attribute__((weak_import));
static void none_ready12(void) { static _Atomic int n; if (own_file() || ++n != 4) return;
    fprintf(stderr, "d3d12: this build has no Direct3D 12 shaders of the game. Build it again\n");
    if (daisy_needs_build) daisy_needs_build("This build is not ready for Direct3D 12", "It was made without the game\u2019s Direct3D 12 shaders, so parts of the picture will be missing. Build the game again in Transplant on your Mac. Until then, remove the launch option for Direct3D 12 or choose Direct3D 11 in the game."); }
/* the shader stage a root parameter is for: 0 is every stage */
static uint32_t own_stage(const char *k) { return *k == 'v' ? 1 : *k == 'p' ? 5 : *k == 'a' ? 6 : *k == 'm' ? 7 : 0; }
/* one resource of the shader in the program's root signature. 0: it is not there */
static int own_find(const rs_part *r, const t12 *rs, uint32_t stage, char c, uint32_t low, uint32_t space, uint32_t n, struct own12 *o) {
    static const char kinds[4] = {'t', 'u', 'b', 's'}; const uint8_t *b = r->data, *params = b + rs_word(b + 8); int to = o->n; uint32_t span = n == ~0u ? 1 : n;
    for (uint32_t i = 0; i < r->count && i < (uint32_t)rs->nrp; i++) {
        uint32_t type = rs_word(params + 12 * i), vis = rs_word(params + 12 * i + 4); const uint8_t *q = b + rs_word(params + 12 * i + 8); if (vis && stage && vis != stage) continue; o->at[to].param = i; o->at[to].off = rs->rp[i].off; o->at[to].add = 0;
        if (type) { if (n != 1 || (type == 1 ? 'b' : type == 2 ? 'b' : type == 3 ? 't' : 'u') != c || rs_word(q) != low || rs_word(q + 4) != space) continue; o->at[to].from = type == 1 ? OWN_WORDS : type == 2 ? OWN_SAME : OWN_VIEW; if (type == 1) o->at[to].add = rs_word(q + 8); o->n++; return 1; }
        uint32_t nr = rs_word(q), w = r->version == 1 ? 20 : 24, next = 0; const uint8_t *g = b + rs_word(q + 4);
        for (uint32_t j = 0; j < nr; j++, g += w) { uint32_t cnt = rs_word(g + 4), base = rs_word(g + 8), at = rs_word(g + w - 4); if (at == ~0u) at = next; next = at + cnt; uint32_t t = rs_word(g);
            if (t > 3 || kinds[t] != c || rs_word(g + 12) != space || low < base || (cnt != ~0u && (low - base >= cnt || span > cnt - (low - base)))) continue;
            o->at[to].from = c == 'b' && n == 1 ? OWN_TABLE : OWN_SAME; o->at[to].add = 24 * (at + low - base); o->n++; return 1; } }
    if (c == 's') { uint32_t w = r->version == 3 ? 56 : 52; const uint8_t *s = b + rs_word(b + 16); for (uint32_t i = 0; i < r->samplers; i++) { uint32_t have = 0; while (have < span && i + have < r->samplers) { const uint8_t *e = s + w * (i + have); uint32_t vis = rs_word(e + 48); if (rs_word(e + 40) != low + have || rs_word(e + 44) != space || (vis && stage && vis != stage)) break; have++; }
        if (have == span) { o->at[to].from = OWN_SAME; o->at[to].param = 255; o->at[to].off = rs->sampoff; o->at[to].add = 24 * i; o->n++; return 1; } } }
    return 0; }
/* list: [class, register, space, how many], and the stage where two became one shader (tools/geometry.py) */
static struct own12 *own_map(NSArray *list, const char *k, const t12 *rs) {
    rs_part r; if (![list isKindOfClass:NSArray.class] || list.count > 96 || !rs_parse(rs->blob, rs->blobn, &r)) return 0; struct own12 *o = calloc(1, sizeof *o);
    for (NSArray *x in list) if (![x isKindOfClass:NSArray.class] || x.count < 4 || !own_find(&r, rs, x.count > 4 ? [x[4] unsignedIntValue] : own_stage(k), [x[0] characterAtIndex:0], [x[1] unsignedIntValue], [x[2] unsignedIntValue], [x[3] unsignedIntValue], o)) { once12("a shader of the game's files asks for more than the root signature has"); free(o); return 0; }
    return o; }
static NSDictionary *own_load(const char *k, uint64_t key, const t12 *rs, id<MTLFunction> *fn, struct own12 **map) { @autoreleasepool {
    const own_head *h = own_file(); if (!h) return nil; const own_entry *e = own_index(); uint32_t lo = 0, hi = h->n; while (lo < hi) { uint32_t m = lo + (hi - lo) / 2; if (e[m].key < key) lo = m + 1; else hi = m; } while (lo < h->n && e[lo].key == key && strncmp(e[lo].kind, k, 4)) lo++;
    if (lo == h->n || e[lo].key != key) return nil; e += lo; NSData *d = own_block(e->block); if (!d || (uint64_t)e->off + e->lib + e->note > d.length) return nil;
    NSError *error = nil; NSDictionary *info = [NSJSONSerialization JSONObjectWithData:[d subdataWithRange:NSMakeRange(e->off + e->lib, e->note)] options:0 error:&error]; if (![info isKindOfClass:NSDictionary.class]) return nil; struct own12 *o = own_map(info[@"own"], k, rs); if (!o) return nil;
    dispatch_data_t code = dispatch_data_create((const char *)d.bytes + e->off, e->lib, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT); id<MTLLibrary> lib = [g_dev newLibraryWithData:code error:&error]; dispatch_release(code); NSString *entry = info[@"EntryPoint"];
    id<MTLFunction> f = [entry isKindOfClass:NSString.class] ? [lib newFunctionWithName:entry] : nil; [lib release]; if (!f) { static _Atomic int said; if (said++ < 20) fprintf(stderr, "d3d12: cannot load %s_%016llx of the game's files: %s\n", k, key, error.localizedDescription.UTF8String ?: "no entry point"); free(o); return nil; }
    g12owned++; *fn = f; *map = o; return [info retain]; } }
/* A dispatch cannot be left out, and the program makes many of its compute shaders only when it needs them: one after another, 130 ms each
   on an iPad. So all in the game's files are made on two other threads from its first pipeline on, only for Metal to keep, as d3d11_kernels.h
   does for Direct3D 11. Not those of an engine that has many thousands: that takes longer than it helps. */
enum { OWN_KERNELS = 3000 };
static void own_kernels(void) {
    static dispatch_once_t once; dispatch_once(&once, ^{
        const own_head *h = own_file(); if (!h) return; const own_entry *e = own_index(); uint32_t n = 0, *todo = malloc(4ull * h->n + 4); if (!todo) return;
        for (uint32_t i = 0; i < h->n; i++) if (!strncmp(e[i].kind, "cs", 4)) todo[n++] = i;
        if (!n || n > OWN_KERNELS) { free(todo); return; }
        qsort_b(todo, n, 4, ^(const void *a, const void *b) { const own_entry *x = e + *(uint32_t *)a, *y = e + *(uint32_t *)b; return x->block != y->block ? x->block < y->block ? -1 : 1 : x->off < y->off ? -1 : x->off > y->off; });
        double t0 = CACurrentMediaTime(); static _Atomic uint32_t next, made; dispatch_group_t grp = dispatch_group_create(); dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
        for (int w = 0; w < 2; w++) dispatch_group_async(grp, q, ^{ uint32_t have = ~0u; NSData *d = nil;      /* few and of low priority: the program loads at the same time */
            for (uint32_t i; (i = next++) < n;) @autoreleasepool { const own_entry *x = e + todo[i];
                if (x->block != have) { [d release]; d = [own_unpack(have = x->block) retain]; } if (!d || (uint64_t)x->off + x->lib + x->note > d.length) continue;
                NSDictionary *info = [NSJSONSerialization JSONObjectWithData:[d subdataWithRange:NSMakeRange(x->off + x->lib, x->note)] options:0 error:nil]; NSString *name = [info isKindOfClass:NSDictionary.class] ? info[@"EntryPoint"] : nil; if (![name isKindOfClass:NSString.class]) continue;
                dispatch_data_t code = dispatch_data_create((const char *)d.bytes + x->off, x->lib, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT); id<MTLLibrary> lib = [g_dev newLibraryWithData:code error:nil]; dispatch_release(code);
                id<MTLFunction> f = [lib newFunctionWithName:name]; id p = f ? [g_dev newComputePipelineStateWithFunction:f error:nil] : nil; made += p != nil; [p release]; [f release]; [lib release]; }
            [d release]; });
        dispatch_group_notify(grp, q, ^{ fprintf(stderr, "d3d12: %u of %u compute shaders ready after %.1f s\n", (uint32_t)made, n, CACurrentMediaTime() - t0); free(todo); });
        dispatch_release(grp); }); }
/* a vertex and a geometry shader of the game's files as one, for any vertex layout */
static NSDictionary *own_pair(uint64_t h, const t12 *rs, id<MTLFunction> *fn, struct own12 **map) { NSDictionary *info = load12([g12sc stringByAppendingFormat:@"/own_%016llx", h], fn); if (!info) return nil; if ((*map = own_map(info[@"own"], "v", rs))) return info; [*fn release]; *fn = nil; return nil; }
/* memory of the list for what a root argument has to point at. It goes when the list is reset, some frames later */
static uint8_t *own_room(lst *L, uint32_t n, uint64_t *va) { n = (n + 255) & ~255u; if (!L->room || L->roomat + n > L->room.length) { full_room12(L); if (!(L->room = spare_take(64 << 10))) { L->room = [g_dev newBufferWithLength:64 << 10 options:MTLResourceStorageModeShared]; if (!L->room) return 0; resident(L->room, 1); } } uint32_t at = L->roomat; L->roomat += n; *va = L->room.gpuAddress + at; return (uint8_t *)L->room.contents + at; }
/* the program's root arguments in the order of a shader's own list */
static uint32_t own_bytes(lst *L, int k, const struct own12 *o, uint64_t *out) {
    for (int i = 0; i < o->n; i++) { const uint8_t *from = L->root[k] + o->at[i].off; uint64_t v = 0, w = 0, off = 0; if (o->at[i].off + 8 > (int)sizeof L->root[k] && o->at[i].from != OWN_WORDS) { out[i] = 0; continue; }
        if (o->at[i].from == OWN_WORDS) { uint32_t n = 4 * o->at[i].add; if (o->at[i].off + n <= sizeof L->root[k]) { uint8_t *p = own_room(L, n, &v); if (p) memcpy(p, from, n); } }
        else { memcpy(&v, from, 8); if (v && o->at[i].from == OWN_SAME) v += o->at[i].add;
            else if (v && o->at[i].from == OWN_VIEW) { id<MTLBuffer> b = vafind(v, &off); uint64_t *p = (uint64_t *)own_room(L, 24, &w); if (p) { p[0] = v; p[1] = 0; p[2] = b ? b.length - off > 0xffffffff ? 0xffffffff : b.length - off : 0; } v = w; }
            else if (v && L->hp[0]) { id<MTLBuffer> h = L->hp[0]->buf; uint64_t at = v + o->at[i].add - h.gpuAddress; v = at + 24 <= h.length ? *(uint64_t *)((char *)h.contents + at) : 0; } }
        out[i] = v; }
    return 8 * o->n; }
enum { OWN_VS, OWN_PS, OWN_AS };   /* pso12.own: the vertex, mesh or compute shader, and the two that can come with one */
/* what stage s is given at buffer 2 */
static const void *own_root(t12 *l, int k, int s, uint64_t *room, uint32_t *n) { lst *L = l->L; const struct own12 *o = L->pso->P->own[s]; if (!o) { *n = L->rs[k]->rsize; return L->root[k]; } *n = own_bytes(L, k, o, room); return room; }
static int own_any(const struct pso12 *p) { return p->own[0] || p->own[1] || p->own[2]; }
/* pipelines differ in where they look: what is bound for the one before does not hold for the next */
static void own_turn(lst *L, int k) { struct pso12 *p = L->pso->P, *now = own_any(p) ? p : 0; if (L->owner[k] != now) { L->owner[k] = now; L->rdirty[k] = 1; } }
/* the root arguments that an indirect command changes, at their places for this stage. 0: some have no place that a command can fill */
static int own_indirect(const struct own12 *o, uint32_t param, uint32_t at, uint32_t n, uint32_t *pt, uint32_t *np) { for (int i = 0; i < o->n; i++) if (o->at[i].param == param) { if (o->at[i].from != OWN_SAME || o->at[i].add || n != 2 || *np >= 32) return 0; pt[3 * *np] = at; pt[3 * *np + 1] = 2 * i; pt[3 * (*np)++ + 2] = 2; } return 1; }
