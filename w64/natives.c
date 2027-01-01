/* Windows functions for 64-bit programs. Grows with each program; the 32-bit runtime's logic moves here as it is needed. */
#include "disk_memory.h"
#include "w64.h"
#include "providers.h"
#include "../runtime/slow.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <unistd.h>
#include <time.h>
#include <errno.h>
typedef struct { pthread_mutex_t *m; } cs64;
W64(KERNEL32, InitializeCriticalSection, void, cs64 *c) { pthread_mutexattr_t a; pthread_mutexattr_init(&a); pthread_mutexattr_settype(&a, PTHREAD_MUTEX_RECURSIVE); c->m = malloc(sizeof *c->m); pthread_mutex_init(c->m, &a); }
W64(KERNEL32, DeleteCriticalSection, void, cs64 *c) { if (c->m) { pthread_mutex_destroy(c->m); free(c->m); c->m = 0; } }
W64(KERNEL32, EnterCriticalSection, void, cs64 *c) { if (pthread_mutex_trylock(c->m)) SLOW_LOCK(c->m, "a critical section", pthread_mutex_lock(c->m)); }
W64(KERNEL32, LeaveCriticalSection, void, cs64 *c) { pthread_mutex_unlock(c->m); }
W64(KERNEL32, GetLastError, uint32_t, void) { return *(uint32_t *)(w64_teb() + 0x68); }
/* 64-bit microseconds: ms * 1000 in 32 bits wrapped above 71 minutes, and INFINITE sleeps for good */
#include <CoreFoundation/CoreFoundation.h>
#include "../runtime/yield.h"
/* the Mac main thread's run loop, once, for what is waiting (the main dispatch queue: a program thread asking Cocoa for
   a window change with dispatch_sync); 0 on any other thread. Called by every wait and sleep of the main thread, so a
   main thread waiting on a worker that waits on Cocoa never deadlocks. */
int w64_main_service(void) { if (pthread_main_np() != 1) return 0; CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, true); return 1; }
void w64_sleep_ms(uint32_t ms) {
    if (pthread_main_np() == 1 && ms) {   /* the main thread sleeps in 2 ms steps, serving its run loop between them */
        uint64_t end = ms == ~0u ? ~0ull : clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + ms * 1000000ull;
        for (;;) { w64_main_service(); uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); if (now >= end) return; uint64_t d = end - now; if (d > 2000000) d = 2000000; struct timespec t = {0, (long)d}; while (nanosleep(&t, &t) && errno == EINTR) {} } }
    if (ms == ~0u) for (;;) pause(); struct timespec t = {ms / 1000, (long)(ms % 1000) * 1000000L}; while (nanosleep(&t, &t) && errno == EINTR) {} }
W64(KERNEL32, Sleep, void, uint32_t ms) { if (ms) w64_sleep_ms(ms); else yield_turn(); }
/* old GNU programs fix their own imported addresses at start-up and ask for writable pages to do it */
#include <sys/mman.h>
/* The host page is 16 KB on Apple silicon and Windows pages are 4 KB: a range on a 4 KB boundary is widened to whole host
   pages, and a host page the range only partly covers keeps read and write (it holds other Windows pages: the C runtime
   makes 0x100 bytes of its own data read-only at start-up, and a refusal here made it stop with fast fail 7). On arm64
   the program's pages are never executable: its code runs as lifted blocks, and a jump into its pages must fault. */
int w64_codegen(uint64_t addr, uint64_t n, uint32_t prot, const char *call, uint64_t ret); uint64_t w64_guest_ret(uint64_t host_ret);   /* w64/codegen.c */
#if W64_LIFTED
/* ARM64 maps a translated image once, read/write, for the life of the
   process. A host page can cover four Windows pages. Remember each Windows
   setting for VirtualProtect and VirtualQuery without changing host access
   or treating a reused heap address as an image. */
typedef struct image_modes {
    const w64_mod *image;
    struct image_modes *next;
    uint32_t page[];
} image_modes;
static image_modes *modes;
static pthread_mutex_t modes_lock = PTHREAD_MUTEX_INITIALIZER;
static image_modes *modes_for(const w64_mod *m, int create) {
    for (image_modes *r = modes; r; r = r->next) if (r->image == m) return r;
    if (!create) return NULL;
    size_t pages = (m->size + 4095) >> 12;
    image_modes *r = calloc(1, sizeof *r + pages * sizeof *r->page);
    if (r) { r->image = m; r->next = modes; modes = r; }
    return r;
}
/* Snapshot the PE32+ section permissions before callbacks can change the
   headers. The lifted code is elsewhere, so the host VM map alone cannot
   distinguish guest instructions, constants, and writable data. */
static uint32_t image_dword(const uint8_t *p) {
    uint32_t v;
    memcpy(&v, p, sizeof v);
    return v;
}
void w64_image_modes(const w64_mod *m) {
    const uint8_t *p = (const uint8_t *)(uintptr_t)m->base;
    if (m->size < 64 || memcmp(p, "MZ", 2)) return;
    uint64_t nt = image_dword(p + 60);
    if (nt + 24 > m->size || memcmp(p + nt, "PE\0\0", 4)) return;
    unsigned count = image_dword(p + nt + 4) >> 16;
    unsigned optional = image_dword(p + nt + 20) & 0xffff;
    uint64_t table = nt + 24 + optional;
    if (optional < 64 || !count || count > 96 || table + count * 40 > m->size ||
        (image_dword(p + nt + 24) & 0xffff) != 0x20b) return;
    uint64_t headers = image_dword(p + nt + 24 + 60);
    if (headers < table + count * 40 || headers > m->size) return;
    pthread_mutex_lock(&modes_lock);
    image_modes *r = modes_for(m, 1);
    if (r) {
        for (uint64_t off = 0; off < headers; off += 4096) r->page[off >> 12] = 2;
        for (unsigned i = 0; i < count; i++) {
            const uint8_t *s = p + table + 40 * i;
            uint64_t start = image_dword(s + 12), size = image_dword(s + 8);
            if (!size) size = image_dword(s + 16);
            if (!size || start + size > m->size) continue;
            /* IMAGE_SCN_MEM_EXECUTE, READ, WRITE in bits 29 through 31. */
            static const uint32_t access[] = {1, 0x10, 2, 0x20, 4, 0x40, 4, 0x40};
            uint32_t mode = access[image_dword(s + 36) >> 29];
            for (uint64_t off = start & ~4095ull; off < start + size; off += 4096)
                r->page[off >> 12] = mode;
        }
    }
    pthread_mutex_unlock(&modes_lock);
}
static int protect_image(const w64_mod *m, uint64_t p, uint64_t n, uint32_t prot, uint32_t *old,
                         uint64_t host, uint64_t bytes, int access) {
    size_t first = (p - m->base) >> 12, last = (p - m->base + n - 1) >> 12;
    pthread_mutex_lock(&modes_lock);
    image_modes *r = modes_for(m, 1);
    int ok = !mprotect((void *)host, bytes, access);
    uint32_t previous = r ? r->page[first] : 0;
    if (ok && r) for (size_t i = first; i <= last; i++) r->page[i] = prot;
    pthread_mutex_unlock(&modes_lock);
    if (ok && old) *old = previous ? previous : prot == 0x40 ? 0x20 : 4;
    return ok;
}
static void query_image(const w64_mod *m, uint64_t ad, uint32_t *mode, uint64_t *length) {
    uint64_t left = m->size - (ad - m->base);
    if (*length > left) *length = left;
    pthread_mutex_lock(&modes_lock);
    image_modes *r = modes_for(m, 0);
    if (r) {
        size_t first = (ad - m->base) >> 12;
        if (r->page[first]) *mode = r->page[first];
        for (uint64_t off = 4096; off < *length; off += 4096) {
            uint32_t next = r->page[first + (off >> 12)];
            if ((next ? next : 4) != *mode) { *length = off; break; }
        }
    }
    pthread_mutex_unlock(&modes_lock);
}
#endif
/* making memory outside every library executable is run-time code: w64/codegen.c answers it (refused for a generator
   with an interpreter to fall back to, a stop by name for any other) */
W64(KERNEL32, VirtualProtect, int, void *p, uint64_t n, uint32_t prot, uint32_t *old) { if (w64_codegen((uint64_t)p, n, prot, "VirtualProtect", w64_guest_ret((uint64_t)__builtin_return_address(0)))) return 0; uint64_t ps = (uint64_t)getpagesize(), a = (uint64_t)p & ~(ps - 1), e = ((uint64_t)p + n + ps - 1) & ~(ps - 1); int pr = prot == 1 ? 0 : prot == 2 ? PROT_READ : prot == 4 || prot == 8 ? PROT_READ | PROT_WRITE : prot == 0x40 || prot == 0x80 ? PROT_READ | PROT_WRITE | PROT_EXEC : PROT_READ | PROT_EXEC;
#if defined(__aarch64__)
    pr &= ~PROT_EXEC; if (pr == 0 && prot != 1) pr = PROT_READ;
#endif
    if (((uint64_t)p & ~4095ull) != a || (((uint64_t)p + n + 4095) & ~4095ull) != e) pr |= PROT_READ | PROT_WRITE;   /* widened past the Windows pages */
    const w64_mod *w64_mod_at(uint64_t);
#if W64_LIFTED
    const w64_mod *m = w64_mod_at((uintptr_t)p);
    if (m && n && n <= m->size - ((uintptr_t)p - m->base))
        return protect_image(m, (uintptr_t)p, n, prot, old, a, e - a, pr);
#endif
    if (old) *old = w64_mod_at(a) && prot == 0x40 ? 0x20 : 4;
    return !mprotect((void *)a, e - a, pr); }
static pthread_mutex_t g_lock = PTHREAD_RECURSIVE_MUTEX_INITIALIZER;
W64(msvcrt, _lock, void, int n) { pthread_mutex_lock(&g_lock); }
W64(msvcrt, _unlock, void, int n) { pthread_mutex_unlock(&g_lock); }
/* The table holds guest addresses. Enter their translated callbacks just as for DllMain. */
W64(msvcrt, _initterm, void, WINAPI64 void (**a)(void), WINAPI64 void (**e)(void)) { for (; a < e; a++) if (*a) A64_ONCE(*a, 0, 0, 0); }
W64(msvcrt, _errno, int *, void) { return &errno; }
/* zeroed, like memory fresh from a Windows heap: programs read fields they never set (ScummVM's graphics manager read a
   recycled dirty-rect count and drew before its window existed, 1 start in 3). macOS malloc hands back freed memory. */
W64(msvcrt, malloc, void *, uint64_t n) { return w64_alloc(n, 1); }
W64(msvcrt, calloc, void *, uint64_t a, uint64_t b) { uint64_t n; return __builtin_mul_overflow(a, b, &n) ? 0 : w64_alloc(n, 1); }
W64(msvcrt, realloc, void *, void *p, uint64_t n) { return w64_realloc(p, n); }
W64(msvcrt, free, void, void *p) { free(p); }
W64(msvcrt, memcpy, void *, void *d, const void *s, uint64_t n) { return memcpy(d, s, n); }
W64(msvcrt, memmove, void *, void *d, const void *s, uint64_t n) { return memmove(d, s, n); }
W64(msvcrt, memset, void *, void *d, int c, uint64_t n) { return memset(d, c, n); }
W64(msvcrt, memchr, const void *, const void *d, int c, uint64_t n) { return memchr(d, c, n); }
W64(msvcrt, strlen, uint64_t, const char *s) { return strlen(s); }
W64(msvcrt, strcmp, int, const char *a, const char *b) { return strcmp(a, b); }
W64(msvcrt, abort, void, void) { abort(); }
W64(msvcrt, _time64, int64_t, int64_t *t) { int64_t v = time(0); if (t) *t = v; return v; }
void *w64_module(const char *), *w64_proc(void *, const char *);
W64(KERNEL32, GetModuleHandleA, void *, const char *n) { return w64_module_handle(n); }
W64(KERNEL32, GetProcAddress, void *, void *h, const char *n) {
    void *fn = w64_proc(h, n);
#if W64_LIFTED
    if (fn && w64_guest_export) return w64_guest_export(h, n, fn);
#endif
    return fn;
}
/* Wine's marker, offered to plug-in helpers only (w64_proc): JUCE 8 draws with Direct2D, which DAISY does not have,
   unless it finds this, and then uses its software renderer (juce_isRunningInWine, Component::createNewPeer). DAISY
   lacks what Wine lacks there; a standalone program is not shown it, since some refuse to run under Wine. */
W64(KERNEL32, wine_get_version, const char *, void) { return "9.0"; }   /* ntdll's lookups land in KERNEL32 (find_native) */
W64(KERNEL32, LoadLibraryW, void *, const uint16_t *n) { char b[1024]; int i = 0; for (; n[i] && i < 1023; i++) b[i] = (char)n[i]; b[i] = 0; return w64_module(b); }
W64(KERNEL32, IsProcessorFeaturePresent, int, uint32_t f) { return f == 6 || f == 10 || f == 13 || f == 17; }   /* SSE, SSE2, SSE3, XSAVE */
W64(KERNEL32, IsDBCSLeadByteEx, int, uint32_t cp, uint8_t c) { return 0; }
W64(KERNEL32, GetCurrentProcess, void *, void) { return (void *)-1; }
#include <TargetConditionals.h>
#include <mach/mach.h>
#if TARGET_OS_IOS
#include <mach/vm_map.h>
#else
#include <mach/mach_vm.h>
#endif
W64(KERNEL32, VirtualQuery, uint64_t, const void *a, uint64_t *i, uint64_t n) {
    if (n < 48) { *(uint32_t *)(w64_teb() + 0x68) = 24; return 0; } /* ERROR_BAD_LENGTH */
    if ((uintptr_t)a >= W64_USER_END) { *(uint32_t *)(w64_teb() + 0x68) = 87; return 0; }
    if (!i) { *(uint32_t *)(w64_teb() + 0x68) = 998; return 0; }
#if W64_LIFTED
    if (w64_system_region && w64_system_region((uintptr_t)a, i)) return 48;
#endif
    const uint64_t ad = (uintptr_t)a & ~4095ull;
    vm_region_basic_info_data_64_t b;
    mach_msg_type_number_t c = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t o = MACH_PORT_NULL;
#if TARGET_OS_IOS
    vm_address_t q = ad; vm_size_t sz = 0;
    kern_return_t kr = vm_region_64(mach_task_self(), &q, &sz, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&b, &c, &o);
#else
    mach_vm_address_t q = ad; mach_vm_size_t sz = 0;
    kern_return_t kr = mach_vm_region(mach_task_self(), &q, &sz, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&b, &c, &o);
#endif
    if (o != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), o);
    /* In a gap Mach returns the next mapping, or KERN_INVALID_ADDRESS
       after the last one. Windows counts from the queried 4 KiB page. */
    if (kr == KERN_INVALID_ADDRESS) q = W64_USER_END;
    else if (kr != KERN_SUCCESS) { *(uint32_t *)(w64_teb() + 0x68) = 31; return 0; }
    if (q > ad) {
        i[0] = ad; i[1] = i[2] = 0;
        i[3] = (q < W64_USER_END ? q : W64_USER_END) - ad;
        i[4] = 0x10000ull | (1ull << 32); /* MEM_FREE, PAGE_NOACCESS */
        i[5] = 0;
        return 48;
    }
    uint32_t pr = b.protection & 4 ? (b.protection & 2 ? 0x40 : 0x20) : b.protection & 2 ? 4 : b.protection & 1 ? 2 : 1; const w64_mod *w64_mod_at(uint64_t); const w64_mod *m = w64_mod_at(ad);
    uint8_t *tb = w64_teb(); if (tb) { uint64_t hi = *(uint64_t *)(tb + 8), lo = *(uint64_t *)(tb + 16); if (ad >= lo && ad < hi) { if (q < lo) q = lo; sz = hi - q; } }
    int w64_va_at(uint64_t, uint64_t *, uint64_t *); uint64_t vb, ve; if (!m && w64_va_at(ad, &vb, &ve)) { if (q + sz > ve) sz = ve - q; q = vb > q ? (sz -= vb - q, vb) : q;
        /* What a program commits in one reservation can be pieces of several files. For Windows they are one region. */
        while (q + sz < ve) {
            vm_region_basic_info_data_64_t d; c = VM_REGION_BASIC_INFO_COUNT_64; o = MACH_PORT_NULL;
#if TARGET_OS_IOS
            vm_address_t r = q + sz; vm_size_t more = 0; kr = vm_region_64(mach_task_self(), &r, &more, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&d, &c, &o);
#else
            mach_vm_address_t r = q + sz; mach_vm_size_t more = 0; kr = mach_vm_region(mach_task_self(), &r, &more, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&d, &c, &o);
#endif
            if (o != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), o);
            if (kr != KERN_SUCCESS || r != q + sz || d.protection != b.protection) break;
            sz = r + more < ve ? r + more - q : ve - q; } } else vb = q;
    i[0] = ad; i[1] = m ? m->base : vb; ((uint32_t *)i)[4] = pr; i[3] = q + sz - ad;
#if W64_LIFTED
    if (m) {
        i[2] = 0x80;  /* allocation protection stays fixed across VirtualProtect */
        query_image(m, ad, &pr, &i[3]);
    }
#endif
    ((uint32_t *)i)[8] = 0x1000; ((uint32_t *)i)[9] = pr; ((uint32_t *)i)[10] = m ? 0x1000000 : 0x20000; return 48; }
