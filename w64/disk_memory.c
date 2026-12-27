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
#include <unistd.h>

#define SPARE (2ull << 30)   /* what has to stay free on the disk */

static uint64_t whole(uint64_t n) { uint64_t p = (uint64_t)getpagesize() - 1; return (n + p) & ~p; }

void *w64_disk_memory(void *at, uint64_t n) {
    static int on = -1; if (on < 0) { const char *e = getenv("W64_DISK_MEMORY"); on = !e || atoi(e); }
    if (!on || !n || n > 1ull << 40) return 0;
    int keep = errno; n = whole(n);
    char path[1024], dir[900]; const char *t = getenv("TMPDIR"); if (!t || !*t) t = confstr(_CS_DARWIN_USER_TEMP_DIR, dir, sizeof dir) ? dir : "/tmp";
    struct statfs fs; void *m = MAP_FAILED; int fd = -1;
    if (!statfs(t, &fs) && (uint64_t)fs.f_bavail * fs.f_bsize > n + SPARE && snprintf(path, sizeof path, "%s/transplant.XXXXXX", t) < (int)sizeof path && (fd = mkstemp(path)) >= 0) {
        unlink(path);
        fstore_t room = {F_ALLOCATEALL, F_PEOFPOSMODE, 0, (off_t)n, 0};
        if (!fcntl(fd, F_PREALLOCATE, &room) && !ftruncate(fd, (off_t)n)) m = mmap(at, n, PROT_READ | PROT_WRITE, MAP_SHARED | (at ? MAP_FIXED : 0), fd, 0);
        close(fd);   /* the mapping keeps it */
    }
    errno = keep;
    static _Atomic int said; if (m == MAP_FAILED && !said++) fprintf(stderr, "w64: %llu MB stay in ordinary memory: no temporary file for them\n", (unsigned long long)(n >> 20));
    return m == MAP_FAILED ? 0 : m;
}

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

void *w64_disk_alloc(uint64_t n) {
    static pthread_once_t once = PTHREAD_ONCE_INIT; pthread_once(&once, add);
    uint8_t *p = w64_disk_memory(0, n); if (!p) return 0; n = whole(n);
    pthread_mutex_lock(&g_mu); int ok = g_top < 512; if (ok) { if ((uint64_t)p < g_low) g_low = (uint64_t)p; if ((uint64_t)p + n > g_high) g_high = (uint64_t)p + n; g_big[g_top].p = p; g_big[g_top++].n = n; } pthread_mutex_unlock(&g_mu);
    if (!ok) { munmap(p, n); return 0; } return p; }
