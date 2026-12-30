/* Small mapped PE images, with native callbacks in place of the translated entry points. */
#include "w64.h"
#include "providers.h"
#include <assert.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

void *w64_module(const char *);
void *w64_proc(void *, const char *);
uint8_t w64_missing_tab[16];
W64(KERNEL32, Example, int, void) { return 7; }
W64(SHLWAPI, value, int, void) { return 42; }
int w64_plugin_mode;
void w64_seh_init(void) {}
void w64_seh_thread(void) {}
void w64_k32_thread_end(void) {}
void w64_image_modes(const w64_mod *image) { assert(image && image->base && image->size); }
void a64_thread_done(void) {}
const char *w64_exedir(void) { return "C:\\Game"; }
const char *w64_mod_realcase(const char *s) { return s; }
int w64_fullpath(const char *s, char *out, int n) { return snprintf(out, n, "%s", s); }
const char *w64_ws_ord(int i) { return NULL; }
const char *w64_ole_ord(int i) { return NULL; }

enum { A, B, PLUGIN, BROKEN, EXE, COUNT };
static _Alignas(8) unsigned char images[COUNT][sizeof(w64_mod) + 16];
const w64_mod *const app_mods[] = {
    (void *)images[A], (void *)images[B], (void *)images[PLUGIN], (void *)images[BROKEN], (void *)images[EXE], NULL
};
static const char *const paths[] = {"a.dll", "b.dll", "plugin.dll", "broken.dll", "game.exe", NULL};
static const char *const absent[] = {"absent.dll", NULL};
static const unsigned char proxy[COUNT];
static const w64_providers providers = {paths, absent, proxy};
static _Alignas(8) unsigned char mem[COUNT][2048];
static uint64_t slots[COUNT];
static uint32_t indices[COUNT];
static int callbacks[COUNT], calls[COUNT], notifications[COUNT], deferred;
enum { NT = 64, DIR = NT + 24 + 112, IAT = 0x380, VALUE = 0x400, ENTRY = 0x500 };

/* Crash reporters walk TEB.Self -> PEB.LoaderLock -> OwningThread directly. */
static uint8_t *shared_lock;
static uint64_t main_tid;
uint32_t w64_native_modules(uint64_t *, uint32_t);
static void check_system_modules(void) {
    uint64_t initial[3];
    assert(w64_native_modules(initial, 3) == 3);
    const char *names[] = {"ntdll", "kernel32", "KernelBase"};
    for (int i = 0; i < 3; i++) {
        void *h = w64_module_handle(names[i]);
        assert(h && h == w64_module(names[i]));
        const uint8_t *image = h;
        assert(!memcmp(image, "MZ", 2));
        const uint8_t *nt = image + *(const uint32_t *)(image + 0x3c);
        assert(!memcmp(nt, "PE\0\0", 4) && *(const uint16_t *)(nt + 24) == 0x20b);
        assert(*(const uint64_t *)(nt + 24 + 24) == (uintptr_t)h);
        assert(*(const uint32_t *)(nt + 24 + 56) == 4096);
        assert((uintptr_t)h == initial[0] || (uintptr_t)h == initial[1] || (uintptr_t)h == initial[2]);
        for (int j = 0; j < i; j++) assert(h != w64_module_handle(names[j]));
    }
    assert(w64_native_modules(NULL, 0) == 3);
    uint64_t startup[4];
    uint32_t native;
    assert(w64_process_modules(startup, 4, &native) == 4 && native == 3);
    assert(startup[0] == (uintptr_t)mem[EXE] && !memcmp(startup + 1, initial, sizeof initial));
}
static void check_module_order(void) {
    uint64_t handles[9] = {0}, initial[3];
    uint32_t native;
    assert(w64_native_modules(initial, 3) == 3);
    void *late = w64_module("shlwapi.dll");
    assert(late && w64_process_modules(NULL, 0, &native) == 8 && native == 4);
    assert(w64_process_modules(handles, 9, &native) == 8 && native == 4);
    assert(handles[0] == (uintptr_t)mem[EXE] && !memcmp(handles + 1, initial, sizeof initial));
    for (int i = A; i <= PLUGIN; i++) {
        int found = 0;
        for (int j = 4; j < 7; j++) found += handles[j] == (uintptr_t)mem[i];
        assert(found == 1);
    }
    assert(handles[7] == (uintptr_t)late && !handles[8]);
    for (int n = 0; n < 8; n++) {
        uint64_t short_list[8] = {0};
        assert(w64_process_modules(short_list, n, &native) == 8 && native == 4);
        assert(!memcmp(short_list, handles, n * sizeof *handles) && !short_list[n]);
    }
}
static uint64_t lock_owner(void) {
    uint8_t *teb = *(uint8_t **)(w64_teb() + 0x30);
    uint8_t *peb = *(uint8_t **)(teb + 0x60);
    uint8_t *lock = *(uint8_t **)(peb + 0x110);
    assert(lock);
    if (!shared_lock) shared_lock = lock;
    assert(lock == shared_lock);
    return *(uint64_t *)(lock + 0x10);
}
static void check_lock(int owned) {
    assert(lock_owner() == (owned ? *(uint64_t *)(w64_teb() + 0x48) : 0));
    int depth = *(int *)(shared_lock + 0xc);
    assert(owned ? depth > 0 : depth == 0);
    assert(*(int *)(shared_lock + 8) == depth - 1);
}

static void check_cycle(void) {
    for (int i = A; i <= B; i++) {
        int other = i == A ? B : A;
        assert(*(void **)(mem[i] + IAT) == mem[other] + VALUE);
        assert(indices[i] && indices[i] != indices[other]);
        void **tls = *(void ***)(w64_teb() + 0x58);
        assert(*(int *)tls[indices[i]] == 41 + i);
        assert(w64_module_handle(paths[i]) == mem[i]);   /* already visible during TLS callbacks */
        void *h = w64_module(paths[i]);
        assert(h == mem[i] && w64_proc(h, "value") == mem[i] + VALUE);
    }
}
static void *worker(void *expected) {
    w64_thread_attach();
    uint64_t first;
    uint32_t native;
    assert(w64_process_modules(&first, 1, &native) >= 4 && first == (uintptr_t)mem[EXE]);
    w64_log_attach_event("worker");
    assert(!w64_attach_error());
    w64_attach_call("worker_only", 0, 0, 2, 0, 0, 0);
    assert(*(uint64_t *)(w64_teb() + 0x48) != main_tid);
    assert(lock_owner() == *(uint64_t *)expected);
    return NULL;
}
static void check_thread(int expected, uint64_t owner) {
    pthread_t thread;
    assert(!pthread_create(&thread, NULL, worker, &owner));
    assert(!pthread_join(thread, NULL));
    assert(lock_owner() == owner);
    assert(notifications[A] == expected && notifications[B] == expected);
}
static void tls_callback(void *base, unsigned reason, void *reserved) {
    check_lock(1);
    if (reason != 1) return;
    w64_log_attach_event("callback");
    w64_attach_call("in_tls", 1, 0, 0, 0, 0, 0);
    int i = base == mem[A] ? A : B;
    assert(!callbacks[i]++ && !calls[i]);
    check_cycle();
    if (!calls[A] && !calls[B]) check_thread(0, main_tid);
}
static int entry(void *base, unsigned reason, void *reserved) {
    check_lock(1);
    int i = 0;
    while (i < COUNT && base != mem[i]) i++;
    assert(i < COUNT);
    if (reason != 1) {
        notifications[i]++;
        return 1;
    }
    assert(!calls[i]++);
    if (i == PLUGIN) w64_attach_call("nested_only", 0, 0, 5, 0, 0, 0);
    if (i == PLUGIN && !deferred) assert(*(int *)(shared_lock + 0xc) > 1);
    if (i <= B) {
        assert(callbacks[i] == 1);
        check_cycle();
        int depth = *(int *)(shared_lock + 0xc);
        if (!deferred) assert(w64_module("plugin") == mem[PLUGIN]);
        if (w64_attach_error()) {
            assert(w64_attach_error() == (uint32_t *)(w64_teb() + 0x68));
            uint32_t saved = *w64_attach_error();
            w64_attach_call("w_KERNEL32_CreateFileW", UINT64_MAX, 0, 2, 0x80000000, 3, 0);
            for (int k = 0; k < 60; k++) w64_attach_call("w_KERNEL32_ReadFile", 1, 2, 2, 0, 512, 0);
            w64_attach_call("w_KERNEL32_GetModuleFileNameW", 31, 2, 2, 0, 32, 0);
            w64_attach_call("w_KERNEL32_K32GetModuleFileNameExA", 33, 2, 2, 0, 0, 40);
            w64_attach_call("w_KERNEL32_K32GetModuleFileNameExA", 16, 2, 122, 0, 0, 16);
            w64_log_attach_event("MessageBox");
            assert(*w64_attach_error() == saved);
        }
        w64_log_attach_event("returned from plugin");
        check_lock(1);
        assert(*(int *)(shared_lock + 0xc) == depth);
    }
    return i != BROKEN;
}
void *a64_cb(void *p) {
    for (int i = 0; i < COUNT; i++) if (p == mem[i] + ENTRY) return entry;
    return p;
}
int a64_has_block(uint64_t address) {
    return address == (uintptr_t)(mem[EXE] + ENTRY);
}
int a64_registered(uint64_t address) { return 0; }  /* no ARM64 thunks in this fixture */

uint64_t a64_once(void *p, uint64_t a, uint64_t b, uint64_t c) {
    if (p == mem[PLUGIN] + ENTRY + 16) {
        assert(calls[PLUGIN] == 1 && !mem[PLUGIN][VALUE]);   /* after DllMain and only once */
        assert(b == strlen("--jitless") && !strcmp((char *)a, "--jitless"));
        mem[PLUGIN][VALUE] = 1;
        return 0;
    }
    return (uint32_t)((int (*)(void *, uint32_t, void *))a64_cb(p))((void *)a, (uint32_t)b, (void *)c);
}
static void image(int i, const char *dependency, int delay) {
    unsigned char *b = mem[i];
    w64_mod *m = (void *)images[i];
    m->base = (uintptr_t)b;
    m->size = sizeof mem[i];
    m->slot = (uintptr_t)&slots[i];
    m->entry = i == EXE ? 0 : ENTRY;
    strcpy(m->name, paths[i]);
    *(uint32_t *)(b + 60) = NT;
    *(uint32_t *)(b + NT) = 0x4550;
    if (i != EXE) *(uint16_t *)(b + NT + 22) = 0x2000;
    if (dependency) {
        *(uint32_t *)(b + DIR + 8 * (delay ? 13 : 1)) = 0x200;
        uint32_t *d = (void *)(b + 0x200);
        if (delay) {
            d[0] = 1; d[1] = 0x280; d[3] = IAT; d[4] = 0x300;
        } else {
            d[0] = 0x300; d[3] = 0x280; d[4] = IAT;
        }
        strcpy((char *)b + 0x280, dependency);
        *(uint64_t *)(b + 0x300) = 0x320;
        strcpy((char *)b + 0x322, "value");
    }
    if (i == PLUGIN) {
        /* A V8 plug-in that offers the public flag setter, except in the delay case. */
        *(uint32_t *)(b + DIR) = 0x140;
        uint32_t *exp = (void *)(b + 0x140);
        exp[4] = 1; exp[5] = exp[6] = delay ? 1 : 2;
        exp[7] = 0x180; exp[8] = 0x188; exp[9] = 0x190;
        *(uint32_t *)(b + 0x180) = VALUE; *(uint32_t *)(b + 0x184) = ENTRY + 16;
        *(uint32_t *)(b + 0x188) = 0x600; *(uint32_t *)(b + 0x18c) = 0x640;
        *(uint16_t *)(b + 0x192) = 1;
        strcpy((char *)b + 0x600, "?FLAG_jitless@internal@v8@@3_NA");
        strcpy((char *)b + 0x640, "?SetFlagsFromString@V8@v8@@SAXPEBD_K@Z");
    }
    if (i > B) return;
    *(uint32_t *)(b + DIR) = 0x140;
    uint32_t *exp = (void *)(b + 0x140);
    exp[4] = exp[5] = exp[6] = 1;
    exp[7] = 0x180; exp[8] = 0x184; exp[9] = 0x188;
    *(uint32_t *)(b + 0x180) = VALUE;
    *(uint32_t *)(b + 0x184) = 0x322;
    *(int *)(b + VALUE) = 41 + i;
    *(uint32_t *)(b + DIR + 9 * 8) = 0x440;
    uint64_t *tls = (void *)(b + 0x440);
    tls[0] = (uintptr_t)(b + VALUE); tls[1] = tls[0] + sizeof(int);
    tls[2] = (uintptr_t)&indices[i]; tls[3] = (uintptr_t)(b + 0x480);
    *(uintptr_t *)(b + 0x480) = (uintptr_t)tls_callback;
}
int main(int argc, char **argv) {
    if (strstr(argv[1], "plan")) w64_use_providers(&providers);
    deferred = strstr(argv[1], "defer") != NULL;
    image(A, "B.DLL", 0);
    image(B, "a.dll", strstr(argv[1], "delay") != NULL);
    image(PLUGIN, "a.dll", strstr(argv[1], "delay") != NULL);
    image(BROKEN, NULL, 0);
    if (strstr(argv[1], "static")) {
        int missing = strstr(argv[1], "missing") != NULL;
        image(EXE, "shlwapi.dll", 0);
        if (missing) strcpy((char *)mem[EXE] + 0x322, "unknown");
        w64_init();
        w64_prepare(app_mods[EXE], argc, argv);
        check_system_modules();
        assert(!w64_load(app_mods[EXE]));
        if (missing) {
            assert(w64_native_modules(NULL, 0) == 3);
            assert(*(void **)(mem[EXE] + IAT) == w64_missing_tab);
            puts("passed");
            return 0;
        }
        uint64_t handles[5] = {0};
        assert(w64_native_modules(handles, 5) == 4);
        void *h = w64_module_handle("Shlwapi");
        assert(h && (uintptr_t)h == handles[3] && !handles[4]);
        assert(w64_proc(h, "value") == *(void **)(mem[EXE] + IAT));
        assert(w64_module("SHLWAPI.dll") == h && w64_native_modules(NULL, 0) == 4);
        puts("passed");
        return 0;
    }
    if (!strstr(argv[1], "helper")) image(EXE, deferred ? NULL : "a.dll", 0);
    w64_init();
    main_tid = *(uint64_t *)(w64_teb() + 0x48);
    check_lock(0);
    if (strstr(argv[1], "helper")) {
        int host = strstr(argv[1], "host") != NULL;
        int absent_dll = strstr(argv[1], "absent") != NULL;
        int missing = strstr(argv[1], "missing") != NULL;
        image(EXE, host ? "shlwapi.dll" : absent_dll ? "absent.dll" : "a.dll", 1);
        w64_prepare(app_mods[EXE], argc, argv);
        uint32_t *d = (void *)(mem[EXE] + 0x200);
        d[2] = 0x3a0;
        if (missing) strcpy((char *)mem[EXE] + 0x322, "missing");
        void **slot = (void *)(mem[EXE] + IAT);
        int fallback = strstr(argv[1], "untranslated") != NULL;
        *slot = mem[EXE] + ENTRY + fallback;
        setenv("W64_DELAY_LOAD", "1", 1);
        for (int i = 0; i < EXE; i++) assert(!w64_load(app_mods[i]));
        assert(!!w64_load(app_mods[EXE]) == (absent_dll || missing));
        check_lock(0);
        if (fallback) {
            assert(calls[A] == 1 && *slot == mem[A] + VALUE);
        } else {
            assert(!calls[A] && !calls[B]);
            if (host) {
                assert(w64_native_modules(NULL, 0) == 3);
                assert(*slot == w64_proc(w64_module("shlwapi"), "value"));
            }
            else if (!absent_dll && !missing) {
                assert(*slot == mem[EXE] + ENTRY);
                assert(!w64_module_handle("A") && !calls[A]);
                void *h = w64_module("a.dll");
                assert(h == mem[A] && w64_proc(h, "value") == mem[A] + VALUE);
                assert(calls[A] == 1 && calls[B] == 1);
            }
        }
        puts("passed");
        return 0;
    }
    w64_prepare(app_mods[EXE], argc, argv);
    check_system_modules();
    assert(w64_module_handle(NULL) == mem[EXE]);
    assert(!w64_module_handle("PLUGIN") && !calls[PLUGIN]);
    assert(*(uint32_t *)(w64_teb() + 0x68) == 126);
    for (int i = 0; i < COUNT; i++) assert(!w64_load(app_mods[i]));
    if (deferred) {
        assert(!calls[A] && !calls[B] && !calls[PLUGIN]);
        assert(w64_module("plugin.dll") == mem[PLUGIN]);
    }
    check_lock(0);
    check_cycle();
    assert(w64_module("plugin.dll") == mem[PLUGIN]);
    assert(w64_module_handle("PLUGIN") == mem[PLUGIN]);
    assert(calls[A] == 1 && calls[B] == 1 && calls[PLUGIN] == 1);
    assert(mem[PLUGIN][VALUE] == (strstr(argv[1], "delay") == NULL));
    assert(!calls[BROKEN]);
    assert(!w64_module("broken.dll") && !w64_module("broken.dll") && calls[BROKEN] == 1);
    assert(!w64_module_handle("broken.dll") && *(uint32_t *)(w64_teb() + 0x68) == 126);
    check_module_order();
    check_lock(0);
    assert(!w64_module("absent.dll"));
    w64_log_attach_event("outside");
    check_thread(2, 0);  /* thread attach and detach */
    check_lock(0);
    assert(notifications[PLUGIN] == 2 && !notifications[BROKEN]);
    puts("passed");
}
