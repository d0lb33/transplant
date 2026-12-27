/* Small mapped PE images, with native callbacks in place of the translated entry points. */
#include "w64.h"
#include "providers.h"
#include <assert.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>

void *w64_module(const char *);
void *w64_proc(void *, const char *);
uint8_t w64_missing_tab[16];
W64(KERNEL32, Example, int, void) { return 7; }
int w64_plugin_mode;
void w64_seh_init(void) {}
void w64_seh_thread(void) {}
void w64_k32_thread_end(void) {}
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

static void check_cycle(void) {
    for (int i = A; i <= B; i++) {
        int other = i == A ? B : A;
        assert(*(void **)(mem[i] + IAT) == mem[other] + VALUE);
        assert(indices[i] && indices[i] != indices[other]);
        void **tls = *(void ***)(w64_teb() + 0x58);
        assert(*(int *)tls[indices[i]] == 41 + i);
        void *h = w64_module(paths[i]);
        assert(h == mem[i] && w64_proc(h, "value") == mem[i] + VALUE);
    }
}
static void *worker(void *unused) {
    w64_thread_attach();
    return NULL;
}
static void check_thread(int expected) {
    pthread_t thread;
    assert(!pthread_create(&thread, NULL, worker, NULL));
    assert(!pthread_join(thread, NULL));
    assert(notifications[A] == expected && notifications[B] == expected);
}
static void tls_callback(void *base, unsigned reason, void *reserved) {
    if (reason != 1) return;
    int i = base == mem[A] ? A : B;
    assert(!callbacks[i]++ && !calls[i]);
    check_cycle();
    if (!calls[A] && !calls[B]) check_thread(0);
}
static int entry(void *base, unsigned reason, void *reserved) {
    int i = 0;
    while (i < COUNT && base != mem[i]) i++;
    assert(i < COUNT);
    if (reason != 1) {
        notifications[i]++;
        return 1;
    }
    assert(!calls[i]++);
    if (i <= B) {
        assert(callbacks[i] == 1);
        check_cycle();
        if (!deferred) assert(w64_module("plugin") == mem[PLUGIN]);
    }
    return i != BROKEN;
}
void *a64_cb(void *p) {
    for (int i = 0; i < COUNT; i++) if (p == mem[i] + ENTRY) return entry;
    return p;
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
    image(PLUGIN, "a.dll", 0);
    image(BROKEN, NULL, 0);
    image(EXE, deferred ? NULL : "a.dll", 0);
    w64_init();
    w64_prepare(app_mods[EXE], argc, argv);
    for (int i = 0; i < COUNT; i++) assert(!w64_load(app_mods[i]));
    if (deferred) {
        assert(!calls[A] && !calls[B] && !calls[PLUGIN]);
        assert(w64_module("plugin.dll") == mem[PLUGIN]);
    }
    check_cycle();
    assert(w64_module("plugin.dll") == mem[PLUGIN]);
    assert(calls[A] == 1 && calls[B] == 1 && calls[PLUGIN] == 1);
    assert(!calls[BROKEN]);
    assert(!w64_module("broken.dll") && !w64_module("broken.dll") && calls[BROKEN] == 1);
    assert(!w64_module("absent.dll"));
    check_thread(2);  /* thread attach and detach */
    assert(notifications[PLUGIN] == 2 && !notifications[BROKEN]);
    puts("passed");
}
