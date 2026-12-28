/* places64 <90 MB library> <another>: with as few free addresses as an iPhone app has (about 5 GB below 0x7180000000), the app that holds
   many games can load a game's library, and the modules and a 32-bit game's 4 GB window still have their places. */
#include "../../w64/places.h"
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#define FLOOR 0x7000000000ull
#define TOP 0x7180000000ull
#define LEAST (0xa0000000ull + (64 << 20))
#define MUST(ok, ...) do { if (!(ok)) { fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); _exit(1); } } while (0)
static int held(uint64_t a, uint64_t e) { for (int k = 0; k < g_nheld; k++) if (a >= g_held[k].a && e <= g_held[k].e) return 1; return 0; }

int main(int argc, char **argv) {
    MUST(argc == 3, "usage");
    /* everything else is taken: all that is free but this window and holes too small for a library */
    for (int again = 0; again < 40; again++) {
        static vmf_map m; int took = 0; vmf_scan(&m, 0x100000000ull, 48 << 20, 0);
        for (int i = 0; i < m.n; i++) for (uint64_t a = m.r[i].a; a < m.r[i].e; ) {
            uint64_t e = m.r[i].e; if (a >= FLOOR && a < TOP) { a = TOP; continue; } if (a < FLOOR && e > FLOOR) e = FLOOR;
            if (e - a > 1ull << 40) e = a + (1ull << 40);
            vm_address_t at = (vm_address_t)a; if (vm_allocate(mach_task_self(), &at, (vm_size_t)(e - a), VM_FLAGS_FIXED) == KERN_SUCCESS) took = 1; a = e;
        }
        if (!took) break;
    }
    static vmf_map m; vmf_scan(&m, 0x100000000ull, 48 << 20, 0);
    static char t[4096]; vmf_text(t, sizeof t, &m, " ");
    if (m.n != 1 || m.r[0].a != FLOOR || m.r[0].e != TOP) { printf("skipped: free is %s\n", t); return 0; }

    /* without a place kept for it, a 32-bit game's window is where the app's own memory goes, and then there is none */
    places_take(0x7040000000, TOP, 1 << 20);
    vm_address_t app = 0; MUST(vm_allocate(mach_task_self(), &app, 128 << 20, VM_FLAGS_ANYWHERE) == KERN_SUCCESS && app >= FLOOR && app < 0x7040000000, "the app's memory is at %#lx: this test shows nothing", (unsigned long)app);
    for (int k = 0; k < g_nheld; k++) vm_deallocate(mach_task_self(), (vm_address_t)g_held[k].a, (vm_size_t)(g_held[k].e - g_held[k].a));
    g_nheld = 0;
    places_window(LEAST); MUST(!g_window.e, "a window at %#llx, with the app's memory in it", g_window.a);
    vm_deallocate(mach_task_self(), app, 128 << 20);

    places_window(LEAST); MUST(g_window.a == FLOOR && g_window.e == FLOOR + LEAST, "the window is %#llx-%#llx", g_window.a, g_window.e);
    places_take(0x7040000000, TOP, 1 << 20);
    MUST(g_nheld == 1, "%d parts are held", g_nheld);
    MUST(!dlopen(argv[1], RTLD_NOW), "the library loaded while all was held: this test shows nothing");
    const char *why = dlerror(); MUST(strstr(why, "vm_allocate") || strstr(why, "mmap"), "another reason: %s", why);

    /* the app's own room: without it the system has no memory for the app while the places are held */
    vm_address_t own = 0; MUST(vm_allocate(mach_task_self(), &own, 128 << 20, VM_FLAGS_ANYWHERE) != KERN_SUCCESS, "there was room for the app without its own: this test shows nothing");
    places_leave(0x70a4000000, 0x7118000000);
    MUST(g_nheld == 1 && !held(0x70a4000000, 0x70a4004000) && held(0x7118000000, TOP), "the app's own room: %d parts", g_nheld);
    MUST(vm_allocate(mach_task_self(), &own, 128 << 20, VM_FLAGS_ANYWHERE) == KERN_SUCCESS && own >= 0x70a4000000 && own < 0x7118000000, "no room for the app, %#lx", (unsigned long)own);
    /* the rest of it is taken, so the library cannot use it */
    vm_address_t more = 0; for (vm_size_t n = 256 << 20; n >= 1 << 20; n >>= 1) while (vm_allocate(mach_task_self(), &more, n, VM_FLAGS_ANYWHERE) == KERN_SUCCESS) {}

    /* room for the library once is too little: the file is mapped as a whole before it gets its own place */
    places_open(100 << 20, 0x7118000000); MUST(!dlopen(argv[1], RTLD_NOW) && strstr(why = dlerror(), "vm_allocate(size="), "with room for one: %s", why); places_close();

    /* opened and closed without use, as after signing, it is as before */
    places_open(200 << 20, 0x7118000000); MUST(g_nheld == 1 && !held(0x7118000000, 0x7118004000), "nothing was given back");
    places_open(200 << 20, 0x7118000000); MUST(g_nheld == 1, "a second time gave more");
    places_close(); places_close(); MUST(held(0x7118000000, TOP), "it is not whole again: %d", g_nheld);

    places_open(2 * (90 << 20) + (64 << 20), 0x7118000000);
    void *lib = dlopen(argv[1], RTLD_NOW); MUST(lib, "%s", dlerror());
    places_close();
    Dl_info di; uint64_t at = (uint64_t)(uintptr_t)dlsym(lib, "places_mark"); MUST(at && dladdr((void *)at, &di), "no symbol");
    uint64_t lo = (uint64_t)(uintptr_t)di.dli_fbase;
    MUST(lo >= 0x7118000000 && lo < 0x7118000000 + (244 << 20), "it is at %#llx", lo);
    MUST(*(const char *)(uintptr_t)at == 7 && held(0x7128000000, TOP), "the modules' places are not held");
    /* a 32-bit game: all goes but its window, which nothing has touched and which other memory did not get into */
    for (int k = 0; k < g_nheld; k++) vm_deallocate(mach_task_self(), (vm_address_t)g_held[k].a, (vm_size_t)(g_held[k].e - g_held[k].a));
    g_nheld = 0;
    MUST(*(volatile int *)(uintptr_t)(FLOOR + 0x30000000) == 0 && *(volatile int *)(uintptr_t)(FLOOR + LEAST - 4) == 0, "the window is in use");
    /* a 64-bit game: its modules may lie there too */
    places_take(0x7180000000 - (1 << 24), TOP, 1 << 20); places_hold(g_window); MUST(held(0x7040000000, 0x70a4000000), "not for modules");

    /* a library so large that the addresses above the app's own room take it once, but not twice: the file is mapped in the window
       of a 32-bit game meanwhile, and that is whole again behind it */
    for (int k = 0; k < g_nheld; k++) vm_deallocate(mach_task_self(), (vm_address_t)g_held[k].a, (vm_size_t)(g_held[k].e - g_held[k].a));
    g_nheld = 0; dlclose(lib);
    const uint64_t best = 0x7130000000, much = 90 << 20;
    places_take(best, best + much + (40 << 20), 1 << 20); g_window = (vmf_range){0x7120000000, 0x7120000000 + much + (16 << 20)}; vm_address_t w = (vm_address_t)g_window.a;
    MUST(vm_allocate(mach_task_self(), &w, (vm_size_t)(g_window.e - g_window.a), VM_FLAGS_FIXED) == KERN_SUCCESS && g_nheld == 1, "no places for the large library");
    for (vm_size_t n = 1 << 30; n >= 1 << 20; n >>= 1) while (vm_allocate(mach_task_self(), &more, n, VM_FLAGS_ANYWHERE) == KERN_SUCCESS) {}
    MUST(!places_open(2 * much + (64 << 20), best), "there is room for both: this test shows nothing");
    places_room(much, best); lib = dlopen(argv[2], RTLD_NOW); MUST(lib, "the large library: %s", dlerror());
    places_close();
    at = (uint64_t)(uintptr_t)dlsym(lib, "places_mark"); MUST(at >= best && at < best + much + (40 << 20) && *(const char *)(uintptr_t)at == 7, "the large library is at %#llx", at);
    vm_address_t again = (vm_address_t)g_window.a;
    MUST(g_window.e && !g_lent && vm_allocate(mach_task_self(), &again, 1 << 14, VM_FLAGS_FIXED) != KERN_SUCCESS, "the window is not held again");
    printf("places: passed\n");
    return 0;
}
