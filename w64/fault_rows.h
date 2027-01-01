/* The rows of a game's fault tables (runtime/arm64/pinned.h) stay in the file of its library. Only a memory fault in the program's code reads
   them, and they are large: 182 MB of the addresses of Satisfactory on an iPhone, which has about 6 GB for all of an app. So their pages
   are given back when the library is loaded, and a fault reads the file. Part of a64glue.c. */
#pragma once
#include <dlfcn.h>
#include <errno.h>
#include <sched.h>
static uint64_t g_rowlo, g_rowhi, g_rowfile; static int g_rowfd = -1;   /* what is gone, and the library that it is in: rowfile is where its file starts */
static int rows_read(void *to, uint64_t n, uint64_t at) {
    for (uint64_t k = 0; k < n; ) { ssize_t r = pread(g_rowfd, (char *)to + k, n - k, (off_t)(at - g_rowfile + k)); if (r < 0 && errno == EINTR) continue; if (r <= 0) return 0; k += (uint64_t)r; }
    return 1; }
/* `row` is any row of the library. Answers the bytes given back. */
static uint64_t rows_away(const void *row) {
    Dl_info d; unsigned long n = 0; if (g_rowfd >= 0 || !row || !dladdr(row, &d) || !d.dli_fname) return 0;
    uint64_t at = (uint64_t)getsectiondata((const struct mach_header_64 *)d.dli_fbase, "__TEXT", "__a64rows", &n), p = (uint64_t)getpagesize() - 1, lo = (at + p) & ~p, hi = (at + n) & ~p;
    if (!at || hi < lo + (1 << 20) || (uint64_t)row < at || (uint64_t)row > at + n) return 0;
    char a[256]; g_rowfile = (uint64_t)d.dli_fbase; g_rowfd = open(d.dli_fname, O_RDONLY | O_CLOEXEC);   /* __TEXT is the start of the file */
    int same = g_rowfd >= 0; for (int k = 0; k < 8 && same; k++) { uint64_t from = lo + (hi - lo - sizeof a) / 7 * k; same = rows_read(a, sizeof a, from) && !memcmp(a, (void *)from, sizeof a); }
    if (!same || munmap((void *)lo, hi - lo)) { if (g_rowfd >= 0) close(g_rowfd); g_rowfd = -1; return 0; }
    g_rowlo = lo; g_rowhi = hi; return hi - lo; }
/* a64_faulted (pinned.h) for a row that is known: the guest registers into c, the way a stored block leaves them. It is here because a change
   of pinned.h compiles every game again. */
static inline void a64_fault_regs(cpu_t *c, uint64_t at, const uint64_t *x, const void *v) { A64_GPRS(A64_FROM) memcpy(c->x, v, 8 * sizeof *c->x); c->eip = (greg_t)at; }
/* The row for pc between w and end, whose offset goes to *at, and the up to four rows that belong to it to late (pc 0: no more). It runs in a
   signal handler. */
static int rows_find(const a64_row *w, const a64_row *end, uint64_t pc, uint32_t *at, a64_row late[5]) {
    static a64_row part[32768]; static _Atomic int busy; int yes = 0;
    if (!w || w >= end) return 0;
    while (atomic_exchange(&busy, 1)) sched_yield();
    for (uint64_t a = (uint64_t)w, e = (uint64_t)end; a < e && !yes; ) {
        const a64_row *from = (const a64_row *)a; uint64_t n = e - a;
        if (g_rowfd >= 0 && a < g_rowhi && e > g_rowlo) { if (n > sizeof part) n = sizeof part; if (!rows_read(part, n, a)) break; from = part; }
        for (uint64_t k = 0; k < n / sizeof *from; k++) if (a + k * sizeof *from + (int64_t)from[k].pc == pc) { *at = from[k].at; yes = 1;
            int m = 0; for (a64_row r; m < 4; m++) { uint64_t to = a + (k + 1 + m) * sizeof r; if (to >= e) break;
                if (g_rowfd >= 0 && to < g_rowhi && to + sizeof r > g_rowlo) { if (!rows_read(&r, sizeof r, to)) break; } else r = *(const a64_row *)to;
                if (!(r.pc & 1)) break; late[m] = r; }
            late[m].pc = 0; break; }
        a += n; }
    busy = 0; return yes; }
