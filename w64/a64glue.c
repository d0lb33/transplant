/* The 64-bit runtime's machine layer on arm64: what seh.s, the gs: thunks and running the program's code in place do
   on x86-64. Built only for arm64 (tools/daisy64.py --arch arm64).

   - Each module's image is mapped at its own base address at start-up (arm64 programs are position independent, so
     the image cannot be linked there), and the program's code runs as the lifted blocks of that module.
   - a64_go is the dispatcher. An address is a lifted block, a function of ours (its thunk from tools/a64thunks.py
     runs and the dispatcher returns to the caller), a missing import, or the end of a call from here.
   - A call from here into the program (a64_call64) is a "level": it puts its arguments and an end marker on the
     program's stack below the current stack pointer and dispatches until a return reaches the marker. Each level
     keeps a host jump buffer, so an exception or longjmp can resume the program at any frame on the thread.
   - Calls into the program not written through WCALL/GCALL (thread starts, DllMain, TLS callbacks, atexit) jump to
     the program's pages, which are not executable: the fault handler turns the jump into the same level.
   - Exceptions: seh.c's dispatcher and unwinder (plain C over the Windows CONTEXT) are used as they are; the parts
     seh.s does in x86 assembly are done here on the register file. */
#include "disk_memory.h"
#include "w64.h"
#include "providers.h"
#include <TargetConditionals.h>
#include <pthread.h>
#include <stdatomic.h>
#include <setjmp.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <fcntl.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/ucontext.h>
#include <mach-o/getsect.h>
#include <mach-o/ldsyms.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include "../runtime/tsc.h"
#define SLOW_HERE
#include "../runtime/slow.h"
#if TARGET_OS_IOS
#include <mach/vm_map.h>
#endif
#include <spawn.h>
extern char **environ;
/* A program that stops on something DAISY cannot run says so on screen, not only in its log: the converted app is
   usually started from Finder, where nobody reads stderr. osascript is started and left running, so the program can
   exit at once; W64_NOALERT=1 (the test farm) keeps the report to stderr. Safe to call from the fault handler: it
   formats into a stack buffer and calls posix_spawn, nothing that takes a lock the faulting code may hold. */
static void a64_alert(const char *what) {
    if (getenv("W64_NOALERT")) return;
#if TARGET_OS_IOS
    fprintf(stderr, "w64: alert: %s\n", what ? what : "");
#else
    char m[600]; size_t k = 0;
    for (const char *q = what; *q && k < 400; q++) m[k++] = (*q == '"' || *q == '\\' || *q == '\n') ? '\'' : *q;
    m[k] = 0;
    char sc[900]; snprintf(sc, sizeof sc, "display alert \"This program stopped\" message \"%s\\n\\nDAISY cannot run this part of the program yet. "
        "Please send NullMoth the program's name and this message.\" as critical", m);
    char *argv[] = {"/usr/bin/osascript", "-e", sc, 0}; pid_t pid; posix_spawn(&pid, argv[0], 0, 0, argv, environ);
#endif
}
const w64_mod *w64_mod_at(uint64_t a), *w64_mod_at_safe(uint64_t a);   /* w64/loader.c; the safe one checks every pointer first */

typedef struct { const w64_mod *m; const a64_mod64 *code; const uint8_t *img; } a64_reg;
extern const a64_reg app_a64[] __attribute__((weak));   /* tools/daisy64.py writes it into mods.c */
__thread char *a64_va;

/* ---------------------------------------------------------------- images */
#include "vm_free.h"
#if TARGET_OS_IOS
/* An iOS process has about 17 GB of addresses, and memory lands anywhere in them. The images' places are taken before
   the app does anything else; a place already gone is reported by w64_map_images. */
#define FREE_FROM 0x100000000ull
static uint8_t *g_taken;   /* one for each module */
static void count_modules(void) { size_t n = 1; for (const a64_reg *r = app_a64; r->m; r++) n++; free(g_taken); g_taken = calloc(n, 1); if (!g_taken) abort(); }
static vmf_map g_free0;   /* what was free when the app was loaded */
#ifdef DAISY_LIBRARY_HOST
#include "places.h"
static mach_port_t g_main;
#if TARGET_OS_SIMULATOR
static const vmf_range g_want[] = {{0x140000000, 0x180000000}, {0x10000000000, 0x10200000000}};
#define LIBRARY_AT 0x10118000000ull
#else
static const vmf_range g_want[] = {{0x140000000, 0x180000000}, {0x7040000000, 0x7180000000}};
#define LIBRARY_AT 0x7118000000ull
#endif
/* Up to PE2_HOSTALIAS (runtime/pe2.h), and 64 MB for the app's image, which goes there. */
#define WINDOW_LEAST (0xa0000000ull + (64 << 20))
/* For the app itself: all from there to a game's library. With only what was left around the held places, no memory was to be had
   for 1.7 KB while a game of 59,000 files was added (Left 4 Dead 2), at 30 MB in use. With 384 MB an iPhone did not start it. */
#define OWN_ROOM ((LIBRARY_AT & 0xffffffffull) + (1ull << 32) - WINDOW_LEAST)
/* A start that did not come to its first picture left this file. The next one holds nothing: the app has to open. */
static char g_starting[1024]; static int g_spared;
__attribute__((constructor(101))) static void hold_places(void) {
    vmf_scan(&g_free0, FREE_FROM, 32 << 20, 0); g_main = mach_thread_self();
    const char *home = getenv("HOME"); int f = -1;
    if (home && snprintf(g_starting, sizeof g_starting, "%s/tmp/transplant-starts", home) < (int)sizeof g_starting) {
        g_spared = !access(g_starting, F_OK);
        if (!g_spared && (f = open(g_starting, O_CREAT | O_WRONLY, 0600)) >= 0) close(f);
    }
    if (g_spared) return;
    places_window(WINDOW_LEAST);
    for (int k = 0; k < 2; k++) places_take(g_want[k].a, g_want[k].e, 1 << 20);
    places_leave(LIBRARY_AT - OWN_ROOM, LIBRARY_AT);
}
/* The app is on the screen. */
void w64_app_started(void) { if (g_starting[0]) unlink(g_starting); g_starting[0] = 0; }
/* Around the loading of a game's library of `size` bytes, and with 0 it is over. */
void w64_library_room(uint64_t size) { if (size) places_room(size, LIBRARY_AT); else places_close(); }
/* What is free, to the log: why a library did not load. */
void w64_log_free(void) { if (g_window.e) fprintf(stderr, "vm: %#llx-%#llx is kept for a 32-bit game\n", g_window.a, g_window.e); else fprintf(stderr, "vm: nothing is kept for a 32-bit game%s\n", g_spared ? ": the last start did not finish" : ""); static vmf_map now; static char t[4096]; vmf_scan(&now, FREE_FROM, 16 << 20, 0); vmf_text(t, sizeof t, &now, "\n"); fprintf(stderr, "vm: addresses end at %#llx, free in parts of 16 MB and more:\n%s", now.top, t); }
/* All of it goes back, but for the places of the game's own modules. A 32-bit game asks for its window: it stays taken, and is
   the game's from now on. {0, 0}: there was none when the app started. */
void w64_let_go(uint64_t window[2]) {
    if (window) window[0] = g_window.a, window[1] = g_window.e;
    pthread_mutex_lock(&g_places);
    for (int k = 0; k < g_nheld; k++) for (uint64_t at = g_held[k].a, e = g_held[k].e; at < e; ) {
        uint64_t stop = e, next = e;
        for (int i = 0; g_taken && app_a64[i].m; i++) {
            uint64_t a = app_a64[i].m->base, z = a + ((app_a64[i].m->size + 0x3fff) & ~0x3fffull);
            if (z > at && a < stop && g_taken[i]) stop = a > at ? a : at, next = z;
        }
        if (stop > at) vm_deallocate(mach_task_self(), (vm_address_t)at, (vm_size_t)(stop - at));
        at = next;
    }
    g_nheld = 0; g_open = (vmf_range){0, 0};
    pthread_mutex_unlock(&g_places);
}
/* The game is chosen (daisy64_a64_at): the places of its modules stay, and everything else that was held for a game is free. Once, and before
   the game's first thread is made: with all of it still held there was no room for the 8 MB of that thread's stack. */
static void take_images(void) {
    static int done; if (done++) return;
    count_modules();
    if (g_window.e) places_hold(g_window);
    g_window = (vmf_range){0, 0};
    for (int i = 0; app_a64[i].m; i++) for (int k = 0; k < g_nheld; k++)
        if (app_a64[i].m->base >= g_held[k].a && app_a64[i].m->base + ((app_a64[i].m->size + 0x3fff) & ~0x3fffull) <= g_held[k].e) g_taken[i] = 1;
    w64_let_go(0);
    for (int i = 0; app_a64[i].m; i++) if (!g_taken[i]) {     /* outside of what was held, and perhaps free */
        vm_address_t dst = (vm_address_t)app_a64[i].m->base;
        g_taken[i] = vm_allocate(mach_task_self(), &dst, (vm_size_t)((app_a64[i].m->size + 0x3fff) & ~0x3fffull), VM_FLAGS_FIXED) == KERN_SUCCESS;
    }
}
void w64_places_ready(void) { take_images(); }
#else
#if TARGET_OS_MACCATALYST
#include "like_phone.h"
#endif
__attribute__((constructor(101))) static void take_images(void) {
#if TARGET_OS_MACCATALYST
    like_phone_if_asked();
#endif
    if (!app_a64) return;
    count_modules(); vmf_scan(&g_free0, FREE_FROM, 32 << 20, 0);
    for (int i = 0; app_a64[i].m; i++) {
        vm_address_t dst = (vm_address_t)app_a64[i].m->base;
        /* VM_FLAGS_FIXED without VM_FLAGS_OVERWRITE fails cleanly if anything already occupies the range. */
        g_taken[i] = vm_allocate(mach_task_self(), &dst, (vm_size_t)((app_a64[i].m->size + 0x3fff) & ~0x3fffull), VM_FLAGS_FIXED) == KERN_SUCCESS;
    }
}
#endif
/* After a failure: which modules had no room, and what is free, to the log and as text for the screen. */
static void free_report(char *err, size_t cap) {
    static vmf_map now, both; static char t[4096]; uint64_t need = 0;
    for (int i = 0; app_a64[i].m; i++) {
        uint64_t n = (app_a64[i].m->size + 0x3fff) & ~0x3fffull; need += (n + 0x2ffffff) & ~0xffffffull;
        fprintf(stderr, "vm: %s %#llx+%#llx %s\n", app_a64[i].m->name, (unsigned long long)app_a64[i].m->base, n, g_taken[i] ? "free" : "TAKEN");
        if (g_taken[i]) vm_deallocate(mach_task_self(), (vm_address_t)app_a64[i].m->base, (vm_size_t)n);   /* the program will not run */
    }
    vmf_scan(&now, FREE_FROM, 32 << 20, stderr); vmf_both(&both, &g_free0, &now, need);
    vmf_text(t, sizeof t, &g_free0, "\n"); fprintf(stderr, "vm: addresses end at %#llx; the modules need %llu MB\nvm: free at load:\n%s", now.top, need >> 20, t);
    vmf_text(t, sizeof t, &now, "\n"); fprintf(stderr, "vm: free now:\n%s", t);
    size_t k = strlen(err); if (k < cap) k += (size_t)snprintf(err + k, cap - k, "\n\nAddresses end at %#llx. Free for all modules (%llu MB):\n", now.top, need >> 20);
    if (k < cap) vmf_text(err + k, cap - k, &both, "\n");
}
#endif
#if defined(DAISY_MAC_RESOURCE_IMAGES) && !TARGET_OS_IOS
#include "mac_images.h"
#endif
static uint32_t *_Atomic *g_near;   /* near_at, below */
#include "fault_rows.h"
#ifdef DAISY_LIBRARY_HOST
/* The images of a game's modules in a file beside its library (tools/build_library.py): then `img` is where the module's is in it. They
   are mapped from there, so that they take no addresses a second time, and no memory until the program writes to them. */
static int g_images = -1; static uint64_t g_images_size;
int w64_images_from(const char *path) {
    struct stat st; if (g_images >= 0) close(g_images);
    g_images = path ? open(path, O_RDONLY | O_CLOEXEC) : -1; if (!path) return 1;
    if (g_images < 0 || fstat(g_images, &st)) return 0;
    g_images_size = (uint64_t)st.st_size; return 1; }
static int image_from_file(void *dst, uint64_t n, const a64_reg *r) {
    uint64_t at; memcpy(&at, r->img, 8); if (at & 0x3fff || at > g_images_size || n > g_images_size - at) return 0;
    return mmap(dst, (size_t)n, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_FIXED, g_images, (off_t)at) == dst; }
#endif
int w64_map_images(char *err, size_t errcap) {
#if TARGET_OS_MACCATALYST && !defined(DAISY_LIBRARY_HOST)
    like_phone_say();
#endif
    if (!app_a64) return 0;
    if (!g_near) { size_t k = 1; for (const a64_reg *r = app_a64; r->m; r++) k++; g_near = calloc(k, sizeof *g_near); }
#ifdef DAISY_LIBRARY_HOST
    take_images();
#endif
    for (const a64_reg *r = app_a64; r->m; r++) {
        uint64_t n = (r->m->size + 0x3fff) & ~0x3fffull;
#if TARGET_OS_IOS
        vm_address_t dst = (vm_address_t)r->m->base;
        kern_return_t kr = g_taken[r - app_a64] ? KERN_SUCCESS : vm_allocate(mach_task_self(), &dst, (vm_size_t)n, VM_FLAGS_FIXED);
        if (kr != KERN_SUCCESS || dst != (vm_address_t)r->m->base) {
            if (err && errcap) snprintf(err, errcap, "%s: address %#llx unavailable (%s)", r->m->name, (unsigned long long)r->m->base, mach_error_string(kr));
            if (err && errcap) free_report(err, errcap);
            return -1;
        }
#ifdef DAISY_LIBRARY_HOST
        if (g_images >= 0) {
            if (image_from_file((void *)dst, n, r)) continue;
            if (err && errcap) snprintf(err, errcap, "%s: the package's modules.img is damaged. Add the game again.", r->m->name);
            return -1;
        }
#endif
        if (n >= W64_BIG / 4) w64_disk_memory((void *)dst, n);   /* or it stays as it is */
        memcpy((void *)dst, r->img, r->m->size);
#else
        /* a hint, never MAP_FIXED: a fixed mapping would silently replace whatever is there already */
        void *p = mmap((void *)r->m->base, n, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (p != (void *)r->m->base) {
            if (p != MAP_FAILED) munmap(p, n);
            if (err && errcap) snprintf(err, errcap, "%s: address %#llx unavailable (got %p)", r->m->name, (unsigned long long)r->m->base, p);
            return -1;
        }
        if (n >= W64_BIG / 4) w64_disk_memory(p, n);   /* or it stays as it is */
#ifndef DAISY_MAC_RESOURCE_IMAGES
        memcpy(p, r->img, r->m->size);
#endif
#endif
    }
#if defined(DAISY_MAC_RESOURCE_IMAGES) && !TARGET_OS_IOS
    /* Reserve all preferred addresses before file I/O can allocate buffers. */
    for (const a64_reg *r = app_a64; r->m; r++) {
        if (load_image_resource((void *)r->m->base, r->m->size, (unsigned)(r - app_a64))) {
            if (err && errcap) snprintf(err, errcap, "%s: invalid or missing image resource", r->m->name);
            return -1;
        }
    }
#endif
#ifdef DAISY_LIBRARY_HOST
    const void *row = 0; for (const a64_reg *r = app_a64; r->m && !row; r++) if (r->code && r->code->rows != r->code->rows_end) row = r->code->rows;
    uint64_t away = rows_away(row); if (away) fprintf(stderr, "vm: %llu MB of tables stay in the game's file\n", (unsigned long long)away >> 20);
#endif
    w64_find_gaps(); return 0;
}
#ifndef DAISY_EXTERNAL_W64_IMAGES
__attribute__((constructor(101))) static void map_images(void) {
    char err[256] = {0};
    if (w64_map_images(err, sizeof err) != 0) { fprintf(stderr, "w64: %s\n", err); _exit(1); }
}
#endif
static const a64_reg *reg_at(uint64_t a) {
    if (!app_a64) return 0;
    for (const a64_reg *r = app_a64; r->m; r++) if (a - r->m->base < r->m->size) return r;
    return 0;
}

/* ---------------------------------------------------------------- the dispatcher's tables */
/* the first of a module's sorted blocks at or after an address */
static uint32_t first_at(const a64_reg *r, uint64_t a) {
    const a64_entry64 *m = r->code->map; uint32_t lo = 0, hi = r->code->count;
    while (lo < hi) { uint32_t mid = (lo + hi) / 2; if (m[mid].orig < a) lo = mid + 1; else hi = mid; }
    return lo;
}
/* A large program has a million blocks. Where each 256 bytes of a module start among them is remembered (plus one; 0: not looked up yet),
   so a search is over a few neighbours instead of the whole list. */
static uint32_t near_at(const a64_reg *r, uint64_t b) {
    size_t k = (size_t)(r - app_a64); if (!g_near) return first_at(r, r->m->base + (b << 8));
    uint32_t *t = atomic_load_explicit(&g_near[k], memory_order_acquire);
    if (!t) { uint32_t *n = calloc((r->m->size >> 8) + 2, 4); if (!n) return first_at(r, r->m->base + (b << 8)); if (atomic_compare_exchange_strong(&g_near[k], &t, n)) t = n; else free(n); }
    uint32_t v = __atomic_load_n(&t[b], __ATOMIC_RELAXED); if (!v) __atomic_store_n(&t[b], v = first_at(r, r->m->base + (b << 8)) + 1, __ATOMIC_RELAXED);
    return v - 1;
}
#define A64_CBN 4096                             /* native entry slots (w64/a64entry.h) */
__attribute__((visibility("hidden"))) uint64_t a64_cbtgt[A64_CBN];
void a64_cbslots(void);
static a64_blk block_at(uint64_t a) {
    /* one of the callback entry points below, handed back to the program (the previous filter or handler a Set...
       function returns): it stands for the program's own function */
    if (a - (uint64_t)(uintptr_t)a64_cbslots < 8 * A64_CBN) a = a64_cbtgt[(a - (uint64_t)(uintptr_t)a64_cbslots) / 8];
    const a64_reg *r = reg_at(a); if (!r) return 0;
    const a64_entry64 *m = r->code->map; uint64_t b = (a - r->m->base) >> 8; uint32_t lo = near_at(r, b), hi = near_at(r, b + 1);
    while (lo < hi) { uint32_t mid = (lo + hi) / 2; if (m[mid].orig < a) lo = mid + 1; else hi = mid; }
    if (lo == r->code->count || m[lo].orig != a) return 0;
    return m[lo].fn;
}
/* The loader may leave a delay slot untouched only if dispatch can enter it. */
int a64_has_block(uint64_t address) { return block_at(address) != NULL; }
static const a64_thunk *g_thk; static unsigned long g_nthk;
static uint8_t *g_told;   /* per function: what a64_next found out from its name. 0: nothing yet */
static int thk_cmp(const void *a, const void *b) { uintptr_t x = (uintptr_t)((const a64_thunk *)a)->fn, y = (uintptr_t)((const a64_thunk *)b)->fn; return x < y ? -1 : x > y; }
static void thk_init(void) {
    unsigned long n; const a64_thunk *t = (const void *)getsectiondata(&_mh_execute_header, "__DATA", "a64thk", &n);
    a64_thunk *s = malloc(n ? n : 1); if (n) memcpy(s, t, n); g_nthk = n / sizeof *t;
    qsort(s, g_nthk, sizeof *s, thk_cmp); g_told = calloc(g_nthk + 1, 1); g_thk = s;
}
static const a64_thunk *registered_thunk(uint64_t a) {
    static pthread_once_t once = PTHREAD_ONCE_INIT; pthread_once(&once, thk_init);
    unsigned long lo = 0, hi = g_nthk;
    while (lo < hi) { unsigned long mid = (lo + hi) / 2; if ((uint64_t)(uintptr_t)g_thk[mid].fn < a) lo = mid + 1; else hi = mid; }
    return lo < g_nthk && (uint64_t)(uintptr_t)g_thk[lo].fn == a ? &g_thk[lo] : 0;
}
int a64_registered(uint64_t a) { return registered_thunk(a) != NULL; }
extern uint64_t w64_image_function(uint64_t) __attribute__((weak_import));
static const a64_thunk *thunk_at(uint64_t a) {
    const a64_thunk *t = registered_thunk(a);
    if (t || !w64_image_function) return t;
    uint64_t fn = w64_image_function(a);
    return fn ? registered_thunk(fn) : NULL;
}

uint8_t w64_missing_tab[16 * 4096];              /* missing imports: addresses only, never run */
uint8_t w64_tramp_ret[16];                       /* the end marker of an exception handler call (seh.c reads it) */
static uint8_t a64_end[16], a64_fiber_end[16];   /* the end marker of any other call from here; a fiber's return */
uint64_t w64_missing(uint32_t i); void w64_tend(uint32_t);
__attribute__((noreturn)) void w64_raise(void *c, uint32_t code, uint32_t flags, uint32_t n, const uint64_t *p);
__attribute__((noreturn)) void w64_unwind_ex(void *c0, uint64_t target, uint64_t ip, void *r, uint64_t ret);

/* ---------------------------------------------------------------- threads */
typedef struct level { struct level *up; jmp_buf jb; uint64_t entry_rsp; } level;
static __thread cpu_t *t_cpu; static __thread level *t_lv; static __thread xmm_t t_x0;
/* the program's own stack. Windows' default reserve is 1 MB; here 8 MB on iOS, 64 MB on macOS */
#if defined(STACK_USUAL)   /* a test says it */
#elif TARGET_OS_IOS
#define STACK_USUAL (8ull << 20)
#else
#define STACK_USUAL (64ull << 20)
#endif
#define STACK_END 0x4000ull
#define STACK_LEAST (2ull << 20)
#define STACK_WHOLE (STACK_LEAST + (1 << 20))   /* one that is smaller gives nothing back */
static __thread uint64_t t_want;
/* What a thread gets that names no size. On Windows that is in the header of the program, mostly 1 MB, and more is never there. Where addresses
   are few it is that and 1 MB more, 2 MB at least and never more than STACK_USUAL: a level of Lawn Mowing Simulator 2 loaded, and then one more
   thread was refused 8 MB, although the others had given back most of theirs. What they give back lies in parts that are too small for much. */
uint64_t a64_stack_of(const uint8_t *h, uint64_t size) {   /* the start of a module's image */
    uint32_t pe; if (size < 0x1000 || h[0] != 'M' || h[1] != 'Z' || (memcpy(&pe, h + 0x3c, 4), pe > 0xf00 || memcmp(h + pe, "PE\0\0", 4)) || h[pe + 24] != 0x0b || h[pe + 25] != 2) return STACK_USUAL;
    uint64_t n; memcpy(&n, h + pe + 24 + 72, 8); if (!n || n > 256ull << 20) return STACK_USUAL;
    n = (n + (1 << 20) + 0xffff) & ~0xffffull; return n < STACK_LEAST ? STACK_LEAST : n < STACK_USUAL ? n : STACK_USUAL; }
static uint64_t usual(void) {
    static _Atomic uint64_t known; extern const w64_mod *w64_main; uint64_t n = known; if (n) return n; if (!w64_main || !w64_few()) return STACK_USUAL;   /* the first thread comes before it */
    const a64_reg *r = app_a64; while (r && r->m && r->m != w64_main) r++;
    n = r && r->m ? a64_stack_of((const uint8_t *)(uintptr_t)w64_main->base, w64_main->size) : STACK_USUAL; known = n;
    fprintf(stderr, "vm: a thread of the program has a stack of %llu KB\n", (unsigned long long)n >> 10); return n; }
/* What a thread has, in its thread block after the part that Windows defines. A thread's own variables here are gone before the block's
   destructor runs the program's code for the end of the thread (loader.c, thread_gone). */
typedef void *(*roots_lock)(void *(*)(void *), void *);
typedef struct has { cpu_t *cpu; uint8_t *stack; uint64_t size; void *alt; uint8_t *full; struct has *next;
    struct has *root_next; roots_lock gc_lock;
} has;   /* full: where the stack began, if a part was given back */
#define HAS ((has *)(w64_teb() + 0x1f00))
/* A thread that starts, before it runs anything of the program: what CreateThread was given. `exact`: with STACK_SIZE_PARAM_IS_A_RESERVATION
   it is the size of the stack, else only of its first part. Unreal starts 80 threads with 128 KB to 1 MB each, and addresses are few on iOS. */
void a64_stack_size(uint64_t bytes, int exact) {
    uint64_t n = ((bytes < 256 << 10 ? 256 << 10 : bytes) + (64 << 10) + 0xffff) & ~0xffffull;
    t_want = bytes && bytes < 1ull << 30 && (exact || n > usual()) ? n : 0;
}
/* Satisfactory has 54 threads that name no size, with 8 MB each: 430 MB of addresses, nearly all untouched. When addresses are few the
   untouched part is given back, but for as much again as was used and 2 MB at least. A thread that gets there later takes it again (stack_back).
   The first thread keeps all of its stack. Answers the bytes. */
static has *g_stacks; static pthread_mutex_t g_stackm = PTHREAD_MUTEX_INITIALIZER;
/* Mono scans the host stack itself. A translated caller can also keep a managed pointer
   in its register file or on its Windows stack. The collector owns this second list:
   never take a mutex held by a suspended thread while marking. */
static has *g_roots;
static void *root_add(void *p) { has *h = p; h->root_next = g_roots; g_roots = h; return 0; }
static void *root_drop(void *p) {
    for (has **q = &g_roots; *q; q = &(*q)->root_next)
        if (*q == p) { *q = (*q)->root_next; break; }
    return 0;
}
void a64_track_roots(roots_lock lock) {
    if (!t_cpu) return;
    has *h = HAS;
    if (h->gc_lock) return;
    pthread_mutex_lock(&g_stackm);
    h->gc_lock = lock;  /* keep this mapping stable while registered */
    pthread_mutex_unlock(&g_stackm);
    lock(root_add, h);
}
void a64_push_roots(void (*push)(void *, void *)) {
    for (has *h = g_roots; h; h = h->root_next) {
        uintptr_t low = (uintptr_t)h->stack + STACK_END, top = (uintptr_t)h->stack + h->size;
        uintptr_t sp = h->cpu->r[4] & ~(uintptr_t)7;
        push(h->cpu, h->cpu + 1);
        if (sp < low || sp > top) sp = low;
        if (sp < top) push((void *)sp, (void *)top);
    }
}
static void stack_moved(has *h, uint64_t was) { uint64_t *limit = (uint64_t *)((uint8_t *)h - 0x1f00 + 0x10); if (*limit == was) *limit = (uint64_t)h->stack + STACK_END; }
uint64_t a64_stacks_lend(void) {
    uint64_t sum = 0, p = (uint64_t)getpagesize(); static char in[8192]; pthread_mutex_lock(&g_stackm);
    for (has *h = g_stacks; h && h->next; h = h->next) {   /* the last one is the first thread's */
        if (h->gc_lock || w64_spare_in(h->stack)) continue;
        uint64_t n = h->size / p, k = 1; if (h->size < STACK_WHOLE || n > sizeof in || mincore(h->stack, h->size, in)) continue;
        while (k < n && !((uint8_t)in[k] & ~MINCORE_ANONYMOUS)) k++;   /* in memory, or compressed */
        uint64_t used = h->size - k * p, keep = ((2 * used > STACK_LEAST ? 2 * used : STACK_LEAST) + STACK_END + 0xffff) & ~0xffffull; if (keep + (1 << 20) > h->size) continue;
        uint64_t cut = h->size - keep, was = (uint64_t)h->stack + STACK_END; uint8_t *low = h->stack + cut;
        if (mprotect(low, STACK_END, PROT_NONE)) continue;
        if (munmap(h->stack, cut)) { mprotect(low, STACK_END, PROT_READ | PROT_WRITE); continue; }
        if (!h->full) h->full = h->stack; h->stack = low; h->size = keep; stack_moved(h, was); sum += cut; }
    pthread_mutex_unlock(&g_stackm); return sum; }
/* A fault at `a`: 1 if it is this thread's stack, which has that part again now. It runs in a signal handler. */
static int stack_back(uint64_t a) {
    if (!t_cpu) return 0; has *h = HAS; uint64_t low = (uint64_t)h->stack, to = (uint64_t)h->full; if (!to || a < to + STACK_END || a >= low + STACK_END) return 0;
    uint64_t from = a & ~0xffffull; from = from > to + (1 << 20) ? from - (1 << 20) : to;   /* with room for the next calls */
    pthread_mutex_lock(&g_stackm); void *p = mmap((void *)from, low - from, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, VM_MAKE_TAG(241), 0); int yes = p == (void *)from;
    if (!yes && p != MAP_FAILED) munmap(p, low - from);
    if (yes) { mprotect((void *)from, STACK_END, PROT_NONE); mprotect((void *)low, STACK_END, PROT_READ | PROT_WRITE); h->stack = p; h->size += low - from; stack_moved(h, low + STACK_END); }
    pthread_mutex_unlock(&g_stackm);
    if (!yes) { static const char t[] = "w64: a thread needs a part of its stack that was given back, and something else is there now\n"; write(2, t, sizeof t - 1); }
    return yes; }
/* The thread has run the last of the program's code. */
void a64_thread_done(void) {
    has *h = HAS; stack_t off = {.ss_flags = SS_DISABLE, .ss_size = 65536}, now;
    if (h->alt && !sigaltstack(0, &now) && now.ss_sp == h->alt && !sigaltstack(&off, 0)) free(h->alt);
    h->alt = 0;
    if (h->gc_lock) h->gc_lock(root_drop, h);
    if (h->cpu) { pthread_mutex_lock(&g_stackm); for (has **p = &g_stacks; *p; p = &(*p)->next) if (*p == h) { *p = h->next; break; } pthread_mutex_unlock(&g_stackm); w64_unmap(h->stack, h->size); free(h->cpu); }
    h->gc_lock = 0; h->root_next = 0;
    h->full = 0; h->next = 0; h->cpu = t_cpu = 0; t_lv = 0;
}
/* Where addresses are few, stacks go into the gaps between modules (disk_memory.h): those that stay whole, or, where a usual one gives a part
   back, those that are as large. Others would land in what was given back. */
static int g_gapped;
void w64_find_gaps(void) {
    if (!w64_few()) return; static vmf_map m; vmf_scan(&m, 0x100000000ull, STACK_LEAST + STACK_END, 0); uint64_t sum = 0;
    for (int i = 0; i < m.n; i++) if (m.r[i].e - m.r[i].a < W64_GAP_MOST) sum += m.r[i].e - m.r[i].a, g_gapped++, w64_gap_add(m.r[i].a, m.r[i].e);
    if (g_gapped) fprintf(stderr, "vm: %d gaps of %llu MB in all are for the threads' stacks and for blocks that fit\n", g_gapped, (unsigned long long)sum >> 20); }
static uint8_t *stack_take(uint64_t n) {
    int prot = PROT_READ | PROT_WRITE, how = MAP_PRIVATE | MAP_ANON, tag = VM_MAKE_TAG(241);
    uint8_t *p; if (g_gapped && (usual() < STACK_WHOLE ? n < STACK_WHOLE : n >= usual()) && (p = w64_gap_take(n, prot, tag, 1))) return p;
    p = mmap(0, n, prot, how, tag, 0); if (p != MAP_FAILED) return p;   /* without one the program ends */
    if ((p = w64_spare_take(n))) { if (!mprotect(p, n, prot)) return p; w64_unmap(p, n); }
    p = MAP_FAILED; for (int i = 0; i < 4 && p == MAP_FAILED && w64_make_room(n); i++) p = mmap(0, n, prot, how, tag, 0);
    return p; }
cpu_t *a64_cpu(void) {
    if (t_cpu) return t_cpu;
    w64_thread_attach();
    has *h = HAS; if (h->cpu) return t_cpu = h->cpu;
    cpu_t *c; if (posix_memalign((void **)&c, 64, sizeof *c)) abort(); memset(c, 0, sizeof *c);
    uint64_t n = t_want ? t_want : usual();
    uint8_t *s = stack_take(n + STACK_END);
    if (s == MAP_FAILED) { w64_refused("a thread's stack", n); _exit(1); }
    h->stack = s; h->size = n + STACK_END; h->cpu = c; mprotect(s, STACK_END, PROT_NONE); s += STACK_END;   /* what runs past its end stops there */
    uint8_t *teb = w64_teb();
    *(uint64_t *)(teb + 0x08) = (uint64_t)(s + n); *(uint64_t *)(teb + 0x10) = (uint64_t)s;   /* stack base and limit */
    pthread_mutex_lock(&g_stackm); h->full = 0; h->next = g_stacks; g_stacks = h; pthread_mutex_unlock(&g_stackm);
    c->r[4] = (uint64_t)(s + n) - 64;
    c->fsbase = (uint64_t)teb; c->mxcsr = 0x1f80; c->fcw = 0x27f;
    for (int k = 0; k < 8; k++) c->ftag[k] = 1;
    t_cpu = c;
    return c;
}

void a64_go(cpu_t *c);
/* one level: a call from here into the program (or to a function of ours by its address) */
static uint64_t run(uint64_t fn, int n, const uint64_t *args, const uint8_t *marker) {
    cpu_t *c = a64_cpu(); cpu_t save = *c; uint64_t fp = a64_fpcr();
    uint64_t sp = a64_frame(c, fn, n, args, (uint64_t)(uintptr_t)marker); c->depth++;
    level lv; lv.up = t_lv; lv.entry_rsp = sp; t_lv = &lv; SLOW_ENTER();
    _setjmp(lv.jb);                              /* (no signal mask: a system call per callback) a resume (exception, longjmp) into this level comes back here */
    SLOW_IN();
    a64_go(t_cpu);
    SLOW_LEAVE();
    t_lv = lv.up;
    uint64_t rax = t_cpu->r[0]; t_x0 = t_cpu->x[0];
    *t_cpu = save; a64_fpmode(fp);
    return rax;
}
uint64_t a64_call64(uint64_t fn, int n, const uint64_t *args) { return run(fn, n, args, a64_end); }
/* a Lua error (tools/luajit_bridge.c) or any other jump that skips calls into the program: the levels it jumped over are
   dropped, and the register file is put back as it was before them */
void *a64_level_mark(void) { return t_lv; }
/* xmm0 as the last call into the program left it: a callback that returns floating point (tools/cef_bridge.c) */
uint64_t a64_last_x0(void) { return t_x0.q[0]; }
void a64_level_restore(void *mark, const cpu_t *save) { t_lv = mark; if (t_cpu && save) *t_cpu = *save; }
/* continue the program at the state in the register file, on whichever level holds that stack frame */
static __attribute__((noreturn)) void resume(cpu_t *c) {
    level *l = t_lv;
    while (l && c->r[4] >= l->entry_rsp) l = l->up;
    if (!l) { fprintf(stderr, "w64: resume at %#llx: no call level holds stack %#llx\n", (unsigned long long)c->eip, (unsigned long long)c->r[4]); _exit(71); }
    t_lv = l; _longjmp(l->jb, 1);
}

/* When a translated thread blocks, the native stack stops at the dispatcher.
   Limit the candidates to addresses in loaded guest modules. */
void a64_wait_trace(void *object, int kind, unsigned count) {
    if (!t_cpu || !t_lv || !getenv("W64_WAIT_LOG")) return;
    uint64_t sp = t_cpu->r[4], words[512];
    if (sp >= t_lv->entry_rsp) return;
    vm_size_t size = t_lv->entry_rsp - sp, got = 0;
    if (size > sizeof words) size = sizeof words;
    if (vm_read_overwrite(mach_task_self(), sp, size, (vm_address_t)words, &got) != KERN_SUCCESS) return;
    char line[1200];
    int used = snprintf(line, sizeof line, "w64: long wait on %p (kind %d, %u objects), tid %#x, guest stack candidates:",
                        object, kind, count, pthread_mach_thread_np(pthread_self()));
    for (size_t i = 0; i < got / sizeof words[0] && used > 0 && used < (int)sizeof line - 1; i++) {
        const w64_mod *m = w64_mod_at(words[i]);
        if (m) used += snprintf(line + used, sizeof line - used, " %s+%#llx", m->name, (unsigned long long)(words[i] - m->base));
    }
    fprintf(stderr, "%s\n", line);
}

/* ---------------------------------------------------------------- the dispatcher */
static __attribute__((noreturn)) void no_code(cpu_t *c, uint64_t a) {
#if defined(DAISY_MAC_RESOURCE_IMAGES) && !TARGET_OS_IOS
    report_missing_block(reg_at(a), a);
#endif
    fprintf(stderr, "w64: no code at %#llx (rsp %#llx, return address %#llx)\n", (unsigned long long)a, (unsigned long long)c->r[4], (unsigned long long)LD64(0, c->r[4]));
    if (getenv("W64_NOCODE_REGS")) {
        static const char *nm[] = {"rax","rcx","rdx","rbx","rsp","rbp","rsi","rdi","r8","r9","r10","r11","r12","r13","r14","r15"};
        for (int k = 0; k < 16; k++) fprintf(stderr, "w64:   %s %#llx\n", nm[k], (unsigned long long)c->r[k]);
    }
    fflush(0); _exit(73);
}
/* The functions of Windows a program calls most only read its thread block: here as blocks of the program, which its calls
   go to like any other. TlsGetValue alone was 20,000 of the 33,000 calls a Unity game makes for a picture */
#define QUICK(nm) static A64_BLOCK void quick_##nm(A64_PARAMS)
#define QUICK_RET(v) do { rax = (v); uint64_t to = LD64(0, rsp); rsp += 8; A64_LOCALS A64_RET(to); } while (0)
extern uint32_t w64_tlsgen[];
static uint64_t g_tlsget;
QUICK(TlsGetValue) {
    uint8_t *teb = (uint8_t *)(uintptr_t)c->fsbase; uint32_t i = (uint32_t)rcx;
    if (__builtin_expect(i < 64 && W64_TEB_TLSGEN(teb)[i] == __atomic_load_n(&w64_tlsgen[i], __ATOMIC_ACQUIRE), 1)) {
        *(uint32_t *)(teb + 0x68) = 0; QUICK_RET(((uint64_t *)(teb + 0x1480))[i]); }
    __atomic_thread_fence(__ATOMIC_ACQUIRE); A64_LOCALS c->eip = g_tlsget; MUSTTAIL return a64_leave(A64_ARGS);
}
QUICK(GetCurrentThreadId) { QUICK_RET(*(uint32_t *)(uintptr_t)(c->fsbase + 0x48)); }
QUICK(GetLastError) { QUICK_RET(*(uint32_t *)(uintptr_t)(c->fsbase + 0x68)); }
static int quick(uint64_t a, const char *name) {
    static const struct { const char *name; a64_blk fn; } q[] = {{"w_KERNEL32_TlsGetValue", quick_TlsGetValue}, {"w_KERNEL32_GetCurrentThreadId", quick_GetCurrentThreadId}, {"w_KERNEL32_GetLastError", quick_GetLastError}};
    for (int k = 0; k < 3; k++) if (!strcmp(name, q[k].name)) { if (!k) { g_tlsget = a; __atomic_thread_fence(__ATOMIC_RELEASE); } a64_way_write(a64_way_of(a), a, q[k].fn); return 1; }
    return 0;
}
/* whether a function of ours may do maths of its own. These only pass numbers on, and are called the most: changing the mode takes longer than the rest of a
   call. What makes shaders is left out */
static int maths(const char *name) { static const char *const plain[] = {"w_KERNEL32_", "w_ID3D11DeviceContext_", "w_ID3D12", "w_IDXGI"};
    for (int i = 0; i < 4; i++) if (!strncmp(name, plain[i], strlen(plain[i]))) return !!strstr(name, "Pipeline");
    return 1; }
static inline int ended(uint64_t a) { return a == (uintptr_t)a64_end || a == (uintptr_t)w64_tramp_ret; }
/* the block c->eip leads to, with the registers in cpu_t. 0: a function of ours, which has run; c->eip is its return address (or
   the end of a call from here, c->eip as it was) */
static a64_blk a64_next(cpu_t *c) {
    {
        uint64_t a = c->eip;
        /* functions of ours by address, per thread, in front of the searches */
        static __thread struct { uint64_t a; const a64_thunk *t; int maths, kind; } seen[1024]; typeof(&seen[0]) e = &seen[(uint32_t)(a >> 2) * 0x9e3779b1u >> 22];
        const a64_thunk *t = e->a == a ? e->t : 0;
        if (!t) {                                   /* (the quick TlsGetValue comes here for the real one) */
            a64_blk f = a == g_tlsget ? 0 : a64_known(a); if (f) return a64_fpmode(a64_fpcr() | A64_AH), f;
            f = block_at(a);
            if (f && a - (uint64_t)(uintptr_t)a64_cbslots >= 8 * A64_CBN) a64_way_write(a64_way_of(a), a, f);
            if (f) return a64_fpmode(a64_fpcr() | A64_AH), f;
            if (ended(a)) return 0;
            if ((t = thunk_at(a))) { const char *nm = t->name ? t->name : ""; uint8_t *told = &g_told[t - g_thk], k = __atomic_load_n(told, __ATOMIC_RELAXED);
                if (!k) __atomic_store_n(told, k = 1 | !!maths(nm) << 1 | quick(a, nm) << 2 | slow_kind(nm) << 3, __ATOMIC_RELAXED); else if (k & 4) quick(a, nm);
                e->a = a; e->t = t; e->maths = k >> 1 & 1; e->kind = k >> 3; }
        }
        if (t) {
            static __thread int tr = -1;
            if (tr < 0) tr = (getenv("W64_ITRACE") ? 1 : 0) | (getenv("W64_ATTACH_LOG") ? 2 : 0);
            if (e->maths) a64_fpmode(a64_fpcr() & ~A64_AH);
            if (tr) {
                uint64_t a1 = c->r[1], a2 = c->r[2];
                if (tr & 2) w64_attach_thunk(t, c);
                else t->thunk(c);
                if (tr & 1) fprintf(stderr, "w64: call %s(%#llx, %#llx) = %#llx from %#llx\n", t->name ? t->name : "?",
                    (unsigned long long)a1, (unsigned long long)a2, (unsigned long long)c->r[0], (unsigned long long)LD64(0, c->r[4]));
            }
            else SLOW_CALL(t->name, e->kind, t->thunk(c));
        } else if (a - (uintptr_t)w64_missing_tab < sizeof w64_missing_tab) c->r[0] = w64_missing((uint32_t)((a - (uintptr_t)w64_missing_tab) / 16));
        else if (a == (uintptr_t)a64_fiber_end) { w64_tend(0); pthread_exit(0); }
        else no_code(c, a);
        c->eip = LD64(0, c->r[4]); c->r[4] += 8; a64_fpmode(a64_fpcr() | A64_AH);
        return 0;
    }
}
#ifdef DAISY_LIBRARY_HOST      /* the table is in the game's library (runtime/game_library.h) */
#undef A64_WAYS
#define A64_WAYS a64_way a64_ways[A64_NWAY]
#endif
A64_DISPATCHER(a64_next, ended, t_lv)

/* ---------------------------------------------------------------- the Windows CONTEXT */
#define CTX_REG(x, k) (*(uint64_t *)((x) + 0x78 + 8 * (k)))
#define CTX_RIP(x) (*(uint64_t *)((x) + 0xf8))
static void to_ctx(const cpu_t *c, uint8_t *x, uint64_t rip, uint64_t rsp) {
    memset(x, 0, 0x4d0);
    *(uint32_t *)(x + 0x30) = 0x10000f; *(uint32_t *)(x + 0x34) = c->mxcsr;
    *(uint16_t *)(x + 0x38) = 0x33; *(uint16_t *)(x + 0x42) = 0x2b;
    /* (a call brings no flags of its caller, so the operands may be anything: no bit of them may become the direction flag) */
    *(uint32_t *)(x + 0x44) = (f_all(c->fop, c->fres, c->fa, c->fb, c->fcf) & FL_ARITH) | 0x202 | c->df << 10;
    for (int k = 0; k < 16; k++) CTX_REG(x, k) = c->r[k];
    CTX_REG(x, 4) = rsp; CTX_RIP(x) = rip;
    *(uint16_t *)(x + 0x100) = c->fcw; *(uint32_t *)(x + 0x100 + 24) = c->mxcsr;
    memcpy(x + 0x1a0, c->x, 256);
}
/* The state of a stopped thread, for a garbage collector that scans its registers and its stack for pointers. In code of ours
   cpu_t has them; in the program's code they are wherever the compiler has them that moment. So everything the thread holds is
   put on its stack, below anything a block may have stored there already, and the stack pointer given is below that. */
void a64_thread_context(const cpu_t *c, uint8_t *x, uint32_t port) {
    enum { REGS = 31, NATIVE = 225, SPARE = 4096 };
    uint64_t v[REGS + NATIVE] = {0}, lo = LD64(0, c->fsbase + 0x10), hi = LD64(0, c->fsbase + 8), sp = c->r[4];
    arm_thread_state64_t t; mach_msg_type_number_t n = ARM_THREAD_STATE64_COUNT;
    if (thread_get_state(port, ARM_THREAD_STATE64, (thread_state_t)&t, &n) == KERN_SUCCESS) {
        memcpy(v, t.__x, sizeof t.__x);
        vm_size_t got = 0; vm_read_overwrite(mach_task_self(), arm_thread_state64_get_sp(t), NATIVE * 8, (vm_address_t)(v + REGS), &got);
    }
    if (sp > lo && sp <= hi) {                                   /* (a fiber has a stack of its own) */
        for (int k = 0; k < REGS + NATIVE; k++) if (v[k] > lo && v[k] < sp) sp = v[k];
        sp = (sp & ~15ull) - lo > SPARE + sizeof v ? (sp & ~15ull) - SPARE - sizeof v : lo;
        if (sp != lo) memcpy((void *)(uintptr_t)sp, v, sizeof v);
    }
    to_ctx(c, x, c->eip, sp);
}
static void from_ctx(cpu_t *c, const uint8_t *x) {
    for (int k = 0; k < 16; k++) c->r[k] = CTX_REG(x, k);
    c->eip = CTX_RIP(x); c->mxcsr = *(const uint32_t *)(x + 0x34);
    uint32_t fl = *(const uint32_t *)(x + 0x44);
    c->fop = FOP(F_RAW, 2); c->fres = fl & FL_ARITH; c->fa = c->fb = 0; c->df = (fl >> 10) & 1;
    memcpy(c->x, x + 0x1a0, 256);
}
/* a function of ours called by the program, which needs the program's registers rather than its arguments */
#define RAW(nm) static void raw_##nm(cpu_t *c); void nm(void) { abort(); } \
    __attribute__((used, section("__DATA,a64thk"))) static const a64_thunk r_##nm = {(void *)nm, raw_##nm, #nm}; static void raw_##nm(cpu_t *c)
/* the caller's state after the call returns: what Windows' RtlCaptureContext and RaiseException record */
static void caller_ctx(cpu_t *c, uint8_t *x) { to_ctx(c, x, LD64(0, c->r[4]), c->r[4] + 8); }
RAW(w64_RtlCaptureContext) { caller_ctx(c, (uint8_t *)(uintptr_t)c->r[1]); }
RAW(w64_RaiseException) {
    uint8_t *x = aligned_alloc(16, 0x500); caller_ctx(c, x);
    w64_raise(x, (uint32_t)c->r[1], (uint32_t)c->r[2], (uint32_t)c->r[8], (const uint64_t *)(uintptr_t)c->r[9]);
}
RAW(w64_RtlUnwindEx) {
    uint8_t *x = aligned_alloc(16, 0x500); caller_ctx(c, x);
    w64_unwind_ex(x, c->r[1], c->r[2], (void *)(uintptr_t)c->r[8], c->r[9]);
}
void w64_restore(void *x) { cpu_t *c = a64_cpu(); from_ctx(c, x); resume(c); }
uint64_t w64_call_handler(uint64_t fn, const void *a, uint64_t b, void *cc, void *d, void *resume_ctx) {
    const uint64_t args[6] = {(uintptr_t)a, b, (uintptr_t)cc, (uintptr_t)d, 0, (uintptr_t)resume_ctx};
    return run(fn, 6, args, w64_tramp_ret);
}
/* the Windows x64 jump buffer: frame, rbx, rsp, rbp, rsi, rdi, r12-r15, rip, mxcsr, fpu control, xmm6-15 */
RAW(w64_setjmp) {
    uint8_t *b = (uint8_t *)(uintptr_t)c->r[1]; static const int k[] = {3, 4, 5, 6, 7, 12, 13, 14, 15};
    *(uint64_t *)b = c->r[2];
    for (int i = 0; i < 9; i++) *(uint64_t *)(b + 8 + 8 * i) = c->r[k[i]];
    *(uint64_t *)(b + 16) = c->r[4] + 8; *(uint64_t *)(b + 80) = LD64(0, c->r[4]);
    *(uint32_t *)(b + 88) = c->mxcsr; *(uint16_t *)(b + 92) = c->fcw;
    memcpy(b + 96, &c->x[6], 160);
    c->r[0] = 0;
}
RAW(w64_longjmp) {
    const uint8_t *b = (const uint8_t *)(uintptr_t)c->r[1]; static const int k[] = {3, 4, 5, 6, 7, 12, 13, 14, 15};
    uint32_t v = (uint32_t)c->r[2];
    for (int i = 0; i < 9; i++) c->r[k[i]] = *(const uint64_t *)(b + 8 + 8 * i);
    c->mxcsr = *(const uint32_t *)(b + 88); c->fcw = *(const uint16_t *)(b + 92);
    memcpy(&c->x[6], b + 96, 160);
    c->r[0] = v ? v : 1; c->eip = *(const uint64_t *)(b + 80);
    resume(c);
}

/* ---------------------------------------------------------------- what lifted code calls */
#include "../runtime/arm64/spin.h"
int pe2_resting(int which) { return which ? pe2_spin_resting() : -1; }
void a64_unimpl(cpu_t *c, greg_t a, const char *what) {
    /* the line goes out before anything that could fault: the module lookup once faulted here (sqlite3, pcmpistri) and the
       program hung in the fault handler instead of reporting */
    char b[600]; int n = snprintf(b, sizeof b, "w64: instruction not lifted at %#llx: %s\n", (unsigned long long)a, what);
    if (n > 0) write(2, b, n < (int)sizeof b ? (size_t)n : sizeof b - 1);
    const w64_mod *m = w64_mod_at_safe(a);
    n = snprintf(b, sizeof b, "an instruction DAISY cannot translate yet (%s, at %s+%#llx)", what, m ? m->name : "?", m ? (unsigned long long)(a - m->base) : (unsigned long long)a);
    if (n > 0) { write(2, "w64: ", 5); write(2, b, n < (int)sizeof b ? (size_t)n : sizeof b - 1); write(2, "\n", 1); }
    a64_alert(b);
    (void)c; fflush(0); _exit(74);
}
void a64_trap(cpu_t *c, greg_t a, int kind) {
    /* int3, ud2, a division fault: a Windows exception at that instruction, as the processor would raise it */
    static const uint32_t code[] = {0x80000003, 0xc000001d, 0xc000001d, 0xc0000094};
    uint32_t k = kind >= 0 && kind < 4 ? code[kind] : 0xc000001d;
    if (kind == 0 && LD8(0, a) == 0xcd && LD8(0, a + 1) == 0x29) {
        fprintf(stderr, "w64: the program stopped itself (fast fail %llu) at %#llx\n", (unsigned long long)c->r[1], (unsigned long long)a);
        /* the stack can end a few hundred bytes above rsp (a failure in startup code): read only mapped pages,
           or the scan itself faults and the report is lost */
        uint64_t s = c->r[4], e = (s & ~0xfffull) + 0x1000;
        {   /* msync says "mapped", not "readable": a guard page passes it. A pipe write fails with EFAULT instead of faulting */
            int pf[2]; char t;
            if (pipe(pf) == 0) { while (e - s < 0x8000 && write(pf[1], (void *)e, 1) == 1) { e += 0x1000; read(pf[0], &t, 1); } close(pf[0]); close(pf[1]); } }
        if (getenv("W64_EXC")) { /* a debugging aid: the raw stack goes to $W64_EXC_DUMP (rsp first) */
            fprintf(stderr, "w64:   rsp %#llx rbp %#llx, %llu stack bytes\n", (unsigned long long)s, (unsigned long long)c->r[5], (unsigned long long)(e - s));
            const char *dp = getenv("W64_EXC_DUMP"); FILE *df = dp ? fopen(dp, "wb") : 0;
            if (df) { fwrite(&s, 8, 1, df); fwrite((void *)s, 1, e - s, df); fclose(df); } }
        if (getenv("W64_EXC"))   /* the return addresses still on the stack, newest first */
            for (int i = 0, k = 0; i < (int)((e - s) / 8) && k < 24; i++) { uint64_t v = ((uint64_t *)c->r[4])[i]; const w64_mod *m = w64_mod_at(v);
                if (m) { fprintf(stderr, "w64:   [rsp+%#x] %s+%#llx\n", i * 8, m->name, (unsigned long long)(v - m->base)); k++; } }
        fflush(0); _exit(71); }
    if (kind == 0 && LD8(0, a) != 0xcc) k = 0xc000001d;
    if (kind == 1) { fprintf(stderr, "w64: a branch at %#llx leaves the program's code\n", (unsigned long long)a); fflush(0); _exit(72); }
    uint8_t *x = aligned_alloc(16, 0x500); to_ctx(c, x, a, c->r[4]);
    w64_raise(x, k, 0, 0, 0);
}
/* W64_AVX=1 offers AVX to any program that was lifted whole, and W64_AVX=0 to none (a64_avx_of) */
static int a64_avx(void) {
    if (!app_a64) return 0;
    uint32_t any = 0; for (const a64_reg *r = app_a64; r->m; r++) if (r->code) any |= r->code->avx;
    return a64_avx_of(any, getenv("W64_AVX"));
}
void a64_cpuid(cpu_t *c) {
    /* what the lifter implements: SSE to SSE4.2 (with cmpxchg16b, popcnt and lzcnt, which it lifts too) */
    uint32_t leaf = (uint32_t)c->r[0], a = 0, b = 0, cx = 0, d = 0;
    int avx = a64_avx();
    if (leaf == 0) { a = avx ? 7 : 1; b = 0x756e6547; d = 0x49656e69; cx = 0x6c65746e; }
    /* edx: fpu tsc cx8 cmov fxsr sse sse2. NOT mmx (bit 23): the lifter has no MMX registers, and SDL2 picks its MMX
       blitters when the bit is set (NXEngine on arm64 stopped at the first emms) */
    /* ecx: sse3 (0), ssse3 (9), cx16 (13), sse4.1 (19), sse4.2 (20: crc32, pcmpgtq and the string compares), popcnt (23).
       tests/arm64/certify.py proves every one of these against x86 */
    else if (leaf == 1) { a = 0x000306a9; b = 0x00010800; cx = 1u << 0 | 1u << 9 | 1u << 13 | 1u << 19 | 1u << 20 | 1u << 23; d = 0x00008111 | 1u << 24 | 1u << 25 | 1u << 26;
        if (avx) cx |= 1u << 12 | 1u << 26 | 1u << 27 | 1u << 28; }   /* fma xsave osxsave avx (xgetbv answers 7) */
    else if (leaf == 7 && avx && (uint32_t)c->r[1] == 0) b = 1u << 3 | 1u << 5 | 1u << 8;   /* bmi1 avx2 bmi2 */
    else if (leaf == 0x80000000) a = 0x80000006;
    else if (leaf >= 0x80000002 && leaf <= 0x80000004) { static const char name[48] = "DAISY on Apple silicon"; uint32_t v[4]; memcpy(v, name + (leaf - 0x80000002) * 16, 16); a = v[0]; b = v[1]; cx = v[2]; d = v[3]; }
    else if (leaf == 0x80000006) cx = 256u << 16 | 6u << 12 | 64;   /* 256 KB of second-level cache in lines of 64 bytes: Unreal Engine divides by the line size */
    else if (leaf == 0x80000001) { cx = 1u << 5; d = 1u << 20 | 1u << 29; }
    c->r[0] = a; c->r[3] = b; c->r[1] = cx; c->r[2] = d;
}
uint64_t a64_rdtsc(void) { return tsc_3ghz(); }
void a64_fx(cpu_t *c, int op) { (void)op; a64_unimpl(c, c->eip, "x87 operation"); }

/* ---------------------------------------------------------------- fibers: a fiber is a saved register file */
void *a64_fiber_new(uint64_t top, uint64_t fn, uint64_t arg) {
    cpu_t *f; if (posix_memalign((void **)&f, 64, sizeof *f)) return 0;
    *f = *a64_cpu();
    uint64_t sp = (top - 0x40) & ~15ull;
    ST64(0, sp - 8, (uintptr_t)a64_fiber_end); ST64(0, sp - 16, fn);
    f->r[4] = sp - 16; f->r[1] = arg;            /* the switch "returns" into fn, whose own return ends the thread */
    return f;
}
/* called from SwitchToFiber's body: the dispatcher's return after it pops the new fiber's return address */
void a64_fiber_switch(void **save, void *to) {
    cpu_t *c = a64_cpu();
    if (!*save && posix_memalign(save, 64, sizeof *c)) abort();
    uint64_t teb = c->fsbase; memcpy(*save, c, sizeof *c); memcpy(c, to, sizeof *c); c->fsbase = teb;      /* a fiber runs on any thread */
}

/* ---------------------------------------------------------------- calls into the program from native code */
static int a64_prog(uint64_t a) { return reg_at(a) != 0 || (w64_image_function && w64_image_function(a)); }
static const a64_mod64 *a64_code_at(uint64_t a) { const a64_reg *r = reg_at(a); return r ? r->code : 0; }
#include "a64entry.h"
/* a memory fault in lifted code: the row of the instruction (runtime/arm64/pinned.h) gives its guest address, and the guest
   registers are in the registers they are passed in. An instruction with no row stored them all in cpu_t first. */
static void fault_state(cpu_t *c, const ucontext_t *uc) {
    const _STRUCT_MCONTEXT64 *m = uc->uc_mcontext; uint32_t at; a64_row late[5];
    static _Atomic uint64_t last[2];   /* a program that uses faults has them at the same place */
    uint64_t pc = m->__ss.__pc, to = last[1]; if (last[0] == pc && last[1] == to && to) { a64_fault_regs(c, to, m->__ss.__x, m->__ns.__v); return; }
    for (const a64_reg *r = app_a64; r && r->m; r++) if (rows_find(r->code->rows, r->code->rows_end, pc, &at, late)) {
        a64_fault_regs(c, to = r->m->base + at, m->__ss.__x, m->__ns.__v);
        if (late[0].pc) for (int k = 0; late[k].pc; k++) a64_late(c, late[k], m->__ns.__v); else { last[0] = 0; last[1] = to; last[0] = pc; }
        return; }
}
static __thread uint64_t t_av[2];
#ifdef DAISY_LIBRARY_HOST      /* what the loaded game says of itself (ios/AppHost64.m) */
extern const void *daisy64_code[2]; extern void (*daisy64_drop_lock)(const void *cpu);
#endif
static __attribute__((noreturn)) void a64_fault_av(cpu_t *c) {
    uint64_t info[2] = {t_av[0], t_av[1]};
#ifdef DAISY_LIBRARY_HOST
    daisy64_drop_lock(c);
#else
    a64_ulock_drop_mine(c);
#endif
    uint8_t *x = aligned_alloc(16, 0x500); to_ctx(c, x, c->eip, c->r[4]);
    w64_raise(x, 0xc0000005, 0, 2, info);
}
static int in_lifted(uint64_t pc) {
#ifdef DAISY_LIBRARY_HOST
    return pc >= (uint64_t)(uintptr_t)daisy64_code[0] && pc < (uint64_t)(uintptr_t)daisy64_code[1];
#else
    static uint64_t lo, hi;
    extern void a64lift_begin(void) __attribute__((weak_import)), a64lift_end(void) __attribute__((weak_import));
    if (!hi && a64lift_begin && a64lift_end) { lo = (uint64_t)(uintptr_t)a64lift_begin; hi = (uint64_t)(uintptr_t)a64lift_end; }   /* the run tools/daisy64.py links */
    if (!hi) { unsigned long n = 0; uint8_t *t = getsectiondata(&_mh_execute_header, "__TEXT", "__a64lift", &n); lo = (uint64_t)(uintptr_t)t; hi = lo + n; }
    return pc >= lo && pc < hi;
#endif
}
#ifdef DAISY_LIBRARY_HOST
/* An ended program's threads go on, because the app does not close with it. The ones in the program's own code are stopped there:
   they hold nothing of ours. Others wait for something, or are in a function of ours and come back to that code. */
int w64_quiet(double seconds) {
    int stopped = 0; mach_port_t me = mach_thread_self();
    for (int left = (int)(seconds / .02); left > 0; left--, usleep(20000)) {
        thread_act_array_t all; mach_msg_type_number_t count = 0;
        if (task_threads(mach_task_self(), &all, &count) != KERN_SUCCESS) break;
        for (mach_msg_type_number_t i = 0; i < count; i++) {
            thread_basic_info_data_t info; mach_msg_type_number_t n = THREAD_BASIC_INFO_COUNT;
            arm_thread_state64_t t; mach_msg_type_number_t m = ARM_THREAD_STATE64_COUNT;
            int ours = all[i] != me && thread_info(all[i], THREAD_BASIC_INFO, (thread_info_t)&info, &n) == KERN_SUCCESS && !info.suspend_count;
            if (ours && all[i] != g_main && thread_suspend(all[i]) == KERN_SUCCESS) {
                if (thread_get_state(all[i], ARM_THREAD_STATE64, (thread_state_t)&t, &m) == KERN_SUCCESS && in_lifted(arm_thread_state64_get_pc(t))) stopped++;
                else thread_resume(all[i]);
            }
            mach_port_deallocate(mach_task_self(), all[i]);
        }
        vm_deallocate(mach_task_self(), (vm_address_t)all, count * sizeof *all);
    }
    mach_port_deallocate(mach_task_self(), me);
    return stopped;
}
#endif
static struct sigaction g_prev[32];
/* The native frames of a crash as offsets in the app, for atos and the build's symbols. Only write() and a Mach read,
   which cannot fault. */
static void report_frames(const ucontext_t *uc) {
    uint64_t base = (uint64_t)(uintptr_t)&_mh_execute_header, fp = uc->uc_mcontext->__ss.__fp; char b[80]; int n;
    n = snprintf(b, sizeof b, "w64: crash in app+%#llx, called from:", uc->uc_mcontext->__ss.__pc - base); write(2, b, (size_t)n);
    uint64_t lr = uc->uc_mcontext->__ss.__lr & 0x7fffffffffull; n = snprintf(b, sizeof b, " (%#llx)", lr - base); write(2, b, (size_t)n);
    for (int i = 0; i < 40; i++) {
        uint64_t f[2]; vm_size_t got = 0;
        if (!fp || (fp & 7) || vm_read_overwrite(mach_task_self(), (vm_address_t)fp, sizeof f, (vm_address_t)f, &got) != KERN_SUCCESS || got != sizeof f) break;
        n = snprintf(b, sizeof b, " %#llx", (f[1] & 0x7fffffffffull) - base); write(2, b, (size_t)n);
        if (f[0] <= fp) break;
        fp = f[0];
    }
    write(2, "\n", 1);
}
#if TARGET_OS_IOS
/* The other ways a program ends at once: abort, a trap, an illegal instruction. iOS keeps its own report where a player
   does not find it. */
static void on_stop(int s, siginfo_t *si, void *uc) {
    char b[160]; const w64_mod *m = t_cpu ? w64_mod_at_safe(t_cpu->eip) : 0;
    int n = snprintf(b, sizeof b, "w64: stopped by signal %d; the program was last dispatched at %s+%#llx\n", s, m ? m->name : "?", m ? (unsigned long long)(t_cpu->eip - m->base) : 0ull);
    write(2, b, (size_t)n); report_frames(uc);
    sigaction(s, &g_prev[s], 0); raise(s);
}
#endif
static void on_fault(int s, siginfo_t *si, void *uc_) {
    ucontext_t *uc = uc_; uint64_t pc = uc->uc_mcontext->__ss.__pc;
    if (stack_back((uint64_t)(uintptr_t)si->si_addr)) return;
    extern int w64_image_access(uintptr_t, uintptr_t);
    if (pc != (uintptr_t)si->si_addr && w64_image_access((uintptr_t)si->si_addr, t_cpu ? t_cpu->fsbase : 0)) return;
    if (a64_entry_fault(si, uc)) return;   /* a jump to the program's code from ours (w64/a64entry.h) */
    if (t_cpu && t_lv && in_lifted(pc)) {
        /* ESR's WnR bit (ISS bit 6) says a write; Windows' first parameter is 0 for a read, 1 for a write */
        t_av[0] = (uc->uc_mcontext->__es.__esr >> 6) & 1; t_av[1] = (uint64_t)(uintptr_t)si->si_addr;
        fault_state(t_cpu, uc);
        uc->uc_mcontext->__ss.__x[0] = (uint64_t)(uintptr_t)t_cpu; uc->uc_mcontext->__ss.__pc = (uint64_t)(uintptr_t)a64_fault_av;
        return;
    }
    /* a fault inside this handler (SA_NODEFER lets it re-enter) ends the program with what is known, never a loop:
       sqlite3 once spun here for good, with SIGSEGV blocked, re-faulting on a module lookup */
    static __thread int depth; if (depth++) { static const char t[] = "w64: a second fault while reporting a fault; stopping\n"; write(2, t, sizeof t - 1); _Exit(139); }
    const w64_mod *m = t_cpu ? w64_mod_at_safe(t_cpu->eip) : 0;
    /* snprintf + write, never fprintf: the fault can land inside a stdio call that holds stderr's lock (NXEngine on
       arm64 faulted inside the unlifted-instruction report), and fprintf here then waits on it forever */
    char b[400]; int n = snprintf(b, sizeof b, "w64: fault (signal %d) at %#llx, address %p; the program was last dispatched at %#llx (%s+%#llx)\n", s,
            (unsigned long long)pc, si->si_addr, t_cpu ? (unsigned long long)t_cpu->eip : 0ull, m ? m->name : "?", m && t_cpu ? (unsigned long long)(t_cpu->eip - m->base) : 0ull);
    if (n > 0) write(2, b, n < (int)sizeof b ? (size_t)n : sizeof b - 1);
    report_frames(uc);
    n = snprintf(b, sizeof b, "it crashed (signal %d) in %s+%#llx", s, m ? m->name : "DAISY's runtime", m && t_cpu ? (unsigned long long)(t_cpu->eip - m->base) : (unsigned long long)pc);
    if (n > 0) a64_alert(b);
    depth = 0; sigaction(s, &g_prev[s], 0);
}
void w64_seh_thread(void) { stack_t ss = {HAS->alt = malloc(65536), 65536, 0}; sigaltstack(&ss, 0); }   /* a64_thread_done lets it go */
void w64_seh_init(void) {
    struct sigaction a = {0}; a.sa_sigaction = on_fault; a.sa_flags = SA_SIGINFO | SA_ONSTACK | SA_NODEFER; sigemptyset(&a.sa_mask);
    int s[] = {SIGSEGV, SIGBUS}; for (int i = 0; i < 2; i++) sigaction(s[i], &a, &g_prev[s[i]]);
#if TARGET_OS_IOS
    a.sa_sigaction = on_stop; a.sa_flags = SA_SIGINFO | SA_ONSTACK;
    int e[] = {SIGABRT, SIGILL, SIGTRAP, SIGSYS, SIGFPE}; for (int i = 0; i < 5; i++) sigaction(e[i], &a, &g_prev[e[i]]);
#endif
}
