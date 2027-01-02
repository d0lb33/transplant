#include "w64.h"
#include "providers.h"
#include "install_path.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <ctype.h>
#include <pthread.h>
#include <sched.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <time.h>
#include <sys/mman.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/time.h>
#include "processors.h"
#include <mach/mach_time.h>
#include "../runtime/ZipFS.h"
#include <malloc/malloc.h>
#include "disk_memory.h"
#include "vm_free.h"
extern const w64_mod *w64_main;
void *w64_module(const char *), *w64_proc(void *, const char *);
#define K(nm, ret, ...) W64(KERNEL32, nm, ret, __VA_ARGS__)
static void err(uint32_t e) { *(uint32_t *)(w64_teb() + 0x68) = e; }
/* Files use 0x100+fd. Event IDs fit a signed LONG and leave the low bits free
   for flags such as OVERLAPPED.hEvent's completion-port opt-out. Other
   waitable objects, including timers and completion ports, use pointers. */
static int event_id(uint64_t h) { return h >= 0x40000000 && h < 0x80000000; }
static int close_event(uint64_t h);
static void directory_closed(int fd);
typedef struct { int kind; pthread_t t; _Atomic uint32_t port;   /* kept: to ask for it takes a lock of the system, and a paused thread may hold that */
    int done; uint32_t code; int susp, nsusp; uint32_t tid; pthread_mutex_t m; pthread_cond_t c; void *f, *arg; int fd; uint64_t size;
#if W64_LIFTED
    cpu_t *guest_cpu;                /* gone when the thread is done */
#endif
    int prio, exact; uint64_t stack;  /* what CreateThread was given */
    char *title;                     /* SetThreadDescription by another thread: it takes the name when it starts or next waits */
} obj;
void w64_wake(void);
static __thread obj *g_self;
#include "../runtime/threads.h"
#include "../runtime/parking.h"
#include "../runtime/yield.h"
#include "slim_lock.h"
/* another thread's priority takes effect when it starts or next waits; the first thread keeps its class at normal */
static __thread int t_prio; static void title_self(void) { if (g_self && __atomic_load_n(&g_self->title, __ATOMIC_RELAXED)) { char *s = __atomic_exchange_n(&g_self->title, 0, __ATOMIC_ACQUIRE); if (s) { pthread_setname_np(s); free(s); } } }
static void prio_self(void) { if (g_self && g_self->prio != t_prio) thread_qos(t_prio = g_self->prio); title_self(); }
int w64_thread_prio(void) { return g_self ? g_self->prio : 0; }   /* what the program gave this thread */
static obj *tobj(obj *o);
#if W64_LIFTED
#define FIRST(o) a64_stack_size((o)->stack, (o)->exact)
#define LAST(o) ((o)->guest_cpu = 0)
#else
#define FIRST(o) ((void)0)
#define LAST(o) ((void)0)
#endif
void w64_tend(uint32_t r) { obj *o = g_self; if (!o) return; pthread_mutex_lock(&o->m); LAST(o); o->code = r; __atomic_store_n(&o->done, 1, __ATOMIC_RELEASE); pthread_cond_broadcast(&o->c); pthread_mutex_unlock(&o->m); w64_wake(); }
K(ExitThread, void, uint32_t r) { w64_tend(r); pthread_exit(0); }
K(FreeLibraryAndExitThread, void, void *h, uint32_t r) { w64_tend(r); pthread_exit(0); }
static obj *g_th[1024]; static pthread_mutex_t g_thm = PTHREAD_MUTEX_INITIALIZER;
static void reg(obj *o) {
    o->port = pthread_mach_thread_np(pthread_self());
#if W64_LIFTED
    o->guest_cpu = a64_cpu();
#endif
    uint64_t t; pthread_threadid_np(0, &t); o->tid = (uint32_t)t; pthread_mutex_lock(&g_thm); for (int i = 0; i < 1024; i++) if (!g_th[i] || g_th[i]->done) { g_th[i] = o; break; } pthread_mutex_unlock(&g_thm); }
static void *trun(void *p) { obj *o = p; g_self = o; { char nm[40]; snprintf(nm, sizeof nm, "game %p", o->f); pthread_setname_np(nm); } FIRST(o); w64_thread_attach(); reg(o); pthread_mutex_lock(&o->m); while (o->susp) pthread_cond_wait(&o->c, &o->m); pthread_mutex_unlock(&o->m); title_self(); t_prio = o->prio; thread_qos(t_prio); uint32_t r = ((WINAPI64 uint32_t (*)(void *))A64_FN(o->f))(o->arg); pthread_mutex_lock(&o->m); LAST(o); o->code = r; __atomic_store_n(&o->done, 1, __ATOMIC_RELEASE); pthread_cond_broadcast(&o->c); pthread_mutex_unlock(&o->m); w64_wake(); return 0; }
static uint64_t thr(void *f, void *arg, uint32_t *id, uint64_t stk, int susp, int exact) {
    obj *o = calloc(1, sizeof *o); o->stack = stk; o->exact = exact; o->susp = susp; o->kind = 1; o->f = f; o->arg = arg; pthread_mutex_init(&o->m, 0); pthread_cond_init(&o->c, 0);
    pthread_attr_t a; pthread_attr_init(&a); thread_stack(&a, stk); pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
    size_t ours = 0; pthread_attr_getstacksize(&a, &ours); int no = pthread_create(&o->t, &a, trun, o);
    for (int i = 0; no && i < 4 && w64_make_room(ours); i++) no = pthread_create(&o->t, &a, trun, o);   /* the stack of ours found no room */
    if (no) { if (getenv("W64_NTRACE")) fprintf(stderr, "w64: CreateThread: pthread_create failed (%s)\n", strerror(no)); free(o); return 0; }
    o->port = pthread_mach_thread_np(o->t); uint64_t t; pthread_threadid_np(o->t, &t); if (id) *id = (uint32_t)t;
    { const char *e = getenv("W64_NTRACE"); if (e && atoi(e) >= 2) fprintf(stderr, "w64: CreateThread(start %p%s) = %p\n", f, susp ? ", suspended" : "", (void *)o); }
    return (uint64_t)o; }
uint64_t w64_thread(void *f, void *arg, uint32_t *id, uint64_t stk) { return thr(f, arg, id, stk, 0, 0); }
uint64_t w64_thread_fl(void *f, void *arg, uint32_t *id, uint64_t stk, uint32_t fl) { return thr(f, arg, id, stk, fl >> 2 & 1, fl >> 16 & 1); }
K(CreateThread, uint64_t, void *sa, uint64_t stk, void *f, void *arg, uint32_t fl, uint32_t *id) { return w64_thread_fl(f, arg, id, stk, fl); }
uint32_t w64_wait1(void *, uint32_t); void w64_wake(void);
K(WaitForSingleObject, uint32_t, void *o, uint32_t ms) { return w64_wait1(o, ms); }
void w64_timer_close(void *);
void w64_unname(uint64_t);
/* FILE_FLAG_DELETE_ON_CLOSE: the path to remove when the handle closes. Qt's QLockFile relies on it, and a lock that
   outlived its unlock made every later QSettings write in Audacity wait on it forever. */
static char *g_doc[0x10000 - 0x100];
/* named pipes: below, after the events they signal */
static int pipe_is(int fd); static void pipe_close(int fd); static uint64_t pipe_open(const char *name); static void share_close(int fd);
static int pipe_rw(int fd, void *b, uint32_t n, uint32_t *got, uint64_t *ov, int wr);
#if TARGET_OS_IOS
#include "keep_log.h"
#else
#define keeplog_close(fd) 0
#define keeplog_open(fd, writes) (void)0
#define keeplog_dup(from, to) (void)0
#define keeplog_write(fd, b, n) (void)0
#endif
K(CloseHandle, int, uint64_t h) { if (event_id(h)) return close_event(h); if (h > 0x10000) w64_unname(h); w64_timer_close((void *)h);
    if (h >= 0x100 && h < 0x10000) directory_closed((int)h - 0x100);
    if (h >= 0x100 && h < 0x10000 && keeplog_close((int)h - 0x100)) return 1;
    if (h >= 0x100 && h < 0x10000) { pipe_close((int)h - 0x100); share_close((int)h - 0x100); void w64_iocp_forget(uint64_t); w64_iocp_forget(h); int r = !close((int)h - 0x100); char *d = g_doc[h - 0x100]; if (d) { g_doc[h - 0x100] = 0; unlink(d); free(d); } return r; }
    return 1; }
/* condition variables live in the program's 8-byte slot as a pointer */
/* each has a wake count: a sleeper with a slim lock reads it under g_cvm before it lets the lock go, so a wake that
   comes between the two is never lost (the slim-lock form used to re-check every 2 ms and never time out) */
typedef struct { pthread_cond_t c; uint64_t gen; } cvobj;
static pthread_mutex_t g_cvm = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t *cvp(void **v) { static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER; if (!__atomic_load_n(v, __ATOMIC_ACQUIRE)) { pthread_mutex_lock(&m); if (!*v) { cvobj *c = calloc(1, sizeof *c); pthread_cond_init(&c->c, 0); __atomic_store_n(v, c, __ATOMIC_RELEASE); } pthread_mutex_unlock(&m); } return *v; }
K(InitializeConditionVariable, void, void **v) { *v = 0; }
K(WakeConditionVariable, void, void **v) { cvobj *c = (cvobj *)cvp(v); pthread_mutex_lock(&g_cvm); c->gen++; pthread_cond_signal(&c->c); pthread_mutex_unlock(&g_cvm); }
K(WakeAllConditionVariable, void, void **v) { cvobj *c = (cvobj *)cvp(v); pthread_mutex_lock(&g_cvm); c->gen++; pthread_cond_broadcast(&c->c); pthread_mutex_unlock(&g_cvm); }
K(SleepConditionVariableCS, int, void **v, pthread_mutex_t **cs, uint32_t ms) {
    if (ms == 0xffffffff) return !pthread_cond_wait(cvp(v), *cs);
    struct timespec ts = {ms / 1000, ms % 1000 * 1000000}; if (pthread_cond_timedwait_relative_np(cvp(v), *cs, &ts)) { err(1460); return 0; } return 1; }
K(InitializeCriticalSectionAndSpinCount, int, pthread_mutex_t **c, uint32_t n) { pthread_mutexattr_t a; pthread_mutexattr_init(&a); pthread_mutexattr_settype(&a, PTHREAD_MUTEX_RECURSIVE); *c = malloc(sizeof **c); pthread_mutex_init(*c, &a); return 1; }
static uint8_t g_tlsu[1088];   /* 64 slots in the thread block, the rest behind its expansion pointer */
static uint64_t *tlsp(uint32_t i, int make) { uint8_t *t = w64_teb(); if (i < 64) return (uint64_t *)(t + 0x1480) + i; uint64_t **x = (uint64_t **)(t + 0x1780); if (!*x && make) *x = calloc(1024, 8); return *x ? *x + (i - 64) : 0; }
/* A new slot reads 0 on EVERY thread, as on Windows, not just on the one that allocated it: each slot has a generation,
   bumped by TlsAlloc and TlsFree, and a thread's value counts only if it was stored under the current generation.
   Without it, a slot freed and handed out again kept the old owner's value on other threads (a stale pointer read
   back as a live object). */
uint32_t w64_tlsgen[1088];   /* (w64/a64glue.c reads the first 64 as well) */
static uint32_t *tlsgen(uint32_t i) { static __thread uint32_t more[1088 - 64]; return i < 64 ? W64_TEB_TLSGEN(w64_teb()) + i : more + (i - 64); }
K(TlsAlloc, uint32_t, void) { for (uint32_t i = 0; i < 1088; i++) if (!__sync_lock_test_and_set(&g_tlsu[i], 1)) { __atomic_add_fetch(&w64_tlsgen[i], 1, __ATOMIC_SEQ_CST); *tlsp(i, 1) = 0; *tlsgen(i) = w64_tlsgen[i]; return i; } err(259); return 0xffffffff; }
K(TlsFree, int, uint32_t i) { if (i >= 1088 || !g_tlsu[i]) { err(87); return 0; } __atomic_add_fetch(&w64_tlsgen[i], 1, __ATOMIC_SEQ_CST); g_tlsu[i] = 0; return 1; }
K(TlsGetValue, uint64_t, uint32_t i) { if (i >= 1088) { err(87); return 0; } err(0); uint64_t *p = tlsp(i, 0); if (!p) return 0;
    if (*tlsgen(i) != __atomic_load_n(&w64_tlsgen[i], __ATOMIC_ACQUIRE)) { *p = 0; *tlsgen(i) = w64_tlsgen[i]; } return *p; }
K(TlsSetValue, int, uint32_t i, uint64_t v) { if (i >= 1088) { err(87); return 0; } *tlsgen(i) = __atomic_load_n(&w64_tlsgen[i], __ATOMIC_ACQUIRE); *tlsp(i, 1) = v;
    return 1; }
K(SetLastError, void, uint32_t e) { err(e); }
K(EncodePointer, void *, void *p) { return p; }
K(DecodePointer, void *, void *p) { return p; }
K(GetCurrentProcessId, uint32_t, void) { return getpid(); }
K(GetCurrentThreadId, uint32_t, void) { return *(uint32_t *)(w64_teb() + 0x48); }
K(GetSystemTimeAsFileTime, void, uint64_t *t) { struct timeval v; gettimeofday(&v, 0); *t = (v.tv_sec * 1000000ull + v.tv_usec) * 10 + 116444736000000000ull; }
K(QueryPerformanceCounter, int, int64_t *v) { *v = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 100; return 1; }
K(QueryPerformanceFrequency, int, int64_t *v) { *v = 10000000; return 1; }
K(GetTickCount, uint32_t, void) { return (uint32_t)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000); }
K(GetTickCount64, uint64_t, void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000; }
K(TerminateProcess, int, void *p, uint32_t c) { fprintf(stderr, "w64: TerminateProcess(%u) from %p\n", c, __builtin_return_address(0)); fflush(0); _exit(c); }
/* lock-free list: one lock is enough for correctness */
/* the program's own folder (W64_SUB below the install directory), the current folder, and full names with . and .. taken out */
/* a system DLL's file name: a .NET program reads the file's version (RichTextBox reads MsftEdit.dll's) through its own
   file functions, so in DAISY_MANAGED it names a file that exists, the program's own */
#define W64_PATHFMT "%s\\%s"
#ifdef DAISY_MANAGED
#define W64_NATNAME(h) (w64_main ? w64_main->name : "app.exe")
#else
#define W64_NATNAME(h) ((const char *)(h))
#endif
const char *w64_exedir(void) { static char b[512];
    if (!b[0]) { const char *s = getenv("W64_SUB"); snprintf(b, 512, "%s%s%s", w64_install_dir(), s && *s ? "\\" : "", s ? s : ""); for (char *q = b; *q; q++) if (*q == '/') *q = '\\'; } return b; }
/* getcwd and F_GETPATH give physical paths. Match the resolved install directory
   at a component boundary, so a sibling with the same prefix stays outside.
   Return whether the root was available. Without one, cwd defaults to the install directory. */
static int host_to_windows(const char *path, char *out, size_t size) {
    char root[PATH_MAX];
    const char *dir = getenv("W64_ROOT");
    size_t n = dir && realpath(dir, root) ? strlen(root) : 0;
    if (n && !strncmp(path, root, n) && (!path[n] || path[n] == '/'))
        snprintf(out, size, "%s%s", w64_install_dir(), path + n);
    else
        snprintf(out, size, "C:%s", path);
    for (char *q = out; *q; q++) if (*q == '/') *q = '\\';
    return n != 0;
}
const char *w64_cwdwin(void) {
    static __thread char b[1100];
    char cwd[PATH_MAX];
    return getcwd(cwd, sizeof cwd) && host_to_windows(cwd, b, sizeof b) ? b : w64_install_dir();
}
int w64_fullpath(const char *n, char *o, int c) {
    char t[2300];
    if (!strncmp(n, "\\\\", 2) || !strncmp(n, "//", 2)) return snprintf(o, c, "%s", n);
    /* C: and C:child start at the current directory on C. Only C:\ starts
       at its root. C is the one drive for which we keep a working directory. */
    if ((n[0] == 'C' || n[0] == 'c') && n[1] == ':' && !w64_sep(n[2]))
        snprintf(t, sizeof t, "%s%s%s", w64_cwdwin(), n[2] ? "\\" : "", n + 2);
    else if (n[0] && n[1] == ':') snprintf(t, sizeof t, "%s", n);
    else if (w64_sep(n[0])) snprintf(t, sizeof t, "C:%s", n);
    else snprintf(t, sizeof t, "%s\\%s", w64_cwdwin(), n);
    for (char *q = t; *q; q++) if (*q == '/') *q = '\\';
    size_t tl = strlen(t);
    int slash = tl > 3 && t[tl - 1] == '\\', k;
    o[0] = t[0]; o[1] = ':'; k = 2; char *p = t + 2, *seg; while ((seg = strsep(&p, "\\"))) { if (!*seg || !strcmp(seg, ".")) continue; if (!strcmp(seg, "..")) { while (k > 2 && o[--k] != '\\') ; if (k < 2) k = 2; continue; } if (k + (int)strlen(seg) + 2 >= c) break; o[k++] = '\\'; strcpy(o + k, seg); k += strlen(seg); } if (k == 2 || slash) o[k++] = '\\'; o[k] = 0; return k; }
static void nar(const uint16_t *w, char *b, int n) { int i = 0; for (; w[i] && i < n - 1; i++) b[i] = (char)w[i]; b[i] = 0; }
K(GetModuleHandleW, void *, const uint16_t *n) {
    char b[1024];
    if (n) nar(n, b, sizeof b);
    return w64_module_handle(n ? b : NULL);
}
/* LOAD_LIBRARY_SEARCH_SYSTEM32 alone leaves the game's folder out, so a proxy gets the library it stands in for */
static void *load_from(const char *n, uint32_t fl) {
    char s[1100];
    if (w64_has_providers() && (fl & 0x1f00) == 0x800 && !strpbrk(n, "/\\")) { snprintf(s, sizeof s, "C:\\Windows\\System32\\%s", n); n = s; }
    return w64_module(n);
}
K(LoadLibraryExW, void *, const uint16_t *n, void *f, uint32_t fl) { char b[1024]; nar(n, b, 1024); void *h = load_from(b, fl); if (!h && !w64_has_providers()) err(126); return h; }
K(LoadLibraryExA, void *, const char *n, void *f, uint32_t fl) { void *h = load_from(n, fl); if (!h && !w64_has_providers()) err(126); return h; }
K(FreeLibrary, int, void *h) { return 1; }
/* a module's file name with the case it has on disk. Module names are kept in lower case (Windows finds a DLL
   whatever its case), but a program builds paths from its own file name: Unity takes "<exe>_Data" from it, and a
   lower-case "kuppi's jenga game_Data" made Mono load the same assembly twice under two paths (it compares paths
   by case), so the second copy had no ahead-of-time code. The file is asked for its real path (F_GETPATH); a file
   that is not there keeps the stored name. */
#include <dirent.h>
static int hpath(const char *w, char *o, int n);
static int mod_u16(const char *s, uint16_t *o, int n) {   /* UTF-8 to UTF-16 with its NUL; returns the units before it */
    const uint8_t *p = (const uint8_t *)s; int k = 0;
    while (*p && k < n - 2) { uint32_t c = *p++;
        if (c >= 0xf0 && p[0] && p[1] && p[2]) { c = (c & 7) << 18 | (p[0] & 63) << 12 | (p[1] & 63) << 6 | (p[2] & 63); p += 3; }
        else if (c >= 0xe0 && p[0] && p[1]) { c = (c & 15) << 12 | (p[0] & 63) << 6 | (p[1] & 63); p += 2; }
        else if (c >= 0xc0 && p[0]) { c = (c & 31) << 6 | (p[0] & 63); p += 1; }
        if (c > 0xffff) { c -= 0x10000; o[k++] = 0xd800 | c >> 10; o[k++] = 0xdc00 | (c & 0x3ff); } else o[k++] = c; }
    o[k] = 0; return k; }
static const char *mod_realcase(const char *nm) {
    static struct { const char *k; char v[256]; } c[64]; static int nc; static pthread_mutex_t lk = PTHREAD_MUTEX_INITIALIZER;
    const char *r = nm; pthread_mutex_lock(&lk);
    for (int i = 0; i < nc; i++) if (c[i].k == nm) { r = c[i].v; goto out; }
    { char w[600], h[1024], pth[PATH_MAX]; snprintf(w, sizeof w, W64_PATHFMT, w64_exedir(), nm);
      if (nc < 64 && hpath(w, h, sizeof h)) { int fd = open(h, O_RDONLY); if (fd >= 0) {
          if (!fcntl(fd, F_GETPATH, pth)) { const char *b = strrchr(pth, '/'); if (b && !strcasecmp(b + 1, nm)) { c[nc].k = nm; snprintf(c[nc].v, 256, "%s", b + 1); r = c[nc++].v; } }
          close(fd); } } }
    /* the file is not in the folder (a converted program ships no .exe): the case comes from the folder's listing,
       an entry with the same name, or for a program its <name>_Data folder (Unity's), whose stem is the program's */
    if (r == nm && nc < 64) { char h[1024]; const char *dot = strrchr(nm, '.'); size_t stem = dot ? (size_t)(dot - nm) : strlen(nm);
        char w[600]; snprintf(w, sizeof w, "%s", w64_exedir());
        DIR *d = hpath(w, h, sizeof h) ? opendir(h) : 0; struct dirent *e;
        while (d && (e = readdir(d))) {
            size_t n = strlen(e->d_name);
            if (!strcasecmp(e->d_name, nm)) { snprintf(c[nc].v, 256, "%s", e->d_name); c[nc].k = nm; r = c[nc++].v; break; }
            if (stem && n == stem + 5 && !strncasecmp(e->d_name, nm, stem) && !strcasecmp(e->d_name + stem, "_Data")) {
                snprintf(c[nc].v, 256, "%.*s%s", (int)stem, e->d_name, dot ? dot : ""); c[nc].k = nm; r = c[nc++].v; break; } }
        if (d) closedir(d); }
out: pthread_mutex_unlock(&lk); return r; }
const char *w64_mod_realcase(const char *nm) { return mod_realcase(nm); }   /* loader.c: argv[0] */
static int module_path(const w64_mod *m, const char *name, char s[512]) {
    extern const char *w64_planned_path(const w64_mod *);
    const char *base = w64_exedir(), *file = m ? w64_planned_path(m) : NULL;
    if (file) base = w64_install_dir();
#ifndef DAISY_MANAGED
    extern const char *w64_native_image(uint64_t);
    if (!m && (file = w64_native_image((uintptr_t)name))) base = "C:\\Windows\\System32";
#endif
    int n = snprintf(s, 512, W64_PATHFMT, base, file ? file : mod_realcase(name));
    for (char *q = s; *q; q++) if (*q == '/') *q = '\\';
    if (w64_log_modules()) fprintf(stderr, "w64: module path %s%s\n", s, n >= 512 ? " (truncated)" : "");
    return n >= 512 ? 511 : n;
}
K(GetModuleFileNameA, uint32_t, void *h, char *b, uint32_t n) { const char *nm = w64_main ? w64_main->name : "app.exe"; const w64_mod *w64_mod_at(uint64_t), *q = h ? w64_mod_at((uint64_t)h) : 0; if (q) nm = q->name; else if (h && (uint64_t)h > 0x10000) nm = W64_NATNAME(h); char s[512]; int k = module_path(h ? q : w64_main, nm, s); for (int i = 0; i <= k && i < (int)n; i++) b[i] = s[i]; if (k >= (int)n) { if (n) b[n - 1] = 0; err(122); return n; } return k; }
K(GetModuleFileNameW, uint32_t, void *h, uint16_t *b, uint32_t n) { const char *nm = w64_main ? w64_main->name : "app.exe"; const w64_mod *w64_mod_at(uint64_t), *q = h ? w64_mod_at((uint64_t)h) : 0; if (q) nm = q->name; else if (h && (uint64_t)h > 0x10000) nm = W64_NATNAME(h); char s[512]; module_path(h ? q : w64_main, nm, s); uint16_t t[512]; int k = mod_u16(s, t, 512); for (int i = 0; i <= k && i < (int)n; i++) b[i] = t[i]; if (k >= (int)n) { if (n) b[n - 1] = 0; err(122); return n; } return k; }
K(GetSystemInfo, void, uint32_t *s) { memset(s, 0, 48); s[0] = 9; s[1] = 4096; ((uint64_t *)s)[1] = 0x10000; ((uint64_t *)s)[2] = W64_USER_END - 1; int n = ncpu(); ((uint64_t *)s)[3] = processor_mask(n); s[8] = n; s[9] = 8664; s[10] = 0x10000; ((uint16_t *)s)[22] = 6; }
/* what the system lets this app use before it stops it, or 0 where only the machine is the limit. A program that asks how
   much memory there is chooses what to load by the answer. */
#include <mach/mach.h>
#if TARGET_OS_IOS
#include <os/proc.h>
#endif
uint64_t w64_memory_limit(void) {
    static _Atomic uint64_t known; uint64_t l = known; if (l) return l == 1 ? 0 : l;
    const char *e = getenv("W64_MEMORY_MB"); l = e ? strtoull(e, 0, 0) << 20 : 0;
#if TARGET_OS_IOS
    if (!l) { task_vm_info_data_t v = {0}; mach_msg_type_number_t n = TASK_VM_INFO_COUNT; task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&v, &n); uint64_t left = os_proc_available_memory(); if (left) l = left + v.phys_footprint; }
#endif
    known = l ? l : 1; return l; }
/* the memory there is, what a program could still get of it, and what this one holds. A program chooses what to load, and what to let
   go of, by these. Available is what the system can hand out without swapping: free pages and those it can drop. */
void w64_memory_now(uint64_t *total, uint64_t *left, uint64_t *mine) {
    uint64_t m = 0, l = w64_memory_limit(), a = 0; size_t z = 8; sysctlbyname("hw.memsize", &m, &z, 0, 0);
    task_vm_info_data_t v = {0}; mach_msg_type_number_t n = TASK_VM_INFO_COUNT; task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&v, &n);
    static _Atomic unsigned host; if (!host) host = mach_host_self();
    vm_statistics64_data_t h = {0}; n = HOST_VM_INFO64_COUNT;
    if (!host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&h, &n)) a = ((uint64_t)h.free_count + h.external_page_count + h.purgeable_count) * vm_kernel_page_size;   /* free includes what was read ahead */
    else a = m / 2;
    if (a > m) a = m;
    if (l && l < m) { m = l; a = l > v.phys_footprint ? l - v.phys_footprint : 0; }   /* the limit is this app's alone */
    if (total) *total = m; if (left) *left = a; if (mine) *mine = v.phys_footprint; }
K(GlobalMemoryStatusEx, int, uint32_t *s) {
    uint64_t m, a, sw = 0, su = 0, *q = (uint64_t *)s; w64_memory_now(&m, &a, 0);
    struct xsw_usage w; size_t z = sizeof w; if (!sysctlbyname("vm.swapusage", &w, &z, 0, 0)) su = w.xsu_used;
    sw = m > su ? m : su;   /* the system makes swap files as it needs them, and large blocks are files where an app has a limit (disk_memory.c) */
    s[1] = (uint32_t)((m - a) * 100 / m); q[1] = m; q[2] = a; q[3] = m + sw; q[4] = a + sw - su; q[5] = 0x7ffffffe0000ull; q[6] = q[5] / 2; return 1; }
K(GetCPInfo, int, uint32_t cp, uint32_t *i) { memset(i, 0, 20); i[0] = 1; ((uint8_t *)i)[4] = '?'; return 1; }
K(GetConsoleMode, int, void *h, uint32_t *m) { err(6); return 0; }
K(GetFileType, uint32_t, uint64_t h) {
    struct stat s;
    if (h < 0x100 || h > 0xffff || fstat((int)h - 0x100, &s)) { err(6); return 0; }
    if (S_ISREG(s.st_mode) || S_ISDIR(s.st_mode)) return 1;   /* FILE_TYPE_DISK */
    return S_ISFIFO(s.st_mode) || S_ISSOCK(s.st_mode) ? 3 : 2;
}
static uint64_t wft(struct timespec t) { return ((uint64_t)t.tv_sec + 11644473600ull) * 10000000ull + t.tv_nsec / 100; }
static uint32_t wattr(const struct stat *s) { return S_ISDIR(s->st_mode) ? 0x10 : s->st_mode & 0222 ? 0x80 : 1; }
K(GetFileInformationByHandle, int, uint64_t h, uint8_t *o) { struct stat s; if (h < 0x100 || h > 0xffff || fstat((int)h - 0x100, &s)) { err(6); return 0; } memset(o, 0, 52); uint32_t v = wattr(&s); memcpy(o, &v, 4); uint64_t t[3] = {wft(s.st_birthtimespec), wft(s.st_atimespec), wft(s.st_mtimespec)}; memcpy(o + 4, t, 24); v = s.st_dev; memcpy(o + 28, &v, 4); v = (uint32_t)(s.st_size >> 32); memcpy(o + 32, &v, 4); v = (uint32_t)s.st_size; memcpy(o + 36, &v, 4); v = s.st_nlink; memcpy(o + 40, &v, 4); v = (uint32_t)(s.st_ino >> 32); memcpy(o + 44, &v, 4); v = (uint32_t)s.st_ino; memcpy(o + 48, &v, 4); return 1; }
K(GetFileInformationByHandleEx, int, uint64_t h, int c, uint8_t *o, uint32_t n) { struct stat s; if (h < 0x100 || h > 0xffff || fstat((int)h - 0x100, &s)) { err(6); return 0; } static const uint8_t need[] = {40, 24, 0, 0, 0, 0, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 24}; if (c < 0 || c > 18 || !need[c]) { err(87); return 0; } if (n < need[c]) { err(24); return 0; } memset(o, 0, need[c]); uint64_t t[4] = {wft(s.st_birthtimespec), wft(s.st_atimespec), wft(s.st_mtimespec), wft(s.st_ctimespec)}; uint32_t at = wattr(&s), ln = s.st_nlink;
    if (c == 0) { memcpy(o, t, 32); memcpy(o + 32, &at, 4); } else if (c == 1) { uint64_t z[2] = {(uint64_t)s.st_blocks * 512, s.st_size}; memcpy(o, z, 16); memcpy(o + 16, &ln, 4); o[21] = S_ISDIR(s.st_mode) != 0; } else if (c == 9) memcpy(o, &at, 4); else { uint64_t z[2] = {s.st_dev, s.st_ino}; memcpy(o, z, 16); } return 1; }
K(SetConsoleCtrlHandler, int, void *f, int a) { return 1; }
K(SetPriorityClass, int, void *p, uint32_t c) { return 1; }
K(FormatMessageA, uint32_t, uint32_t f, void *s, uint32_t e, uint32_t l, char *b, uint32_t n, void *a) { return f & 0x100 ? 0 : snprintf(b, n, "Windows error %u", e); }
/* the temporary folder, both forms the same: this user's own (w64_tmpdir), written the Windows way ("\\var\\...\\T\\",
   a rooted path hpath turns back). The wide form used to say C:\\tmp\\, the shared /tmp the per-user folder exists to
   avoid, and Unity failed to make its folders under it. A buffer too small gets the size it needs, as on Windows. */
static int tmpw(char *b, int n) { int k = snprintf(b, n, "%s", w64_tmpdir()); for (char *q = b; *q; q++) if (*q == '/') *q = '\\'; return k; }
K(GetTempPathA, uint32_t, uint32_t n, char *b) { char t[200]; int k = tmpw(t, sizeof t); if (!b || (uint32_t)k + 1 > n) return k + 1; memcpy(b, t, k + 1); return k; }
K(MultiByteToWideChar, int, uint32_t cp, uint32_t fl, const uint8_t *s, int n, uint16_t *o, int cap) {
    int k = 0; if (n < 0) n = (int)strlen((char *)s) + 1;
    for (int i = 0; i < n;) { uint32_t c = s[i++]; int x = c >= 0xf0 ? 3 : c >= 0xe0 ? 2 : c >= 0xc0 ? 1 : 0; if (x) { c &= 0x3f >> x; while (x-- && i < n) c = c << 6 | (s[i++] & 63); }
        int u = c > 0xffff ? 2 : 1; if (cap) { if (k + u > cap) { err(122); return 0; } if (u == 2) { o[k] = 0xd800 + ((c - 0x10000) >> 10); o[k + 1] = 0xdc00 + ((c - 0x10000) & 0x3ff); } else o[k] = c; } k += u; }
    return k; }
K(WideCharToMultiByte, int, uint32_t cp, uint32_t fl, const uint16_t *s, int n, uint8_t *o, int cap, void *d, int *used) {
    int k = 0; if (n < 0) { n = 0; while (s[n]) n++; n++; }
    for (int i = 0; i < n; i++) { uint32_t c = s[i]; if (c >= 0xd800 && c < 0xdc00 && i + 1 < n) c = 0x10000 + ((c - 0xd800) << 10) + (s[++i] - 0xdc00); uint8_t b[4]; int u;
        if (c < 0x80) { b[0] = c; u = 1; } else if (c < 0x800) { b[0] = 0xc0 | c >> 6; b[1] = 0x80 | (c & 63); u = 2; } else if (c < 0x10000) { b[0] = 0xe0 | c >> 12; b[1] = 0x80 | (c >> 6 & 63); b[2] = 0x80 | (c & 63); u = 3; } else { b[0] = 0xf0 | c >> 18; b[1] = 0x80 | (c >> 12 & 63); b[2] = 0x80 | (c >> 6 & 63); b[3] = 0x80 | (c & 63); u = 4; }
        if (cap) { if (k + u > cap) { err(122); return 0; } memcpy(o + k, b, u); } k += u; }
    if (used) *used = 0; return k; }
K(GetProcessHeap, void *, void) { return (void *)0x7000; }
K(HeapCreate, void *, uint32_t f, uint64_t a, uint64_t b) { return (void *)0x7010; }
K(HeapDestroy, int, void *h) { return 1; }
/* The bytes between what was asked for and the end of the block (malloc_size) are kept at zero on every allocation
   and reallocation. A zero-filling reallocation can then clear from the old block's end and still leave every byte
   past the old REQUESTED size zero (the block does not remember that size). */
void *w64_zslack(void *q, uint64_t n) { if (q) { size_t z = malloc_size(q); if (z > n) memset((uint8_t *)q + n, 0, z - n); } return q; }
void *w64_rezero(void *p, uint64_t n, int zero) { size_t old = p ? malloc_size(p) : 0; uint8_t *q = w64_realloc(p, n ? n : 1); if (q && zero && n > old) memset(q + old, 0, n - old); return w64_zslack(q, n); }
K(HeapAlloc, void *, void *h, uint32_t f, uint64_t n) { return w64_alloc(n, 1); }   /* always zeroed (slack included): see msvcrt malloc */
K(HeapReAlloc, void *, void *h, uint32_t f, void *p, uint64_t n) { if (f & 0x10) { if (n > malloc_size(p)) return 0; w64_zslack(p, n); return p; } return w64_rezero(p, n, f & 8); }
K(HeapFree, int, void *h, uint32_t f, void *p) { free(p); return 1; }
K(LocalAlloc, void *, uint32_t f, uint64_t n) { return w64_zslack(w64_alloc(n, f & 0x40), n); }
K(LocalFree, void *, void *p) { free(p); return 0; }
/* reserve and commit are the same here: memory is only used when touched. Placement at 64 KB like Windows. */
/* every reservation, so VirtualFree and a later commit find it; grows with the program (a fixed 16384 entries left the
   rest unrecorded: never freed, and a commit inside them made a new mapping) */
static struct vae { uint64_t a, n, only, top, full; int open, seen, later; struct unit *units; } *g_va;   /* only: the bytes asked for, while nothing in it was committed. top: the end of what
   ever was. full: the end it had before its unused part was lent (va_lend). open: parts of it are not committed.
   seen: it was unused when addresses were few. later: nothing was committed when it was made, so units notes
   what is of each 64 KB (va_file) */
static int g_vacap, g_vatop /* one past the last in use: every search ends there */; static pthread_mutex_t g_vam = PTHREAD_MUTEX_INITIALIZER;
/* On arm64 the program's code runs as lifted blocks, never from its own pages: they are never executable, so a jump into
   them faults and is handled (a64glue.c). Executable requests become readable ones there. */
#if defined(__aarch64__)
#define PX 0
#else
#define PX PROT_EXEC
#endif
static int prot(uint32_t p) { switch (p & 0xff) { case 1: return PROT_NONE; case 2: return PROT_READ; case 4: case 8: return PROT_READ | PROT_WRITE; case 0x10: case 0x20: return PROT_READ | PX; case 0x40: case 0x80: return -1; default: return -1; } }   /* writable code (0x40/0x80) is refused: see VirtualAlloc */
/* Windows pages are 4 KB; Apple silicon pages are 16 KB. hp_lo/hp_hi widen a range to whole host pages (equal on Intel). */
static uint64_t hp_lo(uint64_t a) { uint64_t ps = (uint64_t)getpagesize(); return a & ~(ps - 1); }
static uint64_t hp_hi(uint64_t a) { uint64_t ps = (uint64_t)getpagesize(); return (a + ps - 1) & ~(ps - 1); }
#define OURS VM_MAKE_TAG(240)   /* the program's own blocks, in `perf: addresses:` */
/* One more place in the table, or -1: then the block is refused. One that was given out without a place could not be freed (Unreal stops then).
   The table has pages of its own: the system's allocator can refuse a large block while there are addresses. g_vam is held. */
#ifdef W64_TEST_LIST
static int g_novas;   /* no page for a longer list */
static int g_nofit;   /* no free part has room on a boundary */
#else
enum { g_novas = 0, g_nofit = 0 };
#endif
static int va_slot(void) {
    int i = 0; while (i < g_vatop && g_va[i].n) i++;
    if (i == g_vacap) {
        int nc = g_vacap ? g_vacap * 2 : 16384; struct vae *nv = g_novas ? MAP_FAILED : mmap(0, sizeof *nv * (size_t)nc, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, OURS, 0); if (nv == MAP_FAILED) return -1;
        if (g_va) { memcpy(nv, g_va, sizeof *nv * (size_t)g_vacap); munmap(g_va, sizeof *nv * (size_t)g_vacap); } g_va = nv; g_vacap = nc;
    }
    if (i >= g_vatop) g_vatop = i + 1;
    return i;
}
/* A program reserves far more than it uses, which costs nothing on Windows: Unreal keeps 512 MB for what lives as long as the program. An
   iPhone has about 6 GB of addresses for everything. When they get few, what a reservation never used at its end is given back, but for
   as much again as it used. va_back takes it again when the program gets there, if nothing else is in it by then. Only what the program
   does not see is put there meanwhile (disk_memory.h, w64_lend). g_vam is held. Answers the bytes. */
#define LEND (64ull << 20)
static uint64_t va_lend(int now) {
    uint64_t sum = 0;
#if W64_LIFTED
    if ((sum = a64_stacks_lend())) fprintf(stderr, "vm: %llu KB of the threads' stacks are given back\n", (unsigned long long)sum >> 10);
#endif
    for (int i = 0; i < g_vatop; i++) {
        struct vae *v = &g_va[i]; if (!v->n || !v->open || v->n < 2 * LEND || w64_spare_in((void *)v->a)) continue;
        uint64_t used = v->top - v->a; if (!used && !v->seen++ && !now) continue;   /* it may be a moment old */
        uint64_t keep = (used + (used > LEND ? used : LEND) + 0xffff) & ~0xffffull; if (keep + LEND / 4 > v->n) continue;
        uint64_t end = v->full ? v->full : v->a + v->n; if (!w64_lend(v->a + keep, end)) continue;   /* before anything can land in it */
        if (munmap((void *)(v->a + keep), v->n - keep)) { w64_lend(v->a + v->n, end); continue; }
        fprintf(stderr, "vm: %llu MB of a reservation of %llu MB are given back, %llu MB of it were used\n", (unsigned long long)(v->n - keep) >> 20, (unsigned long long)((v->full ? v->full : v->a + v->n) - v->a) >> 20, (unsigned long long)used >> 20);
        if (!v->full) v->full = v->a + v->n;
        sum += v->n - keep; v->n = keep; v->only = 0;
    }
    return sum;
}
/* The program commits up to `end` in a reservation whose last part was lent. 0: that is in use now. */
static int va_back(struct vae *v, uint64_t end) {
    uint64_t at = v->a + v->n, need = (hp_hi(end) + 0xffff) & ~0xffffull;
    for (int more = 1; more >= 0; more--) {   /* with room for the next times, or just this */
        uint64_t to = need + (more ? LEND / 4 : 0); if (to > v->full) to = v->full;
        void *p = mmap((void *)at, to - at, PROT_NONE, MAP_ANON | MAP_PRIVATE, OURS, 0);
        if (p == (void *)at) { v->n = to - v->a; w64_lend(to, v->full); return 1; }
        if (p != MAP_FAILED) munmap(p, to - at);
    }
    w64_refused("the rest of a reservation", need - at); return 0;
}
/* Only an app on iOS has few addresses; W64_FEW is for the tests: 2 does not look what is free. */
static int va_tight(void) { static int on = -1; if (on < 0) { const char *e = getenv("W64_FEW"); on = e ? atoi(e) : TARGET_OS_IOS && !TARGET_OS_MACCATALYST && !TARGET_OS_SIMULATOR; } return on; }
int w64_few(void) { return va_tight(); }
int w64_make_room(uint64_t n) {
    if (!va_tight()) return 0;
    pthread_mutex_lock(&g_vam); uint64_t had = va_lend(1); pthread_mutex_unlock(&g_vam); int kept = !had && w64_spare_lend(n);
    static _Atomic int said; if ((had || kept) && said++ < 8) fprintf(stderr, "vm: the system had no room for %llu KB: %s\n", (unsigned long long)n >> 10, had ? "what the program does not use is given back" : "it gets a part of what was kept aside");
    return had || kept; }
#ifdef W64_TEST_LIST
static void (*g_count)(vmf_use *) = vmf_count;
#else
#define g_count vmf_count
#endif
static _Atomic int g_lent, g_looking;
static void va_lend_now(void) { pthread_mutex_lock(&g_vam); if (va_lend(0)) g_lent = 1; pthread_mutex_unlock(&g_vam); }
/* What is free takes a call for each of some thousand parts, up to a tenth of a second on a slow core. The program often holds the lock of its
   own allocator meanwhile, and all its threads waited: Satisfactory stuttered every two seconds. So another thread looks, one at a time. A block
   that finds no room before that is done makes its own (VirtualAlloc, w64_make_room). */
static void va_look(void) {
    if (__c11_atomic_exchange(&g_looking, 1, 5)) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        w64_spare_back(10);   /* the system asks again after it got a part */
        vmf_use u; g_count(&u); if (u.free > 1024ull << 20) { g_looking = 0; return; }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{   /* the program may wait for g_vam */
            uint64_t had = u.free < 384ull << 20 ? w64_spare_drop() : 0; if (had) fprintf(stderr, "vm: the %llu MB for large blocks are given back: addresses are few\n", (unsigned long long)had >> 20);
            va_lend_now(); g_looking = 0; }); }); }
/* Before the program gets n bytes more. */
static void va_few(uint64_t n) {
    static _Atomic uint64_t since; int on = va_tight(); if (!on) return;
    static _Atomic int kept; if (!kept++) {   /* before they fall apart */
        vmf_use u; g_count(&u); uint64_t had = w64_spare_keep(u.most / 3); if (had) fprintf(stderr, "vm: %llu MB are kept aside for large blocks\n", (unsigned long long)had >> 20); }
    if ((since += n) < (g_lent ? 256ull : 64ull) << 20) return;
    since = 0; if (on < 2) va_look(); else va_lend_now();
}
/* What a program commits in a reservation is a piece of a file too (disk_memory.h), or it counts against the limit of iOS: all of Unity's own
   heap did. The system knows only pages of 16 KB and what they may do, so each 64 KB of the reservation notes which of its pages are
   committed, and its piece: 0 is ordinary memory. A piece is taken when nothing in its 64 KB is committed, and goes back when nothing is any more. */
struct unit { uint32_t piece; uint16_t pages; };
#define UNIT 65536ull
static uint16_t unit_pages(uint64_t u, uint64_t s, uint64_t e) {   /* of the 64 KB at u, those in s..e */
    uint64_t ps = (uint64_t)getpagesize(), a = s > u ? s - u : 0, b = e < u + UNIT ? e - u : UNIT; return b <= a ? 0 : (uint16_t)(((1u << (b - a) / ps) - 1) << a / ps); }
/* Before lo..hi (whole host pages) of v becomes accessible. */
static void va_file(struct vae *v, uint64_t lo, uint64_t hi, int pr) {
    uint64_t size = (v->full ? v->full : v->a + v->n) - v->a;
    if (!v->later) return;   /* some of it may be in use without a note */
    if ((v->a & (UNIT - 1)) || size > 64ull << 30 || (!v->units && !(v->units = calloc((size_t)((size + UNIT - 1) / UNIT), sizeof *v->units)))) { v->later = 0; return; }
    uint64_t i = (lo - v->a) / UNIT, to = (hi - v->a + UNIT - 1) / UNIT, last = v->n / UNIT;   /* a piece must not reach past the end */
    while (i < to) {
        uint64_t k = 0; while (!(pr & PROT_EXEC) && i + k < to && i + k < last && k < 256 && !v->units[i + k].pages) k++;
        uint32_t p = 0; while (k && !(p = w64_sheet_take((void *)(v->a + i * UNIT), (int)k))) k /= 2;
        if (!k) k = 1;
        for (uint64_t j = i; j < i + k; j++) { if (p) v->units[j].piece = p + (uint32_t)(j - i); v->units[j].pages |= unit_pages(v->a + j * UNIT, lo, hi); }
        i += k; } }
/* s..e (whole host pages) of v is dropped: 0 if the system refuses it. What stays of a 64 KB keeps its piece, and what goes is zero when it comes back. */
static int va_drop(struct vae *v, uint64_t s, uint64_t e) {
    if (!v->units) return mmap((void *)s, e - s, PROT_NONE, MAP_ANON | MAP_PRIVATE | MAP_FIXED, OURS, 0) != MAP_FAILED;
    for (uint64_t at = s; at < e;) {
        uint64_t i = (at - v->a) / UNIT, u = v->a + i * UNIT, end = u + UNIT < e ? u + UNIT : e; struct unit *x = &v->units[i]; uint16_t gone = unit_pages(u, at, end) & x->pages;
        if (x->piece && (x->pages & ~gone)) {
            for (uint64_t p = at, ps = (uint64_t)getpagesize(); p < end; p += ps) if (gone & unit_pages(u, p, p + ps)) { if (mprotect((void *)p, ps, PROT_READ | PROT_WRITE)) return 0; memset((void *)p, 0, ps); mprotect((void *)p, ps, PROT_NONE); }
            x->pages &= ~gone; at = end; continue; }
        /* as far as nothing stays, in one step */
        uint64_t from = x->piece ? u : at, j = i, to = x->piece ? u + UNIT : end;
        while (to < e && to == v->a + (j + 1) * UNIT) { struct unit *y = &v->units[j + 1]; uint64_t z = to + UNIT < e ? to + UNIT : e; if (y->piece && (y->pages & ~unit_pages(to, to, z))) break; j++; to = y->piece ? to + UNIT : z; }
        if (mmap((void *)from, to - from, PROT_NONE, MAP_ANON | MAP_PRIVATE | MAP_FIXED, OURS, 0) == MAP_FAILED) return 0;
        for (uint64_t k = i; k <= j; k++) { struct unit *y = &v->units[k]; if (y->piece) { w64_sheet_give(y->piece); *y = (struct unit){0}; } else y->pages &= ~unit_pages(v->a + k * UNIT, at, to); }
        at = to; }
    return 1; }
/* the reservation is gone, and nothing of it is mapped */
static void va_done(struct vae *v) {
    if (!v->units) return; uint64_t n = ((v->full ? v->full : v->a + v->n) - v->a + UNIT - 1) / UNIT;
    for (uint64_t i = 0; i < n; i++) if (v->units[i].piece) w64_sheet_give(v->units[i].piece); free(v->units); v->units = 0; }
/* Windows gives an address on a boundary only by a detour: reserve A - 4096 bytes more than it takes, and keep the part that starts on one (va_trim).
   Unity asks for 512 MB this way for each region of 256, and Lawn Mowing Simulator 2 closed on an iPhone with 3951 MB free, 496 of them in one part.
   So where such a size has no room, it gets an address on the boundary already, and only the part that it will keep is behind it. The rest counts as
   lent, as after va_lend: a program that does want it gets it if it is free, or is told. 128 MB can be 64 on a boundary of 64, or 96 on one of 32:
   room for the second, on its boundary, has room for the first too. wide: only such a place, where more than one guess is right. g_vam is held.
   Answers the address, and in *has the bytes. */
static void *va_snug(uint64_t n, int wide, uint64_t *has) {
    uint64_t all = n + 4096, A = all & -all; if (A == all) A /= 2;
    if (!va_tight() || A < 1 << 20 || g_nofit) return 0;
    if (wide) { if ((A /= 8) < 1 << 20) return 0; for (int k = 0; k < 2 && !vmf_fit(all - A, A, w64_lent); k++) A *= 2; }
    for (int again = 0; again < 4; again++) {   /* another thread may be faster */
        uint64_t at = vmf_fit(all - A, A, w64_lent); if (!at) return 0;
        void *p = mmap((void *)at, all - A, PROT_NONE, MAP_ANON | MAP_PRIVATE, OURS, 0); if (p == MAP_FAILED) return 0;
        if (p == (void *)at && w64_lend(at + all - A, at + n)) {
            static int said; if (said++ < 8) fprintf(stderr, "vm: no room for %llu MB, but for the %llu MB on a boundary that the program will keep of them\n", (unsigned long long)all >> 20, (unsigned long long)(all - A) >> 20);
            *has = all - A; return p; }
        munmap(p, all - A); }
    return 0; }
/* A program that always does it (va_trim), and always for the same boundary, does not need the whole detour again: Unity asks for 64 MB, 32 of them on
   a boundary of 32, 121 times until the main menu of Lawn Mowing Simulator 2. The 32 MB of one that is gone were too small for the next one, which
   took 64 from the largest free part, until a level found no 128. So after SURE times such a request gets what it will keep, in a place that had
   room when it was last seen: between two modules, or where one was let go. To look for others takes too long here. One commit in such a
   reservation without the detour ends it. g_vam is held. */
#define SURE 8
static struct { uint64_t A; int times; } g_habit; static uint64_t g_home[256]; static int g_nhome;   /* each has A bytes, in the order of their addresses */
static void home_add(uint64_t a, uint64_t e) {
    uint64_t A = g_habit.A; if (g_habit.times < SURE || w64_spare_in((void *)a)) return;
    for (a = (a + A - 1) & ~(A - 1); a + A <= e && g_nhome < 256; a += A) { int i = g_nhome; while (i && g_home[i - 1] > a) i--; if (i && g_home[i - 1] == a) continue;
        memmove(g_home + i + 1, g_home + i, (size_t)(g_nhome++ - i) * 8); g_home[i] = a; } }
static void home_drop(int i, int k) { memmove(g_home + i, g_home + i + k, (size_t)(g_nhome - i - k) * 8); g_nhome -= k; }
static void habit(uint64_t A) {
    if (g_habit.times >= SURE || g_habit.times < 0 || !va_tight()) return; if (g_habit.A != A) g_habit.A = A, g_habit.times = 0;
    if (++g_habit.times == SURE) { uint64_t a, e; for (int i = 0; w64_gap(i, &a, &e); i++) home_add(a, e); fprintf(stderr, "vm: the program keeps its blocks on boundaries of %llu MB, and %d places between modules have room for one\n", (unsigned long long)A >> 20, g_nhome); } }
static void *va_home(uint64_t n, uint64_t *has) {
    uint64_t A = g_habit.A, all = n + 4096; if (g_habit.times < SURE || !va_tight() || all % A || all <= A || all / A > 9) return 0;
    for (int k = (int)(all / A) - 1;;) {
        int at = -1, best = 1 << 30; for (int i = 0, j; i < g_nhome; i = j) { for (j = i + 1; j < g_nhome && g_home[j] == g_home[j - 1] + A; j++) ; if (j - i >= k && j - i < best) best = j - i, at = i; }   /* the smallest that is enough */
        if (at < 0) return 0;
        uint64_t a = g_home[at]; void *p = mmap((void *)a, all - A, PROT_NONE, MAP_ANON | MAP_PRIVATE, OURS, 0);
        if (p == (void *)a && !w64_lent(p, all - A) && w64_lend(a + all - A, a + n)) { home_drop(at, k); *has = all - A; return p; }
        if (p != MAP_FAILED) munmap(p, all - A);
        int gone = 0; for (int i = 0; i < k; i++) { void *q = mmap((void *)(a + i * A), A, PROT_NONE, MAP_ANON | MAP_PRIVATE, OURS, 0); if (q != MAP_FAILED) munmap(q, A); if (q != (void *)(a + i * A)) { home_drop(at + i - gone, 1); gone++; } }
        if (!gone) home_drop(at, k); } }
int w64_has_luajit(void);
int w64_codegen(uint64_t addr, uint64_t n, uint32_t prot, const char *call, uint64_t ret); uint64_t w64_guest_ret(uint64_t host_ret);   /* w64/codegen.c */
K(VirtualAlloc, void *, uint64_t a, uint64_t n, uint32_t t, uint32_t p) {
    /* MEM_RESET (0x80000): the pages' contents are no longer needed, the range stays committed; MEM_RESET_UNDO
       (0x1000000): wanted again. Both answer the address, as on Windows (a NULL here read as out of memory). */
    if (t & 0x1080000) { if (!a || !n) { err(87); return 0; } uint64_t lo = hp_hi(a), hi = hp_lo(a + n); if ((t & 0x80000) && hi > lo) madvise((void *)lo, hi - lo, MADV_FREE); return (void *)a; }
    if ((t & 0x100000) && w64_has_luajit()) {   /* LuaJIT's code memory: refused, so it keeps running Lua in its interpreter */
        static int once; if (!once++) fprintf(stderr, "w64: LuaJIT found: its compiler stays off and Lua runs in its interpreter\n");
        err(8); return 0;
    }
    /* writable code (a run-time code generator): w64/codegen.c names the library and its generator, and either refuses
       it (one with an interpreter to fall back to) or stops the program by name */
    if ((p & 0xff) == 0x40 || (p & 0xff) == 0x80) { if (w64_codegen(a, n, p, "VirtualAlloc", w64_guest_ret((uint64_t)__builtin_return_address(0)))) { err(8); return 0; } }
    int pr = prot(p); if (pr < 0) { static int once; if (!once++) fprintf(stderr, "w64: refused: this program asked for memory to write machine code into while it runs (a run-time code generator), which DAISY does not ship; it must use its built-in path\n"); err(5); return 0; }
    if (!n || n > 1ull << 46 || a > 1ull << 47) { err(87); return 0; }
    if (a && (t & 0x2000)) { n += a & 0xffff; a &= ~0xffffull; }   /* a reservation starts on the 64 KB allocation granularity, as on Windows */
    n = ((a & 4095) + n + 4095) & ~4095ull; a &= ~4095ull; if (!a) va_few(n); pthread_mutex_lock(&g_vam); void *r = 0; uint64_t snug = 0;
    if (a && (t & 0x3000)) for (int i = 0; i < g_vatop; i++) { struct vae *v = &g_va[i]; if (!v->n || !v->full || a < v->a || a + n <= v->a + v->n || a >= v->full || (a + n > v->full && !(t & 0x2000))) continue;
        int other = 0; for (int k = 0; k < g_vatop && !other; k++) other = k != i && (g_va[k].open || v->only) && g_va[k].n && a >= g_va[k].a && a + n <= g_va[k].a + g_va[k].n;   /* it is a part of a later reservation, or of any block behind one that va_snug made */
        if (other) break; if (t & 0x2000) { pthread_mutex_unlock(&g_vam); err(487); return 0; } if (!va_back(v, a + n)) { pthread_mutex_unlock(&g_vam); err(8); return 0; } break; }
    for (int i = 0; a && i < g_vatop; i++) if (g_va[i].n && a >= g_va[i].a && a + n <= g_va[i].a + g_va[i].n) { if (t & 0x2000) { pthread_mutex_unlock(&g_vam); err(487); return 0; } if (t & 0x1000) { if (g_va[i].only && g_habit.A && g_va[i].only > g_habit.A && !((g_va[i].only + 4096) % g_habit.A)) g_habit.times = -1; g_va[i].only = 0; if (a + n > g_va[i].top) g_va[i].top = a + n; uint64_t lo = hp_lo(a), hi = hp_hi(a + n); va_file(&g_va[i], lo, hi, pr);   /* a host page shared with other Windows pages keeps read+write */
        if (mprotect((void *)lo, hi - lo, (lo != a || hi != a + n) ? pr | PROT_READ | PROT_WRITE : pr) == 0) r = (void *)a; } pthread_mutex_unlock(&g_vam); return r; }
    if (a) { uint64_t w = hp_lo(a), wn = hp_hi(a + n) - w; void *q = mmap((void *)w, wn, t & 0x1000 ? pr : PROT_NONE, MAP_ANON | MAP_PRIVATE, OURS, 0);
        if (q != (void *)w) { if (q != MAP_FAILED) munmap(q, wn); r = 0; } else { r = (void *)a; n = a + n - w; a = w; } }
    else if (!(t & 0x1000) && (r = va_home(n, &snug))) ;
    else for (int again = 0; !r && again < 3; again++) if ((t & 0x1000) && pr == (PROT_READ | PROT_WRITE) && (r = w64_pages_take(n))) ;
    else { /* well above 4 GB, where Windows puts them: engines compress pointers on that assumption */ static uint64_t hint = 0x20000000000ull; uint8_t *m = w64_map(hint, n + 0x10000, OURS); if (m == MAP_FAILED) { void *b = t & 0x1000 ? w64_spare_take(n) : 0;
        if (b) { if (!(pr == (PROT_READ | PROT_WRITE) && n >= W64_BIG && w64_disk_memory(b, n))) mprotect(b, n, pr); r = b; } else if (!(t & 0x1000) && va_tight() && ((r = va_snug(n, 1, &snug)) || (r = w64_spare_take(n)) || (r = va_snug(n, 0, &snug)))) ; else if (!va_lend(1) && !(!(t & 0x1000) && va_tight() && w64_spare_drop())) break; } else { if ((uint64_t)m >= hint && (uint64_t)m < hint + (1ull << 40)) hint = (uint64_t)m + n + 0x10000; uint64_t b = ((uint64_t)m + 0xffff) & ~0xffffull; if (b > (uint64_t)m) munmap(m, b - (uint64_t)m); uint64_t e = hp_hi((uint64_t)m + n + 0x10000), z = hp_hi(b + n); if (e > z) munmap((void *)z, e - z);   /* whole pages: another start is refused, and all of it stayed */
        if ((t & 0x1000) && !(pr == (PROT_READ | PROT_WRITE) && n >= W64_BIG && w64_disk_memory((void *)b, n))) mprotect((void *)b, n, pr); r = (void *)b; } }
    if (r) { uint64_t at = a ? a : (uint64_t)r; int i = va_slot(), all = (t & 0x1000) != 0;
        if (i < 0) { if (snug) { munmap(r, snug); w64_lend(at + n, at + n); } else if (a || !w64_pages_give(r, hp_hi(n))) w64_unmap((void *)at, hp_hi(n)); r = 0; err(8); w64_refused("the list of the program's blocks", n); }
        else g_va[i] = (struct vae){at, snug ? snug : hp_hi(n), !a && !all ? n : 0, all ? at + n : at, snug ? at + n : 0, !all, 0, !all}; } else { err(8);
        static int said; if (!a && said < 8) { said++; uint64_t sum = 0; for (int i = 0; i < g_vatop; i++) sum += g_va[i].n; fprintf(stderr, "w64: no addresses left for %llu MB (the program holds %llu MB)\n", (unsigned long long)n >> 20, (unsigned long long)sum >> 20); w64_refused("VirtualAlloc", n); } }
    if (getenv("W64_VA")) fprintf(stderr, "VA %llx+%llx t%x p%x -> %p\n", a, n, t, p, r);
    pthread_mutex_unlock(&g_vam); return r; }
/* Windows has no plain way to ask for an address on a boundary, so a program that wants n bytes on an A boundary reserves
   A - 4096 bytes more than it needs, rounds the address up, and keeps the rest for nothing. Unity takes 512 MB this way
   for each 256 MB region; a phone has a few GB of addresses for everything, and ran out while the engine started. Such a
   program then says which part it wants by decommitting exactly that part of a reservation it never committed. That
   request does nothing else, so what lies outside it is given back. */
static int va_trim(struct vae *v, uint64_t a, uint64_t n) {
    uint64_t A = v->only + 4096 - n, ps = (uint64_t)getpagesize();
    if (!v->only || !n || n >= v->only || A < 0x10000 || (A & (A - 1)) || a != ((v->a + A - 1) & ~(A - 1)) || ((a | n) & (ps - 1))) return 0;
    if (n > v->n && !va_back(v, a + n)) return 0;   /* va_snug took it for another boundary */
    uint64_t end = v->a + v->n; if (v->full) w64_lend(v->full, v->full);
    if (a > v->a) w64_unmap((void *)v->a, a - v->a);
    uint64_t rest = w64_spare_in((void *)a) ? (a + n + 0xffff) & ~0xffffull : a + n; if (end > rest) w64_unmap((void *)rest, end - rest);
    v->a = v->top = a; v->n = n; v->only = v->full = 0; habit(A); return 1;
}
/* the reservation that holds a, for VirtualQuery: neighbours look like one region to the system */
int w64_va_at(uint64_t a, uint64_t *base, uint64_t *end) {
    int ok = 0; pthread_mutex_lock(&g_vam);
    for (int i = 0; i < g_vatop && !ok; i++) if (g_va[i].n && a >= g_va[i].a && a - g_va[i].a < g_va[i].n) { *base = g_va[i].a; *end = g_va[i].a + g_va[i].n; ok = 1; }
    pthread_mutex_unlock(&g_vam); return ok;
}
K(VirtualFree, int, uint64_t a, uint64_t n, uint32_t t) { if (getenv("W64_VA")) fprintf(stderr, "VF %llx+%llx t%x\n", a, n, t); int ok = 0; pthread_mutex_lock(&g_vam); for (int i = 0; i < g_vatop; i++) if (g_va[i].n && a >= g_va[i].a && a < g_va[i].a + g_va[i].n) { if (t & 0x8000) { if (!w64_pages_give((void *)g_va[i].a, g_va[i].n) && !w64_unmap((void *)g_va[i].a, g_va[i].n)) home_add(g_va[i].a, g_va[i].a + g_va[i].n); va_done(&g_va[i]); if (g_va[i].full) w64_lend(g_va[i].full, g_va[i].full); g_va[i].n = 0; } else if (!va_trim(&g_va[i], a, n)) { uint64_t end = g_va[i].a + g_va[i].n, s = a & ~4095ull, e; if (!n) { s = g_va[i].a; e = end; } else { if (n > end - a) { if (!g_va[i].full || a + n > g_va[i].full) break; n = end - a; } e = (a + n + 4095) & ~4095ull; } s = hp_hi(s); e = hp_lo(e);   /* only whole host pages are dropped: a shared one still holds committed Windows pages */
            if (e > s && !va_drop(&g_va[i], s, e)) break; g_va[i].open = 1; } ok = 1; break; } while (g_vatop && !g_va[g_vatop - 1].n) g_vatop--;
    static int said; if (!ok && said < 8) { said++; fprintf(stderr, "w64: VirtualFree(%#llx, %#llx, %#x): no block of the program is there (%d in use, room for %d)\n", (unsigned long long)a, (unsigned long long)n, t, g_vatop, g_vacap); }
    pthread_mutex_unlock(&g_vam); if (!ok) err(487); return ok; }
K(DisableThreadLibraryCalls, int, void *h) { return 1; }
const char *w64_pgetenv(const char *); char **w64_penv(void); void w64_penv_changed(void);
K(GetEnvironmentVariableA, uint32_t, const char *n, char *b, uint32_t c) { const char *v = w64_pgetenv(n); if (!v) { err(203); return 0; } uint32_t l = (uint32_t)strlen(v); if (l >= c) return l + 1; memcpy(b, v, l + 1); return l; }   /* too small a buffer: the size with the 0 (SDL asks with none first) */
K(OutputDebugStringA, void, const char *s) { fprintf(stderr, "%s", s); }
K(GetVersion, uint32_t, void) { return 0x4a61000a; }
K(lstrcmpiA, int, const char *a, const char *b) { return strcasecmp(a, b); }
/* the registry: w64/reg.c */
K(GetFullPathNameA, uint32_t, const char *n, uint32_t c, char *b, char **fp) { char t[1100]; int k = w64_fullpath(n, t, 1100); if (!b || c <= (uint32_t)k) return k + 1; strcpy(b, t); if (fp) { char *r = strrchr(b, '\\'); *fp = r ? r + 1 : b; } return k; }
K(LCMapStringW, int, uint32_t l, uint32_t f, const uint16_t *s, int n, uint16_t *o, int c) { if (n < 0) { n = 0; while (s[n]) n++; n++; } if (!c) return n; if (c < n) { err(122); return 0; } for (int i = 0; i < n && i < c; i++) o[i] = s[i] < 128 ? (f & 0x100 ? tolower(s[i]) : f & 0x200 ? toupper(s[i]) : s[i]) : s[i]; return n; }
/* Both install paths refer to W64_ROOT, default the current directory. Handles are 0x100 + descriptor. */
#include "../runtime/ModFS.h"
static int hpath(const char *w, char *o, int n) { const char *r = getenv("W64_ROOT"); int k;
    w = w64_unprefix(w);
    /* "<the game folder or the current folder>/C:/daisy/..." - a Mac folder with a Windows path joined on (the .NET class
       library put the Mac current folder in front of "C:/daisy/x" it took for relative: Jenga's settings.json): the
       Windows path from its drive on is what was meant */
    if (w[0] == '/') { char cwd[1024]; const char *pre[2] = { r, getcwd(cwd, sizeof cwd) ? cwd : 0 };
        for (int i = 0; i < 2; i++) { size_t m = pre[i] ? strlen(pre[i]) : 0;
            if (m > 1 && !strncmp(w, pre[i], m) && w[m] == '/' && isalpha((unsigned char)w[m + 1]) && w[m + 2] == ':' && (w[m + 3] == '/' || w[m + 3] == '\\')) { w += m + 1; break; } } }
    /* the NUL device (Luanti opens io.input("NUL") unprotected: a failed open is an uncaught Lua error) */
    if (!strcasecmp(w, "NUL") || !strcasecmp(w, "NUL:")) { if (n < 10) { err(206); return 0; } strcpy(o, "/dev/null"); return 1; }
    const char *rel = w64_install_relative(w);
    if (rel) k = snprintf(o, n, "%s%s%s", r ? r : ".", *rel ? "/" : "", rel);
    else k = snprintf(o, n, "%s", w[0] && w[1] == ':' ? w + 2 : w);
    if (k < 0 || k >= n) { err(206); return 0; } for (char *q = o; *q; q++) if (*q == '\\') *q = '/';
#ifdef DAISY_MODS
    char *to = daisy_mod_path(o);
    if (to) {
        k = snprintf(o, n, "%s", to);
        free(to);
        if (k < 0 || k >= n) { err(206); return 0; }
    }
#endif
    return 1;
}
int w64_hpath(const char *w, char *o, int n) { return hpath(w, o, n); }
static int wide(const uint16_t *w, char *o, int n) { if (!w || !w_KERNEL32_WideCharToMultiByte(65001, 0, w, -1, (uint8_t *)o, n, 0, 0)) { err(206); return 0; } return 1; }
/* the Mac's errno as the Win32 error the same failure gives on Windows (a program branches on these: 3 makes the
   folder, 80 picks another name, 145 empties the folder first, 112 tells the user the disk is full) */
static uint32_t w32err(int e) {
    switch (e) {
    case ENOENT: return 2; case ENOTDIR: return 3; case EMFILE: case ENFILE: return 4; case EACCES: case EPERM: case EISDIR: return 5;
    case EBADF: return 6; case ENOMEM: return 8; case EXDEV: return 17; case EROFS: return 19; case EBUSY: case ETXTBSY: return 32;
    case EAGAIN: return 33; case EEXIST: return 80; case EINVAL: return 87; case ENOSPC: case EDQUOT: return 112; case ENOTEMPTY: return 145;
    case ENAMETOOLONG: return 206; case EPIPE: return 232; case ELOOP: return 1921; case EIO: return 1117; default: return 31; } }
static void herr(void) { err(w32err(errno)); }
/* the same, for a call on path p: a missing file whose folder is missing too is ERROR_PATH_NOT_FOUND (3), as on Windows */
static void herrp(const char *p) { int e = errno; if (e == ENOENT && p) { char d[1024]; snprintf(d, sizeof d, "%s", p); char *s = strrchr(d, '/'); if (s && s != d) { *s = 0; struct stat st; if (stat(d, &st) || !S_ISDIR(st.st_mode)) { err(3); return; } } } err(w32err(e)); }
/* share modes: Windows refuses an open that conflicts with another open handle of the same file (one opened for
   writing without FILE_SHARE_WRITE, say): ERROR_SHARING_VIOLATION. A program uses it as its single-instance or
   in-use check; without it two writers wrote over each other's data. Kept per handle: the file's identity, what the
   handle does (1 read, 2 write, 4 delete) and what it lets others do (FILE_SHARE_READ 1, WRITE 2, DELETE 4). */
static struct { dev_t dev; ino_t ino; uint8_t does, lets, on; } g_share[0x10000 - 0x100]; static pthread_mutex_t g_shm = PTHREAD_MUTEX_INITIALIZER;
static int share_open(int fd, uint32_t acc, uint32_t sh) {
    struct stat st; if (fstat(fd, &st) || fd >= 0x10000 - 0x100) return 1;
    if (S_ISDIR(st.st_mode)) {
        /* Directory SafeFileHandles also close through MonoIO. Track ownership
           without applying regular-file sharing rules to folder searches. */
        pthread_mutex_lock(&g_shm);
        g_share[fd].on = 2;
        pthread_mutex_unlock(&g_shm);
        return 1;
    }
    if (!S_ISREG(st.st_mode)) return 1;
    uint8_t does = ((acc & 0x80000001u) || (acc & 0x10000000) ? 1 : 0) | ((acc & 0x40000006u) || (acc & 0x10000000) ? 2 : 0) | (acc & 0x10000 ? 4 : 0), lets = sh & 7;
    pthread_mutex_lock(&g_shm);
    for (int i = 0; i < 0x10000 - 0x100; i++) if (g_share[i].on == 1 && i != fd && g_share[i].dev == st.st_dev && g_share[i].ino == st.st_ino)
        if ((does & ~g_share[i].lets & 7) || (g_share[i].does & ~lets & 7)) { pthread_mutex_unlock(&g_shm); return 0; }
    g_share[fd].dev = st.st_dev; g_share[fd].ino = st.st_ino; g_share[fd].does = does; g_share[fd].lets = lets; g_share[fd].on = 1;
    pthread_mutex_unlock(&g_shm); return 1; }
static void share_close(int fd) { if (fd >= 0 && fd < 0x10000 - 0x100) { pthread_mutex_lock(&g_shm); g_share[fd].on = 0; pthread_mutex_unlock(&g_shm); } }
/* the open flags for a Windows access mask */
static int access_flags(uint32_t acc) {
    /* FILE_APPEND_DATA without FILE_WRITE_DATA: every write goes to the end (a log opened for appending only was
       opened read-only and its writes failed) */
    if ((acc & 4) && !(acc & 2) && !(acc & 0x50000000)) return ((acc & 0x80000001u) ? O_RDWR : O_WRONLY) | O_APPEND;
    if (acc & 0x10000000) return O_RDWR;
    return (acc & 0x40000002) ? ((acc & 0x80000001u) ? O_RDWR : O_WRONLY) : O_RDONLY; }
static uint64_t cfile(const char *w, uint32_t acc, uint32_t disp, uint32_t sh) {
    if (!strncasecmp(w, "\\\\.\\pipe\\", 9) || !strncasecmp(w, "//./pipe/", 9)) return pipe_open(w + 9);
    char p[1024]; if (!hpath(w, p, 1024)) return ~0ull; int fl = access_flags(acc);
    int had = access(p, F_OK) == 0; if (disp == 1) fl |= O_CREAT | O_EXCL; else if (disp == 2) fl |= O_CREAT | O_TRUNC; else if (disp == 4) fl |= O_CREAT; else if (disp == 5) fl |= O_TRUNC;
    int d = open(p, fl, 0644);
    int saved = errno;
    if (getenv("W64_FTRACE")) fprintf(stderr, "w64: CreateFile(%s) fd %d errno %d\n", w, d, d < 0 ? saved : 0);
    if (d < 0) { errno = saved; herrp(p); return ~0ull; }
    if (!share_open(d, acc, sh)) { close(d); err(32); return ~0ull; }
    keeplog_open(d, (fl & O_ACCMODE) != O_RDONLY);
    err(had && (disp == 2 || disp == 4) ? 183 : 0); return 0x100 + d; }
K(CreateFileA, uint64_t, const char *n, uint32_t acc, uint32_t sh, void *sa, uint32_t disp, uint32_t fl, void *t) { return cfile(n, acc, disp, sh); }
K(CreateFileW, uint64_t, const uint16_t *n, uint32_t acc, uint32_t sh, void *sa, uint32_t disp, uint32_t fl, void *t) { char b[1024]; if (!wide(n, b, 1024)) return ~0ull; uint64_t h = cfile(b, acc, disp, sh);
    if (h != ~0ull && (fl & 0x04000000) && h < 0x10000) { char p[1024]; if (hpath(b, p, 1024)) { free(g_doc[h - 0x100]); g_doc[h - 0x100] = strdup(p); } }
    return h; }
#define FD(h) ((int)(h) - 0x100)
/* MonoIO can receive a SafeFileHandle opened by a Windows P/Invoke. Only
   lend descriptors that CreateFile registered. Keep CloseHandle responsible
   for share reservations, pending deletes and directory searches. */
int w64_unity_file(int fd, int closing) {
    if (fd < 0 || fd >= 0x10000 - 0x100) return -1;
    if (fd <= 2) return closing ? 0 : dup(fd);
    pthread_mutex_lock(&g_shm);
    int active = g_share[fd].on;
    int copy = active && !closing ? dup(fd) : -1;
    pthread_mutex_unlock(&g_shm);
    if (active && closing) return w_KERNEL32_CloseHandle(fd + 0x100) ? 0 : -1;
    return copy;
}
/* an overlapped read or write of a file is done at once (a local file is never slow enough to matter); as on Windows
   it then sets the OVERLAPPED's event and, for a handle tied to a completion port, queues its completion there
   (w64_io_done). Before, the event was never set: a program waiting on it waited forever. */
int w64_io_done(uint64_t h, uint64_t *ov, uint32_t n, uint32_t status);
/* A second handle to an open file, with a position of its own. It fails with INVALID_HANDLE_VALUE: Unreal closes the first
   handle for any other answer, so a 0 left it without the save it was reading, and it stopped. */
K(ReOpenFile, uint64_t, uint64_t h, uint32_t acc, uint32_t sh, uint32_t fl) {
    char p[PATH_MAX]; if (h < 0x100 || h >= 0x10000 || fcntl(FD(h), F_GETPATH, p) < 0) { err(6); return ~0ull; }
    int d = open(p, access_flags(acc)); if (d < 0) { herrp(p); return ~0ull; }
    if (!share_open(d, acc, sh)) { close(d); err(32); return ~0ull; }
    keeplog_open(d, (access_flags(acc) & O_ACCMODE) != O_RDONLY);
    if (fl & 0x04000000) { free(g_doc[d]); g_doc[d] = strdup(p); }
    return 0x100 + d; }
K(ReadFile, int, uint64_t h, void *b, uint32_t n, uint32_t *got, uint64_t *ov) { if (ov && h >= 0x100 && h < 0x10000 && pipe_is(FD(h))) return pipe_rw(FD(h), b, n, got, ov, 0); ssize_t r = ov ? pread(FD(h), b, n, ov[2]) : read(FD(h), b, n); if (got) *got = r < 0 ? 0 : (uint32_t)r; if (r < 0) { herr(); return 0; } if (ov) { if (!r && n) { ov[0] = 38; ov[1] = 0; err(38); return 0; } return w64_io_done(h, ov, (uint32_t)r, 0); } return 1; }
K(WriteFile, int, uint64_t h, const void *b, uint32_t n, uint32_t *got, uint64_t *ov) { if (ov && h >= 0x100 && h < 0x10000 && pipe_is(FD(h))) return pipe_rw(FD(h), (void *)b, n, got, ov, 1); ssize_t r = ov ? pwrite(FD(h), b, n, ov[2]) : write(FD(h), b, n); if (r > 0) keeplog_write(FD(h), b, (size_t)r); if (got) *got = r < 0 ? 0 : (uint32_t)r; if (r < 0) { herr(); return 0; } if (ov) return w64_io_done(h, ov, (uint32_t)r, 0); return 1; }
/* a read or write that ends in a call to the program: Windows makes that call on the same thread, when it next waits in a
   way that allows it ("alertable"). The file is read or written at once here, so only the call is left for later. */
typedef struct due { struct due *next; WINAPI64 void (*f)(uint32_t, uint32_t, void *); uint32_t err, n; void *ov; } due;
static __thread due *t_due;
static int alerted(int allowed) { int any = 0; while (allowed && t_due) { due *d = t_due; t_due = d->next; any = 1; d->f(d->err, d->n, d->ov); free(d); } return any; }
static int file_ex(uint64_t h, void *b, uint32_t n, uint64_t *ov, void *f, int out) {
    if (!ov || !f) { err(87); return 0; } if (pipe_is(FD(h))) { err(50); return 0; } ssize_t r = out ? pwrite(FD(h), b, n, (off_t)ov[2]) : pread(FD(h), b, n, (off_t)ov[2]); if (r < 0) { herr(); return 0; } if (!out && !r && n) { ov[0] = 38; ov[1] = 0; err(38); return 0; } if (out && r > 0) keeplog_write(FD(h), b, (size_t)r);
    due *d = malloc(sizeof *d), **p = &t_due; if (!d) { err(8); return 0; } *d = (due){0, A64_FN((WINAPI64 void (*)(uint32_t, uint32_t, void *))f), 0, (uint32_t)r, ov}; while (*p) p = &(*p)->next; *p = d; ov[0] = 0; ov[1] = (uint64_t)r; err(0); return 1; }   /* its event is the program's own to use: not signalled */
K(ReadFileEx, int, uint64_t h, void *b, uint32_t n, uint64_t *ov, void *f) { return file_ex(h, b, n, ov, f, 0); }
K(WriteFileEx, int, uint64_t h, void *b, uint32_t n, uint64_t *ov, void *f) { return file_ex(h, b, n, ov, f, 1); }
K(GetFileSizeEx, int, uint64_t h, int64_t *o) { struct stat s; if (fstat(FD(h), &s)) { herr(); return 0; } *o = s.st_size; return 1; }
K(GetFileSize, uint32_t, uint64_t h, uint32_t *hi) { struct stat s; if (fstat(FD(h), &s)) { herr(); return ~0u; } if (hi) *hi = (uint32_t)(s.st_size >> 32); err(0); return (uint32_t)s.st_size; }
K(SetFilePointer, uint32_t, uint64_t h, int32_t lo, int32_t *hi, uint32_t m) { int64_t o = hi ? (int64_t)*hi << 32 | (uint32_t)lo : lo; off_t r = lseek(FD(h), o, m); if (r < 0) { err(131); return ~0u; } if (hi) *hi = (int32_t)(r >> 32); err(0); return (uint32_t)r; }
K(SetFilePointerEx, int, uint64_t h, int64_t o, int64_t *n, uint32_t m) { off_t r = lseek(FD(h), o, m); if (r < 0) { err(131); return 0; } if (n) *n = r; return 1; }
K(DeleteFileW, int, const uint16_t *n) { char b[1024], p[1024]; if (!wide(n, b, 1024) || !hpath(b, p, 1024)) { if (getenv("W64_FTRACE")) fprintf(stderr, "w64: DeleteFileW(%s) bad path\n", n ? b : "(null)"); return 0; } int r = unlink(p); if (getenv("W64_FTRACE")) fprintf(stderr, "w64: DeleteFileW(%s -> %s) = %d errno %d\n", b, p, r, r ? errno : 0); if (r) { herr(); return 0; } return 1; }
typedef struct { int kind, fd; uint64_t size; uint32_t prot; } mapobj;
static uint64_t cmap(uint64_t h, uint32_t p, uint64_t n) { mapobj *o = calloc(1, sizeof *o); o->kind = 5; o->prot = p & 0xff; if (h == ~0ull) { char t[1100]; snprintf(t, sizeof t, "%sw64mapXXXXXX", w64_tmpdir()); o->fd = mkstemp(t); unlink(t); if (ftruncate(o->fd, n)) { close(o->fd); free(o); err(8); return 0; } } else { struct stat s; o->fd = daisy_zip_map(FD(h)); if (o->fd < 0) { herr(); free(o); return 0; } fstat(o->fd, &s); if (!n) n = s.st_size; else if (n > (uint64_t)s.st_size && p == 4 && ftruncate(o->fd, n)) { herr(); return 0; } if (!n) { close(o->fd); free(o); err(1006); return 0; } } o->size = n; err(0); return (uint64_t)o; }
K(CreateFileMappingA, uint64_t, uint64_t h, void *sa, uint32_t p, uint32_t hi, uint32_t lo, const void *n) { return cmap(h, p, (uint64_t)hi << 32 | lo); }
K(CreateFileMappingW, uint64_t, uint64_t h, void *sa, uint32_t p, uint32_t hi, uint32_t lo, const void *n) { return cmap(h, p, (uint64_t)hi << 32 | lo); }
static struct { void *p; uint64_t n; } g_mv[1024]; static pthread_mutex_t g_mvm = PTHREAD_MUTEX_INITIALIZER;
static void *mview(mapobj *o, uint32_t acc, uint64_t off, uint64_t n) { if (off & 0xffff) { err(1132); return 0; } if (!n) n = o->size - off; void *at = w64_map(0, n, -1), *r = at == MAP_FAILED ? at : mmap(at, n, acc & 3 ? PROT_READ | PROT_WRITE : PROT_READ, (acc & 1 ? MAP_PRIVATE : MAP_SHARED) | MAP_FIXED, o->fd, off); if (r == MAP_FAILED) { if (at != MAP_FAILED) munmap(at, n); err(8); return 0; } pthread_mutex_lock(&g_mvm); for (int i = 0; i < 1024; i++) if (!g_mv[i].p) { g_mv[i].p = r; g_mv[i].n = n; break; } pthread_mutex_unlock(&g_mvm); return r; }
/* for `perf: files:` (ios/PerfMonitor.m) */
void w64_files_text(char *s, size_t cap) {
    uint64_t all, left, big, seen = 0, own = 0, in, spare; w64_disk_use(&all, &left, &big); w64_sheet_use(&in, &spare);
    pthread_mutex_lock(&g_mvm); for (int i = 0; i < 1024; i++) if (g_mv[i].p) seen += g_mv[i].n; pthread_mutex_unlock(&g_mvm);
    pthread_mutex_lock(&g_vam); for (int i = 0; i < g_vatop; i++) if (g_va[i].n && !g_va[i].open) own += g_va[i].n; pthread_mutex_unlock(&g_vam);
    snprintf(s, cap, "files: %llu MB for the program's small blocks, %llu MB of it free; %llu MB for large ones; the program looks at %llu MB of its own files; its blocks are %llu MB; in its reservations %llu MB, %llu MB of it free; the heap of its scripts %llu MB", (unsigned long long)all >> 20, (unsigned long long)left >> 20, (unsigned long long)big >> 20, (unsigned long long)seen >> 20, (unsigned long long)own >> 20, (unsigned long long)in >> 20, (unsigned long long)spare >> 20, (unsigned long long)w64_heap_use() >> 20); }
K(MapViewOfFile, void *, mapobj *o, uint32_t acc, uint32_t hi, uint32_t lo, uint64_t n) { return mview(o, acc, (uint64_t)hi << 32 | lo, n); }
K(MapViewOfFileEx, void *, mapobj *o, uint32_t acc, uint32_t hi, uint32_t lo, uint64_t n, void *at) { return mview(o, acc, (uint64_t)hi << 32 | lo, n); }
K(UnmapViewOfFile, int, void *p) { int ok = 0; pthread_mutex_lock(&g_mvm); for (int i = 0; i < 1024; i++) if (g_mv[i].p == p) { munmap(p, g_mv[i].n); g_mv[i].p = 0; ok = 1; break; } pthread_mutex_unlock(&g_mvm); return ok; }
K(FlushViewOfFile, int, void *p, uint64_t n) { return !msync(p, n, MS_SYNC); }
/* events, semaphores, mutexes and waiting on any mix of them: one lock, and a list of who waits for each */
typedef struct sobj { int kind, manual, sig, max; pthread_t owner; int depth, abandoned; struct sobj *nextm;
    struct wait_link *waits;
    uint32_t handles, pins;
    int named_event;
} sobj;
static pthread_mutex_t g_sm = PTHREAD_MUTEX_INITIALIZER;
#define EV 10
/* g_sm protects names, handles and wait state together. A named event has
   one name until its last handle closes. Each open or duplicate has its own
   ID. Advance past closed IDs so a late signal won't hit the next event. */
static struct { char n[260]; int kind, refs; uint64_t h; } g_nm[256];
typedef struct event_ref { uint32_t id; sobj *event; struct event_ref *next; } event_ref;
#define EVENT_BUCKETS 4096
static event_ref *g_events[EVENT_BUCKETS];
static uint32_t g_next_event = 0x40000000;
static event_ref **event_slot(uint32_t id) {
    event_ref **r = &g_events[(id >> 2) % EVENT_BUCKETS];
    while (*r && (*r)->id != id) r = &(*r)->next;
    return r;
}
static uint64_t add_event(sobj *o) {
    event_ref *r = malloc(sizeof *r);
    if (!r) return 0;
    uint32_t id, start = g_next_event;
    event_ref **slot;
    do {
        id = g_next_event;
        g_next_event += 4;
        if (g_next_event == 0x80000000) g_next_event = 0x40000000;
        slot = event_slot(id);
    } while (*slot && g_next_event != start);
    if (*slot) { free(r); return 0; }
    *r = (event_ref){id, o, NULL};
    *slot = r;
    ++o->handles;
    return id;
}
static void release_event(sobj *o) {
    if (!o->handles && !o->pins) free(o);
}
static void unname_locked(uint64_t h) {
    for (int i = 0; i < 256; i++) if (g_nm[i].refs && g_nm[i].h == h) { g_nm[i].refs--; break; }
}
void w64_unname(uint64_t h) { pthread_mutex_lock(&g_sm); unname_locked(h); pthread_mutex_unlock(&g_sm); }
static void drop_event(event_ref **slot) {
    event_ref *r = *slot;
    sobj *o = r->event;
    *slot = r->next;
    free(r);
    if (!--o->handles && o->named_event) unname_locked((uint64_t)o);
    release_event(o);
}
static int close_event(uint64_t h) {
    pthread_mutex_lock(&g_sm);
    event_ref **slot = event_slot(h);
    int ok = *slot != NULL;
    if (ok) drop_event(slot);
    pthread_mutex_unlock(&g_sm);
    if (!ok) err(6);
    return ok;
}
static int duplicate_event(uint64_t h, uint64_t *out, int close_source) {
    pthread_mutex_lock(&g_sm);
    event_ref **slot = event_slot(h);
    if (!*slot) { pthread_mutex_unlock(&g_sm); err(6); return 0; }
    uint64_t copy = add_event((*slot)->event);
    if (close_source) drop_event(slot);
    pthread_mutex_unlock(&g_sm);
    if (!copy) { err(8); return 0; }
    if (out) *out = copy;
    return 1;
}
static const char *nmkey(const void *n, int wide, char *b) { if (!n) return 0; int i = 0; if (wide) for (const uint16_t *s = n; s[i] && i < 259; i++) b[i] = (char)(s[i] > 126 ? '?' : s[i]); else for (const char *s = n; s[i] && i < 259; i++) b[i] = s[i]; b[i] = 0; if (!strncmp(b, "Local\\", 6)) return b + 6; if (!strncmp(b, "Global\\", 7)) return b + 7; return i ? b : 0; }
static uint64_t named(int kind, const void *n, int wide, uint64_t (^make)(void)) {
    char b[260];
    const char *k = nmkey(n, wide, b);
    int fr = -1;
    uint32_t error = 0;
    uint64_t h = 0;
    pthread_mutex_lock(&g_sm);
    if (k) for (int i = 0; i < 256; i++) {
        if (!g_nm[i].refs) { if (fr < 0) fr = i; continue; }
        if (strcmp(g_nm[i].n, k)) continue;
        if (g_nm[i].kind != kind) { error = 6; goto done; }
        if (kind == 1) h = add_event((sobj *)g_nm[i].h);
        else { ++g_nm[i].refs; h = g_nm[i].h; }
        error = !h ? 8 : make ? 183 : 0;
        goto done;
    }
    if (!make) { error = 2; goto done; }
    if (kind == 1 && k && fr < 0) { error = 8; goto done; }
    uint64_t object = make();
    if (!object) { error = 8; goto done; }
    h = kind == 1 ? add_event((sobj *)object) : object;
    if (!h) { release_event((sobj *)object); error = 8; goto done; }
    if (k && fr >= 0) {
        if (kind == 1) ((sobj *)object)->named_event = 1;
        snprintf(g_nm[fr].n, 260, "%s", k);
        g_nm[fr].kind = kind; g_nm[fr].refs = 1; g_nm[fr].h = object;
    }
done:
    pthread_mutex_unlock(&g_sm);
    err(error);
    return h;
}
/* A thread that waits is in the list of each object it waits for, and an object wakes those in its own list: all that wait
   for several (one may take another object, or need more), and as many of the others as there is something for. Each
   looks again under g_sm. What has no list (threads, processes) wakes everybody who waits for something of the kind. */
typedef struct wait_link { sleeper *who; int several; struct wait_link *next, **at; } wait_link;
static wait_link *g_plain;
static wait_link **waiters(sobj *s) { return s->kind >= EV && s->kind <= EV + 2 ? &s->waits : &g_plain; }
static void signal_object(sobj *s, int count, sleeper **hit) {      /* park_post(*hit) after g_sm. count: -1 for all */
    for (wait_link *l = s->waits; l; l = l->next) if (!l->who->woken) { if (l->several) park_pick(l->who, hit); else if (count) { park_pick(l->who, hit); count--; } } }
static uint64_t mkev(int man, int init) {
    sobj *o = calloc(1, sizeof *o);
    if (!o) { err(8); return 0; }
    o->kind = EV; o->manual = man; o->sig = init;
    err(0);
    return (uint64_t)o;
}
static void *wait_object(void *h) {
    if (event_id((uint64_t)h)) {
        event_ref *r = *event_slot((uint64_t)h);
        return r ? r->event : NULL;
    }
    return (intptr_t)h > UINT32_MAX ? h : NULL;
}
static int tryw(void *h) { sobj *s = h; if (s->kind == 1) return __atomic_load_n(&((obj *)h)->done, __ATOMIC_ACQUIRE); if (s->kind == EV) { if (!s->sig) return 0; if (!s->manual) s->sig = 0; return 1; } if (s->kind == EV + 1) { if (!s->sig) return 0; s->sig--; return 1; } if (s->kind == EV + 2) { if (s->depth && !pthread_equal(s->owner, pthread_self())) return 0; s->owner = pthread_self(); s->depth++; if (s->abandoned) { s->abandoned = 0; return 2; } return 1; } return 0; }
static int peekw(void *h) { sobj *s = h; if (s->kind == 1) return __atomic_load_n(&((obj *)h)->done, __ATOMIC_ACQUIRE); if (s->kind == EV + 2) return !s->depth || pthread_equal(s->owner, pthread_self()); return s->sig > 0; }
/* With g_sm, which is let go while the thread sleeps. *me goes back with park_give after g_sm. */
static uint32_t wait_locked(uint32_t n, void **h, int all, uint32_t ms, sleeper **me) {
    uint64_t end = ms == ~0u ? ~0ull : clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + ms * 1000000ull;
#if W64_LIFTED
    uint64_t report = 0;
#endif
    /* the Mac main thread also runs its run loop while it waits (2 ms at a time): a program thread asking Cocoa for
       something (dispatch_sync to the main queue) while the main thread waits on that thread would otherwise wait
       forever. A mutex whose owner ended without releasing it is WAIT_ABANDONED (0x80 + index) for its next owner. */
    int main_ = pthread_main_np() == 1; wait_link links[n]; uint32_t r = ~0u;
    for (;;) {
        if (all) { uint32_t i = 0; while (i < n && peekw(h[i])) i++; if (i == n) { int ab = 0; for (i = 0; i < n; i++) ab |= tryw(h[i]) == 2; r = ab ? 0x80 : 0; break; } }
        else { for (uint32_t i = 0; i < n && r == ~0u; i++) { int t = tryw(h[i]); if (t) r = t == 2 ? 0x80 + i : i; } if (r != ~0u) break; }
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); if (now >= end) { r = 258; break; } uint64_t d = end - now; if (d > PARK_LOOK) d = PARK_LOOK; if (main_ && d > 2000000) d = 2000000;
        if (!*me) { *me = park_take(); for (uint32_t i = 0; i < n; i++) { wait_link **p = waiters(h[i]); while (*p) p = &(*p)->next; links[i] = (wait_link){*me, n > 1, 0, p}; *p = &links[i]; } }
#if W64_LIFTED
        if (!report) report = now + 3000000000ull;
        int kind = ((sobj *)h[0])->kind;
#endif
        pthread_mutex_unlock(&g_sm);
#if W64_LIFTED
        if (now >= report) {
            extern void a64_wait_trace(void *, int, unsigned);
            report = ~0ull;
            a64_wait_trace(h[0], kind, n);
        }
#endif
        int posted = park_nap(*me, d); if (main_) { int w64_main_service(void); w64_main_service(); }
        pthread_mutex_lock(&g_sm);
        if ((*me)->woken) { if (!posted) { pthread_mutex_unlock(&g_sm); dispatch_semaphore_wait((*me)->sem, DISPATCH_TIME_FOREVER); pthread_mutex_lock(&g_sm); } (*me)->woken = 0; } }
    if (*me) for (uint32_t i = 0; i < n; i++) { *links[i].at = links[i].next; if (links[i].next) links[i].next->at = links[i].at; }
    return r; }
static uint32_t waitn(uint32_t n, void **h, int all, uint32_t ms) {
    if (!n || n > 64 || !h) { err(87); return ~0u; }
    void *objects[64];
    sobj *pinned[64];
    unsigned count = 0;
    uint32_t result = ~0u;
    sleeper *me = NULL;
    pthread_mutex_lock(&g_sm);
    /* The wait drops g_sm while asleep or servicing the main loop. Keep
       the original events alive even if another thread closes a handle. */
    for (uint32_t i = 0; i < n; i++) {
        void *handle = h[i];
        objects[i] = wait_object(handle);
        if (!objects[i]) { err(6); goto done; }
        if (event_id((uint64_t)handle)) {
            sobj *o = objects[i];
            ++o->pins;
            pinned[count++] = o;
        }
    }
    result = wait_locked(n, objects, all, ms, &me);
done:
    while (count) {
        sobj *o = pinned[--count];
        --o->pins;
        release_event(o);
    }
    pthread_mutex_unlock(&g_sm);
    if (me) park_give(me);
    return result;
}
void w64_wake(void) { sleeper *hit = 0; pthread_mutex_lock(&g_sm); for (wait_link *l = g_plain; l; l = l->next) park_pick(l->who, &hit); pthread_mutex_unlock(&g_sm); park_post(hit); }
uint32_t w64_wait1(void *h, uint32_t ms) { prio_self(); return waitn(1, &h, 0, ms); }
K(WaitForMultipleObjects, uint32_t, uint32_t n, void **h, int all, uint32_t ms) { return waitn(n, h, all, ms); }
K(WaitForSingleObjectEx, uint32_t, void *h, uint32_t ms, int al) { return alerted(al) ? 0xc0 : waitn(1, &h, 0, ms); }   /* 0xc0: WAIT_IO_COMPLETION */
K(WaitForMultipleObjectsEx, uint32_t, uint32_t n, void **h, int all, uint32_t ms, int al) { return alerted(al) ? 0xc0 : waitn(n, h, all, ms); }
K(CreateEventA, uint64_t, void *s, int m, int i, const void *n) { return named(1, n, 0, ^{ return mkev(m, i); }); }
K(CreateEventW, uint64_t, void *s, int m, int i, const void *n) { return named(1, n, 1, ^{ return mkev(m, i); }); }
static int change_event(void *h, int set) {
    sleeper *hit = NULL;
    pthread_mutex_lock(&g_sm);
    sobj *o = wait_object(h);
    int ok = o && o->kind == EV;
    if (ok) {
        o->sig = set;
        if (set) signal_object(o, o->manual ? -1 : 1, &hit);
    }
    pthread_mutex_unlock(&g_sm);
    park_post(hit);
    if (!ok) err(6);
    return ok;
}
K(SetEvent, int, void *h) { return change_event(h, 1); }
K(ResetEvent, int, void *h) { return change_event(h, 0); }
/* ---- named pipes. \\.\pipe\<name> is a Unix socket in this user's temporary folder (w64/pipe_place.h) named by a hash of the (case-blind) pipe name, so
   separate processes find each other. A server instance's handle starts on /dev/null and the accepted connection is
   put on the same descriptor, so the handle the program holds never changes. Overlapped connect and read finish on a
   helper thread that fills the OVERLAPPED (Internal = 0x103 while pending, then 0 or a Win32 error) and sets its
   event. Qt's QLocalServer (KDSingleApplication: Flameshot, many Qt tools) refused to start with "Windows error 50". */
#include <sys/socket.h>
#include <sys/un.h>
#include <poll.h>
void w64_sleep_ms(uint32_t ms);
typedef struct { int on, lfd, gen; char key[24]; } pipeinst;          /* on: 1 server instance, 2 client end */
static pipeinst g_pp[0x10000 - 0x100]; static pthread_mutex_t g_ppm = PTHREAD_MUTEX_INITIALIZER;
static struct { char key[24]; int fd, refs; } g_pl[64];               /* one listening socket per pipe name */
static int pipe_is(int fd) { return fd >= 0 && fd < 0x10000 - 0x100 && g_pp[fd].on; }
/* the per-user temporary folder (mode 0700, owned by this user), never the shared /tmp: another user on the Mac
   could otherwise read a program's temporary files, plant a file or link under the name it is about to use, or bind
   a pipe's name first and serve, or read, what the program sends through it. Ends in a slash. */
const char *w64_tmpdir(void) {
    static char dir[1024]; size_t n = dir[0] ? 1 : confstr(_CS_DARWIN_USER_TEMP_DIR, dir, sizeof dir); if (!n || n > sizeof dir) snprintf(dir, sizeof dir, "%s/", getenv("TMPDIR") ? getenv("TMPDIR") : "/tmp");
    return dir;
}
#include "pipe_place.h"
static void pipe_addr(const char *nm, struct sockaddr_un *a, char *key) {
    uint64_t h = 0xcbf29ce484222325ull; for (const char *q = nm; *q; q++) { int c = *q == '/' ? '\\' : tolower((unsigned char)*q); h ^= (uint8_t)c; h *= 0x100000001b3ull; }
    snprintf(key, 24, "%016llx", (unsigned long long)h);
    pipe_place(w64_tmpdir(), h, a);
}
static int pipe_try(const struct sockaddr_un *a) {
    if (!a->sun_path[0]) return -1;
    int t = socket(AF_UNIX, SOCK_STREAM, 0); if (t < 0) return -1;
    if (connect(t, (const struct sockaddr *)a, sizeof *a)) { close(t); return -1; }
    uid_t u; gid_t g; if (getpeereid(t, &u, &g) || u != getuid()) { close(t); return -1; }   /* only our own user serves a pipe */
    return t;
}
void w64_io_signal(uint64_t h, uint64_t *ov);
static void pipe_ev(int fd, uint64_t *ov) { w64_io_signal((uint64_t)fd + 0x100, ov); }
static uint64_t pipe_open(const char *nm) {
    struct sockaddr_un a; char key[24]; pipe_addr(nm, &a, key);
    int s = pipe_try(&a); if (s < 0) { err(2); return ~0ull; }        /* FILE_NOT_FOUND: no server, the caller becomes it */
    if (s >= 0x10000 - 0x100) { close(s); err(4); return ~0ull; }
    int on = 1; setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
    pthread_mutex_lock(&g_ppm); g_pp[s].on = 2; g_pp[s].lfd = -1; g_pp[s].gen++; pthread_mutex_unlock(&g_ppm); err(0); return 0x100 + s;
}
static void pipe_close(int fd) {
    if (!pipe_is(fd)) return;
    pthread_mutex_lock(&g_ppm); g_pp[fd].gen++;
    if (g_pp[fd].on == 1) for (int i = 0; i < 64; i++) if (g_pl[i].refs && !strcmp(g_pl[i].key, g_pp[fd].key) && !--g_pl[i].refs) {
        struct sockaddr_un a; struct sockaddr_un *ap = &a; socklen_t l = sizeof a;
        if (!getsockname(g_pl[i].fd, (struct sockaddr *)ap, &l)) unlink(a.sun_path);
        close(g_pl[i].fd); g_pl[i].fd = -1;
    }
    g_pp[fd].on = 0; pthread_mutex_unlock(&g_ppm);
}
static uint64_t mkpipe(const char *nm, uint32_t om) {
    struct sockaddr_un a; char key[24]; pipe_addr(nm, &a, key);
    pthread_mutex_lock(&g_ppm);
    int slot = -1, fr = -1;
    for (int i = 0; i < 64; i++) { if (g_pl[i].refs && !strcmp(g_pl[i].key, key)) slot = i; if (!g_pl[i].refs && fr < 0) fr = i; }
    if (slot >= 0 && (om & 0x80000)) { pthread_mutex_unlock(&g_ppm); err(5); return ~0ull; }   /* FILE_FLAG_FIRST_PIPE_INSTANCE */
    if (slot < 0) {
        if (fr < 0) { pthread_mutex_unlock(&g_ppm); err(231); return ~0ull; }
        int t = pipe_try(&a); if (t >= 0) { close(t); pthread_mutex_unlock(&g_ppm); err(5); return ~0ull; }   /* another process serves it */
        unlink(a.sun_path);                                            /* a socket left by a process that ended */
        int l = socket(AF_UNIX, SOCK_STREAM, 0);
        if (l < 0 || !a.sun_path[0] || bind(l, (struct sockaddr *)&a, sizeof a) || listen(l, 32)) { if (l >= 0) close(l); pthread_mutex_unlock(&g_ppm); herr(); return ~0ull; }
        fcntl(l, F_SETFD, FD_CLOEXEC); slot = fr; snprintf(g_pl[slot].key, 24, "%s", key); g_pl[slot].fd = l; g_pl[slot].refs = 0;
    }
    int ph = open("/dev/null", O_RDWR);
    if (ph < 0 || ph >= 0x10000 - 0x100) { if (ph >= 0) close(ph); pthread_mutex_unlock(&g_ppm); err(4); return ~0ull; }
    g_pl[slot].refs++; g_pp[ph].on = 1; g_pp[ph].lfd = g_pl[slot].fd; g_pp[ph].gen++; snprintf(g_pp[ph].key, 24, "%s", key);
    pthread_mutex_unlock(&g_ppm); err(0); return 0x100 + ph;
}
K(CreateNamedPipeW, uint64_t, const uint16_t *n, uint32_t om, uint32_t pm, uint32_t mx, uint32_t os, uint32_t is, uint32_t to, void *sa) {
    char b[1024]; if (!wide(n, b, 1024)) return ~0ull;
    if (strncasecmp(b, "\\\\.\\pipe\\", 9) && strncasecmp(b, "//./pipe/", 9)) { err(123); return ~0ull; }
    return mkpipe(b + 9, om);
}
K(CreateNamedPipeA, uint64_t, const char *n, uint32_t om, uint32_t pm, uint32_t mx, uint32_t os, uint32_t is, uint32_t to, void *sa) {
    if (!n || (strncasecmp(n, "\\\\.\\pipe\\", 9) && strncasecmp(n, "//./pipe/", 9))) { err(123); return ~0ull; }
    return mkpipe(n + 9, om);
}
/* an accepted connection goes on the instance's descriptor only if the instance is still the one that asked */
static int pipe_attach(int ph, int gen, int c) {
    pthread_mutex_lock(&g_ppm); int ok = g_pp[ph].on == 1 && g_pp[ph].gen == gen;
    if (ok) { int on = 1; setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on); dup2(c, ph); }
    pthread_mutex_unlock(&g_ppm); close(c); return ok;
}
/* waits (in 100 ms steps, so a cancel or close is seen) for fd to be readable; 0 = ready, 1 = cancelled */
static int pipe_wait(int fd, int ph, int gen) {
    for (;;) { struct pollfd q = { fd, POLLIN, 0 }; int r = poll(&q, 1, 100); if (g_pp[ph].gen != gen) return 1; if (r > 0) return 0; if (r < 0 && errno != EINTR) return 0; }
}
typedef struct { int ph, gen, lfd; void *b; uint32_t n; uint64_t *ov; } pipejob;
static void *pipe_accept_th(void *v) {
    pipejob *j = v; int c = -1;
    while (!pipe_wait(j->lfd, j->ph, j->gen)) { c = accept(j->lfd, 0, 0); if (c >= 0 || (errno != EINTR && errno != EAGAIN && errno != ECONNABORTED)) break; }
    if (c >= 0 && pipe_attach(j->ph, j->gen, c)) { j->ov[1] = 0; __atomic_store_n(&j->ov[0], 0, __ATOMIC_RELEASE); }
    else __atomic_store_n(&j->ov[0], 995, __ATOMIC_RELEASE);          /* OPERATION_ABORTED */
    pipe_ev(j->ph, j->ov); free(j); return 0;
}
static void *pipe_read_th(void *v) {
    pipejob *j = v; ssize_t r = -1;
    if (!pipe_wait(j->ph, j->ph, j->gen)) while ((r = recv(j->ph, j->b, j->n, 0)) < 0 && errno == EINTR) {}
    else { __atomic_store_n(&j->ov[0], 995, __ATOMIC_RELEASE); pipe_ev(j->ph, j->ov); free(j); return 0; }
    j->ov[1] = r > 0 ? (uint64_t)r : 0; __atomic_store_n(&j->ov[0], r > 0 ? 0 : 109, __ATOMIC_RELEASE);   /* BROKEN_PIPE */
    pipe_ev(j->ph, j->ov); free(j); return 0;
}
static int pipe_spawn(void *(*f)(void *), pipejob *j) {
    pthread_t t; pthread_attr_t at; pthread_attr_init(&at); pthread_attr_setdetachstate(&at, PTHREAD_CREATE_DETACHED);
    int e = pthread_create(&t, &at, f, j); pthread_attr_destroy(&at); if (e) { free(j); err(8); return 0; } return 1;
}
K(ConnectNamedPipe, int, uint64_t h, uint64_t *ov) {
    int ph = (int)h - 0x100; if (h < 0x100 || h >= 0x10000 || g_pp[ph].on != 1) { err(6); return 0; }
    pthread_mutex_lock(&g_ppm); int lfd = g_pp[ph].lfd, gen = g_pp[ph].gen; pthread_mutex_unlock(&g_ppm);
    if (!ov) { int c; while ((c = accept(lfd, 0, 0)) < 0 && errno == EINTR) {} if (c < 0) { herr(); return 0; } return pipe_attach(ph, gen, c) ? 1 : (err(995), 0); }
    pipejob *j = calloc(1, sizeof *j); j->ph = ph; j->gen = gen; j->lfd = lfd; j->ov = ov;
    ov[1] = 0; ov[0] = 0x103; if (!pipe_spawn(pipe_accept_th, j)) { ov[0] = 8; return 0; }
    err(997); return 0;                                                 /* IO_PENDING */
}
K(DisconnectNamedPipe, int, uint64_t h) {
    int ph = (int)h - 0x100; if (h < 0x100 || h >= 0x10000 || g_pp[ph].on != 1) { err(6); return 0; }
    pthread_mutex_lock(&g_ppm); g_pp[ph].gen++; int z = open("/dev/null", O_RDWR); if (z >= 0) { dup2(z, ph); close(z); } pthread_mutex_unlock(&g_ppm); return 1;
}
static int pipe_rw(int fd, void *b, uint32_t n, uint32_t *got, uint64_t *ov, int wr) {
    if (got) *got = 0;
    if (g_pp[fd].on == 1 && !wr) { struct stat st; if (!fstat(fd, &st) && !S_ISSOCK(st.st_mode)) { err(536); return 0; } }   /* PIPE_LISTENING */
    if (wr) {
        size_t d = 0; while (d < n) { ssize_t r = send(fd, (char *)b + d, n - d, 0); if (r < 0) { if (errno == EINTR) continue; err(errno == EPIPE ? 232 : 109); ov[0] = 232; pipe_ev(fd, ov); return 0; } d += (size_t)r; }
        if (got) *got = n; ov[1] = n; ov[0] = 0; pipe_ev(fd, ov); return 1;
    }
    ssize_t r = recv(fd, b, n, MSG_DONTWAIT);
    if (r > 0) { if (got) *got = (uint32_t)r; ov[1] = (uint64_t)r; ov[0] = 0; pipe_ev(fd, ov); return 1; }
    if (r == 0) { ov[1] = 0; ov[0] = 109; err(109); return 0; }
    if (errno != EAGAIN && errno != EWOULDBLOCK) { ov[0] = 109; err(109); return 0; }
    pipejob *j = calloc(1, sizeof *j); j->ph = fd; j->gen = g_pp[fd].gen; j->b = b; j->n = n; j->ov = ov;
    ov[1] = 0; ov[0] = 0x103; if (!pipe_spawn(pipe_read_th, j)) { ov[0] = 8; return 0; }
    err(997); return 0;
}
K(WaitNamedPipeW, int, const uint16_t *n, uint32_t to) {
    char b[1024]; if (!wide(n, b, 1024) || (strncasecmp(b, "\\\\.\\pipe\\", 9) && strncasecmp(b, "//./pipe/", 9))) { err(123); return 0; }
    struct sockaddr_un a; char key[24]; pipe_addr(b + 9, &a, key);
    uint64_t end = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + (uint64_t)(to == 0 ? 50 : to == ~0u ? 1000000000u : to) * 1000000ull;
    for (;;) { int t = pipe_try(&a); if (t >= 0) { close(t); return 1; } if (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) >= end) { err(access(a.sun_path, F_OK) ? 2 : 121); return 0; } w64_sleep_ms(10); }
}
K(WaitNamedPipeA, int, const char *n, uint32_t to) { uint16_t w[512]; int i = 0; for (; n && n[i] && i < 511; i++) w[i] = (uint8_t)n[i]; w[i] = 0; return w_KERNEL32_WaitNamedPipeW(w, to); }
/* a cancel ends every pending connect or read on the handle (they see the generation change within 100 ms) */
int w64_net_cancel(uint64_t h, void *ov);   /* net.c: a socket's pending overlapped operations */
K(CancelIoEx, int, uint64_t h, void *ov) { int fd = (int)h - 0x100; if (h >= 0x100 && h < 0x10000 && !pipe_is(fd) && w64_net_cancel(h, ov)) return 1; if (h < 0x100 || h >= 0x10000 || !pipe_is(fd)) { err(1168); return 0; } pthread_mutex_lock(&g_ppm); g_pp[fd].gen++; pthread_mutex_unlock(&g_ppm); return 1; }
K(CancelIo, int, uint64_t h) { return w_KERNEL32_CancelIoEx(h, 0); }
static uint64_t mksem(int i, int m) { sobj *o = calloc(1, sizeof *o); o->kind = EV + 1; o->sig = i; o->max = m; err(0); return (uint64_t)o; }
K(CreateSemaphoreA, uint64_t, void *s, int i, int m, const void *n) { return named(2, n, 0, ^{ return mksem(i, m); }); }
K(CreateSemaphoreW, uint64_t, void *s, int i, int m, const void *n) { return named(2, n, 1, ^{ return mksem(i, m); }); }
K(ReleaseSemaphore, int, sobj *o, int n, int32_t *p) { if (event_id((uint64_t)o)) { err(6); return 0; } sleeper *hit = 0; pthread_mutex_lock(&g_sm); int ok = o->sig + n <= o->max; if (p) *p = o->sig; if (ok) { o->sig += n; signal_object(o, n, &hit); } pthread_mutex_unlock(&g_sm); park_post(hit); if (!ok) err(298); return ok; }
static sobj *g_mtxs;   /* every mutex, for the ones a thread leaves behind when it ends */
static uint64_t mkmtx(int own) { sobj *o = calloc(1, sizeof *o); o->kind = EV + 2; if (own) { o->owner = pthread_self(); o->depth = 1; } o->nextm = g_mtxs; g_mtxs = o; err(0); return (uint64_t)o; }
/* a thread that ends owning mutexes abandons them: each is free again and says so to its next owner */
static void mutex_abandon(void) { pthread_t me = pthread_self(); sleeper *hit = 0; pthread_mutex_lock(&g_sm); for (sobj *o = g_mtxs; o; o = o->nextm) if (o->depth && pthread_equal(o->owner, me)) { o->depth = 0; o->abandoned = 1; signal_object(o, 1, &hit); } pthread_mutex_unlock(&g_sm); park_post(hit); }
K(CreateMutexA, uint64_t, void *s, int own, const void *n) { return named(3, n, 0, ^{ return mkmtx(own); }); }
K(CreateMutexW, uint64_t, void *s, int own, const void *n) { return named(3, n, 1, ^{ return mkmtx(own); }); }
K(ReleaseMutex, int, sobj *o) { if (event_id((uint64_t)o)) { err(6); return 0; } sleeper *hit = 0; pthread_mutex_lock(&g_sm); int ok = o->depth && pthread_equal(o->owner, pthread_self()); if (ok && !--o->depth) signal_object(o, 1, &hit); pthread_mutex_unlock(&g_sm); park_post(hit); if (!ok) err(288); return ok; }
K(InitializeCriticalSectionEx, int, pthread_mutex_t **c, uint32_t n, uint32_t f) { return w_KERNEL32_InitializeCriticalSectionAndSpinCount(c, n); }
K(TryEnterCriticalSection, int, pthread_mutex_t **c) { return !pthread_mutex_trylock(*c); }
/* slim locks (slim_lock.h) */
K(InitializeSRWLock, void, uint64_t *l) { *l = 0; }
K(AcquireSRWLockExclusive, void, uint64_t *l) { slim_lock(l, 1); }
K(ReleaseSRWLockExclusive, void, uint64_t *l) { slim_unlock(l, 1); }
K(AcquireSRWLockShared, void, uint64_t *l) { slim_lock(l, 0); }
K(ReleaseSRWLockShared, void, uint64_t *l) { slim_unlock(l, 0); }
K(SwitchToThread, int, void) { yield_turn(); return 1; }
K(SetThreadPriority, int, void *t, int p) { obj *o = tobj(t); if (p == 0x10000 || p == 0x20000) return 1; if (!o) { err(6); return 0; } o->prio = p; if (o == g_self) prio_self(); return 1; }   /* (background mode is no priority) */
K(GetCurrentThread, void *, void) { return (void *)-2; }
/* the log and a profiler tell threads by their names. "game " in front: it is the program's own */
K(SetThreadDescription, uint32_t, void *t, const uint16_t *n) {
    obj *o = tobj(t); char s[64] = "game "; int at = 5; if (!n || !*n) return 0;
    for (; *n && at < 60; n++) { uint32_t c = *n; if (c < 0x20 || (c >= 0xd800 && c < 0xe000)) continue; if (c < 0x80) s[at++] = c; else if (c < 0x800) { s[at++] = 0xc0 | c >> 6; s[at++] = 0x80 | (c & 63); } else { s[at++] = 0xe0 | c >> 12; s[at++] = 0x80 | (c >> 6 & 63); s[at++] = 0x80 | (c & 63); } }
    if ((uint64_t)t == (uint64_t)-2 || (o && o == g_self)) pthread_setname_np(s); else if (o) free(__atomic_exchange_n(&o->title, strdup(s), __ATOMIC_RELEASE));
    return 0; }
K(GetModuleHandleExW, int, uint32_t f, const void *n, void **o) {
    if (f & 4) {   /* GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS */
        const w64_mod *w64_mod_at(uint64_t);
        const w64_mod *m = w64_mod_at((uint64_t)n);
        *o = m ? (void *)m->base : NULL;
#if W64_LIFTED
        if (!m && w64_system_region) *o = w64_system_region((uintptr_t)n, NULL);
#endif
        if (!*o) err(126);
    } else *o = w_KERNEL32_GetModuleHandleW(n);
    return *o != NULL;
}

/* ---- second group for whole games */
int w64_wide(const uint16_t *w, char *o, int n) { return wide(w, o, n); }
/* FILE_ATTRIBUTE_READONLY (1) is a file nobody may write (no write bit); HIDDEN (2) the Mac's own hidden flag;
   DIRECTORY 0x10; NORMAL 0x80 only when nothing else is set, as on Windows */
static uint32_t sattr(const struct stat *s) { uint32_t a = (S_ISDIR(s->st_mode) ? 0x10 : 0) | (!(s->st_mode & 0222) ? 1 : 0) | (s->st_flags & UF_HIDDEN ? 2 : 0); return a ? a : 0x80; }
static uint32_t attrs(const char *p) { struct stat s; if (stat(p, &s)) { herrp(p); return ~0u; } return sattr(&s); }
K(GetFileAttributesW, uint32_t, const uint16_t *n) { char b[1024], p[1024]; return wide(n, b, 1024) && hpath(b, p, 1024) ? attrs(p) : ~0u; }
K(GetFileAttributesA, uint32_t, const char *n) { char p[1024]; return hpath(n, p, 1024) ? attrs(p) : ~0u; }
static uint64_t ft(time_t t) { return t * 10000000ull + 116444736000000000ull; }
K(GetFileAttributesExW, int, const uint16_t *n, int l, uint8_t *o) { char b[1024], p[1024]; struct stat s; if (!wide(n, b, 1024) || !hpath(b, p, 1024)) { if (getenv("W64_FTRACE")) fprintf(stderr, "w64: GetFileAttributesExW(%s) bad path\n", n ? b : "(null)"); return 0; } if (stat(p, &s)) { if (getenv("W64_FTRACE")) fprintf(stderr, "w64: GetFileAttributesExW(%s) -> %s: %s\n", b, p, strerror(errno)); herr(); return 0; } uint32_t a = sattr(&s), hi = (uint32_t)(s.st_size >> 32), lo = (uint32_t)s.st_size; uint64_t t[3] = {ft(s.st_ctime), ft(s.st_atime), ft(s.st_mtime)}; memcpy(o, &a, 4); memcpy(o + 4, t, 24); memcpy(o + 28, &hi, 4); memcpy(o + 32, &lo, 4); return 1; }
static int mkd(const char *p) { if (mkdir(p, 0755)) { if (errno == EEXIST) err(183); else herr(); return 0; } return 1; }
K(CreateDirectoryA, int, const char *n, void *s) { char p[1024]; return hpath(n, p, 1024) && mkd(p); }
K(CreateDirectoryW, int, const uint16_t *n, void *s) {
    char b[1024] = {0}, p[1024];
    int ok = wide(n, b, 1024) && hpath(b, p, 1024) && mkd(p);
    if (!ok && getenv("W64_FTRACE")) fprintf(stderr, "w64: CreateDirectoryW(%s) failed, error %u\n", b, *(uint32_t *)(w64_teb() + 0x68));
    return ok;
}
static int rmd(const char *p) { if (rmdir(p)) { herrp(p); return 0; } return 1; }   /* a folder with files in it: 145, as on Windows */
K(RemoveDirectoryA, int, const char *n) { char p[1024]; return hpath(n, p, 1024) && rmd(p); }
K(RemoveDirectoryW, int, const uint16_t *n) { char b[1024], p[1024]; return wide(n, b, 1024) && hpath(b, p, 1024) && rmd(p); }
K(DeleteFileA, int, const char *n) { char p[1024]; if (!hpath(n, p, 1024) || unlink(p)) { herr(); return 0; } return 1; }
/* MoveFile never replaces an existing file: without MOVEFILE_REPLACE_EXISTING (1) the move fails with
   ERROR_ALREADY_EXISTS (183), atomically (renamex_np RENAME_EXCL), as Windows does. rename(2) replaced it, so a
   program's "save to a temporary name, then move over" or "move unless it is there" lost the file it meant to keep.
   MOVEFILE_COPY_ALLOWED (2) copies and deletes across volumes; MOVEFILE_WRITE_THROUGH (8) syncs the copy; a move
   only at the next restart (4) needs an administrator on Windows and is refused (5). Renaming a file to itself in
   another case is a rename. */
#include <copyfile.h>
static int mv(const uint16_t *a, const uint16_t *b, uint32_t f) { char x[1024], y[1024], p[1024], q[1024];
    if (f & 4) { err(5); return 0; }
    if (!b || !b[0]) { err(87); return 0; }
    if (!wide(a, x, 1024) || !wide(b, y, 1024) || !hpath(x, p, 1024) || !hpath(y, q, 1024)) return 0;
    struct stat s1, s2; int same = !stat(p, &s1) && !stat(q, &s2) && s1.st_dev == s2.st_dev && s1.st_ino == s2.st_ino;
    int r = (f & 1) || same ? rename(p, q) : renamex_np(p, q, RENAME_EXCL);
    if (r && errno == EEXIST && !(f & 1)) { err(183); return 0; }
    if (r && errno == EXDEV && (f & 2)) {
        struct stat st; if (!stat(p, &st) && S_ISDIR(st.st_mode)) { err(17); return 0; }   /* folders do not move across volumes on Windows either */
        if (!(f & 1) && !access(q, F_OK)) { err(183); return 0; }
        if (copyfile(p, q, 0, COPYFILE_ALL)) { herrp(q); unlink(q); return 0; }
        if (f & 8) { int d = open(q, O_RDONLY); if (d >= 0) { fsync(d); close(d); } }
        if (unlink(p)) { herrp(p); return 0; } return 1; }
    if (r) { herrp(errno == ENOENT && access(p, F_OK) ? p : q); return 0; }
    return 1; }
K(MoveFileW, int, const uint16_t *a, const uint16_t *b) { return mv(a, b, 2); }
K(MoveFileExW, int, const uint16_t *a, const uint16_t *b, uint32_t f) { return mv(a, b, f); }
K(CopyFileW, int, const uint16_t *a, const uint16_t *b, int f) { char x[1024], y[1024], p[1024], q[1024]; if (!wide(a, x, 1024) || !wide(b, y, 1024) || !hpath(x, p, 1024) || !hpath(y, q, 1024)) return 0; if (f && access(q, F_OK) == 0) { err(80); return 0; } if (copyfile(p, q, 0, COPYFILE_DATA)) { herrp(access(p, F_OK) ? p : q); return 0; } return 1; }
K(SetEndOfFile, int, uint64_t h) { off_t o = lseek(FD(h), 0, SEEK_CUR); return o >= 0 && !ftruncate(FD(h), o); }
/* the file's data to the disk (a program that flushes before it reports a save as done, or before a rename) */
K(FlushFileBuffers, int, uint64_t h) { if (h < 0x103 || h >= 0x10000) return 1; if (fsync(FD(h)) && errno != EINVAL && errno != ENOTSUP && errno != ENOTTY) { herr(); return 0; } return 1; }
K(GetStdHandle, uint64_t, uint32_t n) { return 0x100 + (n == 0xfffffff6u ? 0 : n == 0xfffffff5u ? 1 : 2); }
static void putwide(const uint16_t *w, uint32_t n) { for (uint32_t i = 0; i < n; i++) fputc(w[i] < 128 ? w[i] : '?', stderr); }
K(WriteConsoleW, int, void *h, const uint16_t *s, uint32_t n, uint32_t *g, void *r) { putwide(s, n); if (g) *g = n; return 1; }
K(WriteConsoleA, int, void *h, const char *s, uint32_t n, uint32_t *g, void *r) { fwrite(s, 1, n, stderr); if (g) *g = n; return 1; }
K(OutputDebugStringW, void, const uint16_t *s) { uint32_t n = 0; while (s[n]) n++; putwide(s, n); }
K(AttachConsole, int, uint32_t p) { err(6); return 0; }
/* find files in one folder with a * or ? pattern */
#include <dirent.h>
/* Windows wildcards are only * and ? (fnmatch also read [ ] as a set and a backslash as an escape: "Save [1].sav"
   matched nothing); entries come back sorted by name, case-blind, as NTFS lists them (readdir's order is the disk's,
   and programs that take the first match took a different file than on Windows) */
typedef struct { int kind; DaisyModDir *d; char pat[256], dir[1024]; char **names; int n, at; } fobj;
static int wmatch(const char *p, const char *s) {
    const char *star = 0, *ss = 0;
    while (*s) { if (*p == '?' || tolower((unsigned char)*p) == tolower((unsigned char)*s)) { p++; s++; } else if (*p == '*') { star = p++; ss = s; } else if (star) { p = star + 1; s = ++ss; } else return 0; }
    while (*p == '*') p++;
    /* "*." matches names with no extension, as on Windows */
    if (*p == '.' && !p[1]) return 1;
    return !*p; }
static int ncmp(const void *a, const void *b) { return strcasecmp(*(char *const *)a, *(char *const *)b); }
static void flist(fobj *f) { struct dirent *e; int cap = 0; while ((e = daisy_mod_next(f->d))) { if (!wmatch(f->pat, e->d_name)) continue; if (f->n == cap) { cap = cap ? cap * 2 : 64; f->names = realloc(f->names, sizeof *f->names * (size_t)cap); } f->names[f->n++] = strdup(e->d_name); } if (f->n) qsort(f->names, (size_t)f->n, sizeof *f->names, ncmp); }
static void find_data(uint8_t *o, int w, const char *name, const struct stat *s) {
    memset(o, 0, w ? 592 : 320);
    uint32_t a = sattr(s), hi = (uint32_t)(s->st_size >> 32), lo = (uint32_t)s->st_size;
    uint64_t t[3] = {ft(s->st_ctime), ft(s->st_atime), ft(s->st_mtime)};
    memcpy(o, &a, 4); memcpy(o + 4, t, 24); memcpy(o + 28, &hi, 4); memcpy(o + 32, &lo, 4);
    if (w) w_KERNEL32_MultiByteToWideChar(65001, 0, (const uint8_t *)name, -1, (uint16_t *)(o + 44), 260);
    else strncpy((char *)o + 44, name, 259);
}
static int fnext(fobj *f, uint8_t *o, int w) {
    while (f->at < f->n) {
        const char *name = f->names[f->at++];
        char p[2048]; struct stat s;
        snprintf(p, sizeof p, "%s/%s", f->dir, name);
        if (daisy_mod_stat(p, &s)) continue;
        find_data(o, w, name, &s);
        return 1;
    }
    err(18);
    return 0;
}
static void find_free(fobj *f) {
    for (int i = 0; i < f->n; i++) free(f->names[i]);
    free(f->names);
    if (f->d) daisy_mod_close(f->d);
    free(f);
}
static uint64_t ffirst(const char *n, uint8_t *o, int w) {
    char p[1024];
    if (!hpath(n, p, sizeof p)) return ~0ull;
    fobj *f = calloc(1, sizeof *f);
    if (!f) { err(8); return ~0ull; }
    /* Engines query each component to recover its spelling. The install root
       itself has a virtual name. Never search its physical parent for it. */
    const char *root, *rel = w64_match_install(w64_unprefix(n), &root);
    if (rel && !*rel) {
        struct stat info;
        if (daisy_mod_stat(p, &info)) { free(f); err(2); return ~0ull; }
        find_data(o, w, strrchr(root, '\\') + 1, &info);
        return (uint64_t)f;
    }
    char *s = strrchr(p, '/');
    snprintf(f->pat, sizeof f->pat, "%s", s ? s + 1 : p);
    if (s) {
        *s = 0;
        snprintf(f->dir, sizeof f->dir, "%s", s == p ? "/" : p);
    } else strcpy(f->dir, ".");
    if (!strcmp(f->pat, "*.*")) strcpy(f->pat, "*");
    f->d = daisy_mod_open(f->dir);
    if (!f->d) { free(f); err(3); return ~0ull; }
    flist(f);
    if (!fnext(f, o, w)) { find_free(f); err(2); return ~0ull; }
    return (uint64_t)f;
}
K(FindFirstFileA, uint64_t, const char *n, uint8_t *o) { return ffirst(n, o, 0); }
K(FindFirstFileW, uint64_t, const uint16_t *n, uint8_t *o) { char b[1024]; return wide(n, b, 1024) ? ffirst(b, o, 1) : ~0ull; }
/* a search that found nothing gave INVALID_HANDLE_VALUE, and programs close it all the same (Farming Simulator 2019):
   0 and ERROR_INVALID_HANDLE, as on Windows */
static int nofind(const fobj *f) { if ((uint64_t)f + 1 > 0x10000) return 0; err(6); return 1; }
K(FindNextFileA, int, fobj *f, uint8_t *o) { return nofind(f) ? 0 : fnext(f, o, 0); }
K(FindNextFileW, int, fobj *f, uint8_t *o) { return nofind(f) ? 0 : fnext(f, o, 1); }
K(FindClose, int, fobj *f) { if (nofind(f)) return 0; find_free(f); return 1; }
#include "directory_query.h"
/* Recursive enumerators open a child by name relative to the current directory
   handle. The name is counted in bytes and need not have a trailing zero. */
typedef struct {
    uint32_t size;
    uint64_t root;
    const query_pattern *name;
    uint32_t flags;
    void *security, *quality;
} nt_attributes;
K(NtCreateFile, uint32_t, uint64_t *out, uint32_t acc, const nt_attributes *attr, uint64_t *iosb,
    const int64_t *allocation, uint32_t attrs, uint32_t share, uint32_t disposition, uint32_t options,
    const void *extended, uint32_t extended_size) {
    if (!iosb) return 0xc000000d;
    iosb[1] = 0;
    if (!out || !attr || attr->size != sizeof *attr || !attr->name) return iosb[0] = 0xc000000d;
    /* FILE_OPEN, FILE_DIRECTORY_FILE. Don't perform a different operation for
       callers asking for creation, deletion or non-directory access. */
    if (!attr->root || disposition != 1 || !(options & 1) || (options & 0x1040) || extended_size)
        return iosb[0] = 0xc00000bb;
    if (attr->root < 0x100 || attr->root >= 0x10000) return iosb[0] = 0xc0000008;
    const query_pattern *s = attr->name;
    if (!s->text || !s->length || (s->length & 1) || s->length > s->capacity) return iosb[0] = 0xc000000d;
    char name[1024];
    int n = w_KERNEL32_WideCharToMultiByte(65001, 0, s->text, s->length / 2, (uint8_t *)name, sizeof name - 1, NULL, NULL);
    if (n <= 0) return iosb[0] = 0xc0000106;
    name[n] = 0;
    if (memchr(name, 0, n) || strpbrk(name, "/\\:") || !strcmp(name, "..") || !strcmp(name, "."))
        return iosb[0] = 0xc0000033;
    int parent = FD(attr->root);
    pthread_mutex_lock(&g_shm);
    int dir = g_share[parent].on == 2 ? dup(parent) : -1;
    pthread_mutex_unlock(&g_shm);
    if (dir < 0) return iosb[0] = 0xc0000008;
    int fd = openat(dir, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | ((options & 0x200000) ? O_NOFOLLOW : 0));
    int e = errno;
    close(dir);
    if (fd < 0) return iosb[0] = e == ENOENT ? 0xc0000034 : e == ENOTDIR ? 0xc0000103 :
                                 e == EMFILE || e == ENFILE ? 0xc000011f : 0xc0000022;
    if (fd >= 0x10000 - 0x100 || !share_open(fd, acc, share)) { close(fd); return iosb[0] = 0xc000011f; }
    *out = 0x100 + fd;
    iosb[1] = 1; /* FILE_OPENED */
    return iosb[0] = 0;
}
K(NtQueryDirectoryFile, uint32_t, uint64_t h, void *event, void *routine, void *context, uint64_t *iosb,
    uint8_t *out, uint32_t size, uint32_t kind, uint8_t single, const void *pattern, uint8_t restart) {
    if (!iosb) return 0xc000000d;
    iosb[1] = 0;
    if (event || routine) return iosb[0] = 0xc00000bb;
    if (h < 0x100 || h >= 0x10000) return iosb[0] = 0xc0000008;
    return iosb[0] = directory_query(FD(h), out, size, kind, single, pattern, restart, &iosb[1]);
}
K(GetFullPathNameW, uint32_t, const uint16_t *n, uint32_t c, uint16_t *o, uint16_t **fp) { char b[1024], t[1100]; if (!wide(n, b, 1024)) return 0; int k = w64_fullpath(b, t, 1100); if (!o || c <= (uint32_t)k) return k + 1; w_KERNEL32_MultiByteToWideChar(65001, 0, (uint8_t *)t, -1, o, c); if (fp) { uint16_t *r = o; for (uint16_t *q = o; *q; q++) if (*q == '\\') r = q + 1; *fp = r; } return k; }
K(GetTempPathW, uint32_t, uint32_t n, uint16_t *o) { char t[200]; int k = tmpw(t, sizeof t); if (!o || (uint32_t)k + 1 > n) return k + 1; return w_KERNEL32_MultiByteToWideChar(65001, 0, (uint8_t *)t, -1, o, n) - 1; }
K(GetCurrentDirectoryW, uint32_t, uint32_t n, uint16_t *o) { int k = w_KERNEL32_MultiByteToWideChar(65001, 0, (uint8_t *)w64_cwdwin(), -1, 0, 0); if (!o || n < (uint32_t)k) return k; return w_KERNEL32_MultiByteToWideChar(65001, 0, (uint8_t *)w64_cwdwin(), -1, o, n) - 1; }   /* too little room: the size with the 0 */
extern int w64_argc; extern char **w64_argv; static uint16_t g_cmdw[4096]; static char g_cmda[4096];
const char *w64_cmdline(void) {
    if (!g_cmda[0]) {
        char path[512];
        module_path(w64_main, w64_main ? w64_main->name : "app.exe", path);
        int k = snprintf(g_cmda, sizeof g_cmda, "\"%s\"", path);
        for (int i = 1; i < w64_argc && k < sizeof g_cmda - 1; i++)
            k += snprintf(g_cmda + k, sizeof g_cmda - k, strchr(w64_argv[i], ' ') ? " \"%s\"" : " %s", w64_argv[i]);
        mod_u16(g_cmda, g_cmdw, sizeof g_cmdw / sizeof *g_cmdw);
    }
    return g_cmda;
}
K(GetCommandLineA, const char *, void) { return w64_cmdline(); }
K(GetCommandLineW, const uint16_t *, void) { w64_cmdline(); return g_cmdw; }
K(GetStartupInfoA, void, uint8_t *o) { memset(o, 0, 104); o[0] = 104; }
K(GetStartupInfoW, void, uint8_t *o) { memset(o, 0, 104); o[0] = 104; }
K(GetNativeSystemInfo, void, uint32_t *s) { w_KERNEL32_GetSystemInfo(s); }
K(ExitProcess, void, uint32_t c) { fprintf(stderr, "w64: ExitProcess(%u) from %p\n", c, __builtin_return_address(0)); exit(c); }   /* a quiet exit names its caller */
K(IsDebuggerPresent, int, void) { return 0; }
K(SetErrorMode, uint32_t, uint32_t m) { return 0; }
K(SetHandleCount, uint32_t, uint32_t n) { return n; }   /* the old C runtime asks for file handles; there is no limit to raise */
K(MulDiv, int, int a, int b, int c) { if (!c) return -1; int64_t p = (int64_t)a * b; return (int)((p + (p < 0 ? -1 : 1) * (c < 0 ? -c : c) / 2) / c); }
K(LoadLibraryA, void *, const char *n) { void *h = w64_module(n); if (!h && !w64_has_providers()) err(126); return h; }
K(SetThreadExecutionState, uint32_t, uint32_t f) { return 0x80000000u; }
K(GetSystemPowerStatus, int, uint8_t *o) { memset(o, 0, 12); o[0] = 1; o[1] = 128; o[2] = 255; return 1; }
K(VerSetConditionMask, uint64_t, uint64_t m, uint32_t t, uint8_t c) { for (int i = 0; i < 8; i++) if (t & 1u << i) m |= (uint64_t)(c & 7) << 3 * i; return m; }   /* three bits for each field */
/* compared with the version that GetVersionExW and RtlGetVersion name. A yes to everything made libcurl take Windows for
   both newer and older than it is. Major, minor and service pack are one number, by the condition of the first one given */
static int ver_is(uint64_t have, uint64_t want, int c) { return c == 1 ? have == want : c == 2 ? have > want : c == 3 ? have >= want : c == 4 ? have < want : c == 5 ? have <= want : 0; }
static int ver_ok(const uint32_t *v, const uint16_t *sp, uint8_t product, uint32_t t, uint64_t m) {
    if (!t) { err(87); return 0; } static const uint8_t bit[4] = {1, 0, 5, 4}; const uint32_t mine[4] = {10, 0, 0, 0}, theirs[4] = {v[1], v[2], sp[0], sp[1]}; uint64_t have = 0, want = 0; int c = 0, ok;
    for (int i = 0; i < 4; i++) { have <<= 16; want <<= 16; if (t & 1u << bit[i]) { if (!c) c = m >> 3 * bit[i] & 7; have |= mine[i]; want |= theirs[i] & 0xffff; } }
    ok = !(t & 0x33) || ver_is(have, want, c); if (t & 4) ok = ok && ver_is(19045, v[3], m >> 6 & 7); if (t & 8) ok = ok && ver_is(2, v[4], m >> 9 & 7); if (t & 0x80) ok = ok && ver_is(1, product, m >> 21 & 7);
    if (!ok) err(1150); return ok; }   /* ERROR_OLD_WIN_VERSION */
K(VerifyVersionInfoA, int, const uint8_t *i, uint32_t t, uint64_t m) { return ver_ok((const uint32_t *)i, (const uint16_t *)(i + 148), i[154], t, m); }
K(VerifyVersionInfoW, int, const uint8_t *i, uint32_t t, uint64_t m) { return ver_ok((const uint32_t *)i, (const uint16_t *)(i + 276), i[282], t, m); }
K(VirtualLock, int, void *p, uint64_t n) { return !mlock(p, n); }
K(VirtualUnlock, int, void *p, uint64_t n) { return !munlock(p, n); }
K(GlobalAlloc, void *, uint32_t f, uint64_t n) { return w64_zslack(w64_alloc(n, f & 0x40), n); }
K(GlobalLock, void *, void *p) { return p; }
K(GlobalUnlock, int, void *p) { return 1; }
K(GlobalFree, void *, void *p) { free(p); return 0; }
K(GetExitCodeThread, int, obj *h, uint32_t *c) { obj *o = tobj(h); if (!o) { err(6); return 0; } *c = o->done ? o->code : 259; return 1; }
void w64_sleep_ms(uint32_t); K(SleepEx, uint32_t, uint32_t ms, int a) { if (alerted(a)) return 0xc0; w64_sleep_ms(ms); return 0; }
K(EnumResourceNamesW, int, void *m, void *t, void *f, int64_t l) { err(1813); return 0; }
K(SetEnvironmentVariableA, int, const char *n, const char *v) { int r = v ? !setenv(n, v, 1) : !unsetenv(n); w64_penv_changed(); return r; }
K(GetLocaleInfoA, int, uint32_t l, uint32_t t, char *o, int n) { const char *v = (t & 0xffff) == 0x59 ? "en" : (t & 0xffff) == 0x5a ? "US" : "en"; if (n) snprintf(o, n, "%s", v); return (int)strlen(v) + 1; }
K(GetTimeZoneInformation, uint32_t, uint8_t *o) { memset(o, 0, 172); time_t t = time(0); struct tm *l = localtime(&t); int32_t b = (int32_t)(-l->tm_gmtoff / 60); memcpy(o, &b, 4); return 0; }
K(GetSystemTime, void, uint16_t *o) { struct timeval v; gettimeofday(&v, 0); struct tm *t = gmtime(&v.tv_sec); o[0] = t->tm_year + 1900; o[1] = t->tm_mon + 1; o[2] = t->tm_wday; o[3] = t->tm_mday; o[4] = t->tm_hour; o[5] = t->tm_min; o[6] = t->tm_sec; o[7] = v.tv_usec / 1000; }
K(SystemTimeToFileTime, int, const uint16_t *s, uint64_t *f) { struct tm t = {0}; t.tm_year = s[0] - 1900; t.tm_mon = s[1] - 1; t.tm_mday = s[3]; t.tm_hour = s[4]; t.tm_min = s[5]; t.tm_sec = s[6]; *f = ft(timegm(&t)) + s[7] * 10000ull; return 1; }
K(FormatMessageW, uint32_t, uint32_t f, void *s, uint32_t e, uint32_t l, uint16_t *b, uint32_t n, void *a) { char t[64]; int k = snprintf(t, 64, "Windows error %u", e); if (f & 0x100) { uint16_t *q = calloc(64, 2); for (int i = 0; i <= k; i++) q[i] = t[i]; *(uint16_t **)b = q; return k; } if ((uint32_t)k >= n) return 0; for (int i = 0; i <= k; i++) b[i] = t[i]; return k; }
K(GetDiskFreeSpaceExW, int, const void *p, uint64_t *a, uint64_t *b, uint64_t *c) { uint64_t v = 8ull << 30; if (a) *a = v; if (b) *b = v * 4; if (c) *c = v; return 1; }
K(CreateWaitableTimerA, uint64_t, void *s, int m, const void *n) { return mkev(m, 0); }
/* waitable timers: a Mac timer sets the event when due, then every period */
#include <dispatch/dispatch.h>
static struct { void *h; dispatch_source_t t; } g_wt[256]; static pthread_mutex_t g_wtm = PTHREAD_MUTEX_INITIALIZER;
static void wtstop(void *h) { for (int i = 0; i < 256; i++) if (g_wt[i].h == h) { dispatch_source_cancel(g_wt[i].t); dispatch_release(g_wt[i].t); g_wt[i].h = 0; } }
K(SetWaitableTimer, int, void *h, const int64_t *d, int p, void *f, void *a, int r) { if (event_id((uint64_t)h)) { err(6); return 0; } pthread_mutex_lock(&g_wtm); wtstop(h); int i = 0; while (i < 256 && g_wt[i].h) i++; if (i == 256) { pthread_mutex_unlock(&g_wtm); err(8); return 0; }
    int64_t ns; if (*d <= 0) ns = -*d * 100; else { uint64_t now; w_KERNEL32_GetSystemTimeAsFileTime(&now); ns = (*d - (int64_t)now) * 100; if (ns < 0) ns = 0; } if (!w_KERNEL32_ResetEvent(h)) { pthread_mutex_unlock(&g_wtm); return 0; } dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, DISPATCH_TIMER_STRICT, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0)); dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, ns), p > 0 ? (uint64_t)p * 1000000 : DISPATCH_TIME_FOREVER, 100000); dispatch_source_set_event_handler(t, ^{ w_KERNEL32_SetEvent(h); }); g_wt[i].h = h; g_wt[i].t = t; dispatch_resume(t); pthread_mutex_unlock(&g_wtm); return 1; }
void w64_timer_close(void *h) { if ((uint64_t)h > 0x10000) { pthread_mutex_lock(&g_wtm); wtstop(h); pthread_mutex_unlock(&g_wtm); } }
K(CancelWaitableTimer, int, void *h) { pthread_mutex_lock(&g_wtm); wtstop(h); pthread_mutex_unlock(&g_wtm); return 1; }
K(SetWaitableTimerEx, int, void *h, const int64_t *d, int p, void *f, void *a, void *c, uint32_t tol) { return w_KERNEL32_SetWaitableTimer(h, d, p, f, a, 0); }
/* I/O completion ports. A port is an auto-reset event with a queue of completions behind it; a file, pipe or socket
   handle is tied to a port and a key by CreateIoCompletionPort, and each overlapped operation on it that finishes
   (w64_io_done: at once for files, from the socket thread in net.c for sockets, from the pipe threads) queues its
   (bytes, key, OVERLAPPED) there and sets the OVERLAPPED's event. Before, tying a handle to a port did nothing: a
   server waiting on its port for reads never saw one. An event handle with its low bit set asks for no completion,
   as on Windows; FILE_SKIP_COMPLETION_PORT_ON_SUCCESS (SetFileCompletionNotificationModes) skips the queue for an
   operation that finished at once (the caller had its answer from the call). */
typedef struct { void *port; uint64_t key; uint8_t skip; } ioassoc;
static ioassoc g_ioa[0x10000 - 0x100]; static pthread_mutex_t g_ioam = PTHREAD_MUTEX_INITIALIZER;
typedef struct { void *port; uint32_t n; uint64_t k; void *ov; } cqe;
static cqe *g_cq; static int g_ncq, g_cqcap; static pthread_mutex_t g_cqm = PTHREAD_MUTEX_INITIALIZER;
static int cq_push(void *port, uint32_t n, uint64_t k, void *ov) {
    pthread_mutex_lock(&g_cqm);
    if (g_ncq == g_cqcap) { int nc = g_cqcap ? g_cqcap * 2 : 1024; cqe *q = realloc(g_cq, sizeof *q * (size_t)nc); if (!q) { pthread_mutex_unlock(&g_cqm); return 0; } g_cq = q; g_cqcap = nc; }
    g_cq[g_ncq].port = port; g_cq[g_ncq].n = n; g_cq[g_ncq].k = k; g_cq[g_ncq].ov = ov; g_ncq++; pthread_mutex_unlock(&g_cqm);
    w_KERNEL32_SetEvent(port); return 1; }
void w64_iocp_forget(uint64_t h) { if (h >= 0x100 && h < 0x10000) { pthread_mutex_lock(&g_ioam); memset(&g_ioa[h - 0x100], 0, sizeof g_ioa[0]); pthread_mutex_unlock(&g_ioam); } }
static ioassoc assoc_of(uint64_t h) { ioassoc a = {0}; if (h >= 0x100 && h < 0x10000) { pthread_mutex_lock(&g_ioam); a = g_ioa[h - 0x100]; pthread_mutex_unlock(&g_ioam); } return a; }
/* an operation finished later (a pipe or socket thread): the OVERLAPPED is already filled in */
void w64_io_signal(uint64_t h, uint64_t *ov) {
    uint64_t ev = ov[3]; if (ev & ~1ull) w_KERNEL32_SetEvent((void *)(ev & ~1ull));
    ioassoc a = assoc_of(h); if (a.port && !(ev & 1)) cq_push(a.port, (uint32_t)ov[1], a.key, ov); }
/* an operation of handle h on OVERLAPPED ov finished now with n bytes and status (0 or a Win32 error): the answer the
   call itself gives (1 = success) */
int w64_io_done(uint64_t h, uint64_t *ov, uint32_t n, uint32_t status) {
    ov[1] = n; __atomic_store_n(&ov[0], (uint64_t)status, __ATOMIC_RELEASE);
    uint64_t ev = ov[3]; if (ev & ~1ull) w_KERNEL32_SetEvent((void *)(ev & ~1ull));
    ioassoc a = assoc_of(h); if (a.port && !(ev & 1) && !(a.skip && !status)) cq_push(a.port, n, a.key, ov);
    if (status) { err(status); return 0; } return 1; }
K(CreateIoCompletionPort, uint64_t, uint64_t f, uint64_t p, uint64_t k, uint32_t n) {
    uint64_t port = p ? p : mkev(0, 0); if (!port) { err(8); return 0; }
    if (f != ~0ull) { if (f < 0x100 || f >= 0x10000) { err(87); return 0; } pthread_mutex_lock(&g_ioam); g_ioa[f - 0x100].port = (void *)port; g_ioa[f - 0x100].key = k; pthread_mutex_unlock(&g_ioam); }
    err(0); return port; }
K(SetFileCompletionNotificationModes, int, uint64_t h, uint8_t f) { if (h < 0x100 || h >= 0x10000) { err(6); return 0; } pthread_mutex_lock(&g_ioam); g_ioa[h - 0x100].skip = f & 1; pthread_mutex_unlock(&g_ioam); return 1; }
K(PostQueuedCompletionStatus, int, sobj *o, uint32_t n, uint64_t k, void *v) { if (!cq_push(o, n, k, v)) { err(1450); return 0; } return 1; }
/* the oldest completion for this port; one that failed comes back as FALSE with its OVERLAPPED and error, as on Windows */
static int cq_take(void *o, uint32_t *n, uint64_t *k, void **ov) {
    pthread_mutex_lock(&g_cqm); int got = -1, more = 0;
    for (int i = 0; i < g_ncq; i++) if (g_cq[i].port == o) { if (got < 0) got = i; else { more = 1; break; } }
    if (got < 0) { pthread_mutex_unlock(&g_cqm); return 0; }
    cqe e = g_cq[got]; memmove(&g_cq[got], &g_cq[got + 1], sizeof g_cq[0] * (size_t)(g_ncq - got - 1)); g_ncq--; pthread_mutex_unlock(&g_cqm);
    if (more) w_KERNEL32_SetEvent(o);
    if (n) *n = e.n; if (k) *k = e.k; if (ov) *ov = e.ov;
    uint64_t st = e.ov ? __atomic_load_n(&((uint64_t *)e.ov)[0], __ATOMIC_ACQUIRE) : 0;
    return st && st != 0x103 ? -(int)st : 1; }
K(GetQueuedCompletionStatus, int, void *o, uint32_t *n, uint64_t *k, void **ov, uint32_t ms) {
    uint64_t end = ms == ~0u ? ~0ull : clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + ms * 1000000ull;
    for (;;) {
        int r = cq_take(o, n, k, ov); if (r == 1) return 1; if (r < 0) { err((uint32_t)-r); return 0; }
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); if (now >= end) { if (ov) *ov = 0; err(258); return 0; }
        uint64_t left = end == ~0ull ? ~0u : (end - now) / 1000000 + 1;
        if (w64_wait1(o, left > 0xfffffffeull ? 0xfffffffeu : (uint32_t)left) == 258 && end != ~0ull && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) >= end) { if (cq_take(o, n, k, ov) == 1) return 1; if (ov) *ov = 0; err(258); return 0; }
    } }
/* OVERLAPPED_ENTRY: lpCompletionKey, lpOverlapped, Internal, dwNumberOfBytesTransferred (32 bytes) */
K(GetQueuedCompletionStatusEx, int, void *o, uint8_t *e, uint32_t cnt, uint32_t *got, uint32_t ms, int alert) {
    if (!e || !cnt || !got) { err(87); return 0; } *got = 0; uint32_t n; uint64_t k; void *ov;
    int r = w_KERNEL32_GetQueuedCompletionStatus(o, &n, &k, &ov, ms);
    if (!r && !ov) return 0;
    for (;;) { uint64_t in = ov ? ((uint64_t *)ov)[0] : 0; memcpy(e + 32 * *got, &k, 8); memcpy(e + 32 * *got + 8, &ov, 8); memcpy(e + 32 * *got + 16, &in, 8); memcpy(e + 32 * *got + 24, &n, 4); (*got)++;
        if (*got == cnt) break; int q = cq_take(o, &n, &k, &ov); if (!q) break; }
    return 1; }
K(UnregisterWait, int, void *h) { return 1; }   /* RegisterWaitForSingleObject registers nothing (it fails), so nothing is waiting */
K(CompareStringA, int, uint32_t l, uint32_t f, const char *a, int n, const char *b, int m) { int la = n < 0 ? (int)strlen(a) : n, lb = m < 0 ? (int)strlen(b) : m, k = la < lb ? la : lb, r = f & 1 ? strncasecmp(a, b, k) : strncmp(a, b, k); if (!r) r = la - lb; return r < 0 ? 1 : r > 0 ? 3 : 2; }

/* ---- third group */
/* fiber-local storage: per thread, in a block the thread block points to (FlsData, +0x17c8), so the values are still
   there when the thread ends; each slot's callback then runs with its value, as on Windows (a C runtime frees its
   per-thread data there; nothing ran before) */
static void *g_flsf[128]; static uint8_t g_flsu[128];
static void **flsv(int make) { void ***x = (void ***)(w64_teb() + 0x17c8); if (!*x && make) *x = calloc(128, sizeof(void *)); return *x; }
K(FlsAlloc, uint32_t, void *f) { for (int i = 0; i < 128; i++) if (!__sync_lock_test_and_set(&g_flsu[i], 1)) { g_flsf[i] = f; return i; } err(1128); return ~0u; }
K(FlsFree, int, uint32_t i) { if (i >= 128 || !g_flsu[i]) { err(87); return 0; } void **v = flsv(0); if (v && v[i] && g_flsf[i]) ((WINAPI64 void (*)(void *))A64_FN(g_flsf[i]))(v[i]); if (v) v[i] = 0; g_flsf[i] = 0; g_flsu[i] = 0; return 1; }
/* FlsGetValue2 reads the same slot without changing the thread's last error,
   even when the slot has no value yet. */
K(FlsGetValue2, void *, uint32_t i) {
    void **v = flsv(0);
    return v && i < 128 ? v[i] : NULL;
}
K(FlsGetValue, void *, uint32_t i) {
    if (i >= 128) { err(87); return NULL; }
    err(0);
    return w_KERNEL32_FlsGetValue2(i);
}
K(FlsSetValue, int, uint32_t i, void *v) { if (i >= 128) { err(87); return 0; } void **b = flsv(1); if (!b) { err(8); return 0; } b[i] = v; return 1; }
/* a thread is ending (w64/loader.c, its thread block's destructor): its fiber-local callbacks, then its mutexes */
/* threads that ended lately, for a message sent or posted to one (user32: SendMessage gives up, PostThreadMessage fails) */
static uint32_t g_deadt[256]; static unsigned g_deadn;
int w64_tid_state(uint32_t tid) { int r = -1; pthread_mutex_lock(&g_thm);
    for (int i = 0; i < 1024 && r < 0; i++) if (g_th[i] && g_th[i]->tid == tid) r = !g_th[i]->done;
    for (int i = 0; i < 256 && r < 0; i++) if (g_deadt[i] && g_deadt[i] == tid) r = 0;
    pthread_mutex_unlock(&g_thm); return r; }
void w64_k32_thread_end(void) { uint32_t me = *(uint32_t *)(w64_teb() + 0x48); pthread_mutex_lock(&g_thm); g_deadt[g_deadn++ % 256] = me; pthread_mutex_unlock(&g_thm); void **v = flsv(0); if (v) { for (int i = 0; i < 128; i++) if (g_flsu[i] && g_flsf[i] && v[i]) { void *x = v[i]; v[i] = 0; ((WINAPI64 void (*)(void *))A64_FN(g_flsf[i]))(x); } free(v); *(void ***)(w64_teb() + 0x17c8) = 0; } mutex_abandon(); }
K(GetACP, uint32_t, void) { return 65001; }
K(GetOEMCP, uint32_t, void) { return 65001; }
K(GetConsoleCP, uint32_t, void) { return 65001; }
K(GetConsoleOutputCP, uint32_t, void) { return 65001; }
K(SetConsoleOutputCP, int, uint32_t c) { return 1; }
K(IsValidCodePage, int, uint32_t c) { return 1; }
K(SetConsoleMode, int, void *h, uint32_t m) { err(6); return 0; }
K(GetConsoleScreenBufferInfo, int, void *h, void *o) { err(6); return 0; }
K(SetConsoleTextAttribute, int, void *h, uint16_t a) { return 1; }
K(SetStdHandle, int, uint32_t n, uint64_t h) { return 1; }
K(lstrlenW, int, const uint16_t *s) { int n = 0; while (s && s[n]) n++; return n; }
K(lstrlenA, int, const char *s) { return s ? (int)strlen(s) : 0; }
K(GetEnvironmentStringsW, uint16_t *, void) { char **environ = w64_penv(); size_t n = 1; for (int i = 0; environ[i]; i++) n += strlen(environ[i]) + 1; uint16_t *o = calloc(n + 1, 2), *p = o; for (int i = 0; environ[i]; i++) { for (char *c = environ[i]; *c; c++) *p++ = (uint8_t)*c; *p++ = 0; } return o; }
K(FreeEnvironmentStringsW, int, void *p) { free(p); return 1; }
K(GetEnvironmentVariableW, uint32_t, const uint16_t *n, uint16_t *o, uint32_t c) { char b[256]; if (!wide(n, b, 256)) return 0; const char *v = w64_pgetenv(b); if (!v) { err(203); return 0; } uint32_t l = (uint32_t)strlen(v); if (l >= c) return l + 1; for (uint32_t i = 0; i <= l; i++) o[i] = (uint8_t)v[i]; return l; }
K(SetEnvironmentVariableW, int, const uint16_t *n, const uint16_t *v) { char a[256], b[2048]; if (!wide(n, a, 256)) return 0; int r = !v ? !unsetenv(a) : wide(v, b, 2048) && !setenv(a, b, 1); w64_penv_changed(); return r; }
K(ExpandEnvironmentStringsW, uint32_t, const uint16_t *s, uint16_t *o, uint32_t n) { uint32_t l = w_KERNEL32_lstrlenW(s); if (o && l < n) memcpy(o, s, l * 2 + 2); return l + 1; }
K(SetCurrentDirectoryW, int, const uint16_t *p) { char b[1024], q[1024]; return wide(p, b, 1024) && hpath(b, q, 1024) && !chdir(q); }
K(FindFirstFileExA, uint64_t, const char *n, int l, uint8_t *o, int s, void *f, uint32_t fl) { return w_KERNEL32_FindFirstFileA(n, o); }
K(FindFirstFileExW, uint64_t, const uint16_t *n, int l, uint8_t *o, int s, void *f, uint32_t fl) { return w_KERNEL32_FindFirstFileW(n, o); }
K(GetFileTime, int, uint64_t h, uint64_t *a, uint64_t *b, uint64_t *c) { struct stat s; if (fstat(FD(h), &s)) { herr(); return 0; } if (a) *a = ft(s.st_ctime); if (b) *b = ft(s.st_atime); if (c) *c = ft(s.st_mtime); return 1; }
K(SetFileTime, int, uint64_t h, void *a, void *b, const uint64_t *c) { if (c) { struct timeval t[2]; t[0].tv_sec = t[1].tv_sec = (time_t)((*c - 116444736000000000ull) / 10000000); t[0].tv_usec = t[1].tv_usec = 0; futimes(FD(h), t); } return 1; }
/* read-only: the write bits off (on, for the owner, when cleared); hidden: the Mac's hidden flag. A program that marks
   its settings read-only, or clears the flag before it writes, gets what it asked for. */
K(SetFileAttributesW, int, const uint16_t *n, uint32_t a) { char b[1024], p[1024]; struct stat s; if (!wide(n, b, 1024) || !hpath(b, p, 1024)) return 0; if (stat(p, &s)) { herrp(p); return 0; }
    mode_t m = a & 1 ? s.st_mode & ~0222 : s.st_mode | 0200; if ((m & 07777) != (s.st_mode & 07777) && chmod(p, m & 07777)) { herrp(p); return 0; }
    uint32_t fl = a & 2 ? s.st_flags | UF_HIDDEN : s.st_flags & ~UF_HIDDEN; if (fl != s.st_flags && chflags(p, fl)) { herrp(p); return 0; } return 1; }
/* Qt 6 renames (QSaveFile commit) and deletes (QFile::remove, QLockFile) through the handle. Answering 1 without doing it
   left Audacity's settings unwritten and its settings lock in place, so every later start waited on that lock forever. */
K(SetFileInformationByHandle, int, uint64_t h, int c, void *p, uint32_t n) {
    if (c == 6) return !ftruncate(FD(h), *(int64_t *)p);                       /* FileEndOfFileInfo */
    if (c == 4 || c == 21 || c == 3 || c == 22) {
        char cur[1024]; if (fcntl(FD(h), F_GETPATH, cur) < 0) { herr(); return 0; }
        if (c == 4 || c == 21) {                                                /* FileDisposition(Ex)Info: delete flag in bit 0 */
            if (!(*(uint8_t *)p & 1)) return 1;
            if (unlink(cur)) { herr(); return 0; } return 1;
        }
        uint32_t fl = *(uint32_t *)p, len = *(uint32_t *)((char *)p + 16) / 2; /* FileRename(Ex)Info: flags, root, length, name */
        int repl = c == 3 ? (fl & 0xff) != 0 : (fl & 1) != 0;
        uint16_t w[1024]; if (len > 1023) len = 1023; memcpy(w, (char *)p + 20, len * 2); w[len] = 0;
        char b[1024], q[1024]; if (!wide(w, b, 1024) || !hpath(b, q, 1024)) { err(3); return 0; }
        if (!repl && access(q, F_OK) == 0) { err(183); return 0; }
        if (rename(cur, q)) { herr(); return 0; } return 1;
    }
    return 1;
}
K(GetFinalPathNameByHandleW, uint32_t, uint64_t h, uint16_t *o, uint32_t n, uint32_t f) {
    char p[PATH_MAX], b[1100] = "\\\\?\\";
    if (fcntl(FD(h), F_GETPATH, p) < 0) { herr(); return 0; }
    host_to_windows(p, b + 4, sizeof b - 4);
    int need = w_KERNEL32_MultiByteToWideChar(65001, 0, (const uint8_t *)b, -1, NULL, 0);
    if (!o || n < (uint32_t)need) return need;
    return w_KERNEL32_MultiByteToWideChar(65001, 0, (const uint8_t *)b, -1, o, need) - 1;
}
static void fts(uint64_t f, uint16_t *o) { time_t t = (time_t)((f - 116444736000000000ull) / 10000000); struct tm k; gmtime_r(&t, &k); o[0] = k.tm_year + 1900; o[1] = k.tm_mon + 1; o[2] = k.tm_wday; o[3] = k.tm_mday; o[4] = k.tm_hour; o[5] = k.tm_min; o[6] = k.tm_sec; o[7] = f / 10000 % 1000; }
K(FileTimeToSystemTime, int, const uint64_t *f, uint16_t *o) { fts(*f, o); return 1; }
K(FileTimeToLocalFileTime, int, const uint64_t *f, uint64_t *o) { time_t t = (time_t)((*f - 116444736000000000ull) / 10000000); struct tm k; localtime_r(&t, &k); *o = *f + k.tm_gmtoff * 10000000ll; return 1; }
K(LocalFileTimeToFileTime, int, const uint64_t *f, uint64_t *o) { time_t t = time(0); struct tm k; localtime_r(&t, &k); *o = *f - k.tm_gmtoff * 10000000ll; return 1; }
K(SystemTimeToTzSpecificLocalTime, int, void *z, const uint16_t *s, uint16_t *o) { uint64_t f, g; w_KERNEL32_SystemTimeToFileTime(s, &f); w_KERNEL32_FileTimeToLocalFileTime(&f, &g); fts(g, o); return 1; }
K(GetLocalTime, void, uint16_t *o) { uint64_t f, g; w_KERNEL32_GetSystemTimeAsFileTime(&f); w_KERNEL32_FileTimeToLocalFileTime(&f, &g); fts(g, o); }
K(GetSystemTimePreciseAsFileTime, void, uint64_t *t) { w_KERNEL32_GetSystemTimeAsFileTime(t); }
K(CompareFileTime, int, const uint64_t *a, const uint64_t *b) { return *a < *b ? -1 : *a > *b; }
K(FileTimeToDosDateTime, int, const uint64_t *f, uint16_t *d, uint16_t *t) { uint16_t s[8]; fts(*f, s); *d = (s[0] - 1980) << 9 | s[1] << 5 | s[3]; *t = s[4] << 11 | s[5] << 5 | s[6] / 2; return 1; }
K(GetProcessTimes, int, void *p, uint64_t *c, uint64_t *e, uint64_t *k, uint64_t *u) { *c = *e = 0; *k = 0; *u = clock() * 10ull; return 1; }
K(GetProcessAffinityMask, int, void *p, uint64_t *a, uint64_t *b) { int n = ncpu(); *a = *b = processor_mask(n); return 1; }
K(SetProcessAffinityMask, int, void *p, uint64_t m) { return 1; }
K(SetThreadAffinityMask, uint64_t, void *t, uint64_t m) { return 1; }
K(GetThreadPriority, int, void *t) { obj *o = tobj(t); return o ? o->prio : 0; }
#include <mach/mach.h>
static obj *cur(void) { if (!g_self) { obj *o = calloc(1, sizeof *o); o->kind = 1; o->t = pthread_self(); pthread_mutex_init(&o->m, 0); pthread_cond_init(&o->c, 0); g_self = o; reg(o); } return g_self; }
static obj *tobj(obj *o) { return (uint64_t)o == (uint64_t)-2 ? cur() : (intptr_t)o > UINT32_MAX && o->kind == 1 ? o : 0; }
K(ResumeThread, uint32_t, obj *h) { obj *o = tobj(h); if (!o) { if (getenv("W64_NTRACE")) fprintf(stderr, "w64: ResumeThread(%p): not a thread handle\n", (void *)h); err(6); return ~0u; } /* its mutex only if it has not begun: a paused one may hold it */ if (__atomic_load_n(&o->susp, __ATOMIC_ACQUIRE)) { pthread_mutex_lock(&o->m); int s = o->susp; if (s) { o->susp = 0; pthread_cond_broadcast(&o->c); pthread_mutex_unlock(&o->m); return 1; } pthread_mutex_unlock(&o->m); } if (o->done) return ~0u; int p = o->nsusp; if (p) { o->nsusp--; thread_resume(o->port); } return p; }
K(SuspendThread, uint32_t, obj *h) { obj *o = tobj(h); if (!o || o->done) { err(6); return ~0u; } int p = o->nsusp; if (thread_suspend(o->port)) { err(5); return ~0u; } o->nsusp++; return p; }
#ifdef __aarch64__
/* Read a suspended Windows thread's translated register file, not the host registers. */
K(GetThreadContext, int, obj *h, uint8_t *c) {
#if W64_LIFTED
    extern void a64_thread_context(const cpu_t *, uint8_t *, uint32_t);
    obj *o = tobj(h);
    if (!o || o->done || o == g_self) { err(6); return 0; }
    if (!c || !o->guest_cpu || !o->nsusp) { err(87); return 0; }
    a64_thread_context(o->guest_cpu, c, o->port);
    return 1;
#else
    err(50); return 0;
#endif
}
K(SetThreadContext, int, obj *h, const uint8_t *c) { err(50); return 0; }
#else
K(GetThreadContext, int, obj *h, uint8_t *c) { obj *o = tobj(h); if (!o || o->done || o == g_self) { err(6); return 0; } x86_thread_state64_t t; mach_msg_type_number_t n = x86_THREAD_STATE64_COUNT; if (thread_get_state(o->port, x86_THREAD_STATE64, (thread_state_t)&t, &n)) { err(5); return 0; }
    uint64_t v[17] = {t.__rax, t.__rcx, t.__rdx, t.__rbx, t.__rsp, t.__rbp, t.__rsi, t.__rdi, t.__r8, t.__r9, t.__r10, t.__r11, t.__r12, t.__r13, t.__r14, t.__r15, t.__rip}; memcpy(c + 0x78, v, 136); uint32_t f = (uint32_t)t.__rflags; memcpy(c + 0x44, &f, 4); return 1; }
K(SetThreadContext, int, obj *h, const uint8_t *c) { obj *o = tobj(h); if (!o || o->done || o == g_self) { err(6); return 0; } x86_thread_state64_t t; mach_msg_type_number_t n = x86_THREAD_STATE64_COUNT; if (thread_get_state(o->port, x86_THREAD_STATE64, (thread_state_t)&t, &n)) return 0; uint64_t v[17]; memcpy(v, c + 0x78, 136);
    t.__rax = v[0]; t.__rcx = v[1]; t.__rdx = v[2]; t.__rbx = v[3]; t.__rsp = v[4]; t.__rbp = v[5]; t.__rsi = v[6]; t.__rdi = v[7]; t.__r8 = v[8]; t.__r9 = v[9]; t.__r10 = v[10]; t.__r11 = v[11]; t.__r12 = v[12]; t.__r13 = v[13]; t.__r14 = v[14]; t.__r15 = v[15]; t.__rip = v[16]; return !thread_set_state(o->port, x86_THREAD_STATE64, (thread_state_t)&t, n); }
#endif
K(OpenThread, void *, uint32_t a, int i, uint32_t t) { obj *r = 0; if (t == *(uint32_t *)(w64_teb() + 0x48)) return cur(); pthread_mutex_lock(&g_thm); for (int k = 0; k < 1024; k++) if (g_th[k] && !g_th[k]->done && g_th[k]->tid == t) r = g_th[k]; pthread_mutex_unlock(&g_thm); if (!r) err(87); return r; }
/* DUPLICATE_CLOSE_SOURCE (1): the source handle is closed, in every case (also when the copy fails, as on Windows).
   Events have separate IDs. Mutexes and semaphores share a pointer, so
   each copy takes another reference on the name unless moving the handle. */
static void nmref(uint64_t h) { pthread_mutex_lock(&g_sm); for (int i = 0; i < 256; i++) if (g_nm[i].refs && g_nm[i].h == h) { g_nm[i].refs++; break; } pthread_mutex_unlock(&g_sm); }
K(DuplicateHandle, int, void *a, uint64_t h, void *b, uint64_t *o, uint32_t x, int i, uint32_t f) {
    if (event_id(h)) return duplicate_event(h, o, f & 1);
    if (h >= 0x100 && h < 0x10000) { int d = dup(FD(h)); keeplog_dup(FD(h), d); if (f & 1) w_KERNEL32_CloseHandle(h); if (d < 0) { herr(); return 0; } if (o) *o = 0x100 + d; return 1; }
    if (h == (uint64_t)-2) { if (o) *o = (uint64_t)cur(); return 1; }
    if (o) *o = h; if (!(f & 1) && h > 0x10000) nmref(h); return 1; }
K(GetVersionExA, int, uint32_t *o) { o[1] = 10; o[2] = 0; o[3] = 19045; o[4] = 2; return 1; }
K(GetVersionExW, int, uint32_t *o) { o[1] = 10; o[2] = 0; o[3] = 19045; o[4] = 2; return 1; }
/* a folder of Windows: with too little room, or none, the size with the 0, and nothing is written (Halo asks with no buffer first) */
static uint32_t windir(const char *s, void *o, uint32_t n, int w) { uint32_t k = (uint32_t)strlen(s); if (!o || n <= k) return k + 1; for (uint32_t i = 0; i <= k; i++) if (w) ((uint16_t *)o)[i] = (uint8_t)s[i]; else ((char *)o)[i] = s[i]; return k; }
K(GetWindowsDirectoryW, uint32_t, uint16_t *o, uint32_t n) { return windir("C:\\Windows", o, n, 1); }
K(GetWindowsDirectoryA, uint32_t, char *o, uint32_t n) { return windir("C:\\Windows", o, n, 0); }
K(GetSystemDirectoryW, uint32_t, uint16_t *o, uint32_t n) { return windir("C:\\Windows\\System32", o, n, 1); }
K(GetSystemDirectoryA, uint32_t, char *o, uint32_t n) { return windir("C:\\Windows\\System32", o, n, 0); }
K(GetDriveTypeW, uint32_t, const void *p) { return 3; }
K(GetLogicalDrives, uint32_t, void) { return 4; }
K(AreFileApisANSI, int, void) { return 1; }
K(GetStringTypeW, int, uint32_t t, const uint16_t *s, int n, uint16_t *o) { if (n < 0) n = w_KERNEL32_lstrlenW(s) + 1; for (int i = 0; i < n; i++) { uint16_t c = s[i]; o[i] = c > 127 ? (t == 1 ? 0x100 : 0) : t != 1 ? 0 : (isupper(c) ? 1 : 0) | (islower(c) ? 2 : 0) | (isdigit(c) ? 4 : 0) | (isspace(c) ? 8 : 0) | (ispunct(c) ? 16 : 0) | (iscntrl(c) ? 32 : 0) | (c == ' ' ? 64 : 0) | (isxdigit(c) ? 128 : 0) | (isalpha(c) ? 256 : 0); } return 1; }
K(LCMapStringEx, int, void *l, uint32_t f, const uint16_t *s, int n, uint16_t *o, int c, void *a, void *b, int64_t d) { return w_KERNEL32_LCMapStringW(0, f, s, n, o, c); }
static int cmpw(const uint16_t *a, int n, const uint16_t *b, int m, int ic) { if (n < 0) n = w_KERNEL32_lstrlenW(a); if (m < 0) m = w_KERNEL32_lstrlenW(b); for (int i = 0; i < n && i < m; i++) { int x = a[i], y = b[i]; if (ic && x < 128) x = tolower(x); if (ic && y < 128) y = tolower(y); if (x != y) return x < y ? 1 : 3; } return n < m ? 1 : n > m ? 3 : 2; }
K(CompareStringW, int, uint32_t l, uint32_t f, const uint16_t *a, int n, const uint16_t *b, int m) { return cmpw(a, n, b, m, f & 1); }
K(CompareStringEx, int, void *l, uint32_t f, const uint16_t *a, int n, const uint16_t *b, int m, void *x, void *y, int64_t z) { return cmpw(a, n, b, m, f & 1); }
K(CompareStringOrdinal, int, const uint16_t *a, int n, const uint16_t *b, int m, int i) { return cmpw(a, n, b, m, i); }
K(GetLocaleInfoW, int, uint32_t l, uint32_t t, uint16_t *o, int n) { const char *v = (t & 0xffff) == 0x59 ? "en" : (t & 0xffff) == 0x5a ? "US" : "en"; if (n > 2) { o[0] = v[0]; o[1] = v[1]; o[2] = 0; } return 3; }
K(GetLocaleInfoEx, int, void *l, uint32_t t, uint16_t *o, int n) { return w_KERNEL32_GetLocaleInfoW(0, t, o, n); }
K(GetUserDefaultLCID, uint32_t, void) { return 0x409; }
K(GetUserDefaultUILanguage, uint16_t, void) { return 0x409; }
K(GetUserDefaultLangID, uint16_t, void) { return 0x409; }
K(GetUserDefaultLocaleName, int, uint16_t *o, int n) { const char *s = "en-US"; for (int i = 0; i < 6 && i < n; i++) o[i] = s[i]; return 6; }


K(TryAcquireSRWLockExclusive, int, uint64_t *l) { return slim_take(l, 1); }
K(TryAcquireSRWLockShared, int, uint64_t *l) { return slim_take(l, 0); }
/* a condition variable with a slim lock: bounded re-checks keep it simple; wake-ups may be spurious, as Windows allows */
K(SleepConditionVariableSRW, int, void **v, uint64_t *l, uint32_t ms, uint32_t f) { cvobj *c = (cvobj *)cvp(v); int to = 0; pthread_mutex_lock(&g_cvm); uint64_t g = c->gen; slim_unlock(l, !(f & 1));
    if (ms == ~0u) { while (c->gen == g) pthread_cond_wait(&c->c, &g_cvm); }
    else { uint64_t end = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + ms * 1000000ull; while (c->gen == g) { uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); if (now >= end) { to = 1; break; } uint64_t d = end - now; struct timespec ts = {(time_t)(d / 1000000000), (long)(d % 1000000000)}; pthread_cond_timedwait_relative_np(&c->c, &g_cvm, &ts); } }
    pthread_mutex_unlock(&g_cvm); slim_lock(l, !(f & 1)); if (to) { err(1460); return 0; } return 1; }
K(WaitOnAddress, int, const void *a, const void *c, uint64_t n, uint32_t ms) { if (n != 1 && n != 2 && n != 4 && n != 8) { err(87); return 0; } if (addr_sleep(a, c, n, ms)) return 1; err(1460); return 0; }
K(WakeByAddressSingle, void, void *a) { addr_wake(a, 0); }
K(WakeByAddressAll, void, void *a) { addr_wake(a, 1); }
/* INIT_ONCE: 0 not begun, 1 being initialized by one thread (the others wait for it), context | 2 done. Each object
   is its own: the callback runs with no lock held (one global lock deadlocked a callback that started a thread which
   initialized another object), a failed initialization lets the next caller try, and the context comes back. */
static pthread_mutex_t g_iom = PTHREAD_MUTEX_INITIALIZER; static pthread_cond_t g_ioc = PTHREAD_COND_INITIALIZER;
static void io_set(void **o, uint64_t v) { pthread_mutex_lock(&g_iom); __atomic_store_n((uint64_t *)o, v, __ATOMIC_RELEASE); pthread_cond_broadcast(&g_ioc); pthread_mutex_unlock(&g_iom); }
/* 1: done (*c the context); 0: this caller begins; -1: check only and not done */
static int io_begin(void **o, int check, void **c) {
    for (;;) { uint64_t v = __atomic_load_n((uint64_t *)o, __ATOMIC_ACQUIRE);
        if (v & 2) { if (c) *c = (void *)(v & ~3ull); return 1; }
        if (check) return -1;
        if (!v) { uint64_t z = 0; if (__atomic_compare_exchange_n((uint64_t *)o, &z, 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) return 0; continue; }
        pthread_mutex_lock(&g_iom); while (__atomic_load_n((uint64_t *)o, __ATOMIC_ACQUIRE) == 1) pthread_cond_wait(&g_ioc, &g_iom); pthread_mutex_unlock(&g_iom); } }
K(InitOnceExecuteOnce, int, void **o, WINAPI64 int (*f)(void *, void *, void **), void *p, void **c) {
    int b = io_begin(o, 0, c); if (b == 1) return 1;
    void *x = 0; int ok = (int)A64_ONCE(f, o, (uintptr_t)p, &x); io_set(o, ok ? (((uint64_t)x & ~3ull) | 2) : 0);
    if (ok && c) *c = (void *)((uint64_t)x & ~3ull); return ok; }
K(InitOnceBeginInitialize, int, void **o, uint32_t f, int *p, void **c) { int b = io_begin(o, f & 1, c); if (b < 0) { err(31); return 0; } *p = b == 0; return 1; }
K(InitOnceComplete, int, void **o, uint32_t f, void *c) { io_set(o, f & 4 ? 0 : (((uint64_t)c & ~3ull) | 2)); return 1; }
K(CreateEventExW, uint64_t, void *s, const void *n, uint32_t f, uint32_t a) { return named(1, n, 1, ^{ return mkev(f & 1, f >> 1 & 1); }); }
K(CreateEventExA, uint64_t, void *s, const void *n, uint32_t f, uint32_t a) { return named(1, n, 0, ^{ return mkev(f & 1, f >> 1 & 1); }); }
K(CreateMutexExW, uint64_t, void *s, const void *n, uint32_t f, uint32_t a) { return named(3, n, 1, ^{ return mkmtx(f & 1); }); }
K(CreateMutexExA, uint64_t, void *s, const void *n, uint32_t f, uint32_t a) { return named(3, n, 0, ^{ return mkmtx(f & 1); }); }
K(OpenEventA, uint64_t, uint32_t a, int i, const void *n) { return named(1, n, 0, 0); }
K(OpenEventW, uint64_t, uint32_t a, int i, const void *n) { return named(1, n, 1, 0); }
K(OpenSemaphoreA, uint64_t, uint32_t a, int i, const void *n) { return named(2, n, 0, 0); }
K(OpenSemaphoreW, uint64_t, uint32_t a, int i, const void *n) { return named(2, n, 1, 0); }
K(OpenMutexA, uint64_t, uint32_t a, int i, const void *n) { return named(3, n, 0, 0); }
K(OpenMutexW, uint64_t, uint32_t a, int i, const void *n) { return named(3, n, 1, 0); }
K(CreateSemaphoreExW, uint64_t, void *s, int i, int m, const void *n, uint32_t f, uint32_t a) { return named(2, n, 1, ^{ return mksem(i, m); }); }
K(CreateWaitableTimerExW, uint64_t, void *s, const void *n, uint32_t f, uint32_t a) { return mkev(f & 1, 0); }
static int signal_waitable(void *h) {
    if ((intptr_t)h > UINT32_MAX) {
        sobj *o = h;
        if (o->kind == EV + 1) return w_KERNEL32_ReleaseSemaphore(o, 1, NULL);
        if (o->kind == EV + 2) return w_KERNEL32_ReleaseMutex(o);
    }
    return w_KERNEL32_SetEvent(h);
}
K(SignalObjectAndWait, uint32_t, void *a, void *b, uint32_t ms, int al) { if (!signal_waitable(a)) return ~0u; return alerted(al) ? 0xc0 : waitn(1, &b, 0, ms); }
K(GetThreadId, uint32_t, obj *h) { obj *o = tobj(h); if (!o) { err(6); return 0; } uint64_t t = 0; pthread_threadid_np(o->t, &t); return (uint32_t)t; }
K(GetCurrentProcessorNumber, uint32_t, void) { return 0; }
/* Both Windows queries describe the same cores and caches. The older one has
   fixed 32-byte entries. The extended one has a header and group-relative masks. */
enum { CpuCore, CpuNode, CpuCache, CpuPackage, CpuGroup, CpuNodeEx = 6, CpuAll = 0xffff };
typedef struct { uint8_t level, ways; uint16_t line; uint32_t size, type; } cpu_cache;
typedef struct { uint64_t mask; uint16_t group, reserved[3]; } cpu_affinity;
typedef struct { uint32_t relation, size; } cpu_header;
typedef struct {
    cpu_header header;
    uint8_t flags, reserved[21];   /* also covers node number 0 for RelationNumaNode */
    uint16_t groups;
    cpu_affinity affinity;
} cpu_relation;
typedef struct {
    cpu_header header;
    cpu_cache cache;
    uint8_t reserved[18];
    uint16_t groups;
    cpu_affinity affinity;
} cpu_cache_relation;
typedef struct {
    cpu_header header;
    uint16_t maximum, active;
    uint8_t reserved[20];
    uint8_t capacity, count, padding[38];
    uint64_t mask;
} cpu_group_relation;

static uint64_t sysv(const char *k, uint64_t d) { uint64_t v = 0; size_t z = sizeof v; return sysctlbyname(k, &v, &z, 0, 0) || !v ? d : v; }

static uint8_t *cpu_entry(uint8_t *out, int extended, uint32_t relation, uint64_t mask, const cpu_cache *cache) {
    int smt = relation == CpuCore && (mask & (mask - 1));
    if (!extended) {
        uint8_t entry[32] = {0};
        memcpy(entry, &mask, 8);
        memcpy(entry + 8, &relation, 4);
        if (cache) memcpy(entry + 16, cache, sizeof *cache);
        else entry[16] = smt;
        memcpy(out, entry, sizeof entry);
        return out + sizeof entry;
    }
    if (cache) {
        cpu_cache_relation entry = {.header = {relation, sizeof entry}, .cache = *cache,
                                    .groups = 1, .affinity.mask = mask};
        memcpy(out, &entry, sizeof entry);
        return out + sizeof entry;
    }
    cpu_relation entry = {.header = {relation, sizeof entry}, .flags = smt,
                          .groups = 1, .affinity.mask = mask};
    memcpy(out, &entry, sizeof entry);
    return out + sizeof entry;
}

static int processor_information(int extended, uint32_t filter, void *buffer, uint32_t *length) {
    if (filter == CpuNodeEx) filter = CpuNode;   /* the sole node spans just group zero */
    if (!length || (filter > CpuGroup && filter != CpuAll)) { err(87); return 0; }
    int logical = ncpu(), physical = (int)sysv("hw.physicalcpu", 1);
    if (physical < 1) physical = 1;
    if (physical > logical) physical = logical;
    int cores = filter == CpuAll || filter == CpuCore;
    int caches = filter == CpuAll || filter == CpuCache;
    int package = filter == CpuAll || filter == CpuPackage;
    int node = filter == CpuAll || filter == CpuNode;
    int group = extended && (filter == CpuAll || filter == CpuGroup);
    uint32_t need = (physical * cores + package + node) * (extended ? sizeof(cpu_relation) : 32)
                  + (physical * 3 + 1) * caches * (extended ? sizeof(cpu_cache_relation) : 32)
                  + group * sizeof(cpu_group_relation);
    if (!buffer || *length < need) { *length = need; err(122); return 0; }

    uint8_t *out = buffer;
    uint64_t all = processor_mask(logical);
    cpu_cache cache[4];
    if (caches) {
        uint16_t line = sysv("hw.cachelinesize", 64);
        cache[0] = (cpu_cache){1, 8, line, sysv("hw.l1dcachesize", 32768), 2};
        cache[1] = (cpu_cache){1, 8, line, sysv("hw.l1icachesize", 32768), 1};
        cache[2] = (cpu_cache){2, 8, line, sysv("hw.l2cachesize", 262144), 0};
        cache[3] = (cpu_cache){3, 16, line, sysv("hw.l3cachesize", 8 << 20), 0};
    }
    /* Partition even an uneven thread count without losing any processor bits. */
    uint64_t previous = 0;
    for (int i = 1; (cores || caches) && i <= physical; i++) {
        uint64_t through = processor_mask(i * logical / physical), mask = through ^ previous;
        previous = through;
        if (cores) out = cpu_entry(out, extended, CpuCore, mask, NULL);
        if (caches) for (int j = 0; j < 3; j++) out = cpu_entry(out, extended, CpuCache, mask, &cache[j]);
    }
    if (caches) out = cpu_entry(out, extended, CpuCache, all, &cache[3]);
    if (package) out = cpu_entry(out, extended, CpuPackage, all, NULL);
    if (node) out = cpu_entry(out, extended, CpuNode, all, NULL);
    if (group) {
        cpu_group_relation entry = {.header = {CpuGroup, sizeof entry}, .maximum = 1, .active = 1,
                                    .capacity = logical, .count = logical, .mask = all};
        memcpy(out, &entry, sizeof entry);
    }
    *length = need;
    return 1;
}
K(GetLogicalProcessorInformation, int, void *b, uint32_t *n) { return processor_information(0, CpuAll, b, n); }
K(GetLogicalProcessorInformationEx, int, uint32_t relation, void *b, uint32_t *n) { return processor_information(1, relation, b, n); }
K(SetThreadStackGuarantee, int, uint32_t *n) { return 1; }
K(SetHandleInformation, int, void *h, uint32_t m, uint32_t f) { return 1; }
K(SetDllDirectoryW, int, const void *p) { return 1; }
K(SetDefaultDllDirectories, int, uint32_t f) { return 1; }
K(FlushInstructionCache, int, void *p, void *a, uint64_t n) { return 1; }
K(FlushProcessWriteBuffers, void, void) { __sync_synchronize(); }
K(RaiseFailFastException, void, void *a, void *b, uint32_t f) { fprintf(stderr, "w64: fail fast\n"); abort(); }
K(HeapSetInformation, int, void *h, int c, void *p, uint64_t n) { return 1; }
K(HeapValidate, int, void *h, uint32_t f, void *p) { return 1; }
W64(bcryptprimitives, ProcessPrng, int, void *p, uint64_t n) { arc4random_buf(p, n); return 1; }
K(RtlNtStatusToDosError, uint32_t, uint32_t s) { return 31; }
K(RtlGetVersion, uint32_t, uint32_t *o) { o[1] = 10; o[2] = 0; o[3] = 19045; return 0; }

K(GetHandleInformation, int, void *h, uint32_t *f) { *f = 0; return 1; }
/* byte-range locks on the Mac's record locks: shared or exclusive (LOCKFILE_EXCLUSIVE_LOCK 2), waiting unless
   LOCKFILE_FAIL_IMMEDIATELY (1); a range held elsewhere is ERROR_LOCK_VIOLATION (33). Another program (a second copy
   of the same one) sees them; the Mac's locks are per process, so two handles of this one program do not exclude
   each other, as they would on Windows. The overlapped form's offset is in the OVERLAPPED. */
static int flock_(uint64_t h, int type, int wait, uint64_t off, uint64_t len) {
    if (h < 0x100 || h >= 0x10000) { err(6); return 0; }
    struct flock l = { .l_start = (off_t)off, .l_len = len >= (uint64_t)INT64_MAX - off ? 0 : (off_t)len, .l_type = (short)type, .l_whence = SEEK_SET };
    int r; do r = fcntl(FD(h), wait ? F_SETLKW : F_SETLK, &l); while (r && errno == EINTR);
    if (r) { err(errno == EACCES || errno == EAGAIN ? 33 : w32err(errno)); return 0; } return 1; }
K(LockFileEx, int, uint64_t h, uint32_t f, uint32_t r, uint32_t a, uint32_t b, uint64_t *o) { int ok = flock_(h, f & 2 ? F_WRLCK : F_RDLCK, !(f & 1), o ? o[2] : 0, (uint64_t)b << 32 | a); if (ok && o) w64_io_done(h, o, 0, 0); return ok; }
K(UnlockFileEx, int, uint64_t h, uint32_t r, uint32_t a, uint32_t b, uint64_t *o) { int ok = flock_(h, F_UNLCK, 0, o ? o[2] : 0, (uint64_t)b << 32 | a); if (!ok) err(158); return ok; }
K(LockFile, int, uint64_t h, uint32_t a, uint32_t b, uint32_t c, uint32_t d) { return flock_(h, F_WRLCK, 0, (uint64_t)b << 32 | a, (uint64_t)d << 32 | c); }
K(UnlockFile, int, uint64_t h, uint32_t a, uint32_t b, uint32_t c, uint32_t d) { int ok = flock_(h, F_UNLCK, 0, (uint64_t)b << 32 | a, (uint64_t)d << 32 | c); if (!ok) err(158); return ok; }
K(SetFileApisToOEM, void, void) {}
K(AllocConsole, int, void) { return 0; }
K(SetConsoleTitleW, int, void *t) { return 1; }
K(SetConsoleTitleA, int, void *t) { return 1; }
K(lstrcatW, uint16_t *, uint16_t *d, const uint16_t *s) { uint16_t *p = d; while (*p) p++; while ((*p++ = *s++)) ; return d; }
K(lstrcpyW, uint16_t *, uint16_t *d, const uint16_t *s) { uint16_t *p = d; while ((*p++ = *s++)) ; return d; }
K(lstrcmpW, int, const uint16_t *a, const uint16_t *b) { return cmpw(a, -1, b, -1, 0) - 2; }
K(lstrcmpiW, int, const uint16_t *a, const uint16_t *b) { return cmpw(a, -1, b, -1, 1) - 2; }
K(GetComputerNameExW, int, int t, uint16_t *o, uint32_t *n) { const char *c = "MAC"; if (!o || *n < 4) { *n = 4; err(234); return 0; } for (int i = 0; i < 4; i++) o[i] = c[i]; *n = 3; return 1; }
K(GetComputerNameW, int, uint16_t *o, uint32_t *n) { return w_KERNEL32_GetComputerNameExW(0, o, n); }
K(NtQueryVolumeInformationFile, uint32_t, void *h, void *io, void *b, uint32_t n, int c) { return 0xc0000002u; }
K(GetTickCountPrecise, uint64_t, void) { return 0; }

K(GetDiskFreeSpaceW, int, const void *p, uint32_t *a, uint32_t *b, uint32_t *c, uint32_t *d) { *a = 8; *b = 512; *c = *d = 2000000; return 1; }
K(GetVolumeInformationW, int, const void *r, uint16_t *n, uint32_t nn, uint32_t *s, uint32_t *m, uint32_t *f, uint16_t *fs, uint32_t fn) { if (n && nn) n[0] = 0; if (s) *s = 1; if (m) *m = 255; if (f) *f = 6; return 1; }
K(DeviceIoControl, int, void *h, uint32_t c, void *a, uint32_t b, void *d, uint32_t e, uint32_t *r, void *o) { err(1); return 0; }
K(CreateHardLinkW, int, const void *a, const void *b, void *s) { err(1); return 0; }
K(GetSystemDefaultLangID, uint16_t, void) { return 0x409; }
K(IsWow64Process, int, void *p, int *o) { *o = 0; return 1; }
K(GetModuleHandleExA, int, uint32_t f, const void *n, void **o) {
    if (f & 4) return w_KERNEL32_GetModuleHandleExW(f, n, o);
    *o = w64_module_handle(n);
    return *o != NULL;
}
K(SetFilePointerExDummy, int, void) { return 0; }
K(GetNumberOfProcessorsDummy, int, void) { return 0; }
K(SetUnhandledExceptionFilterDummy, int, void) { return 0; }
K(CreateFile2, uint64_t, const uint16_t *n, uint32_t a, uint32_t s, uint32_t d, void *p) { return w_KERNEL32_CreateFileW(n, a, s, 0, d, 0, 0); }
K(GetFileAttributesExA, int, const char *n, int l, uint8_t *o) { uint16_t w[1024]; w_KERNEL32_MultiByteToWideChar(65001, 0, (const uint8_t *)n, -1, w, 1024); return w_KERNEL32_GetFileAttributesExW(w, l, o); }
K(PeekNamedPipe, int, void *h, void *b, uint32_t n, uint32_t *r, uint32_t *a, uint32_t *l) {
    int fd = (int)(uint64_t)h - 0x100, av = 0; if (r) *r = 0; if (l) *l = 0;
    if ((uint64_t)h >= 0x100 && (uint64_t)h < 0x10000) { struct stat st; if (!fstat(fd, &st) && (S_ISSOCK(st.st_mode) || S_ISFIFO(st.st_mode))) {
        if (ioctl(fd, FIONREAD, &av) < 0) av = 0;
        if (b && n && av) { ssize_t k = recv(fd, b, n, MSG_PEEK | MSG_DONTWAIT); if (k < 0 && S_ISFIFO(st.st_mode)) k = 0; if (r) *r = k > 0 ? (uint32_t)k : 0; }
        if (!av && S_ISSOCK(st.st_mode)) { char c; if (recv(fd, &c, 1, MSG_PEEK | MSG_DONTWAIT) == 0) { if (a) *a = 0; err(109); return 0; } } } }
    if (a) *a = (uint32_t)av; return 1; }
/* A program that starts itself again, as games do after a change of display settings: the Mac app is started again with the
   same options. 0 for any other program, and on iOS, where an app cannot start one. */
#if !TARGET_OS_IOS || TARGET_OS_MACCATALYST
#include <mach-o/dyld.h>
#include <spawn.h>
extern char **environ;
static const char *cmd_word(const char *s, char *o, size_t n) {   /* one word of a command line, as Windows splits it but for \" */
    size_t k = 0; int q = 0; while (*s == ' ' || *s == '\t') s++; if (!*s) return 0;
    for (; *s && (q || (*s != ' ' && *s != '\t')); s++) if (*s == '"') q = !q; else if (k + 1 < n) o[k++] = *s;
    o[k] = 0; return s; }
int w64_start_again(const char *app, const char *cmd, void *pi) {
    char w[2048], me[2048], *args[64]; int n = 0; uint32_t size = sizeof me; const char *s = cmd ? cmd_word(cmd, w, sizeof w) : 0;
    if (app) snprintf(w, sizeof w, "%s", app); else if (!s) return 0;
    const char *b = w; for (const char *p = w; *p; p++) if (*p == '\\' || *p == '/') b = p + 1;
    if (!w64_main || strcasecmp(b, w64_main->name) || _NSGetExecutablePath(me, &size)) return 0;
    args[n++] = me; while (s && n < 63 && (s = cmd_word(s, w, sizeof w))) args[n++] = strdup(w); args[n] = 0;
#if TARGET_OS_MACCATALYST       /* the options go as the app host takes them (ios/AppHost64.m) */
    char all[4096] = ""; for (int i = 1; i < n; i++) { if (i > 1) strlcat(all, ",", sizeof all); strlcat(all, args[i], sizeof all); }
    setenv("W64_ARGS", all, 1);
#endif
    pid_t pid = 0; int e = posix_spawn(&pid, me, 0, 0, args, environ); for (int i = 1; i < n; i++) free(args[i]);
    fprintf(stderr, "w64: the program starts itself again: %s\n", e ? strerror(e) : "done"); if (e) return 0;
    if (pi) { void *w64_native_fn(const char *, const char *); WINAPI64 void *(*ev)(void *, int, int, const char *) = w64_native_fn("KERNEL32.dll", "CreateEventA");
        void *h[2] = {ev ? ev(0, 1, 0, 0) : 0, ev ? ev(0, 1, 0, 0) : 0}; uint32_t id[2] = {(uint32_t)pid, (uint32_t)pid}; memcpy(pi, h, 16); memcpy((char *)pi + 16, id, 8); }
    return 1; }
#else
int w64_start_again(const char *app, const char *cmd, void *pi) { return 0; }
#endif
K(CreateProcessW, int, const uint16_t *a, const uint16_t *b, void *c, void *d, int e, uint32_t f, void *g, void *h, void *i, void *j) {
    char t[2][2048]; const uint16_t *in[2] = {a, b}; for (int k = 0; k < 2; k++) if (in[k]) w_KERNEL32_WideCharToMultiByte(65001, 0, in[k], -1, (uint8_t *)t[k], sizeof t[k], 0, 0);
    if (w64_start_again(a ? t[0] : 0, b ? t[1] : 0, j)) return 1; err(50); return 0; }
K(OpenProcess, void *, uint32_t a, int i, uint32_t p) { if (p == (uint32_t)getpid()) return (void *)-1; err(5); return 0; }   /* this process: steam_api.dll checks "Steam" is alive this way */
K(ReadConsoleW, int, void *h, uint16_t *o, uint32_t n, uint32_t *r, void *c) { char b[512]; if (!fgets(b, n < 512 ? n : 512, stdin)) { *r = 0; return 1; } int k = 0; for (; b[k]; k++) o[k] = (uint8_t)b[k]; *r = k; return 1; }

/* SHGetValue (SumatraPDF) = open the key, read the value, close */
/* SHGetValueW: w64/reg.c */

/* ---------------- version.dll: the RT_VERSION resource of a loaded module or of a PE file on disk. A system DLL the
   program names (luanti reads kernel32.dll's, and uses the answer without checking it) gets a plain one saying 10.0 */
const w64_mod *w64_mod_at(uint64_t a);
static const uint8_t *ver_fake(uint32_t *n) {
    static uint8_t b[92]; uint16_t *w = (uint16_t *)b; const char *k = "VS_VERSION_INFO";
    w[0] = 92; w[1] = 52; for (int i = 0; k[i]; i++) w[3 + i] = (uint16_t)k[i];
    uint32_t *f = (uint32_t *)(b + 40); f[0] = 0xfeef04bd; f[1] = 0x10000; f[2] = f[4] = 10 << 16; f[3] = f[5] = (19041u << 16) | 1;
    f[6] = 0x3f; f[8] = 0x40004; f[9] = 2; *n = sizeof b; return b;
}
static const uint8_t *ver_res(const uint8_t *img, uint64_t isz, uint32_t *n) {   /* isz 0: a mapped module */
    uint32_t pe = *(uint32_t *)(img + 0x3c); int p64 = *(uint16_t *)(img + pe + 24) == 0x20b;
    uint32_t root = *(uint32_t *)(img + pe + 24 + (p64 ? 112 : 96) + 16), d = root;
    if (!root || (isz && root + 16 > isz)) return 0;
    for (int lvl = 0; lvl < 3; lvl++) {
        const uint8_t *dir = img + d; uint32_t cnt = *(uint16_t *)(dir + 12) + *(uint16_t *)(dir + 14), off = 0; int hit = 0;
        if (isz && d + 16 + 8ull * cnt > isz) return 0;
        for (uint32_t i = 0; i < cnt && !hit; i++) { uint32_t id = *(uint32_t *)(dir + 16 + 8 * i); if (lvl || id == 16) { off = *(uint32_t *)(dir + 20 + 8 * i); hit = 1; } }
        if (!hit) return 0;
        if (lvl < 2) { if (!(off & 0x80000000)) return 0; d = root + (off & 0x7fffffff); continue; }
        if ((off & 0x80000000) || (isz && root + off + 8 > isz)) return 0;
        uint32_t rva = *(uint32_t *)(img + root + off), sz = *(uint32_t *)(img + root + off + 4);
        if (isz && (uint64_t)rva + sz > isz) return 0;
        *n = sz; return img + rva;
    }
    return 0;
}
static uint8_t *ver_file(const char *host, uint64_t *isz) {   /* a PE file laid out at its section addresses */
    FILE *f = fopen(host, "rb"); if (!f) return 0;
    fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET); if (n < 0x200 || n > (256 << 20)) { fclose(f); return 0; }
    uint8_t *b = malloc((size_t)n); if (fread(b, 1, (size_t)n, f) != (size_t)n) { fclose(f); free(b); return 0; } fclose(f);
    uint32_t pe = *(uint32_t *)(b + 0x3c); if (b[0] != 'M' || b[1] != 'Z' || pe + 0x200 > (uint64_t)n || *(uint32_t *)(b + pe) != 0x4550) { free(b); return 0; }
    uint16_t ns = *(uint16_t *)(b + pe + 6), oh = *(uint16_t *)(b + pe + 20); uint32_t size = *(uint32_t *)(b + pe + 24 + 56);
    if (size < 0x400 || size > (256u << 20) || pe + 24 + oh + 40ull * ns > (uint64_t)n) { free(b); return 0; }
    uint8_t *img = calloc(1, size); memcpy(img, b, 0x400);
    for (uint16_t i = 0; i < ns; i++) {
        const uint8_t *s = b + pe + 24 + oh + 40 * i; uint32_t va = *(uint32_t *)(s + 12), rs = *(uint32_t *)(s + 16), ro = *(uint32_t *)(s + 20);
        if (va < size && ro < (uint64_t)n) { uint64_t k = rs; if (ro + k > (uint64_t)n) k = (uint64_t)n - ro; if (va + k > size) k = size - va; memcpy(img + va, b + ro, k); }
    }
    free(b); *isz = size; return img;
}
static uint8_t *ver_get(const char *nm, uint32_t *n) {   /* a malloc'd copy, or 0 */
    const char *b = nm; for (const char *q = nm; *q; q++) if (*q == '\\' || *q == '/') b = q + 1;
    void *h = w64_module(b); const uint8_t *r = 0; uint8_t *img = 0; uint64_t isz = 0;
    if (h && w64_mod_at((uint64_t)h)) r = ver_res(h, 0, n);
    else { char p[1024]; if (hpath(nm, p, 1024) && (img = ver_file(p, &isz))) r = ver_res(img, isz, n); }
    if (!r && !img && (b == nm || strcasestr(nm, "\\windows\\"))) r = ver_fake(n);   /* a system file */
    uint8_t *o = r ? malloc(*n) : 0; if (o) memcpy(o, r, *n); free(img); return o;
}
static uint32_t ver_size(const char *nm, uint32_t *h) { if (h) *h = 0; uint32_t n = 0; uint8_t *r = ver_get(nm, &n); if (!r) { err(1813); return 0; } free(r); return n; }
static int ver_info(const char *nm, uint32_t len, void *o) { uint32_t n = 0; uint8_t *r = ver_get(nm, &n); if (!r) { err(1813); return 0; } memcpy(o, r, n < len ? n : len); free(r); return 1; }
W64(version, GetFileVersionInfoSizeA, uint32_t, const char *nm, uint32_t *h) { return ver_size(nm, h); }
W64(version, GetFileVersionInfoA, int, const char *nm, uint32_t h, uint32_t len, void *o) { return ver_info(nm, len, o); }
W64(version, GetFileVersionInfoSizeW, uint32_t, const uint16_t *nm, uint32_t *h) { char b[1024]; if (!wide(nm, b, 1024)) return 0; return ver_size(b, h); }
W64(version, GetFileVersionInfoW, int, const uint16_t *nm, uint32_t h, uint32_t len, void *o) { char b[1024]; if (!wide(nm, b, 1024)) return 0; return ver_info(b, len, o); }
W64(version, GetFileVersionInfoSizeExW, uint32_t, uint32_t fl, const uint16_t *nm, uint32_t *h) { char b[1024]; if (!wide(nm, b, 1024)) return 0; return ver_size(b, h); }
W64(version, GetFileVersionInfoExW, int, uint32_t fl, const uint16_t *nm, uint32_t h, uint32_t len, void *o) { char b[1024]; if (!wide(nm, b, 1024)) return 0; return ver_info(b, len, o); }
/* VS_VERSIONINFO nodes: wLength, wValueLength, wType, szKey, padding, value, padding, children. The A form answers the
   binary values only: a string value would need the ANSI copy of the block that Windows appends and this does not */
static int ver_query(const uint8_t *blk, const char *sub, void **out, uint32_t *len, int ansi) {
    char path[256]; snprintf(path, sizeof path, "%s", sub ? sub : ""); uint32_t node = 0, total = *(uint16_t *)blk;
    char *save = 0, *seg = strtok_r(path, "\\", &save);
    #define AL4(x) (((x) + 3) & ~3u)
    for (; seg; seg = strtok_r(0, "\\", &save)) {
        uint32_t k = node + 6, kl = 0; while (*(uint16_t *)(blk + k + 2 * kl)) kl++;
        uint16_t vl = *(uint16_t *)(blk + node + 2), ty = *(uint16_t *)(blk + node + 4);
        uint32_t val = AL4(k + 2 * kl + 2), kid = AL4(val + (ty == 1 ? 2u * vl : vl)), end = node + *(uint16_t *)(blk + node); int found = 0;
        for (; kid + 6 < end && kid < total; ) {
            uint16_t cl = *(uint16_t *)(blk + kid); if (!cl) break;
            char key[128]; uint32_t i = 0; for (; i < 127 && *(uint16_t *)(blk + kid + 6 + 2 * i); i++) key[i] = (char)*(uint16_t *)(blk + kid + 6 + 2 * i); key[i] = 0;
            if (!strcasecmp(key, seg)) { found = 1; break; }
            kid = AL4(kid + cl);
        }
        if (!found) { err(1813); return 0; }
        node = kid;
    }
    uint32_t k = node + 6, kl = 0; while (*(uint16_t *)(blk + k + 2 * kl)) kl++;
    uint16_t vl = *(uint16_t *)(blk + node + 2), ty = *(uint16_t *)(blk + node + 4);
    if (!vl || (ansi && ty == 1)) { err(1813); return 0; }
    if (out) *out = (void *)(blk + AL4(k + 2 * kl + 2)); if (len) *len = vl;
    #undef AL4
    return 1;
}
W64(version, VerQueryValueA, int, const void *blk, const char *sub, void **out, uint32_t *len) { return blk ? ver_query(blk, sub, out, len, 1) : 0; }
W64(version, VerQueryValueW, int, const void *blk, const uint16_t *sub, void **out, uint32_t *len) { char b[256]; if (!blk || !wide(sub, b, 256)) return 0; return ver_query(blk, b, out, len, 0); }

/* ---------------- A (ANSI) forms of file calls, through their W forms; and calls libraries make while they start */
void *w64_native_fn(const char *, const char *);
static uint16_t *a2w(const char *s, uint16_t *o, int n) { if (!s) return 0; if (!w_KERNEL32_MultiByteToWideChar(65001, 0, (const uint8_t *)s, -1, o, n)) o[0] = 0; return o; }
#define WFN(name, T) ((WINAPI64 T)w64_native_fn("KERNEL32.dll", name))
K(SetFileAttributesA, int, const char *n, uint32_t a) { uint16_t w[1024]; return w_KERNEL32_SetFileAttributesW(a2w(n, w, 1024), a); }
K(MoveFileA, int, const char *a, const char *b) { uint16_t x[1024], y[1024]; return w_KERNEL32_MoveFileW(a2w(a, x, 1024), a2w(b, y, 1024)); }
K(CopyFileA, int, const char *a, const char *b, int f) { uint16_t x[1024], y[1024]; return w_KERNEL32_CopyFileW(a2w(a, x, 1024), a2w(b, y, 1024), f); }
K(CopyFileExA, int, const char *a, const char *b, void *cb, void *d, int *cancel, uint32_t f) { uint16_t x[1024], y[1024]; return WFN("CopyFileExW", int (*)(const uint16_t *, const uint16_t *, void *, void *, int *, uint32_t))(a2w(a, x, 1024), a2w(b, y, 1024), cb, d, cancel, f); }
K(ReplaceFileA, int, const char *a, const char *b, const char *bak, uint32_t f, void *x, void *y) { uint16_t p[1024], q[1024], r[1024]; return WFN("ReplaceFileW", int (*)(const uint16_t *, const uint16_t *, const uint16_t *, uint32_t, void *, void *))(a2w(a, p, 1024), a2w(b, q, 1024), bak ? a2w(bak, r, 1024) : 0, f, x, y); }
K(GetDiskFreeSpaceA, int, const char *p, uint32_t *a, uint32_t *b, uint32_t *c, uint32_t *d) { return w_KERNEL32_GetDiskFreeSpaceW(0, a, b, c, d); }
/* a Windows program file is 64-bit (SCS_64BIT_BINARY); anything else is not one */
K(GetBinaryTypeW, int, const uint16_t *n, uint32_t *t) { char b[1024], p[1024]; if (!wide(n, b, 1024) || !hpath(b, p, 1024)) return 0; FILE *f = fopen(p, "rb"); if (!f) { err(2); return 0; }
    uint8_t h[0x400] = {0}; size_t k = fread(h, 1, sizeof h, f); fclose(f); uint32_t pe = k >= 0x40 ? *(uint32_t *)(h + 0x3c) : 0;
    if (k < 0x40 || h[0] != 'M' || h[1] != 'Z' || pe + 26 > k || memcmp(h + pe, "PE\0\0", 4)) { err(193); return 0; }
    *t = *(uint16_t *)(h + pe + 4) == 0x8664 || *(uint16_t *)(h + pe + 4) == 0xaa64 ? 6 : 0; return 1; }
K(GetBinaryTypeA, int, const char *n, uint32_t *t) { uint16_t w[1024]; return w_KERNEL32_GetBinaryTypeW(a2w(n, w, 1024), t); }
/* the clock belongs to macOS */
K(SetSystemTime, int, const void *t) { err(1314); return 0; }
K(SetLocalTime, int, const void *t) { err(1314); return 0; }
/* the old 32-bit form of GlobalMemoryStatusEx: sizes cap at 4 GB less one, as on Windows */
K(GlobalMemoryStatus, void, uint32_t *s) { uint32_t x[16] = {64}; w_KERNEL32_GlobalMemoryStatusEx(x); const uint64_t *q = (const uint64_t *)x;
    s[0] = 56; s[1] = x[1]; uint64_t *o = (uint64_t *)(s + 2); for (int i = 0; i < 6; i++) o[i] = q[1 + i] > 0xffffffffull ? 0xffffffffull : q[1 + i]; }
/* one locale, US English, as EnumSystemLocalesW answers (w64/more.m) */
K(EnumSystemLocalesA, int, WINAPI64 int (*f)(const char *), uint32_t fl) { if (!f) { err(87); return 0; } A64_FN(f)("00000409"); return 1; }
/* a resource's languages: every resource DAISY reads is taken as US English (libintl asks of system DLLs) */
K(EnumResourceLanguagesW, int, void *m, const void *t, const void *n, WINAPI64 int (*f)(void *, const void *, const void *, uint16_t, int64_t), int64_t l) { if (!f) { err(87); return 0; } A64_FN(f)(m, t, n, 0x409, l); return 1; }
K(EnumResourceLanguagesA, int, void *m, const void *t, const void *n, WINAPI64 int (*f)(void *, const void *, const void *, uint16_t, int64_t), int64_t l) { return w_KERNEL32_EnumResourceLanguagesW(m, t, n, f, l); }
K(EnumResourceLanguagesExW, int, void *m, const void *t, const void *n, WINAPI64 int (*f)(void *, const void *, const void *, uint16_t, int64_t), int64_t l, uint32_t fl, uint16_t lang) { return w_KERNEL32_EnumResourceLanguagesW(m, t, n, f, l); }
/* a side-by-side manifest section (MFC asks for comctl32's): there is none, ERROR_SXS_KEY_NOT_FOUND */
K(FindActCtxSectionStringW, int, uint32_t fl, const void *g, uint32_t id, const uint16_t *s, void *o) { err(0x36b7); return 0; }
K(FindActCtxSectionStringA, int, uint32_t fl, const void *g, uint32_t id, const char *s, void *o) { err(0x36b7); return 0; }
/* ntdll: the user's registry key path, as an allocated UNICODE_STRING { length, capacity, buffer } that
   RtlFreeUnicodeString releases. Chromium's chrome_elf reads it while it loads; the answer was garbage before. */
K(RtlFormatCurrentUserKeyPath, uint32_t, uint8_t *us) { static const char k[] = "\\REGISTRY\\USER\\S-1-5-21-1000-1000-1000-1001"; uint16_t n = sizeof k - 1;
    if (!us) return 0xc000000du; uint16_t *b = malloc(2u * n + 2); if (!b) return 0xc0000017u; for (int i = 0; i <= n; i++) b[i] = (uint8_t)k[i];
    *(uint16_t *)us = 2 * n; *(uint16_t *)(us + 2) = 2 * n + 2; *(uint16_t **)(us + 8) = b; return 0; }
K(RtlFreeUnicodeString, void, uint8_t *us) { if (!us) return; free(*(void **)(us + 8)); memset(us, 0, 16); }
/* user32 questions about the input queue and the clipboard: nothing is waiting, no viewer, nobody has it open */
W64(user32, GetInputState, int, void) { return 0; }
W64(user32, GetClipboardViewer, void *, void) { return 0; }
W64(user32, GetOpenClipboardWindow, void *, void) { return 0; }

/* ---------------- what an MFC program (WinMerge) calls while it starts: languages, atoms, number formats, SHLWAPI
   path and string helpers, the old registry forms, GDI mapping-mode queries and user32 text helpers */
K(GetSystemDefaultUILanguage, uint16_t, void) { return 0x409; }
K(SetThreadUILanguage, uint16_t, uint16_t l) { return l ? l : 0x409; }
K(GetNumberFormatW, int, uint32_t lc, uint32_t f, const uint16_t *v, void *fm, uint16_t *o, int n) { return WFN("GetNumberFormatEx", int (*)(void *, uint32_t, const uint16_t *, void *, uint16_t *, int))(0, f, v, fm, o, n); }
K(GetSystemWow64DirectoryW, uint32_t, uint16_t *o, uint32_t n) { err(120); return 0; }   /* a 64-bit program: there is no WOW64 folder */
K(GetSystemWow64DirectoryA, uint32_t, char *o, uint32_t n) { err(120); return 0; }
K(GetCompressedFileSizeW, uint32_t, const uint16_t *n, uint32_t *hi) { uint8_t a[36]; if (!w_KERNEL32_GetFileAttributesExW(n, 0, a)) { if (hi) *hi = 0; return ~0u; } if (hi) memcpy(hi, a + 28, 4); uint32_t lo; memcpy(&lo, a + 32, 4); err(0); return lo; }
K(ExpandEnvironmentStringsA, uint32_t, const char *s, char *o, uint32_t n) { uint32_t l = (uint32_t)strlen(s); if (o && l < n) memcpy(o, s, l + 1); return l + 1; }   /* as the W form: no variables are expanded */
K(GlobalHandle, void *, const void *p) { return (void *)p; }   /* GlobalAlloc's handle is the memory itself */
K(GlobalFlags, uint32_t, void *h) { return 0; }
/* atoms: one process-wide table; an atom is 0xC000 + its slot, a number below 0xC000 is its own atom */
static struct { char n[256]; int refs; } g_atom[1024]; static pthread_mutex_t g_atm = PTHREAD_MUTEX_INITIALIZER;
static uint16_t atom_find(const char *n, int add) {
    if (n[0] == '#') { long v = strtol(n + 1, 0, 10); return v > 0 && v < 0xc000 ? (uint16_t)v : 0; }
    pthread_mutex_lock(&g_atm); int fr = -1;
    for (int i = 0; i < 1024; i++) { if (g_atom[i].refs && !strcasecmp(g_atom[i].n, n)) { if (add) g_atom[i].refs++; pthread_mutex_unlock(&g_atm); return 0xc000 + i; } if (!g_atom[i].refs && fr < 0) fr = i; }
    uint16_t r = 0; if (add && fr >= 0) { snprintf(g_atom[fr].n, 256, "%s", n); g_atom[fr].refs = 1; r = 0xc000 + fr; }
    pthread_mutex_unlock(&g_atm); if (!r) err(add ? 8 : 2); return r; }
static void atom_name(const void *s, int wide, char *b) { if ((uint64_t)s < 0x10000) snprintf(b, 256, "#%u", (unsigned)(uint64_t)s); else if (wide) nar(s, b, 256); else snprintf(b, 256, "%s", (const char *)s); }
K(GlobalAddAtomW, uint16_t, const uint16_t *s) { char b[256]; atom_name(s, 1, b); return atom_find(b, 1); }
K(GlobalAddAtomA, uint16_t, const char *s) { char b[256]; atom_name(s, 0, b); return atom_find(b, 1); }
K(GlobalFindAtomW, uint16_t, const uint16_t *s) { char b[256]; atom_name(s, 1, b); return atom_find(b, 0); }
K(GlobalFindAtomA, uint16_t, const char *s) { char b[256]; atom_name(s, 0, b); return atom_find(b, 0); }
K(GlobalDeleteAtom, uint16_t, uint16_t a) { if (a >= 0xc000 && a < 0xc000 + 1024) { pthread_mutex_lock(&g_atm); if (g_atom[a - 0xc000].refs) g_atom[a - 0xc000].refs--; pthread_mutex_unlock(&g_atm); } return 0; }
static uint32_t atom_get(uint16_t a, char *b) { if (a < 0xc000) { snprintf(b, 256, "#%u", a); return 1; } if (a >= 0xc000 + 1024) return 0; pthread_mutex_lock(&g_atm); int ok = g_atom[a - 0xc000].refs > 0; if (ok) snprintf(b, 256, "%s", g_atom[a - 0xc000].n); pthread_mutex_unlock(&g_atm); return ok; }
K(GlobalGetAtomNameW, uint32_t, uint16_t a, uint16_t *o, int n) { char b[256]; if (!atom_get(a, b) || n < 1) { err(6); return 0; } int i = 0; for (; b[i] && i < n - 1; i++) o[i] = (uint8_t)b[i]; o[i] = 0; return i; }
K(GlobalGetAtomNameA, uint32_t, uint16_t a, char *o, int n) { char b[256]; if (!atom_get(a, b) || n < 1) { err(6); return 0; } return snprintf(o, n, "%s", b) < n ? (uint32_t)strlen(o) : (uint32_t)n - 1; }
K(AddAtomW, uint16_t, const uint16_t *s) { return w_KERNEL32_GlobalAddAtomW(s); }
K(AddAtomA, uint16_t, const char *s) { return w_KERNEL32_GlobalAddAtomA(s); }
K(FindAtomW, uint16_t, const uint16_t *s) { return w_KERNEL32_GlobalFindAtomW(s); }
K(DeleteAtom, uint16_t, uint16_t a) { return w_KERNEL32_GlobalDeleteAtom(a); }
K(GetAtomNameW, uint32_t, uint16_t a, uint16_t *o, int n) { return w_KERNEL32_GlobalGetAtomNameW(a, o, n); }
/* a file by name in the given folder, else beside the program, else in the current folder */
K(SearchPathW, uint32_t, const uint16_t *path, const uint16_t *f, const uint16_t *ext, uint32_t n, uint16_t *o, uint16_t **part) {
    if (!f) { err(87); return 0; } uint16_t c[1024]; const char *dirs[3]; char pd[1024] = ""; int nd = 0;
    if (path) { nar(path, pd, 1024); char *sc = strchr(pd, ';'); if (sc) *sc = 0; dirs[nd++] = pd; } else { dirs[nd++] = w64_exedir(); dirs[nd++] = "."; }
    char fn[512]; nar(f, fn, 512); int hasext = strchr(fn, '.') != 0; char ex[32] = ""; if (ext && !hasext) nar(ext, ex, 32);
    int abs = fn[0] == '\\' || fn[0] == '/' || (fn[0] && fn[1] == ':');
    for (int i = 0; i < (abs ? 1 : nd); i++) {
        char full[1100]; if (abs) snprintf(full, sizeof full, "%s%s", fn, ex); else snprintf(full, sizeof full, "%s\\%s%s", dirs[i], fn, ex);
        int k = 0; for (; full[k] && k < 1023; k++) c[k] = (uint8_t)full[k]; c[k] = 0;
        if (w_KERNEL32_GetFileAttributesW(c) == ~0u) continue;
        if ((uint32_t)k + 1 > n) return k + 1;
        memcpy(o, c, 2 * (k + 1)); if (part) { int s = k; while (s > 0 && o[s - 1] != '\\' && o[s - 1] != '/') s--; *part = o + s; } return k; }
    err(2); return 0; }
K(SearchPathA, uint32_t, const char *path, const char *f, const char *ext, uint32_t n, char *o, char **part) {
    uint16_t p[1024], fw[512], e[32], r[1024]; uint16_t *pp = 0; uint32_t k = w_KERNEL32_SearchPathW(path ? a2w(path, p, 1024) : 0, a2w(f, fw, 512), ext ? a2w(ext, e, 32) : 0, 1024, r, &pp);
    if (!k) return 0; if (k + 1 > n) return k + 1; for (uint32_t i = 0; i <= k; i++) o[i] = (char)r[i]; if (part) *part = o + (pp - r); return k; }
#include "wapi.h"
W64(user32, AdjustWindowRectExForDpi, int, int32_t *r, uint32_t s, int m, uint32_t e, uint32_t dpi) { return UFN("AdjustWindowRectEx", int (*)(int32_t *, uint32_t, int, uint32_t))(r, s, m, e); }
W64(user32, SystemParametersInfoForDpi, int, uint32_t a, uint32_t b, void *p, uint32_t f, uint32_t dpi) { return UFN("SystemParametersInfoW", int (*)(uint32_t, uint32_t, void *, uint32_t))(a, b, p, f); }
W64(user32, EnableNonClientDpiScaling, int, void *w) { return 1; }
W64(user32, GetWindowDpiAwarenessContext, void *, void *w) { return (void *)(intptr_t)-4; }   /* PER_MONITOR_AWARE_V2, as GetThreadDpiAwarenessContext */
W64(user32, SetDisplayAutoRotationPreferences, int, uint32_t o) { return 1; }
W64(user32, ChangeWindowMessageFilter, int, uint32_t m, uint32_t f) { return 1; }   /* every message reaches every window here */
W64(user32, GetPointerType, int, uint32_t id, uint32_t *t) { if (t) *t = 4; return 1; }   /* PT_MOUSE */
/* Mouse input arrives as window messages. There are no digitizers to enumerate. */
W64(user32, GetPointerDevices, int, uint32_t *count, void *devices) {
    if (!count) { err(87); return 0; }
    *count = 0;
    return 1;
}
W64(user32, GetPointerFrameTouchInfo, int, uint32_t id, uint32_t *n, void *o) { if (n) *n = 0; err(87); return 0; }
W64(user32, GetPointerPenInfo, int, uint32_t id, void *o) { err(87); return 0; }
W64(user32, SkipPointerFrameMessages, int, uint32_t id) { return 1; }
/* the virtual key and shift state that type a character on a US keyboard */
W64(user32, VkKeyScanW, int16_t, uint16_t c) {
    if (c >= 'a' && c <= 'z') return c - 32; if (c >= 'A' && c <= 'Z') return 0x100 | c; if (c >= '0' && c <= '9') return c; if (c == ' ') return 0x20; if (c == '\r') return 0x0d; if (c == '\t') return 0x09; if (c == 8) return 0x08; if (c == 27) return 0x1b;
    static const char un[] = ";=,-./`[\\]'", sh[] = ":+<_>?~{|}\""; static const uint8_t vk[] = {0xba, 0xbb, 0xbc, 0xbd, 0xbe, 0xbf, 0xc0, 0xdb, 0xdc, 0xdd, 0xde};
    for (int i = 0; un[i]; i++) { if (c == (uint8_t)un[i]) return vk[i]; if (c == (uint8_t)sh[i]) return 0x100 | vk[i]; }
    static const char ds[] = ")!@#$%^&*("; for (int i = 0; i < 10; i++) if (c == (uint8_t)ds[i]) return 0x100 | ('0' + i);
    return -1; }
K(ProcessIdToSessionId, int, uint32_t pid, uint32_t *s) { if (s) *s = 1; return 1; }   /* the one interactive session */
K(IsWow64Process2, int, void *h, uint16_t *proc, uint16_t *native) { if (proc) *proc = 0; if (native) *native = 0x8664; return 1; }   /* a native 64-bit process on an x64 machine */
K(GetCurrentPackageFullName, int32_t, uint32_t *n, uint16_t *o) { return 15700; }   /* APPMODEL_ERROR_NO_PACKAGE: not a Store app */
/* the rest of the package-identity family: a desktop program has no package, and Windows says so with
   APPMODEL_ERROR_NO_PACKAGE (15700), or APPMODEL_ERROR_NO_APPLICATION (15703) for the application id. Greenshot and
   every .NET program built for both the Store and the desktop ask GetPackageFullName for its own process at start. A
   length the caller passed is left as it was, as Windows leaves it. */
K(GetPackageFullName, int32_t, void *proc, uint32_t *n, uint16_t *o) { return 15700; }
K(GetPackageFamilyName, int32_t, void *proc, uint32_t *n, uint16_t *o) { return 15700; }
K(GetPackageId, int32_t, void *proc, uint32_t *n, uint8_t *o) { return 15700; }
K(GetCurrentPackageFamilyName, int32_t, uint32_t *n, uint16_t *o) { return 15700; }
K(GetCurrentPackageId, int32_t, uint32_t *n, uint8_t *o) { return 15700; }
K(GetCurrentPackagePath, int32_t, uint32_t *n, uint16_t *o) { return 15700; }
K(GetCurrentPackageInfo, int32_t, uint32_t f, uint32_t *n, uint8_t *o, uint32_t *c) { if (c) *c = 0; return 15700; }
K(GetApplicationUserModelId, int32_t, void *proc, uint32_t *n, uint16_t *o) { return 15703; }
K(GetCurrentApplicationUserModelId, int32_t, uint32_t *n, uint16_t *o) { return 15703; }
K(GetActiveProcessorGroupCount, uint16_t, void) { return 1; }
K(SetThreadInformation, int, void *t, int cls, void *p, uint32_t n) { return 1; }   /* power throttling hints */
K(SetCurrentDirectoryA, int, const char *p) { uint16_t w[1024]; return WFN("SetCurrentDirectoryW", int (*)(const uint16_t *))(a2w(p, w, 1024)); }
/* ---------------- OBS (Qt 6) at its first window: the keyboard layout's name, WinRT error reports, security descriptors */
W64(user32, GetKeyboardLayoutNameW, int, uint16_t *o) { static const char k[] = "00000409"; if (!o) { err(87); return 0; } for (int i = 0; i < 9; i++) o[i] = (uint8_t)k[i]; return 1; }   /* US English */
W64(user32, GetKeyboardLayoutNameA, int, char *o) { if (!o) { err(87); return 0; } memcpy(o, "00000409", 9); return 1; }
/* a WinRT error report: there is no debugger or error reporting to tell; "reported" is the answer either way */
K(RoOriginateLanguageException, int, int32_t hr, void *msg, void *lang) { return 1; }
K(RoOriginateError, int, int32_t hr, void *msg) { return 1; }
K(RoOriginateErrorW, int, int32_t hr, uint32_t n, const uint16_t *msg) { return 1; }
K(RoTransformError, int, int32_t a, int32_t b, void *msg) { return 1; }
K(GetRestrictedErrorInfo, uint32_t, void **o) { if (o) *o = 0; return 1; }   /* S_FALSE: none */
K(SetRestrictedErrorInfo, uint32_t, void *e) { return 0; }
K(RoGetErrorReportingFlags, uint32_t, uint32_t *f) { if (f) *f = 0; return 0; }
K(RoCaptureErrorContext, uint32_t, int32_t hr) { return 0; }
K(RoFailFastWithErrorContext, void, int32_t hr) { fprintf(stderr, "w64: RoFailFastWithErrorContext %#x\n", (unsigned)hr); fflush(0); abort(); }
/* security descriptors (absolute form, revision 1): owner at +8, group at +16, control bits at +2 */
W64(advapi32, SetSecurityDescriptorOwner, int, uint8_t *sd, void *sid, int dflt) { if (!sd) { err(87); return 0; } memcpy(sd + 8, &sid, 8); uint16_t c; memcpy(&c, sd + 2, 2); c = dflt ? c | 1 : c & ~1; memcpy(sd + 2, &c, 2); return 1; }
W64(advapi32, SetSecurityDescriptorGroup, int, uint8_t *sd, void *sid, int dflt) { if (!sd) { err(87); return 0; } memcpy(sd + 16, &sid, 8); uint16_t c; memcpy(&c, sd + 2, 2); c = dflt ? c | 2 : c & ~2; memcpy(sd + 2, &c, 2); return 1; }
K(SetProcessMitigationPolicy, int, int p, void *b, uint64_t n) { return 1; }
K(SetProcessShutdownParameters, int, uint32_t l, uint32_t f) { return 1; }
