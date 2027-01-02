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
#include <time.h>
#include <unistd.h>

/* What was given back of the program's reservations. The one thread that changes it holds the lock of k32.c's list; others only read. */
static struct { _Atomic uint64_t from, to; } g_lent[64]; static _Atomic int g_nlent;
int w64_lend(uint64_t from, uint64_t to) {
    int i = 0, n = g_nlent, spare = -1; for (; i < n && g_lent[i].to != to; i++) if (!g_lent[i].to && spare < 0) spare = i;
    if (i < n) { if (from < to) g_lent[i].from = from; else { g_lent[i].from = ~0ull; g_lent[i].to = 0; } return 1; }
    if (from >= to) return 1;
    if ((i = spare) < 0) { if (n == 64) return 0; i = n; }
    g_lent[i].from = ~0ull; g_lent[i].to = to; g_lent[i].from = from; if (i == n) g_nlent = n + 1; return 1; }
uint64_t w64_lent(const void *p, uint64_t n) {
    uint64_t a = (uint64_t)p; for (int i = 0, k = g_nlent; i < k; i++) { uint64_t to = g_lent[i].to; if (a < to && a + n > g_lent[i].from) return to; } return 0; }
static struct { uint64_t a, e; int wide; } g_gap[48]; static _Atomic int g_ngap;   /* before the program runs */
void w64_gap_add(uint64_t a, uint64_t e) { int i = g_ngap; if (i == 48) return; g_gap[i].a = a; g_gap[i].e = e; g_gap[i].wide = ((a + (32 << 20) - 1) & ~((32ull << 20) - 1)) + (32 << 20) <= e; g_ngap = i + 1; }
int w64_gap(int i, uint64_t *a, uint64_t *e) { if (i >= g_ngap) return 0; *a = g_gap[i].a; *e = g_gap[i].e; return 1; }
void *w64_gap_take(uint64_t n, int prot, int tag, int all) {
    for (int wide = 0; wide <= all; wide++) for (int i = 0, k = g_ngap; i < k; i++) {
        if (g_gap[i].wide != wide || g_gap[i].e - g_gap[i].a < n) continue;
        uint8_t *p = mmap((void *)g_gap[i].a, n, prot, MAP_ANON | MAP_PRIVATE, tag, 0); if (p == MAP_FAILED) continue;   /* the first that is free from there on */
        if ((uint64_t)p >= g_gap[i].a && (uint64_t)p + n <= g_gap[i].e && !w64_lent(p, n)) return p;
        munmap(p, n); }
    return 0; }
uint64_t w64_addresses_end;
void *w64_map(uint64_t hint, uint64_t n, int tag) {
#ifdef W64_TEST_LIST
    extern uint64_t w64_nomap; if (w64_nomap && n >= w64_nomap) { errno = ENOMEM; return MAP_FAILED; }
#endif
    void *in; if (g_ngap && n >= 1 << 20 && n < W64_GAP_MOST && (in = w64_gap_take(n, PROT_NONE, tag, 0))) return in;
    if (w64_addresses_end && hint >= w64_addresses_end) hint = 0;
    int low = 0;   /* the system looks upward from the hint, then from the lowest address: each part that was given back is stepped over */
    for (int i = 2 * g_nlent + 3; i; i--) {
        void *p = mmap((void *)hint, n, PROT_NONE, MAP_ANON | MAP_PRIVATE, tag, 0);
        if (p == MAP_FAILED) { if (!hint || low++) return p; hint = 0; continue; }
        if (w64_addresses_end && (uint64_t)p >= w64_addresses_end) { munmap(p, n); if (!hint || low++) break; hint = 0; continue; }
        uint64_t past = w64_lent(p, n); if (!past) return p;
        munmap(p, n); hint = past; }
    static _Atomic int said; if (!said++) fprintf(stderr, "vm: no room for %llu KB outside of what was given back\n", (unsigned long long)n >> 10);
    errno = ENOMEM; return MAP_FAILED; }

#define SPARE (2ull << 30)   /* what has to stay free on the disk */

/* The piece that is kept aside, in units of 64 KB. All of it stays mapped, so nothing else can get in between. */
#define UNITS 8192   /* 512 MB */
static _Atomic uint64_t g_spare, g_spareend; static uint8_t g_spared[UNITS]; static int g_spareused; static pthread_mutex_t g_sparemu = PTHREAD_MUTEX_INITIALIZER;
uint64_t w64_spare_keep(uint64_t n) {
    n &= ~0xffffull; if (n > UNITS * 65536ull) n = UNITS * 65536ull; if (!n || g_spare) return 0;
    uint8_t *m = w64_map(0x20000000000ull, n + 65536, -1); if (m == MAP_FAILED) return 0;
    uint8_t *p = (uint8_t *)(((uint64_t)m + 65535) & ~65535ull); if (p > m) munmap(m, (size_t)(p - m)); if (m + 65536 > p) munmap(p + n, (size_t)(m + 65536 - p));
    pthread_mutex_lock(&g_sparemu); g_spareend = (uint64_t)p + n; g_spare = (uint64_t)p; pthread_mutex_unlock(&g_sparemu); return n; }
int w64_spare_in(const void *p) { uint64_t a = g_spare; return a && (uint64_t)p >= a && (uint64_t)p < g_spareend; }
void *w64_spare_take(uint64_t n) {
    uint64_t k = (n + 65535) >> 16, all, run = 0; void *p = 0; if (!n || n > UNITS * 65536ull) return 0;
    pthread_mutex_lock(&g_sparemu); all = g_spare ? (g_spareend - g_spare) >> 16 : 0;
    for (uint64_t i = 0; i < all && !p; i++) { run = g_spared[i] ? 0 : run + 1; if (run == k) { i -= k - 1; memset(g_spared + i, 1, k); g_spareused += (int)k; p = (void *)(g_spare + (i << 16)); } }
    pthread_mutex_unlock(&g_sparemu);
    static _Atomic int said; if (p && said++ < 8) fprintf(stderr, "vm: %llu KB are in what was kept aside: there is no other room\n", (unsigned long long)n >> 10);
    return p; }
int w64_unmap(void *p, uint64_t n) {
    if (!w64_spare_in(p)) return munmap(p, n);
    uint64_t k = (n + 65535) >> 16; if (mmap(p, k << 16, PROT_NONE, MAP_ANON | MAP_PRIVATE | MAP_FIXED, -1, 0) == MAP_FAILED) return -1;   /* then it stays taken */
    pthread_mutex_lock(&g_sparemu); memset(g_spared + (((uint64_t)p - g_spare) >> 16), 0, k); g_spareused -= (int)k; pthread_mutex_unlock(&g_sparemu); return 0; }
static uint64_t g_sparelost, g_sparewhen;   /* what the system got of its end, and when it did last */
int w64_spare_lend(uint64_t n) {
    uint64_t k = ((n + 65535) >> 16) + 32, all, i; int yes = 0;   /* 2 MB more: the system has boundaries of its own */
    pthread_mutex_lock(&g_sparemu); all = g_spare ? (g_spareend - g_spare) >> 16 : 0; for (i = all; i && !g_spared[i - 1]; i--) ;
    if (all - i < k && all - i >= k - 32) k = all - i;
    if (k && all - i >= k) { g_spareend -= k << 16; g_sparelost += k << 16; g_sparewhen = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); munmap((void *)(uint64_t)g_spareend, k << 16); if (g_spareend == g_spare) g_spare = 0; yes = 1; }
    pthread_mutex_unlock(&g_sparemu); return yes; }
uint64_t w64_spare_back(uint32_t s) {   /* all of it at once, or it waits for the next time */
    pthread_mutex_lock(&g_sparemu); uint64_t at = g_spareend, n = g_spare && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - g_sparewhen >= s * 1000000000ull ? g_sparelost : 0;
    if (n) { void *p = mmap((void *)at, n, PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0); if (p == (void *)at) { g_spareend += n; g_sparelost = 0; } else { if (p != MAP_FAILED) munmap(p, n); n = 0; } }
    pthread_mutex_unlock(&g_sparemu); return n; }
uint64_t w64_spare_drop(void) {
    pthread_mutex_lock(&g_sparemu); uint64_t a = g_spare, n = a && !g_spareused ? g_spareend - a : 0; if (n) { g_spare = 0; munmap((void *)a, n); } pthread_mutex_unlock(&g_sparemu); return n; }

#ifdef W64_TEST_LIST
uint64_t w64_nomap;   /* the system has no room for so many bytes; 0: it has */
uint64_t w64_spare_size(void) { return g_spare ? g_spareend - g_spare : 0; }
#endif
static uint64_t whole(uint64_t n) { uint64_t p = (uint64_t)getpagesize() - 1; return (n + p) & ~p; }

static int g_off(void) { static int on = -1; if (on < 0) { const char *e = getenv("W64_DISK_MEMORY"); on = !e || atoi(e); } return !on; }
/* a private file of n bytes that has its space on the disk, or -1 */
static int file_of(uint64_t n) {
    char path[1024], dir[900]; const char *t = getenv("TMPDIR"); if (!t || !*t) t = confstr(_CS_DARWIN_USER_TEMP_DIR, dir, sizeof dir) ? dir : "/tmp";
    struct statfs fs; int fd = -1;
    if (!statfs(t, &fs) && (uint64_t)fs.f_bavail * fs.f_bsize > n + SPARE && snprintf(path, sizeof path, "%s/transplant.XXXXXX", t) < (int)sizeof path && (fd = mkstemp(path)) >= 0) {
        unlink(path);
        fstore_t room = {F_ALLOCATEALL, F_PEOFPOSMODE, 0, (off_t)n, 0};
        if (fcntl(fd, F_PREALLOCATE, &room) || ftruncate(fd, (off_t)n)) { close(fd); fd = -1; } else fcntl(fd, F_SETFD, FD_CLOEXEC);
    }
    static _Atomic int said; if (fd < 0 && !said++) fprintf(stderr, "w64: %llu MB stay in ordinary memory: no temporary file for them\n", (unsigned long long)(n >> 20));
    return fd; }
/* the same, mapped; -1 in *keep: the mapping keeps it */
static void *file_memory(void *at, uint64_t n, int prot, int *keep) {
    int fd = file_of(n); if (fd < 0) return 0;
    void *m = mmap(at, n, prot, MAP_SHARED | (at ? MAP_FIXED : 0), fd, 0); if (keep && m != MAP_FAILED) *keep = fd; else close(fd);
    return m == MAP_FAILED ? 0 : m; }
/* iOS lets an app open 256 files, and those that are cut into pieces stay open */
static void more_files(void) { static int once; struct rlimit l; if (!once++ && !getrlimit(RLIMIT_NOFILE, &l) && l.rlim_cur < 1024) { l.rlim_cur = l.rlim_max < 1024 ? l.rlim_max : 1024; setrlimit(RLIMIT_NOFILE, &l); } }

void *w64_disk_memory(void *at, uint64_t n) {
    if (g_off() || !n || n > 1ull << 40) return 0;
    int keep = errno; void *m = file_memory(at, whole(n), PROT_READ | PROT_WRITE, 0); errno = keep; return m; }

/* The first use of a page whose space was reserved takes the system 14 us, so 32 MB took 30 ms. To write the zeros first takes 3 in all. */
void *w64_disk_filled(uint64_t n) {
    static const char zero[1 << 20]; if (g_off() || !n || n > 1ull << 40) return 0;
    int keep = errno, fd = file_of(n = whole(n)); void *m = MAP_FAILED;
    for (uint64_t at = 0; fd >= 0 && at < n; at += sizeof zero) if (pwrite(fd, zero, n - at < sizeof zero ? n - at : sizeof zero, (off_t)at) < 0) break;   /* what is missing comes when it is used */
    if (fd >= 0) { m = mmap(0, n, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0); close(fd); }
    errno = keep; return m == MAP_FAILED ? 0 : m; }
int w64_disk_file(uint64_t n) { if (g_off() || !n || n > 1ull << 40) return -1; int keep = errno; more_files(); int fd = file_of(whole(n)); errno = keep; return fd; }

/* Unreal's allocator takes its memory in pieces of 64 KB: Satisfactory holds 2.4 GB in 40,000 of them. A file for each is too many, so
   they are cut from files of 64 MB, or of 32 or 16 where free addresses have no larger part. What was given back is zeroed when it is taken again, and a file that is all free is let go. */
#define CUT 65536ull
#define CUTS 1024
#define CUTS_LEAST 256   /* a block below W64_BIG fits in one */
struct cutter { uint8_t *p; int fd, cuts, left, from; uint64_t used[CUTS / 64], old[CUTS / 64]; };
static struct cutter *g_cut[1024]; static int g_ncut, g_last, g_wait; static pthread_mutex_t g_cutmu = PTHREAD_MUTEX_INITIALIZER;
static int bit(const uint64_t *b, int i) { return b[i >> 6] >> (i & 63) & 1; }
static int cut(struct cutter *c, int k) {   /* k free places in a row, or -1; from: nothing below is free */
    if (c->left < k) return -1;
    while (c->from < c->cuts && bit(c->used, c->from)) c->from++;
    for (int i = c->from, n = 0; i < c->cuts; i++) { if (!(i & 63) && !n && c->used[i >> 6] == ~0ull) { i += 63; continue; } if (bit(c->used, i)) n = 0; else if (++n == k) return i - k + 1; }
    return -1; }
/* Zeroes what was in use before. What the system has written out is not read in for that: 8 MB took 2.7 ms on a Mac, and 0.35 this way. */
static void clear(int fd, uint8_t *p, uint64_t at, uint64_t n) {
    static const uint8_t zero[4 * CUT]; char in[W64_BIG / 16384]; size_t page = (size_t)getpagesize(); int away = 0;
    for (uint64_t i = 0, k; i < n; i += k) { k = n - i < sizeof zero ? n - i : sizeof zero; if (k / page <= sizeof in && !mincore(p + i, k, in)) { away = 0; for (size_t j = 0; j < k / page; j++) away |= !(in[j] & MINCORE_INCORE); }
        if (!away || pwrite(fd, zero, k, (off_t)(at + i)) != (ssize_t)k) memset(p + i, 0, k); } }
void *w64_pages_take(uint64_t n) {
    if (g_off() || !n || n >= W64_BIG) return 0;
    int k = (int)((n + CUT - 1) / CUT), at = -1, keep = errno; struct cutter *c = 0; uint8_t *p = 0; pthread_mutex_lock(&g_cutmu);
    for (int i = 0; i < g_ncut && at < 0; i++) { int j = (g_last + i) % g_ncut; c = g_cut[j]; if ((at = cut(c, k)) >= 0) g_last = j; }
    if (at < 0 && g_wait) g_wait--;      /* the disk was full a moment ago */
    else if (at < 0 && g_ncut < 1024 && (c = calloc(1, sizeof *c))) { more_files();
        uint64_t size = CUT * CUTS / 2; uint8_t *room = g_ngap ? w64_gap_take(size + CUT, PROT_NONE, -1, 0) : 0;   /* files are mapped on 16 KB, programs want 64 */
        if (!room) for (size *= 2; (room = w64_map(0x20000000000ull, size + CUT, -1)) == MAP_FAILED && size > CUT * CUTS_LEAST; ) size /= 2;
        uint8_t *q = room == MAP_FAILED ? 0 : (uint8_t *)(((uint64_t)room + CUT - 1) & ~(CUT - 1));
        if (q && file_memory(q, size, PROT_NONE, &c->fd)) { if (q > room) munmap(room, (size_t)(q - room)); if (room + CUT > q) munmap(q + size, (size_t)(room + CUT - q)); c->p = q; c->left = c->cuts = (int)(size / CUT); g_last = g_ncut; g_cut[g_ncut++] = c; at = 0; }
        else { if (q) munmap(room, size + CUT); free(c); g_wait = 4096; }
    }
    uint64_t dirty[W64_BIG / CUT / 64 + 1] = {0};
    if (at >= 0 && !mprotect(c->p + at * CUT, k * CUT, PROT_READ | PROT_WRITE)) {
        p = c->p + at * CUT; for (int i = at; i < at + k; i++) { if (bit(c->old, i)) dirty[(i - at) >> 6] |= 1ull << ((i - at) & 63); c->used[i >> 6] |= 1ull << (i & 63); c->old[i >> 6] |= 1ull << (i & 63); } c->left -= k; }
    int fd = p ? c->fd : -1; pthread_mutex_unlock(&g_cutmu); if (p) for (int i = 0, j; i < k; i = j) { for (j = i + 1; j < k && bit(dirty, j) == bit(dirty, i); j++) ; if (bit(dirty, i)) clear(fd, p + i * CUT, (at + i) * CUT, (j - i) * CUT); }   /* it is this thread's alone now */
    errno = keep; return p; }
int w64_pages_give(void *a, uint64_t n) {
    uint8_t *p = a; int yes = 0, keep = errno; pthread_mutex_lock(&g_cutmu);
    for (int j = 0; j < g_ncut && !yes; j++) { struct cutter *c = g_cut[j]; if (p < c->p || p >= c->p + CUT * c->cuts) continue;
        int at = (int)((uint64_t)(p - c->p) / CUT), k = (int)((n + CUT - 1) / CUT); yes = 1;
        if (mmap(p, k * CUT, PROT_NONE, MAP_SHARED | MAP_FIXED, c->fd, (off_t)(at * CUT)) == MAP_FAILED) break;   /* then it stays taken */
        for (int i = at; i < at + k; i++) c->used[i >> 6] &= ~(1ull << (i & 63)); c->left += k; if (at < c->from) c->from = at;
        if (c->left == c->cuts && g_ncut > 1) { munmap(c->p, CUT * c->cuts); close(c->fd); free(c); g_cut[j] = g_cut[--g_ncut]; g_last = 0; } }
    pthread_mutex_unlock(&g_cutmu); errno = keep; return yes; }

/* What a program commits inside a reservation has its address already: Unity reserves regions of 256 MB and commits 64 KB and more at a time,
   1.2 GB in all. The same files, but nothing of them is mapped except where the program wants it. A piece is named by file and place. */
static struct cutter *g_sheet[1024]; static int g_nsheet, g_sheets, g_lastsheet, g_sheetwait;
uint32_t w64_sheet_take(void *at, int k) {
    if (g_off() || k < 1 || k > CUTS) return 0;
    int keep = errno, j = -1, from = -1; uint32_t name = 0; pthread_mutex_lock(&g_cutmu);
    for (int i = 0; i < g_nsheet && from < 0; i++) { int n = (g_lastsheet + i) % g_nsheet; if (g_sheet[n] && (from = cut(g_sheet[n], k)) >= 0) j = n; }
    if (from < 0 && g_sheetwait) g_sheetwait--;   /* the disk was full a moment ago */
    else if (from < 0) {
        for (j = 0; j < g_nsheet && g_sheet[j]; j++) ;
        struct cutter *c = j < 1024 ? calloc(1, sizeof *c) : 0; more_files();
        if (c && (c->fd = file_of(CUT * CUTS)) >= 0) { c->left = c->cuts = CUTS; g_sheet[j] = c; g_sheets++; if (j == g_nsheet) g_nsheet++; from = 0; } else { free(c); g_sheetwait = 4096; } }
    if (from >= 0) { struct cutter *c = g_sheet[j]; uint8_t *p = at;
        if (mmap(p, k * CUT, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_FIXED, c->fd, (off_t)(from * CUT)) == (void *)p) {
            for (int i = from; i < from + k; i++) { if (bit(c->old, i)) clear(c->fd, p + (i - from) * CUT, i * CUT, CUT); c->used[i >> 6] |= 1ull << (i & 63); c->old[i >> 6] |= 1ull << (i & 63); }
            mprotect(p, k * CUT, PROT_NONE); c->left -= k; g_lastsheet = j; name = (uint32_t)(j * CUTS + from + 1); }
        else mmap(p, k * CUT, PROT_NONE, MAP_ANON | MAP_PRIVATE | MAP_FIXED, -1, 0); }
    pthread_mutex_unlock(&g_cutmu); errno = keep; return name; }
void w64_sheet_give(uint32_t name) {
    int j = (int)(name - 1) / CUTS, i = (int)(name - 1) % CUTS; pthread_mutex_lock(&g_cutmu); struct cutter *c = g_sheet[j];
    c->used[i >> 6] &= ~(1ull << (i & 63)); c->left++; if (i < c->from) c->from = i;
    if (c->left == CUTS && g_sheets > 1) { close(c->fd); free(c); g_sheet[j] = 0; g_sheets--; }
    pthread_mutex_unlock(&g_cutmu); }
void w64_sheet_use(uint64_t *all, uint64_t *left) {
    *all = *left = 0; pthread_mutex_lock(&g_cutmu); for (int i = 0; i < g_nsheet; i++) if (g_sheet[i]) { *all += CUT * CUTS; *left += CUT * (uint64_t)g_sheet[i]->left; } pthread_mutex_unlock(&g_cutmu); }

/* The heap of a runtime with a garbage collector, such as Unity's for C#: it grows in blocks and never gives one back, but drops parts and
   takes them up again. It calls with its own lock held, and only while its threads run. The blocks lie one behind the other in files of
   64 MB. What was dropped has its old contents when it is taken up: the collector clears what it hands out, as for all it uses again. */
static struct { uint64_t a, n, at; int fd; } g_heap[4096]; static int g_nheap, g_heapfd = -1; static uint64_t g_heapat, g_heapend, g_heapall; static pthread_mutex_t g_heapmu = PTHREAD_MUTEX_INITIALIZER;
void *w64_heap_take(size_t n) {
    if (g_off() || !n || n != whole(n) || n > 1ull << 36) return 0;
    int keep = errno; void *p = 0; pthread_mutex_lock(&g_heapmu);
    if (g_nheap < 4096) {
        if (g_heapfd < 0 || g_heapend - g_heapat < n) {   /* the last file stays open for its blocks */
            uint64_t size = n > CUT * CUTS ? n : CUT * CUTS; more_files(); int fd = file_of(size);
            if (fd >= 0) { g_heapfd = fd; g_heapat = 0; g_heapend = size; } }
        if (g_heapfd >= 0 && g_heapend - g_heapat >= n && (p = w64_map(0, n, -1)) != MAP_FAILED) {
            if (mmap(p, n, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_FIXED, g_heapfd, (off_t)g_heapat) != p) { munmap(p, n); p = 0; }
            else { g_heap[g_nheap].a = (uint64_t)p; g_heap[g_nheap].n = n; g_heap[g_nheap].at = g_heapat; g_heap[g_nheap++].fd = g_heapfd; g_heapat += n; g_heapall += n; } }
        else p = 0; }
    pthread_mutex_unlock(&g_heapmu); errno = keep; return p; }
int w64_heap_again(void *at, size_t n) {
    uint64_t a = (uint64_t)at, e = a + n; int ok = 1; pthread_mutex_lock(&g_heapmu);
    while (ok && a < e) { uint64_t to = e; int i = 0;   /* free parts of neighbouring blocks are one for the collector, and some can be ordinary memory */
        for (; i < g_nheap && !(a >= g_heap[i].a && a < g_heap[i].a + g_heap[i].n); i++) if (g_heap[i].a > a && g_heap[i].a < to) to = g_heap[i].a;
        if (i < g_nheap) { if (to > g_heap[i].a + g_heap[i].n || to < e) to = g_heap[i].a + g_heap[i].n < e ? g_heap[i].a + g_heap[i].n : e;
            ok = mmap((void *)a, to - a, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_FIXED, g_heap[i].fd, (off_t)(g_heap[i].at + a - g_heap[i].a)) == (void *)a; }
        else ok = !mprotect((void *)a, to - a, PROT_READ | PROT_WRITE);
        a = to; }
    pthread_mutex_unlock(&g_heapmu); return ok; }
uint64_t w64_heap_use(void) { return g_heapall; }

/* A zone of the system's allocator, so that every free, realloc and malloc_size finds these blocks. */
#define BIGS 2048
static struct { uint8_t *p; uint64_t n; } g_big[BIGS]; static int g_top; static pthread_mutex_t g_mu = PTHREAD_MUTEX_INITIALIZER; static _Atomic uint64_t g_low = ~0ull, g_high;
/* Small ones (w64_elsewhere): 64 KB with blocks of one size each, found by the address. What is free is kept for the next. */
#define RUNS 16384   /* 1 GB */
static struct { uint64_t at, size; } g_run[RUNS]; static int g_runs; static void *g_next[11];   /* 16 bytes to 16 KB */
static uint64_t run_of(const void *p) { uint64_t at = (uint64_t)p >> 16; for (uint64_t i = at * 0x9e3779b97f4a7c15ull >> 50; g_run[i].at; i = (i + 1) % RUNS) if (g_run[i].at == at) return g_run[i].size; return 0; }
static uint8_t *run_pages(void) {   /* without g_mu: what it calls may free a block */
    uint8_t *p = w64_pages_take(CUT);
    if (!p) { uint8_t *m = w64_map(0, 2 * CUT, -1); if (m == MAP_FAILED) return 0; p = (uint8_t *)(((uint64_t)m + CUT - 1) & ~(CUT - 1)); if (p > m) munmap(m, (size_t)(p - m)); if (m + CUT > p) munmap(p + CUT, (size_t)(m + CUT - p)); if (mprotect(p, CUT, PROT_READ | PROT_WRITE)) { munmap(p, CUT); return 0; } }
    return p; }
static void run_add(uint8_t *p, int k) {
    uint64_t at = (uint64_t)p >> 16, i = at * 0x9e3779b97f4a7c15ull >> 50, size = 16ull << k; while (g_run[i].at) i = (i + 1) % RUNS;
    g_run[i].size = size; g_run[i].at = at; g_runs++; for (uint64_t o = CUT; o; o -= size) { *(void **)(p + o - size) = g_next[k]; g_next[k] = p + o - size; }
    if ((uint64_t)p < g_low) g_low = (uint64_t)p; if ((uint64_t)p + CUT > g_high) g_high = (uint64_t)p + CUT; }
static size_t z_size(malloc_zone_t *z, const void *p) {
    if ((uint64_t)p < g_low || (uint64_t)p >= g_high) return 0;
    size_t n = 0; pthread_mutex_lock(&g_mu); n = run_of(p); if (n && (uint64_t)p % n) { pthread_mutex_unlock(&g_mu); return 0; } for (int i = 0; i < g_top && !n; i++) if (g_big[i].p == p) n = g_big[i].n; pthread_mutex_unlock(&g_mu); return n; }
static void z_free(malloc_zone_t *z, void *p) {
    if (!p) return;
    uint64_t n = 0; pthread_mutex_lock(&g_mu);
    if ((n = run_of(p))) { int k = __builtin_ctzll(n) - 4; *(void **)p = g_next[k]; g_next[k] = p; pthread_mutex_unlock(&g_mu); return; }
    for (int i = 0; i < g_top; i++) if (g_big[i].p == p) { n = g_big[i].n; g_big[i] = g_big[--g_top]; break; } pthread_mutex_unlock(&g_mu);
    if (n) w64_unmap(p, n); else free(p); }
static void *z_malloc(malloc_zone_t *z, size_t n) { return calloc(1, n ? n : 1); }
static void *z_calloc(malloc_zone_t *z, size_t a, size_t b) { return calloc(a, b); }
static void *z_valloc(malloc_zone_t *z, size_t n) { return valloc(n); }
static void *z_realloc(malloc_zone_t *z, void *p, size_t n) {
    uint64_t old = z_size(z, p); if (!old) return realloc(p, n);
    if (n <= old && (n > old / 2 || old == 16) && (old < CUT || whole(n) == old)) return p;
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
    uint64_t f = 0, b = 0; pthread_mutex_lock(&g_cutmu); *all = 0; for (int i = 0; i < g_ncut; i++) *all += CUT * (uint64_t)g_cut[i]->cuts, f += CUT * (uint64_t)g_cut[i]->left; pthread_mutex_unlock(&g_cutmu);
    pthread_mutex_lock(&g_mu); for (int i = 0; i < g_top; i++) b += g_big[i].n; pthread_mutex_unlock(&g_mu); *left = f; *big = b; }
static pthread_once_t g_once = PTHREAD_ONCE_INIT;
static void *keep_big(uint8_t *p, uint64_t n) {
    pthread_mutex_lock(&g_mu); int ok = g_top < BIGS; if (ok) { if ((uint64_t)p < g_low) g_low = (uint64_t)p; if ((uint64_t)p + n > g_high) g_high = (uint64_t)p + n; g_big[g_top].p = p; g_big[g_top++].n = n; } pthread_mutex_unlock(&g_mu);
    if (!ok) { w64_unmap(p, n); return 0; } return p; }
void *w64_disk_alloc(uint64_t n) {
    pthread_once(&g_once, add); if (g_off() || !n || n > 1ull << 40) return 0;
    n = whole(n); uint8_t *p = w64_map(0, n, -1); if (p == MAP_FAILED && !(p = w64_spare_take(n))) return 0;
    if (!w64_disk_memory(p, n)) { w64_unmap(p, n); return 0; } return keep_big(p, n); }
void *w64_elsewhere(uint64_t n) {
    pthread_once(&g_once, add); if (n > 1ull << 40) return 0;
    if (n > 16384) { n = whole(n); uint8_t *p = w64_map(0, n, -1); if (p == MAP_FAILED && !(p = w64_spare_take(n))) return 0; if (mprotect(p, n, PROT_READ | PROT_WRITE)) { w64_unmap(p, n); return 0; } return keep_big(p, n); }
    int k = n <= 16 ? 0 : 60 - __builtin_clzll(n - 1); pthread_mutex_lock(&g_mu);
    if (!g_next[k]) {
        pthread_mutex_unlock(&g_mu); uint8_t *more = run_pages(); if (!more) return 0; pthread_mutex_lock(&g_mu);
        if (g_runs >= RUNS / 4 * 3) { pthread_mutex_unlock(&g_mu); if (!w64_pages_give(more, CUT)) munmap(more, CUT); return 0; }
        run_add(more, k); }
    void *p = g_next[k]; g_next[k] = *(void **)p; pthread_mutex_unlock(&g_mu); return memset(p, 0, 16ull << k); }
void *w64_realloc(void *p, uint64_t n) {
    void *q = realloc(p, n); if (!q || !w64_lent(q, n)) return q;
    void *r = w64_elsewhere(n); if (!r) return q;   /* the block it had is gone already */
    uint64_t had = malloc_size(q); memcpy(r, q, had < n ? had : n); free(q); return r; }
