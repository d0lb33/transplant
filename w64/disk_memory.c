/* iOS ends an app whose own memory passes a limit, and has no swap space for it. Memory that belongs to a file does not count: the system
   can write it out when it needs the room, and reads it back when it is touched. So a program's large blocks, and the images of its
   modules, are private temporary files here. Halo: Reach fills 1.1 GB of one 2 GB block. While there is room nothing is written, and it
   is as fast as other memory. The file has no name, so it is gone when the block is, also after a crash. Its space on the disk is
   reserved first: a full disk must not take pages away from a program that runs. W64_DISK_MEMORY=0 turns this off. */
#include "disk_memory.h"
#include <errno.h>
#include <fcntl.h>
#include <malloc/malloc.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/mount.h>
#include <sys/resource.h>
#include <unistd.h>

#define SPARE (2ull << 30)   /* what has to stay free on the disk */

static uint64_t whole(uint64_t n) { uint64_t p = (uint64_t)getpagesize() - 1; return (n + p) & ~p; }

static int g_off(void) { static int on = -1; if (on < 0) { const char *e = getenv("W64_DISK_MEMORY"); on = !e || atoi(e); } return !on; }
/* a private file of n bytes that has its space on the disk, mapped; -1 in *keep: the mapping keeps it */
static void *file_memory(void *at, uint64_t n, int prot, int *keep) {
    char path[1024], dir[900]; const char *t = getenv("TMPDIR"); if (!t || !*t) t = confstr(_CS_DARWIN_USER_TEMP_DIR, dir, sizeof dir) ? dir : "/tmp";
    struct statfs fs; void *m = MAP_FAILED; int fd = -1;
    if (!statfs(t, &fs) && (uint64_t)fs.f_bavail * fs.f_bsize > n + SPARE && snprintf(path, sizeof path, "%s/transplant.XXXXXX", t) < (int)sizeof path && (fd = mkstemp(path)) >= 0) {
        unlink(path);
        fstore_t room = {F_ALLOCATEALL, F_PEOFPOSMODE, 0, (off_t)n, 0};
        if (!fcntl(fd, F_PREALLOCATE, &room) && !ftruncate(fd, (off_t)n)) m = mmap(at, n, prot, MAP_SHARED | (at ? MAP_FIXED : 0), fd, 0);
        if (keep && m != MAP_FAILED) { fcntl(fd, F_SETFD, FD_CLOEXEC); *keep = fd; } else close(fd);
    }
    static _Atomic int said; if (m == MAP_FAILED && !said++) fprintf(stderr, "w64: %llu MB stay in ordinary memory: no temporary file for them\n", (unsigned long long)(n >> 20));
    return m == MAP_FAILED ? 0 : m; }

void *w64_disk_memory(void *at, uint64_t n) {
    if (g_off() || !n || n > 1ull << 40) return 0;
    int keep = errno; void *m = file_memory(at, whole(n), PROT_READ | PROT_WRITE, 0); errno = keep; return m; }

/* Unreal's allocator takes its memory in pieces of 64 KB: Satisfactory holds 2.4 GB in 40,000 of them. A file for each is too many, so
   they are cut from files of 64 MB. What was given back is zeroed when it is taken again, and a file that is all free is let go. */
#define CUT 65536ull
#define CUTS 1024
struct cutter { uint8_t *p; int fd, left, from; uint64_t used[CUTS / 64], old[CUTS / 64]; };
static struct cutter *g_cut[1024]; static int g_ncut, g_last, g_wait; static pthread_mutex_t g_cutmu = PTHREAD_MUTEX_INITIALIZER;
static int bit(const uint64_t *b, int i) { return b[i >> 6] >> (i & 63) & 1; }
static int cut(struct cutter *c, int k) {   /* k free places in a row, or -1; from: nothing below is free */
    if (c->left < k) return -1;
    while (c->from < CUTS && bit(c->used, c->from)) c->from++;
    for (int i = c->from, n = 0; i < CUTS; i++) { if (!(i & 63) && !n && c->used[i >> 6] == ~0ull) { i += 63; continue; } if (bit(c->used, i)) n = 0; else if (++n == k) return i - k + 1; }
    return -1; }
void *w64_pages_take(uint64_t n) {
    if (g_off() || !n || n >= W64_BIG) return 0;
    int k = (int)((n + CUT - 1) / CUT), at = -1, keep = errno; struct cutter *c = 0; uint8_t *p = 0; pthread_mutex_lock(&g_cutmu);
    for (int i = 0; i < g_ncut && at < 0; i++) { int j = (g_last + i) % g_ncut; c = g_cut[j]; if ((at = cut(c, k)) >= 0) g_last = j; }
    if (at < 0 && g_wait) g_wait--;      /* the disk was full a moment ago */
    else if (at < 0 && !g_ncut && ({ struct rlimit l; if (!getrlimit(RLIMIT_NOFILE, &l) && l.rlim_cur < 1024) { l.rlim_cur = l.rlim_max < 1024 ? l.rlim_max : 1024; setrlimit(RLIMIT_NOFILE, &l); } 0; })) ;   /* iOS lets an app open 256 files, and these stay open */
    else if (at < 0 && g_ncut < 1024 && (c = calloc(1, sizeof *c))) {
        uint64_t size = CUT * CUTS; uint8_t *room = mmap((void *)0x20000000000ull, size + CUT, PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0);   /* files are mapped on 16 KB, programs want 64 */
        uint8_t *q = room == MAP_FAILED ? 0 : (uint8_t *)(((uint64_t)room + CUT - 1) & ~(CUT - 1));
        if (q && file_memory(q, size, PROT_NONE, &c->fd)) { if (q > room) munmap(room, (size_t)(q - room)); if (room + CUT > q) munmap(q + size, (size_t)(room + CUT - q)); c->p = q; c->left = CUTS; g_last = g_ncut; g_cut[g_ncut++] = c; at = 0; }
        else { if (q) munmap(room, size + CUT); free(c); g_wait = 4096; }
    }
    uint64_t dirty[W64_BIG / CUT / 64 + 1] = {0};
    if (at >= 0 && !mprotect(c->p + at * CUT, k * CUT, PROT_READ | PROT_WRITE)) {
        p = c->p + at * CUT; for (int i = at; i < at + k; i++) { if (bit(c->old, i)) dirty[(i - at) >> 6] |= 1ull << ((i - at) & 63); c->used[i >> 6] |= 1ull << (i & 63); c->old[i >> 6] |= 1ull << (i & 63); } c->left -= k; }
    pthread_mutex_unlock(&g_cutmu); if (p) for (int i = 0; i < k; i++) if (bit(dirty, i)) memset(p + i * CUT, 0, CUT);   /* it is this thread's alone now */
    errno = keep; return p; }
int w64_pages_give(void *a, uint64_t n) {
    uint8_t *p = a; int yes = 0, keep = errno; pthread_mutex_lock(&g_cutmu);
    for (int j = 0; j < g_ncut && !yes; j++) { struct cutter *c = g_cut[j]; if (p < c->p || p >= c->p + CUT * CUTS) continue;
        int at = (int)((uint64_t)(p - c->p) / CUT), k = (int)((n + CUT - 1) / CUT); yes = 1;
        if (mmap(p, k * CUT, PROT_NONE, MAP_SHARED | MAP_FIXED, c->fd, (off_t)(at * CUT)) == MAP_FAILED) break;   /* then it stays taken */
        for (int i = at; i < at + k; i++) c->used[i >> 6] &= ~(1ull << (i & 63)); c->left += k; if (at < c->from) c->from = at;
        if (c->left == CUTS && g_ncut > 1) { munmap(c->p, CUT * CUTS); close(c->fd); free(c); g_cut[j] = g_cut[--g_ncut]; g_last = 0; } }
    pthread_mutex_unlock(&g_cutmu); errno = keep; return yes; }

/* A zone of the system's allocator, so that every free, realloc and malloc_size finds these blocks. */
static struct { uint8_t *p; uint64_t n; } g_big[512]; static int g_top; static pthread_mutex_t g_mu = PTHREAD_MUTEX_INITIALIZER; static _Atomic uint64_t g_low = ~0ull, g_high;
static size_t z_size(malloc_zone_t *z, const void *p) {
    if ((uint64_t)p < g_low || (uint64_t)p >= g_high) return 0;
    size_t n = 0; pthread_mutex_lock(&g_mu); for (int i = 0; i < g_top && !n; i++) if (g_big[i].p == p) n = g_big[i].n; pthread_mutex_unlock(&g_mu); return n; }
static void z_free(malloc_zone_t *z, void *p) {
    if (!p) return;
    uint64_t n = 0; pthread_mutex_lock(&g_mu); for (int i = 0; i < g_top; i++) if (g_big[i].p == p) { n = g_big[i].n; g_big[i] = g_big[--g_top]; break; } pthread_mutex_unlock(&g_mu);
    if (n) munmap(p, n); else free(p); }
static void *z_malloc(malloc_zone_t *z, size_t n) { return calloc(1, n ? n : 1); }
static void *z_calloc(malloc_zone_t *z, size_t a, size_t b) { return calloc(a, b); }
static void *z_valloc(malloc_zone_t *z, size_t n) { return valloc(n); }
static void *z_realloc(malloc_zone_t *z, void *p, size_t n) {
    uint64_t old = z_size(z, p); if (!old) return realloc(p, n);
    if (whole(n) == old) return p;
    void *q = w64_alloc(n, 0); if (!q) return 0; memcpy(q, p, n < old ? n : old); z_free(z, p); return q; }
static void z_destroy(malloc_zone_t *z) {}
static kern_return_t i_each(task_t t, void *c, unsigned k, vm_address_t z, memory_reader_t r, vm_range_recorder_t f) { return KERN_SUCCESS; }
static size_t i_good(malloc_zone_t *z, size_t n) { return whole(n); }
static boolean_t i_check(malloc_zone_t *z) { return 1; }
static void i_print(malloc_zone_t *z, boolean_t v) {}
static void i_log(malloc_zone_t *z, void *p) {}
static void i_lock(malloc_zone_t *z) { pthread_mutex_lock(&g_mu); }
static void i_unlock(malloc_zone_t *z) { pthread_mutex_unlock(&g_mu); }
static void i_stats(malloc_zone_t *z, malloc_statistics_t *s) { memset(s, 0, sizeof *s); for (int i = 0; i < g_top; i++) s->blocks_in_use++, s->size_in_use += g_big[i].n; s->max_size_in_use = s->size_allocated = s->size_in_use; }
static boolean_t i_locked(malloc_zone_t *z) { if (pthread_mutex_trylock(&g_mu)) return 1; pthread_mutex_unlock(&g_mu); return 0; }
static struct malloc_introspection_t g_look = {.enumerator = i_each, .good_size = i_good, .check = i_check, .print = i_print, .log = i_log, .force_lock = i_lock, .force_unlock = i_unlock, .statistics = i_stats, .zone_locked = i_locked};
static malloc_zone_t g_zone = {.size = z_size, .malloc = z_malloc, .calloc = z_calloc, .valloc = z_valloc, .free = z_free, .realloc = z_realloc, .destroy = z_destroy, .zone_name = "Transplant large blocks", .introspect = &g_look, .version = 4};
static void add(void) { malloc_zone_register(&g_zone); }

void w64_disk_use(uint64_t *all, uint64_t *left, uint64_t *big) {   /* what the files above take of the addresses, and how much of it is free */
    uint64_t f = 0, b = 0; pthread_mutex_lock(&g_cutmu); *all = CUT * CUTS * (uint64_t)g_ncut; for (int i = 0; i < g_ncut; i++) f += CUT * (uint64_t)g_cut[i]->left; pthread_mutex_unlock(&g_cutmu);
    pthread_mutex_lock(&g_mu); for (int i = 0; i < g_top; i++) b += g_big[i].n; pthread_mutex_unlock(&g_mu); *left = f; *big = b; }
void *w64_disk_alloc(uint64_t n) {
    static pthread_once_t once = PTHREAD_ONCE_INIT; pthread_once(&once, add);
    uint8_t *p = w64_disk_memory(0, n); if (!p) return 0; n = whole(n);
    pthread_mutex_lock(&g_mu); int ok = g_top < 512; if (ok) { if ((uint64_t)p < g_low) g_low = (uint64_t)p; if ((uint64_t)p + n > g_high) g_high = (uint64_t)p + n; g_big[g_top].p = p; g_big[g_top++].n = n; } pthread_mutex_unlock(&g_mu);
    if (!ok) { munmap(p, n); return 0; } return p; }
