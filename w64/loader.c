#include <mach-o/ldsyms.h>
#include "w64.h"
#include "providers.h"
#include "install_path.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <stdatomic.h>
#ifdef __aarch64__
#define A64_BUILD 1
#else
#define A64_BUILD 0
#endif
#include <pthread.h>
#include <mach-o/getsect.h>
#include <mach-o/dyld.h>
#include <sys/mman.h>
#include <unistd.h>

/* A program with more libraries than a Mac program has sections (VLC: 368) keeps the ones it can start without as
   data (tools/daisy64.py, pe64.build late=True); each is copied to the address it was rewritten for before anything runs */
typedef struct { const w64_mod *m; const uint8_t *img; uint64_t start, len; } w64_late;
/* tools/daisy64.py writes the real list into mods.c; this empty one stands in for builds that have none */
__attribute__((weak)) const w64_late *const app_late[] = {0};
__attribute__((constructor(101))) static void map_late(void) {
    for (int i = 0; app_late[i]; i++) {
        const w64_late *l = app_late[i]; uint64_t at = l->m->base + l->start, n = (l->len + 0xfff) & ~0xfffull;
        /* a hint, never MAP_FIXED: a fixed mapping would silently replace whatever is there already */
        void *p = mmap((void *)at, n, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (p != (void *)at) { fprintf(stderr, "w64: %s: its address %#llx is taken\n", l->m->name, at); _exit(1); }
        memcpy(p, l->img, l->len);
    }
}

static pthread_key_t g_key;
static uint32_t g_tls_count = 1;   /* slot 0 belongs to the program itself: its code may assume that */
/* VLC has 369 libraries and every one has thread storage (MinGW writes a TLS directory into each): room for all */
#define W64_MAXMODS 1024
static struct { const uint8_t *start; uint64_t len, zero; } g_tls[W64_MAXMODS];
/* every thread's TLS array, so a module registered later (the program itself included) gets its block in threads
   that already exist. Thread blocks are never freed, so the pointers stay valid. */
static void ***g_tarr; static int g_ntarr, g_captarr; static pthread_mutex_t g_tlsm = PTHREAD_MUTEX_INITIALIZER;
static void tls_fill(void **arr, uint32_t i) { void *o = arr[i]; arr[i] = calloc(1, g_tls[i].len + g_tls[i].zero + 16); if (g_tls[i].len) memcpy(arr[i], g_tls[i].start, g_tls[i].len); free(o); }
static const w64_mod *g_mods[W64_MAXMODS]; static int g_nmods;
/* Native handles live for the process lifetime. Remember how many preceded
   each guest, so PSAPI can enumerate both in registration order. */
static pthread_mutex_t native_lock = PTHREAD_MUTEX_INITIALIZER;
static int native_count, native_before[W64_MAXMODS];
/* LuaJIT writes machine code while it runs; DAISY only runs code it rewrote. See VirtualAlloc in k32.c. */
int w64_has_luajit(void) {
    static int found;
    for (int i = 0; !found && i < g_nmods; i++) if (memmem((void *)g_mods[i]->base, g_mods[i]->size, "LuaJIT 2.", 9)) found = 1;
    return found;
}
#define AT(m, rva, T) ((T *)(uintptr_t)((m)->base + (rva)))
/* every thread gets its thread block on first use: a .NET runtime, Unity's Mono (its Finalizer and GC threads) and
   any Mac library start threads that never went through CreateThread. Without this, GetCurrentThreadId on Mono's
   Finalizer thread read 0x48 off a NULL block and Jenga died on Intel after ~40 s. */
uint8_t *w64_teb(void) { void w64_thread_attach(void); uint8_t *t = pthread_getspecific(g_key); if (!t) { w64_thread_attach(); t = pthread_getspecific(g_key); } return t; }
static void w64_thread_notify(uint32_t reason);

static _Alignas(8) uint8_t w64_peb[0x1000];
/* Win64 PEB.LoaderLock points to an RTL_CRITICAL_SECTION. Crashpad checks
   OwningThread directly before starting a helper. Keep the recursive loader
   mutex in the first word, as EnterCriticalSection in natives.c expects. */
static pthread_mutex_t g_ldm = PTHREAD_RECURSIVE_MUTEX_INITIALIZER;
static struct {
    pthread_mutex_t *mutex;
    int32_t count, depth;
    _Atomic uint64_t owner;
    uint64_t semaphore, spin;
} loader_lock = { .mutex = &g_ldm, .count = -1 };

static void loader_enter(void) {
    pthread_mutex_lock(&g_ldm);
    loader_lock.count++;
    if (!loader_lock.depth++) {
        uint64_t tid;
        pthread_threadid_np(NULL, &tid);  /* same ID as TEB.ClientId.UniqueThread */
        loader_lock.owner = tid;
    }
}
static void loader_leave(void) {
    if (!--loader_lock.depth) loader_lock.owner = 0;
    loader_lock.count--;
    pthread_mutex_unlock(&g_ldm);
}

void w64_thread_attach(void) {
    if (pthread_getspecific(g_key)) return;
    uint8_t *t = calloc(1, 0x2000), *sp = pthread_get_stackaddr_np(pthread_self());
    *(uint64_t *)(t + 0x08) = (uint64_t)sp;
    *(uint64_t *)(t + 0x10) = (uint64_t)sp - pthread_get_stacksize_np(pthread_self());
    *(uint64_t *)(t + 0x30) = (uint64_t)t;
    uint64_t tid; pthread_threadid_np(0, &tid);
    *(uint64_t *)(t + 0x40) = getpid(); *(uint64_t *)(t + 0x48) = tid;
    *(void **)(t + 0x60) = w64_peb;
    void **arr = calloc(W64_MAXMODS, 8); *(void ***)(t + 0x58) = arr;
    pthread_mutex_lock(&g_tlsm); for (uint32_t i = 0; i < g_tls_count; i++) tls_fill(arr, i);
    if (g_ntarr == g_captarr) { g_captarr = g_captarr ? g_captarr * 2 : 64; g_tarr = realloc(g_tarr, sizeof *g_tarr * g_captarr); } g_tarr[g_ntarr++] = arr; pthread_mutex_unlock(&g_tlsm);
    /* load-time mode only writes the gs slots macOS leaves free. Measured on the target box (macOS 26):
       across localtime/gmtime/ttyname/uselocale/libdispatch, gs:[0x30] and gs:[0x58] stay 0 the whole time,
       so Windows code owns them. gs:[0x60] is NOT ours: libdispatch parks a pointer there on first use, so we
       never write it. The PEB stays reachable the ABI way, through the self-pointer: gs:[0x30] -> TEB, TEB+0x60 -> PEB. */
    pthread_setspecific(g_key, t); 
#ifndef DAISY_MANAGED   /* the .NET runtime owns faults in a managed program: null references become exceptions */
    w64_seh_thread();
#endif
    w64_thread_notify(2);  /* DLL_THREAD_ATTACH: on the main thread g_nmods == 0 (modules load later), so only real new threads notify */
}
/* a thread is ending (its thread block's key destructor, every thread that had one): as on Windows its DLLs hear
   DLL_THREAD_DETACH (TLS callbacks, then DllMain), its fiber-local callbacks run, the mutexes it still owns are
   abandoned; then its TLS blocks, its place in g_tarr and its thread block are freed (each thread leaked all of them,
   and a program that starts a thread per task grew without end). The block is put back for the callbacks, which use it. */
void w64_k32_thread_end(void);
static void thread_gone(void *v) {
    uint8_t *t = v; if (!t) return;
    pthread_setspecific(g_key, t);
    w64_thread_notify(3);
    w64_k32_thread_end();
#if W64_LIFTED
    a64_thread_done();
#endif
    void **arr = *(void ***)(t + 0x58);
    pthread_mutex_lock(&g_tlsm);
    for (int i = 0; i < g_ntarr; i++) if (g_tarr[i] == arr) { g_tarr[i] = g_tarr[--g_ntarr]; break; }
    if (arr) for (uint32_t i = 0; i < g_tls_count; i++) free(arr[i]);
    pthread_mutex_unlock(&g_tlsm);
    free(arr); free(*(void **)(t + 0x1780)); free(t);
    pthread_setspecific(g_key, 0); }
void w64_init(void) {
    if (pthread_key_create(&g_key, thread_gone)) abort();
    /* Shared by all threads. w64_prepare supplies the image base. */
    static uint8_t par[0x600] = {[8] = 1};
    *(void **)(w64_peb + 0x20) = par;
    *(void **)(w64_peb + 0x110) = &loader_lock;
    w64_thread_attach();
#ifndef DAISY_MANAGED
    w64_seh_init();
#endif
#if !defined(__aarch64__) && !defined(DAISY_MANAGED)   /* lifted code reaches the TEB through its own gs: base, not the host's */
    /* the thunks read gs:[key*8]: prove that is where this macOS keeps the slot before any Windows code runs */
    uint64_t v; __asm__("movq %%gs:(%1), %0" : "=r"(v) : "r"((uint64_t)g_key * 8));
    if (v != (uint64_t)w64_teb()) { fprintf(stderr, "w64: thread slot is not at gs:[key*8]\n"); abort(); }
#endif
}
/* A library host restarts the process before the next 64-bit launch. Never cache a
   selection in a shared service or infer it from files in writable game data. */
static const w64_providers *plan;
extern const w64_mod *const app_mods[];
static int planned_count;
int w64_has_providers(void) { return plan != NULL; }
void w64_use_providers(const w64_providers *p) {
    plan = p;
    planned_count = 0;
    if (plan) {
        while (plan->paths[planned_count]) planned_count++;
        if (!planned_count || planned_count > W64_MAXMODS) abort();
    }
}
static int plan_index(const char *name) {
    if (!plan) return -1;
    int path = strpbrk(name, "/\\") != NULL;
    char full[2048], bare[512];
    if (path) {
        extern int w64_fullpath(const char *, char *, int) __attribute__((weak_import));
        if (!w64_fullpath) return -2;   /* the small standalone probe has no file services */
        w64_fullpath(name, full, sizeof full);
        for (char *q = full; *q; q++) if (*q == '\\') *q = '/';
        name = w64_install_relative(full);
        if (!name) return -1;
    }
    const char *leaf = strrchr(name, '/');
    if (snprintf(bare, sizeof bare, "%s%s", name, strchr(leaf ? leaf + 1 : name, '.') ? "" : ".dll") >= sizeof bare) return -2;
    leaf = strrchr(bare, '/');
    for (int i = 0; plan->absent[i]; i++) if (!strcasecmp(plan->absent[i], leaf ? leaf + 1 : bare)) return -2;
    int found = -1;
    const char *exe = plan->paths[planned_count - 1], *slash = strrchr(exe, '/');
    size_t prefix = slash ? slash - exe + 1 : 0;
    for (int i = 0; i < planned_count; i++) {
        const char *p = plan->paths[i];
        if (path) {
            if (!strcasecmp(p, bare)) return i;
        } else if (!strcasecmp(app_mods[i]->name, bare)) {
            if (!strncasecmp(p, exe, prefix) && !strcasecmp(p + prefix, bare)) return i;
            found = found == -1 ? i : -2;
        }
    }
    return path ? -2 : found;
}
const char *w64_planned_path(const w64_mod *m) {
    for (int i = 0; i < planned_count; i++) if (app_mods[i] == m) return plan->paths[i];
    return NULL;
}
/* A proxy opens the Windows library whose place it took by the system folder's path. Only an
   eligible one goes to the host here, never an absent name or another selected library. */
static int system_copy(const char *name, const char *dll) {
    extern int w64_fullpath(const char *, char *, int) __attribute__((weak_import));
    static const char dir[] = "C:\\Windows\\System32\\";
    char full[2048];
    if (!plan || !strpbrk(name, "/\\") || !w64_fullpath) return 0;
    w64_fullpath(name, full, sizeof full);
    if (strncasecmp(full, dir, sizeof dir - 1) || strchr(full + sizeof dir - 1, '\\')) return 0;
    for (int i = 0; plan->absent[i]; i++) if (!strcasecmp(plan->absent[i], dll)) return 0;
    for (int i = 0; i < planned_count; i++) if (plan->proxy[i] && !strcasecmp(app_mods[i]->name, dll)) return 1;
    return 0;
}
static const w64_mod *load_index(int i);
static void *find_native(const char *dll, const char *fn) {
    if (!fn) return 0;
    unsigned long n; const w64_native *r = (void *)getsectiondata((void *)&_mh_execute_header, "__DATA", "w64nat", &n);
    if (!r) return NULL;
    /* the api-ms-* names and ntdll are doors to the same functions */
    int crt = !strncasecmp(dll, "api-ms-win-crt-", 15) || !strcasecmp(dll, "ucrtbase.dll");
    if (!strcasecmp(dll, "libgcc_s_seh-1.dll")) dll = "libgcc_s_seh_1.dll"; if (!strcasecmp(dll, "dxgi.dll") || 0) {}
    const char *want = crt ? "msvcrt.dll" : !strncasecmp(dll, "api-ms-win-", 11) || !strcasecmp(dll, "ntdll.dll") || !strcasecmp(dll, "kernelbase.dll") ? "KERNEL32.dll" : dll;
    const char *w64_ws_ord(int); if (fn[0] == '#' && (!strcasecmp(want, "ws2_32.dll") || !strcasecmp(want, "wsock32.dll"))) { const char *q = w64_ws_ord(atoi(fn + 1)); if (q) fn = q; }
    const char *w64_ole_ord(int); if (fn[0] == '#' && !strcasecmp(want, "oleaut32.dll")) { const char *q = w64_ole_ord(atoi(fn + 1)); if (q) fn = q; }
    if (fn[0] == '#' && !strcasecmp(want, "shell32.dll") && atoi(fn + 1) == 165) fn = "SHCreateDirectory";   /* exported by ordinal only */
    if (fn[0] == '#' && !strcasecmp(want, "shlwapi.dll") && atoi(fn + 1) == 12) fn = "SHCreateMemStream";   /* imported by ordinal (WinMerge) */
    if (fn[0] == '#' && !strcasecmp(want, "comctl32.dll")) { int o = atoi(fn + 1); if (o == 380) fn = "LoadIconMetric"; else if (o == 381) fn = "LoadIconWithScaleDown"; }
    if (fn[0] == '#' && !strcasecmp(want, "dsound.dll")) { static const char *n[] = {0, "DirectSoundCreate", "DirectSoundEnumerateA", "DirectSoundEnumerateW", 0, 0, "DirectSoundCaptureCreate", "DirectSoundCaptureEnumerateA",
        "DirectSoundCaptureEnumerateW", "GetDeviceID", "DirectSoundFullDuplexCreate", "DirectSoundCreate8", "DirectSoundCaptureCreate8"}; int o = atoi(fn + 1); if (o > 0 && o < 13 && n[o]) fn = n[o]; }   /* imported by ordinal */
    if (!strcasecmp(want, "ncrypt.dll") && !strncmp(fn, "BCrypt", 6)) want = "bcrypt.dll";   /* MPC-HC takes BCrypt from ncrypt, which forwards it */
    if (!strcasecmp(want, "shfolder.dll")) want = "shell32.dll"; if (!strcasecmp(want, "security.dll")) want = "secur32.dll";
    char dash[96]; snprintf(dash, 96, "%s", want); for (char *q = dash; *q; q++) if (*q == '-') *q = '_'; want = dash;
    for (unsigned long i = 0; i < n / sizeof *r; i++) if (!strcasecmp(r[i].dll, want) && !strcmp(r[i].name, fn)) return r[i].fn;
    if (!strcasecmp(want, "ws2_32.dll")) return find_native("wsock32.dll", fn);
    /* kernel32 has psapi's functions with K32 before the name. Unreal takes them out of PSAPI.DLL by name, and its crash
       report called EnumProcessModules through the null pointer it got */
    if (!strcasecmp(want, "psapi.dll") && strncmp(fn, "K32", 3)) { char k[96]; snprintf(k, sizeof k, "K32%s", fn); return find_native("KERNEL32.dll", k); }
    /* an api-ms-win-* set can be any DLL's door (Audacity: api-ms-win-shcore-obsolete -> shell32 CommandLineToArgvW):
       the name alone is unique enough across our table */
    if (!crt && !strncasecmp(dll, "api-ms-win-", 11)) for (unsigned long i = 0; i < n / sizeof *r; i++) if (!strcmp(r[i].name, fn) && plan_index(r[i].dll) == -1) return r[i].fn;
    /* combase.dll holds WinRT activation and COM: ours live under KERNEL32 (Ro*, Windows*String) and ole32/oleaut32.
       C++/WinRT (Qt 6's Windows plug-in) loads combase.dll by name and asks GetProcAddress for RoGetActivationFactory;
       with no combase it fell back to a stub returning CLASS_E_CLASSNOTAVAILABLE, thrown as hresult_class_not_available
       and ending Audacity and Flameshot in terminate() */
    if (!strcasecmp(dll, "combase.dll")) { void *f = find_native("KERNEL32.dll", fn); if (!f) f = find_native("ole32.dll", fn); if (!f) f = find_native("oleaut32.dll", fn); return f; }
    /* MinGW programs import the SEH language handler from msvcrt; ours is the one exception dispatch knows (KERNEL32) */
    if (!strcasecmp(want, "msvcrt.dll") && !strcmp(fn, "__C_specific_handler")) return find_native("KERNEL32.dll", fn);
    return 0;
}
/* The bridge exists only in a Unity AOT build. Keep the original Mono
   image in app_mods for stable addresses, but never run its DllMain or
   bind an import to it. All other names still follow the provider plan. */
static int bridged_mono(const char *path) {
    const char *b = path;
    for (const char *p = path; *p; p++) if (w64_sep(*p)) b = p + 1;
    if (strncasecmp(b, "mono", 4)) return 0;
    return (!strcasecmp(b, "mono-2.0-bdwgc.dll") || !strcasecmp(b, "mono-2.0-sgen.dll") ||
            !strcasecmp(b, "mono.dll") || !strcasecmp(b, "mono")) &&
           find_native("mono_bridge.dll", "mono_jit_init_version");
}
static const char *import_name(const char *dll) {
    return bridged_mono(dll) ? "mono_bridge.dll" : dll;
}
static int app_index(const char *dll);
static void *export_at(const w64_mod *m, const char *name, int depth) {
    if (depth > 32) return 0;
    uint32_t *nt = AT(m, *AT(m, 0x3c, uint32_t), uint32_t), *d = AT(m, nt[(24 + 112) / 4], uint32_t);
    if (!nt[(24 + 112) / 4]) return 0;
    uint32_t *fn = AT(m, d[7], uint32_t), *nm = AT(m, d[8], uint32_t); uint16_t *od = AT(m, d[9], uint16_t);
    /* by ordinal ("#108": Teeworlds imports FreeType's functions by number): the number less the table's base indexes it */
    uint32_t oi = 0xffffffffu; if (name[0] == '#') { uint32_t o = (uint32_t)atoi(name + 1); if (o >= d[4] && o - d[4] < d[5]) oi = o - d[4]; else return 0; }
    for (uint32_t i = 0; i < (oi != 0xffffffffu ? 1 : d[6]); i++) if (oi != 0xffffffffu || !strcmp(AT(m, nm[i], char), name)) {
        uint32_t r = fn[oi != 0xffffffffu ? oi : od[i]], dr = nt[(24 + 112) / 4], dn = nt[(24 + 116) / 4]; if (!r) return 0; if (r - dr >= dn) return AT(m, r, void);
        char b[256]; snprintf(b, sizeof b, "%s", AT(m, r, char)); char *q = strrchr(b, '.'); if (!q) return 0; *q = 0; char d[270]; snprintf(d, sizeof d, "%s.dll", b);   /* the name lives in another library */
        if (strlen(b) > 4 && !strcasecmp(b + strlen(b) - 4, ".dll")) snprintf(d, sizeof d, "%s", b);
        if (bridged_mono(d)) return find_native("mono_bridge.dll", q + 1);
        if (plan) {
            int i = plan_index(d);
            if (i == -2) return 0;
            if (i >= 0 && (app_mods[i] != m || !plan->proxy[i])) {
                const w64_mod *to = load_index(i);
                return to ? export_at(to, q + 1, depth + 1) : NULL;
            }
            void *f = find_native(d, q + 1);
            if (!f) fprintf(stderr, "w64: missing forward %s!%s to %s!%s\n", m->name, name, d, q + 1);
            return f;
        }
        for (int k = 0; k < g_nmods; k++) if (g_mods[k] != m && !strcasecmp(g_mods[k]->name, d)) return export_at(g_mods[k], q + 1, depth + 1);
        int index = app_index(d);
        if (index >= 0 && app_mods[index] != m) {
            const w64_mod *to = load_index(index);
            return to ? export_at(to, q + 1, depth + 1) : NULL;
        }
        return find_native(d, q + 1); }
    return 0;
}
void *w64_export(const w64_mod *m, const char *name) { return export_at(m, name, 0); }
/* a missing function stops with its name when it is called, never silently; the stubs are part of the binary (seh.s) */
static const char *g_miss[4096]; static int g_nmiss; extern uint8_t w64_missing_tab[];
/* A function DAISY does not have yet answers 0 and the program goes on (as in 32-bit programs), logged once each.
   W64_STRICT=1 stops at the first one instead, for finding them. */
/* The answer is 0, except for GDI+: there 0 is Ok, and a program trusted the bitmap or path a missing call never
   made (WinMerge jumped through it). GDI+ calls answer NotImplemented (6) instead, so the program takes its own
   failure path. */
/* The answer for one missing function, by the way its family reports failure. */
static uint64_t miss_answer(const char *nm) {
    uint64_t ans = 0;
    if (nm && !strncasecmp(nm, "gdiplus.dll!Gdip", 16)) ans = 6;                                   /* NotImplemented */
    /* Chromium, where it is not in the build: its version is text that the program compares with its own before it starts
       the browser. No version is a wrong one, so the browser fails to start; a null pointer ended Halo there */
    else if (nm && !strcasecmp(nm, "libcef.dll!cef_api_hash")) ans = (uint64_t)"";
    /* 0 is success for these too: a program went on with a key, a media session or a login that was never made */
    else if (nm && (!strncasecmp(nm, "bcrypt.dll!", 11) || !strncasecmp(nm, "ncrypt.dll!BCrypt", 17))) ans = 0xc00000bbu;   /* STATUS_NOT_SUPPORTED */
    else if (nm && !strncasecmp(nm, "secur32.dll!", 12) && (strstr(nm, "Context") || strstr(nm, "Credentials") || strstr(nm, "AuthToken") || strstr(nm, "Security")) && !strstr(nm, "InitSecurityInterface")) ans = 0x80090302u;                          /* SEC_E_UNSUPPORTED_FUNCTION */
    else if (nm && (!strncasecmp(nm, "mf.dll!MF", 9) || !strncasecmp(nm, "mfplat.dll!MF", 13) || !strncasecmp(nm, "mfreadwrite.dll!MF", 18))) ans = 0x80004001u;   /* E_NOTIMPL */
    /* calls that return a Win32 error code: 0 is ERROR_SUCCESS. A package query answers "not a Store app", as on
       any desktop install; the registry and the rest answer ERROR_CALL_NOT_IMPLEMENTED */
    else if (nm && !strncasecmp(nm, "kernel32.dll!", 13) && (strcasestr(nm, "Package") || strcasestr(nm, "ApplicationUserModelId"))) ans = 15700;
    else if (nm && !strncasecmp(nm, "advapi32.dll!Reg", 16)) ans = 120;
    else if (nm) {   /* calls that return an HRESULT: 0 is S_OK, and the object they were to make was used (WinMerge
                        called through the accessibility object CreateStdAccessibleObject never made) */
        static const char *hr[] = { "oleacc.dll!", "propsys.dll!", "ole32.dll!StringFromCLSID", "ole32.dll!OleRun",
            "ole32.dll!CreateStreamOnHGlobal", "ole32.dll!CoRevokeClassObject", "ole32.dll!OleTranslateAccelerator",
            "shell32.dll!SHGetDesktopFolder", "shell32.dll!SHCreateShellItem", "shell32.dll!SHGetPropertyStoreFromParsingName",
            "shell32.dll!SHCreateItemFromParsingName", "shell32.dll!SHGetKnownFolderItem", "oleaut32.dll!CreateErrorInfo",
            /* Direct2D and DirectComposition, not in DAISY: with S_OK a JUCE 8 plug-in (Airwindows Consolidated) took the
               factory it was never given and its editor drew nothing; a failure sends it to its software renderer */
            "d2d1.dll!", "dcomp.dll!", 0 };
        for (int k = 0; hr[k]; k++) { size_t l = strlen(hr[k]); if (!strncasecmp(nm, hr[k], l) && (hr[k][l - 1] == '!' || !nm[l])) { ans = 0x80004001u; break; } }   /* E_NOTIMPL */
    }
    return ans;
}
uint64_t w64_missing(uint32_t i) {
    static uint8_t seen[1 << 16];
    const char *nm = i < 4096 ? g_miss[i] : 0; uint64_t ans = miss_answer(nm);
    if (i < sizeof seen) { if (seen[i]) return ans; seen[i] = 1; }
    fprintf(stderr, "w64: MISSING %s called (answered %#llx, the program goes on)\n", g_miss[i], (unsigned long long)ans); fflush(stderr);
    if (getenv("W64_STRICT")) _exit(70);
    return ans;
}
/* A .NET program's P/Invoke DAISY has no function for: daisynet points it here with its "dll!name", so it answers
   like a native program's missing call (an error the program can handle) instead of DllNotFoundException. */
uint64_t w64_missing_named(const char *nm) {
    static pthread_mutex_t lk = PTHREAD_MUTEX_INITIALIZER; static const char *said[1024]; static int nsaid;
    uint64_t ans = miss_answer(nm); int fresh = 1;
    pthread_mutex_lock(&lk);
    for (int k = 0; k < nsaid; k++) if (said[k] == nm) { fresh = 0; break; }
    if (fresh && nsaid < 1024) said[nsaid++] = nm;
    pthread_mutex_unlock(&lk);
    if (fresh) { fprintf(stderr, "w64: MISSING %s called (answered %#llx, the program goes on)\n", nm, (unsigned long long)ans); fflush(stderr); }
    if (getenv("W64_STRICT")) _exit(70);
    return ans;
}
static void *missing_stub(const char *what) { if (g_nmiss == 4096) { fprintf(stderr, "w64: too many missing functions\n"); abort(); } g_miss[g_nmiss] = what; return w64_missing_tab + 16 * g_nmiss++; }
/* W64_CALLS=<file>: a debugging aid, the last million calls as 64-byte records (thread, caller, name). Never on in a shipped program. */
#include <sys/mman.h>
#include <fcntl.h>
static uint8_t *g_calls; static uint64_t g_calln;
static WINAPI64 void calllog(const char *n, uint64_t ret) { uint64_t k = __atomic_fetch_add(&g_calln, 1, __ATOMIC_RELAXED); uint8_t *r = g_calls + (k & 0x3fffff) * 64; *(uint64_t *)r = k; uint8_t *tb = w64_teb(); *(uint32_t *)(r + 8) = tb ? *(uint32_t *)(tb + 0x48) : 0;   /* Mac threads (main queue) have no thread block */ *(uint64_t *)(r + 16) = ret; const char *e = strchr(n, '!'); e = e ? e + 1 : n; int i = 0; for (; e[i] && i < 39; i++) r[24 + i] = e[i]; r[24 + i] = 0; }
/* W64_REGS=1: every call is also checked for the registers a Windows call must keep */
#ifndef __aarch64__   /* the call checker and call log are x86-64 code (W64_REGS, W64_CALLS) */
__asm__(".text\n.globl _w64_chk_in\n_w64_chk_in:\n"   /* r10 = name, r11 = function */
" push %rax\n push %rcx\n push %rdx\n push %r8\n push %r9\n push %r11\n push %r15\n push %r14\n push %r13\n push %r12\n push %rdi\n push %rsi\n push %rbp\n push %rbx\n sub $0x80,%rsp\n movups %xmm4,0x60(%rsp)\n movups %xmm5,0x70(%rsp)\n movups %xmm0,0x20(%rsp)\n movups %xmm1,0x30(%rsp)\n movups %xmm2,0x40(%rsp)\n movups %xmm3,0x50(%rsp)\n"
" mov %r10,%rcx\n lea 0x80(%rsp),%rdx\n call _w64_chk_enter\n movups 0x20(%rsp),%xmm0\n movups 0x30(%rsp),%xmm1\n movups 0x40(%rsp),%xmm2\n movups 0x50(%rsp),%xmm3\n movups 0x60(%rsp),%xmm4\n movups 0x70(%rsp),%xmm5\n add $0x80,%rsp\n pop %rbx\n pop %rbp\n pop %rsi\n pop %rdi\n pop %r12\n pop %r13\n pop %r14\n pop %r15\n pop %r11\n pop %r9\n pop %r8\n pop %rdx\n pop %rcx\n pop %rax\n pop %r10\n pop %r11\n ret\n"
".globl _w64_chk_out\n_w64_chk_out:\n push %rax\n push %rax\n push %r15\n push %r14\n push %r13\n push %r12\n push %rdi\n push %rsi\n push %rbp\n push %rbx\n sub $0xb0,%rsp\n movups %xmm0,0x20(%rsp)\n movups %xmm1,0x30(%rsp)\n movups %xmm2,0x40(%rsp)\n movups %xmm3,0x50(%rsp)\n movups %xmm4,0x60(%rsp)\n movups %xmm5,0x70(%rsp)\n mov %rcx,0x80(%rsp)\n mov %rdx,0x88(%rsp)\n mov %r8,0x90(%rsp)\n mov %r9,0x98(%rsp)\n mov %r10,0xa0(%rsp)\n mov %r11,0xa8(%rsp)\n lea 0xb0(%rsp),%rcx\n call _w64_chk_leave\n movups 0x20(%rsp),%xmm0\n movups 0x30(%rsp),%xmm1\n movups 0x40(%rsp),%xmm2\n movups 0x50(%rsp),%xmm3\n movups 0x60(%rsp),%xmm4\n movups 0x70(%rsp),%xmm5\n mov 0x80(%rsp),%rcx\n mov 0x88(%rsp),%rdx\n mov 0x90(%rsp),%r8\n mov 0x98(%rsp),%r9\n mov 0xa0(%rsp),%r10\n mov 0xa8(%rsp),%r11\n add $0xb0,%rsp\n pop %rbx\n pop %rbp\n pop %rsi\n pop %rdi\n pop %r12\n pop %r13\n pop %r14\n pop %r15\n mov %rax,8(%rsp)\n pop %rax\n ret\n");
#else
uint8_t w64_chk_in[16], w64_chk_out[16];
#endif
extern uint8_t w64_chk_in[], w64_chk_out[];
typedef struct { const char *n; uint64_t r[8], ret, sp; } chk; static __thread chk *g_ck; static __thread int g_ckn;
/* W64_DUMP=<hooked name, e.g. prog.exe+0x2ca20b0>:<bytes>: at that function's first call, print the object its first
   argument points at (debugging aid; compare a good and a bad run field by field) */
static void dump_arg(const char *n, uint64_t *r) { static int done; const char *e = getenv("W64_DUMP"); if (!e || done) return; const char *c = strchr(e, ':'); if (!c || strncasecmp(n, e, c - e) || n[c - e]) return; done = 1;   /* name up to the first colon: <module>+<offset> */
    uint8_t *o = (uint8_t *)r[12]; int len = atoi(c + 1); fprintf(stderr, "w64: dump %s rcx=%p\n", n, o); for (int i = 0; o && i < len; i += 16) { fprintf(stderr, "w64: dump %05x", i); for (int j = 0; j < 16; j++) fprintf(stderr, " %02x", o[i + j]); fputc('\n', stderr); } }
__attribute__((used)) WINAPI64 void w64_chk_enter(const char *n, uint64_t *r) { dump_arg(n, r); if (!g_ck) g_ck = calloc(4096, sizeof *g_ck); uint64_t *ret = r + 17; uint64_t orig = *ret; while (g_ckn && g_ck[g_ckn - 1].sp <= (uint64_t)ret) { if (g_ck[g_ckn - 1].sp == (uint64_t)ret && orig == (uint64_t)w64_chk_out) orig = g_ck[g_ckn - 1].ret; g_ckn--; } if (g_ckn >= 4095) return; chk *c = &g_ck[g_ckn++]; c->n = n; memcpy(c->r, r, 64); c->ret = orig; c->sp = (uint64_t)ret; *ret = (uint64_t)w64_chk_out; }
__attribute__((used)) WINAPI64 uint64_t w64_chk_leave(uint64_t *r) { chk *c = &g_ck[--g_ckn]; while (c->sp < (uint64_t)(r + 9) && g_ckn) c = &g_ck[--g_ckn]; static const char *const nm[] = {"rbx", "rbp", "rsi", "rdi", "r12", "r13", "r14", "r15"}; if (getenv("W64_RETS")) fprintf(stderr, "ret %s = %llx\n", c->n, r[8]); for (int i = 0; i < 8; i++) if (r[i] != c->r[i]) fprintf(stderr, "w64: %s did not keep %s: %#llx -> %#llx\n", c->n, nm[i], c->r[i], r[i]); return c->ret; }
static uint8_t *ckstub(uint8_t *s, const char *name, void *f) { void *in = w64_chk_in; uint8_t *c = s; memcpy(c, "\x48\x83\xec\x08\x41\x53\x41\x52\x49\xba", 10); c += 10; memcpy(c, &name, 8); c += 8; memcpy(c, "\x49\xbb", 2); memcpy(c + 2, &f, 8); c += 10; memcpy(c, "\x4c\x89\x5c\x24\x10\xff\x25\0\0\0\0", 11); memcpy(c + 11, &in, 8); return s; }
static void *checked(const char *name, void *f) { static uint8_t *p, *end; if (p + 64 > end) { p = mmap(0, 1 << 20, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_ANON | MAP_PRIVATE, -1, 0); end = p + (1 << 20); } p += 64; return ckstub(p - 64, name, f); }
static void *traced(const char *name, void *f) { static uint8_t *p, *end; if (p + 160 > end) { p = mmap(0, 1 << 20, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_ANON | MAP_PRIVATE, -1, 0); end = p + (1 << 20); } uint8_t *s = p, *c = p; 
#define B(...) do { static const uint8_t b[] = {__VA_ARGS__}; memcpy(c, b, sizeof b); c += sizeof b; } while (0)
    B(0x50, 0x51, 0x52, 0x41, 0x50, 0x41, 0x51, 0x48, 0x83, 0xec, 0x60, 0x0f, 0x11, 0x44, 0x24, 0x20, 0x0f, 0x11, 0x4c, 0x24, 0x30, 0x0f, 0x11, 0x54, 0x24, 0x40, 0x0f, 0x11, 0x5c, 0x24, 0x50, 0x48, 0xb9); memcpy(c, &name, 8); c += 8; B(0x48, 0x8b, 0x94, 0x24, 0x88, 0, 0, 0, 0x48, 0xb8); void *lg = calllog; memcpy(c, &lg, 8); c += 8;
    B(0xff, 0xd0, 0x0f, 0x10, 0x44, 0x24, 0x20, 0x0f, 0x10, 0x4c, 0x24, 0x30, 0x0f, 0x10, 0x54, 0x24, 0x40, 0x0f, 0x10, 0x5c, 0x24, 0x50, 0x48, 0x83, 0xc4, 0x60, 0x41, 0x59, 0x41, 0x58, 0x5a, 0x59, 0x58, 0x49, 0xba); memcpy(c, &f, 8); c += 8; B(0x41, 0xff, 0xe2); p = s + ((c - s + 15) & ~15); return s; }
/* one hook: the first k bytes at ad (whole instructions, none relative to rip, at least 16) move to a stub and ad jumps
   to the call checker, which logs the call (W64_CALLS) or checks it and runs W64_DUMP */
static void hook_at(const w64_mod *m, uint64_t ad, int k) { static uint8_t *p, *end; if (p + 80 > end) { p = mmap(0, 1 << 20, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_ANON | MAP_PRIVATE, -1, 0); end = p + (1 << 20); } uint8_t *s = p; p += 80; memcpy(s, (void *)ad, k); uint8_t *c = s + k; uint64_t back = ad + k; memcpy(c, "\xff\x25\0\0\0\0", 6); memcpy(c + 6, &back, 8); char *nm; asprintf(&nm, "%s+%#llx", m->name, ad - m->base); uint8_t *ck = g_calls ? traced(nm, s) : checked(nm, s);   /* with W64_CALLS a hooked function lands in the call log */
    mprotect((void *)(ad & ~4095ull), 8192, PROT_READ | PROT_WRITE | PROT_EXEC); uint8_t *d = (void *)ad; uint64_t to = (uint64_t)ck; d[0] = 0x50; d[1] = 0x48; d[2] = 0xb8; memcpy(d + 3, &to, 8); memcpy(d + 11, "\x48\x87\x04\x24\xc3", 5); }
static void hooks(const w64_mod *m) {
    /* W64_DUMP=<module>+<offset>:<bytes>:<k> hooks that function by itself (k = the bytes of whole instructions at its
       start to move, at least 16, none rip-relative); without :k the function must be listed in W64_HOOKS */
    const char *e = getenv("W64_DUMP"), *pl = e ? strchr(e, '+') : 0;
    if (pl && (size_t)(pl - e) == strlen(m->name) && !strncasecmp(e, m->name, pl - e)) { char *x; uint64_t off = strtoull(pl + 1, &x, 16); int len = 0, k = 0;
        if (!A64_BUILD && sscanf(x, ":%d:%d", &len, &k) == 2 && k >= 16 && k <= 48 && off < m->size) { hook_at(m, m->base + off, k); fprintf(stderr, "w64: dump hook at %s+%#llx\n", m->name, off); } }
    const char *h = getenv("W64_HOOKS"); if (!h) return; FILE *f = fopen(h, "r"); if (!f) return; char l[64]; int n = 0;
    while (fgets(l, 64, f)) { uint64_t ad; int k; if (sscanf(l, "%llx %d", &ad, &k) != 2 || ad < m->base || ad >= m->base + m->size) continue; hook_at(m, ad, k); n++; }
    fclose(f); if (n) fprintf(stderr, "w64: %d functions hooked in %s\n", n, m->name); }
/* only code is wrapped: some imports are variables (msvcrt _acmdln, _iob, _environ) and a trampoline there is garbage */
static int w64_in_text(void *f) { static uint64_t a, e; if (!e) { unsigned long n; uint8_t *s = getsegmentdata((void *)&_mh_execute_header, "__TEXT", &n); a = (uint64_t)s; e = a + n; } return (uint64_t)f >= a && (uint64_t)f < e; }
/* COM methods (Direct3D, DXGI) are not imports: their tables are built later, so the call log wraps them here too */
void *w64_trace_method(const char *iface, const char *m, void *f) { if (!g_calls || !f) return f; char *w; asprintf(&w, "%s!%s.%s", iface, iface, m); return traced(w, f); }
const w64_mod *w64_mod_at(uint64_t);
/* Libraries that nothing links to (plug-ins, libraries opened by name) start when the program opens them, as on
   Windows. Starting every built-in library before the program ran its own setup was wrong for plug-ins: OBS's
   obs-webrtc ran its initializers before obs_startup and read obs.dll's still-empty core (obs.dll+0x761a7, address
   0x110). The libraries the program links to, directly or through each other, still load first, in order.
   W64_EAGER=1 starts everything at once, as before. */
static uint8_t g_need[W64_MAXMODS], g_needok;
static int app_index(const char *dll) { if (bridged_mono(dll)) return -1; if (plan) return plan_index(dll); for (int i = 0; i < W64_MAXMODS && app_mods[i]; i++) if (!strcasecmp(app_mods[i]->name, dll)) return i; return -1; }
/* Compare startup with the linker's delay helper. Keep binding host imports,
   old VA descriptors and tables without a full set of translated thunks.
   Both the startup walk and later LoadLibrary calls must make the same choice. */
static int delay_helper(const w64_mod *m, const uint32_t *d, int index) {
    extern int a64_has_block(uint64_t) __attribute__((weak_import));
    if (index < 0 || !getenv("W64_DELAY_LOAD") || getenv("W64_EAGER") || !a64_has_block ||
        d[0] != 1 || !d[2] || !d[3] || !d[4] || d[2] + 8ull > m->size ||
        d[3] + 8ull > m->size || d[4] + 8ull > m->size) return 0;
    const uint64_t *iat = AT(m, d[3], uint64_t), *names = AT(m, d[4], uint64_t);
    size_t count = (m->size - (d[3] > d[4] ? d[3] : d[4])) / 8;
    for (size_t k = 0; k < count; k++) {
        if (!names[k]) return k != 0;
        if (iat[k] - m->base >= m->size || !a64_has_block(iat[k])) return 0;
    }
    return 0;
}
static void need_of(const w64_mod *m) {
    uint32_t *nt = AT(m, *AT(m, 0x3c, uint32_t), uint32_t); if (nt[0] != 0x4550) return; uint32_t imp = nt[(24 + 112 + 8) / 4], dly = nt[(24 + 112 + 104) / 4];
    uint64_t pref = *(uint64_t *)((uint8_t *)nt + 24 + 24);
    for (uint32_t *d = AT(m, imp, uint32_t); imp && d[3]; d += 5) { int i = app_index(AT(m, d[3], char)); if (i >= 0 && !g_need[i]) { g_need[i] = 1; need_of(app_mods[i]); } }
    for (uint32_t *d = AT(m, dly, uint32_t); dly && d[1]; d += 8) {
        uint64_t v = d[1];
        if (!(d[0] & 1)) v = v >= pref ? v - pref : v >= m->base ? v - m->base : v;
        int i = app_index(AT(m, v, char));
        if (i >= 0 && !g_need[i] && !delay_helper(m, d, i)) {
            g_need[i] = 1;
            need_of(app_mods[i]);
        }
    }
}
/* An import cycle can use an export as soon as its image is mapped. But even the first TLS
   callback may call through the other image's imports and use its thread storage. Bind the
   whole dependency group before running any of its callbacks. Keep dependency completion
   order for attach, and give a LoadLibrary inside a callback a group of its own. */
typedef struct {
    enum { waiting, binding, bound, ready, failed } state;
    uint32_t imports, missing;
} module_load;
static module_load loads[W64_MAXMODS];
static int pending[W64_MAXMODS], npending, bind_depth;
static const w64_mod *attached[W64_MAXMODS];
static _Atomic int nattached;
static int bind_module(const w64_mod *m, module_load *load);
static int attach_module(const w64_mod *m, const module_load *load);

/* Make handles and GetProcAddress work across a cycle before its first callback.
   Thread notifications, in contrast, go only to modules that have completed attach. */
static void register_module(const w64_mod *m) {
    if (g_nmods == W64_MAXMODS) { fprintf(stderr, "w64: more than %d modules\n", W64_MAXMODS); abort(); }
#if W64_LIFTED
    if (w64_image_modes) w64_image_modes(m);
#endif
    pthread_mutex_lock(&native_lock);
    native_before[g_nmods] = native_count;
    g_mods[g_nmods++] = m;
    pthread_mutex_unlock(&native_lock);
    hooks(m);
}
static void unregister_module(const w64_mod *m) {
    pthread_mutex_lock(&native_lock);
    for (int i = 0; i < g_nmods; i++) if (g_mods[i] == m) {
        memmove(g_mods + i, g_mods + i + 1, (--g_nmods - i) * sizeof *g_mods);
        memmove(native_before + i, native_before + i + 1, (g_nmods - i) * sizeof *native_before);
        break;
    }
    pthread_mutex_unlock(&native_lock);
}
static void load_result(int i, int bad) {
    loads[i].state = bad ? failed : ready;
    if (plan) fprintf(stderr, "w64: provider %s %s\n", plan->paths[i], bad ? "failed" : "loaded");
}
static const w64_mod *load_index(int i) {
    if (i < 0 || i >= (plan ? planned_count : W64_MAXMODS)) return NULL;
    loader_enter();
    const w64_mod *m = app_mods[i];
    if (loads[i].state == waiting) {
        int first = npending;
        loads[i].state = binding;
        bind_depth++;
        int bad = bind_module(m, &loads[i]);
        bind_depth--;
        if (bad) load_result(i, 1);
        else {
            loads[i].state = bound;
            pending[npending++] = i;
        }
        if (!bind_depth) {
            int end = npending, registered = !bad;
            if (registered) for (int k = first; k < end; k++) register_module(app_mods[pending[k]]);
            for (int k = first; k < end; k++) {
                int j = pending[k];
                if (!bad) bad = attach_module(app_mods[j], &loads[j]);
                if (registered && bad) unregister_module(app_mods[j]);
                load_result(j, bad);
            }
            npending = first;
        }
    }
    if (loads[i].state == failed) m = NULL;
    loader_leave();
    return m;
}
int w64_load(const w64_mod *m) {
    if (bridged_mono(m->name)) return 0;
    extern const w64_mod *w64_main;
    int i = 0;
    while (i < W64_MAXMODS && app_mods[i] && app_mods[i] != m) i++;
    if (i == W64_MAXMODS || !app_mods[i]) {
        /* Standalone probes supply modules one at a time without an app_mods table. */
        module_load load = {0};
        if (plan) return 1;
        loader_enter();
        int bad = bind_module(m, &load);
        if (!bad) {
            register_module(m);
            bad = attach_module(m, &load);
            if (bad) unregister_module(m);
        }
        loader_leave();
        return bad;
    }
    if (w64_main && m != w64_main && !getenv("W64_EAGER")) {
        if (!g_needok) {
            need_of(w64_main);
            g_needok = 1;
        }
        if (!g_need[i] && strncasecmp(m->name, "vcruntime", 9)) return 0;
    }
    return !load_index(i);
}
/* A successful lookup with no guest means the host. Delay and direct imports must agree. */
static int import_module(const char *dll, const w64_mod **from) {
    int i = app_index(dll);
    *from = NULL;
    if (i == -1) {
        if (plan) fprintf(stderr, "w64: provider %s host import\n", dll);
        else for (int j = 0; j < g_nmods; j++) if (!strcasecmp(g_mods[j]->name, dll)) *from = g_mods[j];
        return 1;
    }
    *from = load_index(i);
    if (!*from) fprintf(stderr, "w64: cannot load selected provider for %s\n", dll);
    return *from != NULL;
}
static void *missing_import(const w64_mod *m, const char *dll, const char *fn) {
    char *w;
    asprintf(&w, "%s!%s", dll, fn);
    fprintf(stderr, "w64: missing %s in %s\n", w, m->name);
    return missing_stub(w);
}
static void *nat_handle(const char *name);
static void *native_library(const char *b);
static void trust_lookup(const char *dll, const char *origin, const char *fn, const char *provider, void *address) {
    if ((*dll == 'w' || *dll == 'W') && !strcasecmp(dll, "wintrust.dll") && w64_wintrust_log())
        fprintf(stderr, "w64: wintrust %s %.160s provider=%s %s\n",
                origin, fn, provider, address ? "resolved" : "missing");
}
static int bind_module(const w64_mod *m, module_load *load) {
    uint32_t *nt = AT(m, *AT(m, 0x3c, uint32_t), uint32_t), imp = nt[(24 + 112 + 8) / 4], tls = nt[(24 + 112 + 72) / 4], dly = nt[(24 + 112 + 104) / 4], miss = 0, n = 0;
    if (nt[0] != 0x4550) { fprintf(stderr, "w64: %s is not mapped at %#llx\n", m->name, m->base); return 1; }
    *(uint64_t *)m->slot = (uint64_t)g_key * 8;
    if (!g_calls && getenv("W64_CALLS") && !A64_BUILD) { int fd = open(getenv("W64_CALLS"), O_RDWR | O_CREAT | O_TRUNC, 0644); ftruncate(fd, 256 << 20); g_calls = mmap(0, 256 << 20, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0); }
    for (uint32_t *d = AT(m, imp, uint32_t); imp && d[3]; d += 5) {
        const char *dll = AT(m, d[3], char); uint64_t *t = AT(m, d[0] ? d[0] : d[4], uint64_t), *iat = AT(m, d[4], uint64_t);
        const w64_mod *from;
        dll = import_name(dll);
        if (!import_module(dll, &from)) return 1;
        int bound_native = 0;
        for (; *t; t++, iat++, n++) {
            char ord[16]; const char *fn = ord; if (*t >> 63) snprintf(ord, 16, "#%d", (int)(*t & 0xffff)); else fn = AT(m, (uint32_t)*t + 2, char);
            void *f = from ? w64_export(from, fn) : find_native(dll, fn);
            trust_lookup(dll, "import", fn, from ? "guest" : "host", f);
            if (!from && f) bound_native = 1;
            if (plan && !f && (from || !strncasecmp(dll, "steam", 5))) {
                fprintf(stderr, "w64: %s needs missing %s!%s\n", m->name, dll, fn);
                return 1;
            }
            for (int i = 0; !plan && !f && !from && fn[0] != '#' && i < g_nmods; i++) if (!strncasecmp(g_mods[i]->name, "vcruntime", 9)) f = w64_export(g_mods[i], fn);   /* by name only: SHLWAPI #12 bound to vcruntime's 12th export */
            if (!plan && !f && !from && !strcmp(fn, "__CxxFrameHandler")) for (int i = 0; !f && i < g_nmods; i++) f = w64_export(g_mods[i], "__CxxFrameHandler3");
            if (!f) { f = missing_import(m, dll, fn); miss++; }
            /* never wrap a placeholder: exception dispatch recognises some (__C_specific_handler) by their address */
            if (f && g_calls && !from && !((uint8_t *)f >= (uint8_t *)w64_missing_tab && (uint8_t *)f < (uint8_t *)w64_missing_tab + 16 * 4096) && w64_in_text(f)) { char *w; asprintf(&w, "%s!%s", dll, fn); f = traced(w, f); } static int rg = -1; if (rg < 0) rg = getenv("W64_REGS") != 0; if (f && rg && !strstr(fn, "Rtl") && !strstr(fn, "RaiseEx") && !strstr(fn, "jmp") && !strstr(fn, "@") && !strstr(fn, "Frame") && !strstr(fn, "_C_spec") && strncasecmp(dll, "vcruntime", 9) && strncasecmp(dll, "msvcp", 5) && (w64_mod_at((uint64_t)f) == 0) && *(uint8_t *)f != 0) { if (!strstr(fn, "_iob") && !strstr(fn, "_acmdln") && !strstr(fn, "_environ")) f = checked(strdup(fn), f); }
            *iat = (uint64_t)f;
        }
        /* A direct import loads its provider before the first callback.
           Use a stable registry name, never a pointer into the guest IAT.
           Do not turn a missing stub or a delay import into a loaded DLL. */
        if (bound_native) {
            const char *name = native_library(dll);
            if (name) nat_handle(name);
        }
    }
    /* Delay-load descriptor: attributes, DLL name, module handle, IAT, name table, bound, unload, time stamp. */
    /* The old descriptor form (attributes bit 0 clear, still written by GNU ld) holds addresses, not offsets: each one
       is made an offset from the image's preferred base, and so are the name-table entries. */
    uint64_t pref = *(uint64_t *)((uint8_t *)nt + 24 + 24);
    #define DLY_RVA(v) ((uint32_t)((v) >= pref ? (v) - pref : (v) >= (uint64_t)m->base ? (v) - (uint64_t)m->base : (v)))
    for (uint32_t *d = AT(m, dly, uint32_t); dly && d[1]; d += 8) {
        int va = !(d[0] & 1);
        const char *dll = AT(m, va ? DLY_RVA(d[1]) : d[1], char); uint64_t *t = AT(m, va ? DLY_RVA(d[4]) : d[4], uint64_t), *iat = AT(m, va ? DLY_RVA(d[3]) : d[3], uint64_t);
        const w64_mod *from;
        dll = import_name(dll);
        int index = app_index(dll), delayed = delay_helper(m, d, index);
        if (delayed) {
            /* Validate the selected image's exports without attaching it. */
            from = app_mods[index];
            fprintf(stderr, "w64: %s defers %s until first use\n", m->name, dll);
        } else if (!import_module(dll, &from)) return 1;
        for (; *t; t++, iat++, n++) {
            char ord[16]; const char *fn = ord; if (*t >> 63) snprintf(ord, 16, "#%d", (int)(*t & 0xffff)); else fn = AT(m, (va ? DLY_RVA(*t) : (uint32_t)*t) + 2, char);
            void *f = from ? w64_export(from, fn) : find_native(dll, fn);
            trust_lookup(dll, "delay-import", fn, from ? "guest" : "host", f);
            if (plan && !f && (from || !strncasecmp(dll, "steam", 5))) {
                fprintf(stderr, "w64: %s needs missing %s!%s\n", m->name, dll, fn);
                return 1;
            }
            if (delayed) continue;
            if (!f) { f = missing_import(m, dll, fn); miss++; }
            *iat = (uint64_t)f;
        }
    }
    load->imports = n;
    load->missing = miss;
    uint64_t *td = tls ? AT(m, tls, uint64_t) : 0;
    if (td) pthread_mutex_lock(&g_tlsm);
    if (td && g_tls_count < W64_MAXMODS) {
        extern const w64_mod *w64_main; uint32_t i = m == w64_main ? 0 : g_tls_count++; g_tls[i].start = (void *)td[0]; g_tls[i].len = td[1] - td[0]; g_tls[i].zero = (uint32_t)td[4];
        *(uint32_t *)td[2] = i;
        for (int k = 0; k < g_ntarr; k++) tls_fill(g_tarr[k], i);   /* threads made before this module loaded, the current one included */
        pthread_mutex_unlock(&g_tlsm);
    } else if (td) { pthread_mutex_unlock(&g_tlsm); fprintf(stderr, "w64: more than %d modules with thread storage; this one gets none\n", W64_MAXMODS); }
    return 0;
}
/* A Windows DLL that exports V8's flag and public setter can select Ignition before its
   clients initialize the engine. Let V8 parse its own options. Never write the flag or
   change the executable memory checks if the engine cannot run in this mode. */
static void w64_v8_jitless(const w64_mod *m) {
    const unsigned char *flag = w64_export(m, "?FLAG_jitless@internal@v8@@3_NA");
    if (!flag || (uintptr_t)flag - m->base >= m->size || *flag) return;
    void *set = w64_export(m, "?SetFlagsFromString@V8@v8@@SAXPEBD_K@Z");
    if (!set || (uintptr_t)set - m->base >= m->size) return;
    static const char option[] = "--jitless";
    A64_ONCE(set, option, sizeof option - 1, 0);
    fprintf(stderr, "w64: %s V8 --jitless %s\n", m->name, *flag ? "enabled" : "unavailable");
}

/* Keep a small history on the attaching thread. A DLL can show a dialog and
   never return, so report before displaying it as well as on return. */
enum { TRACE_APIS = 128, TRACE_LAST = 12, TRACE_DETAILS = 48 };
typedef struct {
    const char *name;
    unsigned calls, zeros, invalid, changes;
    uint32_t min_capacity, max_length, full;
    int module_path;
} attach_api;
typedef struct {
    const char *name, *value;
    uint32_t before, after;
} attach_recent;
typedef struct {
    const char *dll;
    unsigned calls, used, overflow, details;
    unsigned detail_limit, entered;
    attach_api api[TRACE_APIS];
    attach_recent last[TRACE_LAST];
} attach_trace;
static __thread attach_trace *tracing;
uint32_t *w64_attach_error(void) {
    return tracing ? (uint32_t *)(w64_teb() + 0x68) : NULL;
}

void w64_attach_call(const char *name, uint64_t result, uint32_t before, uint32_t after,
                     uint32_t second, uint32_t third, uint32_t fourth) {
    attach_trace *t = tracing;
    if (!t) return;
    if (!name) name = "?";
    const char *value = !result ? "zero" : result == UINT64_MAX ? "all-ones" : "other";
    t->last[t->calls++ % TRACE_LAST] = (attach_recent){name, value, before, after};
    unsigned i = 0;
    while (i < t->used && t->api[i].name != name && strcmp(t->api[i].name, name)) i++;
    if (i == TRACE_APIS) t->overflow++;
    else {
        attach_api *a = &t->api[i];
        if (i == t->used) {
            a->name = name;
            a->min_capacity = UINT32_MAX;
            if (!strcmp(name, "w_KERNEL32_GetModuleFileNameW") || !strcmp(name, "w_KERNEL32_GetModuleFileNameA"))
                a->module_path = 3;
            if (!strcmp(name, "w_KERNEL32_K32GetModuleFileNameExW") || !strcmp(name, "w_KERNEL32_K32GetModuleFileNameExA"))
                a->module_path = 4;
            t->used++;
        }
        if (a->module_path) {
            uint32_t capacity = a->module_path == 4 ? fourth : third;
            if (capacity < a->min_capacity) a->min_capacity = capacity;
            if (result > a->max_length) a->max_length = (uint32_t)result;
            /* Includes a name that fits exactly, with just its terminator to spare. */
            if (!capacity || result >= capacity - 1) a->full++;
        }
        a->calls++;
        a->zeros += result == 0;
        a->invalid += result == UINT64_MAX;
        a->changes += before != after;
    }
    /* Only decode scalar flags and byte counts. Never dereference a guest argument. */
    int open = !strcmp(name, "w_KERNEL32_CreateFileW") || !strcmp(name, "w_KERNEL32_CreateFileA");
    int read = !strcmp(name, "w_KERNEL32_ReadFile");
    int dir = !strcmp(name, "w_KERNEL32_CreateDirectoryW") || !strcmp(name, "w_KERNEL32_CreateDirectoryA");
    if ((open || read || dir || before != after) && t->details++ < TRACE_DETAILS) {
        char args[64] = "";
        if (open) snprintf(args, sizeof args, " access=%#x share=%#x", second, third);
        if (read) snprintf(args, sizeof args, " requested=%u", third);
        fprintf(stderr, "w64: attach %s #%u %s%s result=%s last-error=%u->%u\n",
                t->dll, t->calls, name, args, value, before, after);
    }
}
static const char *attaching_name, *attaching_phase;
#if W64_LIFTED
#include "attach_detail.h"
#endif
static void attach_summary(const char *event) {
    attach_trace *t = tracing;
    if (!t) return;
    if (t->detail_limit)
        fprintf(stderr, "w64: detail %s %s entered=%u omitted=%u\n", t->dll, event, t->entered,
                t->entered > t->detail_limit ? t->entered - t->detail_limit : 0);
    fprintf(stderr, "w64: attach %s %s calls=%u ungrouped=%u omitted-details=%u\n",
            t->dll, event, t->calls, t->overflow, t->details > TRACE_DETAILS ? t->details - TRACE_DETAILS : 0);
    for (unsigned i = 0; i < t->used; i++) {
        const attach_api *a = &t->api[i];
        fprintf(stderr, "w64: attach %s %s calls=%u rax-zero=%u rax-all-ones=%u last-error-changes=%u\n",
                t->dll, a->name, a->calls, a->zeros, a->invalid, a->changes);
        if (a->module_path)
            fprintf(stderr, "w64: attach %s %s min-capacity=%u max-length=%u full=%u\n",
                    t->dll, a->name, a->min_capacity, a->max_length, a->full);
    }
    for (unsigned i = t->calls > TRACE_LAST ? t->calls - TRACE_LAST : 0; i < t->calls; i++) {
        const attach_recent *r = &t->last[i % TRACE_LAST];
        fprintf(stderr, "w64: attach %s recent #%u %s rax=%s last-error=%u->%u\n",
                t->dll, i + 1, r->name, r->value, r->before, r->after);
    }
}

/* The loader lock serializes process attach. Only the owning thread reads
   the description. A nested LoadLibrary restores its caller's phase. */
static _Atomic uintptr_t attaching_teb;
void w64_log_attach_event(const char *event) {
    if (tracing && !strcmp(event, "MessageBox")) attach_summary(event);
    uintptr_t owner = atomic_load_explicit(&attaching_teb, memory_order_relaxed);
    if (owner && owner == (uintptr_t)pthread_getspecific(g_key))
        fprintf(stderr, "w64: %s during process attach of %s (%s)\n", event, attaching_name, attaching_phase);
}
static int attach_module(const w64_mod *m, const module_load *load) {
    uint32_t *nt = AT(m, *AT(m, 0x3c, uint32_t), uint32_t), tls = nt[(24 + 112 + 72) / 4];
    uint64_t *td = tls ? AT(m, tls, uint64_t) : 0;
    uint64_t *cb = td ? (uint64_t *)td[3] : NULL;
    int dll = (nt[22 / 4] >> 16) & 0x2000, ok = 1;
    const char *target = getenv("W64_ATTACH_LOG");
    attach_trace *previous = tracing;
    tracing = target && *target && !strcasecmp(target, m->name) ? calloc(1, sizeof *tracing) : NULL;
    if (tracing) tracing->dll = m->name;
#if W64_LIFTED
    if (tracing) tracing->detail_limit = attach_detail_limit();
#endif
    int log = w64_log_modules() || tracing || attaching_name;
    const char *outer = attaching_name, *phase = attaching_phase;
    if (log) {
        attaching_name = m->name;
        if (!outer) atomic_store(&attaching_teb, (uintptr_t)w64_teb());
        attaching_phase = "TLS";
        if (cb && *cb) w64_log_attach_event("enter");
    }
    for (; cb && *cb; cb++) A64_ONCE(*cb, m->base, 1, 0);
    if (dll && m->entry) {
        if (log) { attaching_phase = "DllMain"; w64_log_attach_event("enter"); }
        ok = (int)A64_ONCE(m->base + m->entry, m->base, 1, 0);
    }
    if (log) {
        attaching_name = outer;
        attaching_phase = phase;
        if (!outer) atomic_store(&attaching_teb, 0);
    }
    if (tracing) {
        attach_summary(ok ? "returned" : "failed");
        free(tracing);
    }
    tracing = previous;
    fprintf(stderr, "w64: %s at %#llx, %u imports (%u missing), DllMain %s\n", m->name, m->base, load->imports, load->missing, ok ? "ok" : "FAILED");
    if (ok) {
        if (dll) w64_v8_jitless(m);
        attached[nattached] = m;
        nattached++;
    }
    return !ok;
}
static void w64_thread_notify(uint32_t reason) {
    /* A callback can load another DLL. Only notify the ones already attached at thread entry or exit. */
    int locked = 0;
    for (int k = 0, count = nattached; k < count; k++) {
        const w64_mod *m = attached[k];
        uint32_t *nt = AT(m, *AT(m, 0x3c, uint32_t), uint32_t), tls = nt[(24 + 112 + 72) / 4];
        uint64_t *td = tls ? AT(m, tls, uint64_t) : 0;
        uint64_t *cb = td ? (uint64_t *)td[3] : NULL;
        int entry = ((nt[22 / 4] >> 16) & 0x2000) && m->entry;
        /* A thread without callbacks need not wait for another thread's DLL initialization. */
        if (!entry && !(cb && *cb)) continue;
        if (!locked) { loader_enter(); locked = 1; }
        for (; cb && *cb; cb++) A64_ONCE(*cb, m->base, reason, 0);
        if (entry) A64_ONCE(m->base + m->entry, m->base, reason, 0);
    }
    if (locked) loader_leave();
}
/* An HMODULE is the base of an image. Programs such as Godot read its headers
   directly. Keep native names in the registry, outside the guest-visible DOS
   header. No executable pages are needed for a registered Windows function. */
#include "image_exports.h"
#if W64_LIFTED
/* Level 2 logs the first direct access to each system image. Only use
   dedicated mappings, never change permissions on a page of the heap.
   Images live for the whole process. Publish the complete line before
   returning the handle so the fault handler needs no locks or formatting. */
static struct {
    uint8_t *base;
    char line[384];
    size_t length, size;
    _Atomic int reported;
} watched_images[256];
static _Atomic unsigned nwatched;
#define ATTACH_PREFIX "process attach thread, "
int w64_image_access(uintptr_t address, uintptr_t teb) {
    unsigned count = atomic_load_explicit(&nwatched, memory_order_acquire);
    for (unsigned i = 0; i < count; i++) {
        typeof(watched_images[0]) *w = &watched_images[i];
        if (address - (uintptr_t)w->base >= w->size) continue;
        if (mprotect(w->base, w->size, PROT_READ | PROT_WRITE)) return 0;
        if (!atomic_exchange_explicit(&w->reported, 1, memory_order_relaxed)) {
            size_t skip = teb && teb == atomic_load_explicit(&attaching_teb, memory_order_relaxed)
                          ? 0 : sizeof ATTACH_PREFIX - 1;
            write(2, w->line + skip, w->length - skip);
        }
        return 1;
    }
    return 0;
}
static void watch_image(uint8_t *m, size_t size, const char *name) {
    unsigned i = atomic_load_explicit(&nwatched, memory_order_relaxed);
    if (i == 256 || mprotect(m, size, PROT_NONE)) return;
    typeof(watched_images[0]) *w = &watched_images[i];
    w->base = m;
    w->size = size;
    snprintf(w->line, sizeof w->line, ATTACH_PREFIX "w64: first access to system image %.255s\n", name);
    w->length = strlen(w->line);
    atomic_store_explicit(&nwatched, i + 1, memory_order_release);
}
#endif
static void *nat_handle(const char *name) {
    pthread_mutex_lock(&native_lock); void *r = 0;
    for (int i = 0; i < native_count; i++) if (!strcasecmp(native_images[i].name, name)) { r = native_images[i].img; break; }
    if (!r && native_count < 256) {
        uint8_t *m = NULL;
        system_image image = {.name = name, .size = 4096};
#if W64_LIFTED
        image_names(&image);
        const char *level = getenv("W64_MODULE_LOG");
        int watch = (level && !strcmp(level, "2")) || (!strcasecmp(name, "wintrust.dll") && w64_wintrust_log());
        /* Keep heap allocations outside the pages occupied by an image. */
        m = mmap(NULL, image.size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (m != MAP_FAILED) {
#else
        if (m || posix_memalign((void **)&m, 4096, image.size) == 0) {
#endif
            image.img = m;
            memset(m, 0, image.size); memcpy(m, "MZ", 2); *(uint32_t *)(m + 0x3c) = 0x40;
            uint8_t *nh = m + 0x40; memcpy(nh, "PE\0\0", 4); *(uint16_t *)(nh + 4) = 0x8664; *(uint16_t *)(nh + 20) = 0xf0; *(uint16_t *)(nh + 22) = 0x2022;
            uint8_t *oh = nh + 24; *(uint16_t *)oh = 0x20b; *(uint64_t *)(oh + 24) = (uint64_t)m; *(uint32_t *)(oh + 32) = 0x1000; *(uint32_t *)(oh + 36) = 0x200;
            *(uint32_t *)(oh + 56) = image.size; *(uint32_t *)(oh + 60) = 0x200; *(uint32_t *)(oh + 108) = 16;
            *(uint32_t *)(oh + 112) = 0x240; *(uint32_t *)(oh + 116) = 40;     /* exports: none (a zeroed directory) */
            *(uint32_t *)(oh + 120) = 0x200; *(uint32_t *)(oh + 124) = 20;     /* imports: the all-zero descriptor that ends the list */
#if W64_LIFTED
            image_directory(&image);
            if (watch) watch_image(m, image.size, name);
#endif
            native_images[native_count++] = image; r = m;
#if W64_LIFTED
            atomic_store_explicit(&published_images, native_count, memory_order_release);
#endif
            if (!strcasecmp(name, "wintrust.dll") && w64_wintrust_log())
                fprintf(stderr, "w64: wintrust registered host image bytes=%u exports=%u\n", image.size, image.count);
            if (plan) fprintf(stderr, "w64: provider %s host handle\n", name);
        } else free(image.functions);
    }
    pthread_mutex_unlock(&native_lock);
    if (!r) *(uint32_t *)(w64_teb() + 0x68) = 8;
    return r;
}
/* These three Windows libraries are present before the program's entry point.
   They share implementations in find_native, but each has its own HMODULE. */
static void system_modules(void) {
    static const char *const names[] = {"ntdll.dll", "KERNEL32.dll", "KERNELBASE.dll"};
    for (int i = 0; i < 3; i++) if (app_index(names[i]) == -1) nat_handle(names[i]);
}
/* The initial modules, direct imports and handles the program has opened. */
uint32_t w64_native_modules(uint64_t *out, uint32_t slots) {
    pthread_mutex_lock(&native_lock);
    uint32_t n = native_count;
    for (uint32_t i = 0; i < n && i < slots; i++) out[i] = (uintptr_t)native_images[i].img;
    pthread_mutex_unlock(&native_lock);
    return n;
}
/* Include the program during dependency startup, even before it registers.
   Do not take the loader lock here. A callback may be waiting on the caller. */
uint32_t w64_process_modules(uint64_t *out, uint32_t slots, uint32_t *host) {
    extern const w64_mod *w64_main;
    pthread_mutex_lock(&native_lock);
    uint32_t count = 0;
    if (w64_main) {
        if (slots) out[0] = w64_main->base;
        count++;
    }
    int j = 0;
    for (int i = 0; i <= g_nmods; i++) {
        int limit = i == g_nmods ? native_count : native_before[i];
        for (; j < limit; j++, count++)
            if (count < slots) out[count] = (uintptr_t)native_images[j].img;
        if (i < g_nmods && g_mods[i] != w64_main) {
            if (count < slots) out[count] = g_mods[i]->base;
            count++;
        }
    }
    *host = native_count;
    pthread_mutex_unlock(&native_lock);
    return count;
}
const char *w64_native_image(uint64_t base) {
    const char *name = NULL;
    pthread_mutex_lock(&native_lock);
    for (int i = 0; i < native_count; i++) if ((uintptr_t)native_images[i].img == base) { name = native_images[i].name; break; }
    pthread_mutex_unlock(&native_lock);
    return name;
}
uint32_t w64_native_size(uint64_t base) {
    uint32_t size = 0;
    pthread_mutex_lock(&native_lock);
    for (int i = 0; i < native_count; i++) if ((uintptr_t)native_images[i].img == base) { size = native_images[i].size; break; }
    pthread_mutex_unlock(&native_lock);
    return size;
}
static void *w64_module_(const char *name, int load);
/* a library DAISY left out because it links Chromium (daisy64.py: CEF makes its code while it runs) opens as an empty
   module whose every function answers 0: a program that requires the file to open (OBS 32 checks its core plug-ins by
   name) starts, and the plug-in's start function answering 0 reads as "declined to start", as on a PC without it */
__attribute__((weak)) const char *const app_standins[] = {0};   /* the build's list (mods.c) replaces it */
static const char *standin(const char *b) { for (int i = 0; app_standins[i]; i++) if (!strcasecmp(app_standins[i], b)) return app_standins[i]; return 0; }
static WINAPI64 uint64_t standin_zero(void) { return 0; }
static void *module_handle(const char *name, int load) {
    if (bridged_mono(name)) return nat_handle("mono_bridge.dll");
    void *h = w64_module_(name, load);
    if (!h) {
        if (!load || plan) *(uint32_t *)(w64_teb() + 0x68) = load && plan_index(name) >= 0 ? 1114 : 126;
        if (w64_log_modules()) fprintf(stderr, "w64: %s failed for %s\n", load ? "LoadLibrary" : "GetModuleHandle", name);
        return NULL;
    }
    if (plan && plan_index(name) >= 0) return h;
    for (int i = 0; i < g_nmods; i++) if ((void *)g_mods[i]->base == h) return h;
    return nat_handle(h);
}
void *w64_module(const char *name) { return module_handle(name, 1); }
/* GetModuleHandle can see a registered dependency during process attach,
   but must never start a guest DLL just because its image was translated. */
void *w64_module_handle(const char *name) {
    extern const w64_mod *w64_main;
    if (!name) return w64_main ? (void *)w64_main->base : NULL;
    loader_enter();
    void *h = module_handle(name, 0);
    loader_leave();
    return h;
}
static void *w64_module_(const char *name, int load) {
    if (plan) {
        int i = plan_index(name);
        if (i == -2) return NULL;
        if (i >= 0) {
            const w64_mod *m = load ? load_index(i) : w64_mod_at(app_mods[i]->base);
            return m ? (void *)m->base : NULL;
        }
    }
    const char *asked = name;
    for (const char *q = name; *q; q++) if (*q == '\\' || *q == '/') name = q + 1; char b[256]; snprintf(b, sizeof b, "%s%s", name, strchr(name, '.') ? "" : ".dll"); if (b[0] && b[strlen(b) - 1] == '.') b[strlen(b) - 1] = 0;
    if (plan && plan_index(b) != -1) {
        if (!system_copy(asked, b)) return NULL;
        unsigned long size;
        const w64_native *own = (void *)getsectiondata((void *)&_mh_execute_header, "__DATA", "w64nat", &size);
        for (unsigned long i = 0; i < size / sizeof *own; i++) if (!strcasecmp(own[i].dll, b)) return (void *)own[i].dll;
        return NULL;
    }
    { const char *q = standin(b); if (q) return (void *)q; }
    static char *missd[64]; static int missn; for (int i = 0; i < missn && i < 64; i++) if (missd[i] && !strcasecmp(missd[i], b)) return 0; /* programs ask for the same absent library thousands of times */
    for (int i = 0; i < g_nmods; i++) if (!strcasecmp(g_mods[i]->name, b)) return (void *)g_mods[i]->base;
    int index = app_index(b);
    if (index >= 0) {
        if (!load) return NULL;
        const w64_mod *d = load_index(index);
        return d ? (void *)d->base : NULL;
    }
    void *native = native_library(b);
    if (native) return native;
    if (missn < 64) { char *q = strdup(b); __atomic_store_n(&missd[missn], q, __ATOMIC_RELEASE); missn++; }
    if (getenv("W64_STRICT") || getenv("W64_SOFT")) fprintf(stderr, "w64: no DLL %s\n", b);
    return 0;
}
static void *native_library(const char *b) {
    unsigned long n; const w64_native *r = (void *)getsectiondata((void *)&_mh_execute_header, "__DATA", "w64nat", &n);
    for (unsigned long i = 0; i < n / sizeof *r; i++) if (!strcasecmp(r[i].dll, b)) return (void *)r[i].dll;
    if (!strcasecmp(b, "combase.dll")) return (void *)"combase.dll";   /* C++/WinRT opens it by name for RoGetActivationFactory (see find_native) */
    /* RichEdit: its window classes (RichEdit20W, RICHEDIT50W) are DAISY's own controls, registered with the others; a
       program, and .NET's RichTextBox, loads the DLL by name first and stops if that fails */
    if (!strcasecmp(b, "msftedit.dll") || !strcasecmp(b, "riched20.dll") || !strcasecmp(b, "riched32.dll")) return (void *)"user32.dll";
    if (!strcasecmp(b, "security.dll")) return (void *)"secur32.dll"; if (!strcasecmp(b, "shfolder.dll")) return (void *)"shell32.dll";
    if (!strncasecmp(b, "api-ms-win-crt", 14) || !strcasecmp(b, "ucrtbase.dll")) return (void *)"msvcrt.dll";
    if (!strcasecmp(b, "ntdll.dll")) return (void *)"ntdll.dll";
    if (!strcasecmp(b, "kernelbase.dll")) return (void *)"KERNELBASE.dll";
    if (!strncasecmp(b, "api-ms-win-core", 15)) return (void *)"KERNEL32.dll";
    return 0;
}
static void *no_proc(void) {
    *(uint32_t *)(w64_teb() + 0x68) = 127;   /* ERROR_PROC_NOT_FOUND */
    return NULL;
}
void *w64_proc(void *h, const char *fn) {
    /* no address in the first 64 KB is a library's: Epic's online services ask 0xe08 for a function and expect none */
    if (h && (uint64_t)h < 65536) { *(uint32_t *)(w64_teb() + 0x68) = 126; return 0; }
    if (plan && h && (uintptr_t)fn < 65536) {
        char ordinal[16];
        snprintf(ordinal, sizeof ordinal, "#%u", (unsigned)(uintptr_t)fn);
        return w64_proc(h, ordinal);
    }
    char ob[16]; if (!h) return 0; if ((uint64_t)fn < 0x10000) { for (int i = 0; i < g_nmods; i++) if ((void *)g_mods[i]->base == h) { const w64_mod *m = g_mods[i]; uint32_t *nt = AT(m, *AT(m, 0x3c, uint32_t), uint32_t), *d = AT(m, nt[(24 + 112) / 4], uint32_t); uint32_t k = (uint32_t)(uint64_t)fn - d[4]; if (!nt[(24 + 112) / 4] || k >= d[5]) return 0; uint32_t r = AT(m, d[7], uint32_t)[k]; return r ? AT(m, r, void) : 0; } snprintf(ob, 16, "#%d", (int)(uint64_t)fn); fn = ob; }
    for (int i = 0; i < g_nmods; i++) if ((void *)g_mods[i]->base == h) {
        void *f = w64_export(g_mods[i], fn);
        trust_lookup(g_mods[i]->name, "GetProcAddress", fn, "guest", f);
        if (!f && plan) fprintf(stderr, "w64: missing %s!%s\n", w64_planned_path(g_mods[i]), fn);
        return f ? f : no_proc();
    }
    const char *dll = w64_native_image((uintptr_t)h);
    if (!dll) { *(uint32_t *)(w64_teb() + 0x68) = 126; return NULL; }
    /* kernel32.dll itself does not export the WaitOnAddress family (it lives in KernelBase / api-ms-win-core-synch):
       VLC asks kernel32 for it, and when it is found skips setting up its condition-variable calls, then calls one
       through a null pointer. A program's import of it from the api set still binds. */
    if (!strncasecmp(dll, "kernel32", 8) && (!strcmp(fn, "WaitOnAddress") || !strcmp(fn, "WakeByAddressAll") || !strcmp(fn, "WakeByAddressSingle"))) return no_proc();
    if (standin(dll)) return (void *)standin_zero;
    { extern int w64_plugin_mode; if (!w64_plugin_mode && !strcmp(fn, "wine_get_version")) return no_proc(); }   /* natives.c */
    void *f = find_native(dll, fn);
    trust_lookup(dll, "GetProcAddress", fn, "host", f);
    if (!f && getenv("W64_SOFT")) fprintf(stderr, "w64: GetProcAddress failed for %s!%s\n", dll, fn);
    return f ? f : no_proc();
}
const w64_mod *w64_mod_nth(int i) { return i >= 0 && i < g_nmods ? g_mods[i] : 0; }
const w64_mod *w64_mod_at(uint64_t a) { for (int i = 0; i < g_nmods; i++) if (a - g_mods[i]->base < g_mods[i]->size) return g_mods[i]; return 0; }
/* the same lookup for a fault report: every pointer is checked readable first (a pipe write fails instead of faulting) */
static int mod_readable(const void *p, size_t n) { int f[2]; if (pipe(f)) return 0; int ok = write(f[1], p, n) == (ssize_t)n; close(f[0]); close(f[1]); return ok; }
const w64_mod *w64_mod_at_safe(uint64_t a) {
    if (g_nmods <= 0 || g_nmods > 4096 || !mod_readable(&g_mods[0], sizeof g_mods[0] * (size_t)g_nmods)) return 0;
    for (int i = 0; i < g_nmods; i++) if (mod_readable(g_mods[i], sizeof *g_mods[i]) && a - g_mods[i]->base < g_mods[i]->size) return g_mods[i];
    return 0; }
int w64_argc; char **w64_argv; const w64_mod *w64_main;
/* what a library may ask about the program while it loads */
void w64_prepare(const w64_mod *m, int argc, char **argv) {
    if (w64_main) return;
    w64_argc = argc; w64_argv = argv; w64_main = m;
    system_modules();
    static char a0[300]; const char *w64_exedir(void), *w64_mod_realcase(const char *); snprintf(a0, sizeof a0, "%s\\%s", w64_exedir(), w64_mod_realcase(m->name));   /* the name as it is on disk: programs build paths from argv[0] (Unity its <exe>_Data folder) */ if (argc > 0) argv[0] = a0; *(uint64_t *)(w64_peb + 0x10) = m->base; if (getenv("W64_ROOT") && chdir(getenv("W64_ROOT"))) perror("W64_ROOT"); if (getenv("W64_SUB") && *getenv("W64_SUB") && chdir(getenv("W64_SUB"))) perror("W64_SUB"); }
int w64_run(const w64_mod *m, int argc, char **argv) { w64_prepare(m, argc, argv); if (w64_load(m)) return 1; return ((WINAPI64 int (*)(void))A64_FN((void *)(m->base + m->entry)))(); }
/* A raw guest address is valid in an import slot. An internal C call needs its ARM thunk. */
static void *runtime_proc(const char *dll, const char *fn) {
    dll = import_name(dll);
    int i = plan_index(dll);
    if (i == -1) return find_native(dll, fn);
    const w64_mod *m = load_index(i);
    void *f = m ? w64_export(m, fn) : NULL;
    return f && w64_mod_at((uint64_t)f) ? A64_FN(f) : f;
}
void *w64_find_native(const char *dll, const char *fn) { return runtime_proc(dll, fn); }   /* 0 when there is none (wglGetProcAddress) */
void *w64_proc_or_missing(const char *dll, const char *name) { void *f = runtime_proc(dll, name); if (f) return f; char *w; asprintf(&w, "%s!%s", dll, name); return missing_stub(w); }
void *w64_native_fn(const char *dll, const char *name) { return runtime_proc(dll, name); }

/* Keep the weak fallback after all uses. The generated array can have more than one element. */
__attribute__((weak)) const w64_mod *const app_mods[] = {0};
