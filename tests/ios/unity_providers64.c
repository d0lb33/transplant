/* The real loader, generated Mono fallback and generated ARM64 P/Invoke
   thunk. Only the final call into translated guest code is a stand-in. */
#include "bridge.c"
#include "providers.h"
#include <assert.h>
uint8_t w64_missing_tab[16];
int w64_plugin_mode;
void w64_seh_init(void) {}
void w64_seh_thread(void) {}
void w64_k32_thread_end(void) {}
void a64_thread_done(void) {}
const char *w64_ws_ord(int i) { return NULL; }
const char *w64_ole_ord(int i) { return NULL; }
int w64_fullpath(const char *s, char *out, int n) { return snprintf(out, n, "%s", s); }
static const char *const paths[] = {"MonoBleedingEdge/EmbedRuntime/mono-2.0-bdwgc.dll",
    "A/sample.dll", "B/sample.dll", "UnityPlayer.dll", "game.exe", NULL};
static const char *const omitted[] = {"absent.dll", NULL};
static const unsigned char proxy[5];
static const w64_providers providers = {paths, omitted, proxy};
static _Alignas(8) unsigned char images[5][sizeof(w64_mod) + 32], mem[5][2048];
static uint64_t slots[5];
const w64_mod *const app_mods[] = {(void *)images[0], (void *)images[1], (void *)images[2],
                                  (void *)images[3], (void *)images[4], NULL};
static void image(int i) {
    unsigned char *b = mem[i];
    w64_mod *m = (void *)images[i];
    m->base = (uintptr_t)b;
    m->size = sizeof mem[i];
    m->slot = (uintptr_t)&slots[i];
    const char *leaf = strrchr(paths[i], '/');
    strcpy(m->name, leaf ? leaf + 1 : paths[i]);
    *(uint32_t *)(b + 60) = 64;
    *(uint32_t *)(b + 64) = 0x4550;
    *(uint32_t *)(b + 64 + 24 + 112) = 0x140;
    uint32_t *exp = (void *)(b + 0x140);
    exp[4] = exp[5] = exp[6] = 1;
    exp[7] = 0x180; exp[8] = 0x184; exp[9] = 0x188;
    *(uint32_t *)(b + 0x180) = 0x400;
    *(uint32_t *)(b + 0x184) = 0x322;
    strcpy((char *)b + 0x322, "answer");
}
uint64_t a64_call64(uint64_t fn, int n, const uint64_t *v) {
    assert(n == 1 && v[0] == 40);
    for (int i = 1; i <= 3; i++) if (fn == (uintptr_t)(mem[i] + 0x400)) return v[0] + i;
    abort();
}
int main(void) {
    for (int i = 0; i < 5; i++) image(i);
    w64_use_providers(&providers);
    w64_init();
    void *h = w64_module("C:\\daisy\\MonoBleedingEdge\\EmbedRuntime\\mono-2.0-bdwgc.dll");
#ifdef WITHOUT_BRIDGE
    assert(h == mem[0] && w64_proc(h, "answer") == mem[0] + 0x400);
#else
    assert(h && h != mem[0] && w64_module("MONO-2.0-BDWGC.DLL") == h);
    assert(w64_proc(h, "mono_jit_init_version") == (void *)w_mono_bridge_mono_jit_init_version);
    assert(w64_module("Mono.dll") == h && w64_module("mono-2.0-sgen.dll") == h);
    /* Give the player a direct import, a delay import and a forwarded export. */
    unsigned char *b = mem[3];
    uint32_t *dirs = (void *)(b + 64 + 24 + 112);
    dirs[2] = 0x200;
    dirs[26] = 0x240;
    uint32_t *imp = (void *)(b + 0x200), *delay = (void *)(b + 0x240);
    imp[0] = delay[4] = 0x280;
    imp[3] = delay[1] = 0x340;
    imp[4] = 0x290;
    delay[0] = 1;
    delay[3] = 0x2a0;
    *(uint64_t *)(b + 0x280) = 0x360;
    strcpy((char *)b + 0x340, "mono-2.0-bdwgc.dll");
    strcpy((char *)b + 0x362, "mono_jit_init_version");
    dirs[1] = 0xc0;
    *(uint32_t *)(b + 0x180) = 0x1a0;
    strcpy((char *)b + 0x1a0, "mono-2.0-bdwgc.dll.mono_jit_init_version");
    assert(w64_module("UnityPlayer.dll") == b);
    assert(*(void **)(b + 0x290) == (void *)w_mono_bridge_mono_jit_init_version);
    assert(*(void **)(b + 0x2a0) == (void *)w_mono_bridge_mono_jit_init_version);
    assert(w64_proc(b, "answer") == (void *)w_mono_bridge_mono_jit_init_version);
#endif
    assert(w64_module("UnityPlayer.dll") == mem[3]);
    assert(!dl_load("absent.dll", 0, NULL, NULL));
    assert(!dl_load("sample", 0, NULL, NULL));  /* ambiguous */
    assert(!dl_load("C:/daisy/Wrong/sample.dll", 0, NULL, NULL));
    void *plugin = dl_load("C:/daisy/B/SAMPLE.dll", 0, NULL, NULL);
    assert(plugin);
    uint64_t (*answer)(uint64_t) = dl_sym(plugin, "answer", NULL, NULL);
    assert(answer && answer(40) == 42);
    void *another = dl_load("C:\\daisy\\A\\sample.dll", 0, NULL, NULL);
    assert(another);
    uint64_t (*other)(uint64_t) = dl_sym(another, "answer", NULL, NULL);
    assert(other && other(40) == 41 && answer(40) == 42);
    dl_close(another, NULL);
    dl_close(plugin, NULL);
    puts("passed");
}
