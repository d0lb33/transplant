/* Which addresses of this process are free. An iOS app has few, and what else is in the process (the system, a host app
   that loads this one) takes some, so a module's fixed address has to be chosen from what a device really has. */
#pragma once
#include <mach/mach.h>
#include <mach/vm_map.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <TargetConditionals.h>
#define VMF_MAX 48
#define VMF_NOT_OURS 242   /* what like_phone.h takes away: no app has it */
typedef struct { uint64_t a, e; } vmf_range;
typedef struct { vmf_range r[VMF_MAX]; int n; uint64_t top; } vmf_map;

static inline uint64_t vmf_top(uint64_t *lo) {
    task_vm_info_data_t t; mach_msg_type_number_t c = TASK_VM_INFO_COUNT;
    uint64_t top = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&t, &c) == KERN_SUCCESS && c >= TASK_VM_INFO_REV1_COUNT ? (*lo < t.min_address ? *lo = t.min_address : 0, t.max_address) : 0;
#if !TARGET_OS_IPHONE || TARGET_OS_MACCATALYST
    const char *e = getenv("W64_ADDRESSES_END"); if (e) return strtoull(e, 0, 0);   /* like_phone.h */
#endif
    return top;
}
/* The free ranges of at least `least` bytes from `lo` up. log: also name what takes 64 MB or more. */
static inline void vmf_scan(vmf_map *m, uint64_t lo, uint64_t least, FILE *log) {
    m->n = 0; m->top = vmf_top(&lo);
    uint64_t at = lo, big = 0, bige = 0; unsigned bigtag = 0;
    for (;;) {
        vm_address_t a = (vm_address_t)at; vm_size_t n = 0; natural_t depth = 0;
        struct vm_region_submap_info_64 i; mach_msg_type_number_t c = VM_REGION_SUBMAP_INFO_COUNT_64;
        int end = vm_region_recurse_64(mach_task_self(), &a, &n, &depth, (vm_region_recurse_info_t)&i, &c) != KERN_SUCCESS || (m->top && a >= m->top);
        uint64_t stop = end ? m->top : (uint64_t)a;
        if (stop > at && stop - at >= least && m->n < VMF_MAX) m->r[m->n++] = (vmf_range){at, stop};
        if (log && bige > big && (end || (uint64_t)a != bige || i.user_tag != bigtag)) {
            if (bige - big >= 64 << 20) fprintf(log, "vm: used %#llx-%#llx (%llu MB, tag %u)\n", big, bige, (bige - big) >> 20, bigtag);
            big = bige = 0;
        }
        if (end) return;
        if (!bige) { big = a; bigtag = i.user_tag; }
        at = bige = (uint64_t)a + n;
    }
}
/* What is free in both. */
static inline void vmf_both(vmf_map *out, const vmf_map *x, const vmf_map *y, uint64_t least) {
    out->n = 0; out->top = y->top;
    for (int i = 0; i < x->n; i++) for (int j = 0; j < y->n; j++) {
        uint64_t a = x->r[i].a > y->r[j].a ? x->r[i].a : y->r[j].a, e = x->r[i].e < y->r[j].e ? x->r[i].e : y->r[j].e;
        if (e > a && e - a >= least && out->n < VMF_MAX) out->r[out->n++] = (vmf_range){a, e};
    }
}
static inline size_t vmf_text(char *s, size_t cap, const vmf_map *m, const char *sep) {
    size_t k = 0; if (cap) *s = 0;
    for (int i = 0; i < m->n && k < cap; i++) k += (size_t)snprintf(s + k, cap - k, "%#llx-%#llx (%llu MB)%s", m->r[i].a, m->r[i].e, (m->r[i].e - m->r[i].a) >> 20, sep);
    return k < cap ? k : cap;
}
/* Where `want` bytes on a boundary of `edge` fit, in the smallest free part that has room for them, or 0. past: 0, or the end of something that
   a..a+want must not touch. */
static inline uint64_t vmf_fit(uint64_t want, uint64_t edge, uint64_t (*past)(const void *, uint64_t)) {
    uint64_t lo = 0x100000000ull, top = vmf_top(&lo), at = lo, best = 0, size = ~0ull;
    for (;;) {
        vm_address_t a = (vm_address_t)at; vm_size_t n = 0; natural_t depth = 0;
        struct vm_region_submap_info_64 i; mach_msg_type_number_t c = VM_REGION_SUBMAP_INFO_COUNT_64;
        int end = vm_region_recurse_64(mach_task_self(), &a, &n, &depth, (vm_region_recurse_info_t)&i, &c) != KERN_SUCCESS || (top && a >= top);
        uint64_t stop = end ? top : (uint64_t)a;
        if (stop > at && stop - at >= want && stop - at < size) for (uint64_t p = (at + edge - 1) & ~(edge - 1), z; p + want <= stop; p = (z + edge - 1) & ~(edge - 1))
            if (!(z = past((void *)p, want))) { best = p; size = stop - at; break; }
        if (end) return best;
        at = (uint64_t)a + n;
    }
}
/* What is free as a whole and in one part, and what the rest is used for: the kinds of memory that hold the most (mach/vm_statistics.h). */
typedef struct { uint64_t free, most, kinds[257], gaps[3]; unsigned parts; } vmf_use;   /* 256: files. gaps: what is free in parts under 1 MB, 16 MB and 64 MB */
static inline void vmf_count(vmf_use *u) {
    uint64_t lo = 0x100000000ull, top = vmf_top(&lo), at = lo; *u = (vmf_use){0};
    for (;;) {
        vm_address_t a = (vm_address_t)at; vm_size_t n = 0; natural_t depth = 0;
        struct vm_region_submap_info_64 i; mach_msg_type_number_t c = VM_REGION_SUBMAP_INFO_COUNT_64;
        int end = vm_region_recurse_64(mach_task_self(), &a, &n, &depth, (vm_region_recurse_info_t)&i, &c) != KERN_SUCCESS || (top && a >= top);
        uint64_t stop = end ? top : (uint64_t)a;
        if (stop > at) { u->free += stop - at; uint64_t g = (stop - at) >> 20; if (g < 64) u->gaps[g < 1 ? 0 : g < 16 ? 1 : 2] += stop - at; if (stop - at > u->most) u->most = stop - at; }
        if (end) return;
        if (n < 64ull << 30 && i.user_tag != VMF_NOT_OURS) u->kinds[i.external_pager ? 256 : i.user_tag & 255] += n;   /* a larger one is what iOS keeps from every app */
        u->parts++; at = (uint64_t)a + n;
    }
}
static inline size_t vmf_use_text(char *s, size_t cap, const vmf_use *u) {
    size_t k = (size_t)snprintf(s, cap, "addresses: %llu MB free, %llu MB of it in one part (under 1 MB: %llu, under 16: %llu, under 64: %llu); used in %u parts", u->free >> 20, u->most >> 20, u->gaps[0] >> 20, u->gaps[1] >> 20, u->gaps[2] >> 20, u->parts); uint64_t under = ~0ull; int before = -1;
    for (int n = 0; n < 8 && k < cap; n++) {
        int b = -1; for (int i = 0; i < 257; i++) if ((u->kinds[i] < under || (u->kinds[i] == under && i > before)) && (b < 0 || u->kinds[i] > u->kinds[b])) b = i;
        if (b < 0 || u->kinds[b] < 16 << 20) break;
        under = u->kinds[b]; before = b;
        const char *name = b == 256 ? "files" : b == 240 ? "the program's reservations" : b == 241 ? "its threads' stacks" : 0;
        k += name ? (size_t)snprintf(s + k, cap - k, "%s %s %llu MB", n ? "," : ":", name, under >> 20) : (size_t)snprintf(s + k, cap - k, "%s kind %d %llu MB", n ? "," : ":", b, under >> 20);
    }
    return k < cap ? k : cap;
}
/* The system gave no memory: to the log, what holds the addresses and how much memory is in use, since either can have run out. */
#if !TARGET_OS_IPHONE || TARGET_OS_MACCATALYST
/* How large the files are that take the addresses, for a game that a Mac gives an iPhone's (like_phone.h). A sandbox does not tell their names. */
static inline void vmf_files(FILE *f) {
    static struct { uint64_t mb; unsigned parts; } g[256]; int k = 0; uint64_t lo = 0x100000000ull, top = vmf_top(&lo), at = lo;
    for (vm_size_t n = 0;; at += n) {
        vm_address_t a = (vm_address_t)at; natural_t depth = 0; struct vm_region_submap_info_64 i; mach_msg_type_number_t c = VM_REGION_SUBMAP_INFO_COUNT_64;
        if (vm_region_recurse_64(mach_task_self(), &a, &n, &depth, (vm_region_recurse_info_t)&i, &c) != KERN_SUCCESS || (top && a >= top)) break;
        at = (uint64_t)a; if (!i.external_pager || i.is_submap || !(n >> 20)) continue;
        int j = 0; while (j < k && g[j].mb != n >> 20) j++; if (j == 256) continue;
        if (j == k) g[k].mb = n >> 20, g[k++].parts = 0; g[j].parts++; }
    fprintf(f, "vm: files with addresses:");
    for (int r = 0; r < 16; r++) { int b = -1; for (int j = 0; j < k; j++) if (g[j].parts && (b < 0 || g[j].mb * g[j].parts > g[b].mb * g[b].parts)) b = j; if (b < 0) break;
        fprintf(f, "%s %u of %llu MB", r ? "," : "", g[b].parts, (unsigned long long)g[b].mb); g[b].parts = 0; }
    fputc('\n', f); }
#endif
static inline void w64_refused(const char *what, uint64_t bytes) {
    static _Atomic int said; if (said++ >= 4) return;
    char t[1000]; vmf_use u; vmf_count(&u); vmf_use_text(t, sizeof t, &u);
    task_vm_info_data_t v = {0}; mach_msg_type_number_t c = TASK_VM_INFO_COUNT; task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&v, &c);
    fprintf(stderr, "vm: %s of %llu KB was refused; %llu MB of memory in use, %llu MB left; %s\n", what, (unsigned long long)bytes >> 10, (unsigned long long)v.phys_footprint >> 20,
            (unsigned long long)v.limit_bytes_remaining >> 20, t);
#if !TARGET_OS_IPHONE || TARGET_OS_MACCATALYST
    if (getenv("W64_ADDRESSES_END")) vmf_files(stderr);
#endif
}
