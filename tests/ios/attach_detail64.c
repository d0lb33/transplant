// Send Windows x64 calls through the ARM64 dispatcher from a synthetic TLS callback.
#include "../../w64/loader.c"
#include <assert.h>
#include <errno.h>
int w64_plugin_mode;
void w64_main_service(void) {}
static uint32_t *error;
static unsigned calls;
static unsigned char addresses[128];

static void example(cpu_t *c) {
    assert(errno == EDOM && *error == 123);
    calls++;
    c->r[0] = UINT64_MAX;
    if (calls == 1) {
        assert(a64_slot(c, 4) == 3 && a64_slot(c, 6) == 77);
        c->r[2] = 0;  // clobber a volatile register
    } else if (calls == 2) {
        uint16_t text[] = {'A', '\n', 0x96ea, 'X'};
        memcpy((void *)c->r[2], text, sizeof text);
        c->r[0] = 3;
    } else if (calls == 3) {
        c->r[0] = 9;  // size query, no output
    } else if (calls == 4) {
        *(uint32_t *)c->r[9] = 7;
        c->r[9] = 0;
        c->r[0] = 1;
    } else if (calls == 5) {
        c->r[0] = 1;  // deliberately unreadable output address
    } else if (calls == 6) {
        *(uint32_t *)c->r[9] = 16;
        c->r[0] = 1;
    } else if (calls == 7) {
        strcpy((char *)a64_slot(c, 4), "sample");
        c->r[0] = 0;
    } else if (calls == 8) {
        c->r[0] = 0;  // failed call, no output
    } else if (calls == 16) {
        uint64_t info[6] = {0x100000000009, 0x10000, 0x7ffffffeffff, 15, 4, 65536};
        memcpy((void *)c->r[1], info, sizeof info);
        c->r[0] = 0;  // void
    } else if (calls == 15) {
        uint64_t info[6] = {0x82000, 0x80000, 0x80, 4096, 0x2000001000, 0x1000000};
        memcpy((void *)c->r[2], info, sizeof info);
        c->r[0] = sizeof info;
    } else if (calls == 12) {
        uint32_t info[13] = {32, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12};
        memcpy((void *)c->r[2], info, sizeof info);
        c->r[0] = 1;
    }
    *error = 5;
    errno = ERANGE;
}
#define TH(i, name) {addresses + 8*(i), example, "w_" #name}
__attribute__((used, section("__DATA,a64thk"))) static const a64_thunk sample[] = {
    TH(1, KERNEL32_CreateFileW), TH(2, KERNEL32_GetModuleFileNameW),
    TH(3, KERNEL32_GetCurrentDirectoryA), TH(4, KERNEL32_ReadFile),
    TH(5, KERNEL32_GetFileSizeEx), TH(6, KERNEL32_K32EnumProcessModules),
    TH(7, shell32_SHGetFolderPathA), TH(8, KERNEL32_GetModuleFileNameA),
    TH(9, KERNEL32_GetProcAddress), TH(10, KERNEL32_GetProcAddress),
    TH(11, KERNEL32_GetFileAttributesA), TH(12, KERNEL32_GetFileInformationByHandle),
    TH(13, KERNEL32_GetFileAttributesA), TH(14, KERNEL32_GetFileAttributesA),
    TH(15, KERNEL32_VirtualQuery), TH(16, KERNEL32_GetSystemInfo), TH(17, KERNEL32_Outside)
};
static uint64_t invoke(unsigned i, uint64_t *slots, unsigned count) {
    *error = 123;
    errno = EDOM;
    uint64_t r = a64_call64((uintptr_t)sample[i-1].fn, count, slots);
    assert(*error == 5 && errno == ERANGE && calls == i);
    return r;
}
#define CALL(i, ...) invoke(i, (uint64_t[]){__VA_ARGS__}, sizeof((uint64_t[]){__VA_ARGS__}) / 8)
static uint64_t callback(uint64_t base, uint64_t reason, uint64_t unused) {
    uint16_t file[] = {'d','\\','"', 'x',0}, out[4];
    uint32_t transferred;
    uint64_t modules[] = {0x12340000, 0xabcdef01};
    char path[260];
    assert(CALL(1, (uintptr_t)file, 0x80000000, 7, 0, 3, 128, 77) == UINT64_MAX);
    assert(CALL(2, 0, (uintptr_t)out, 4) == 3 && out[3] == 'X');
    CALL(3, 2, (uintptr_t)"private-content");
    CALL(4, 8, (uintptr_t)"private-content", 7, (uintptr_t)&transferred, 0);
    CALL(5, 8, 1);
    CALL(6, 1, (uintptr_t)modules, 8, (uintptr_t)&transferred);
    CALL(7, 0, 5, 0, 0, (uintptr_t)path);
    CALL(8, 0, (uintptr_t)"private-content", 16);
    CALL(9, 1, 123);
    CALL(10, 1, (uintptr_t)"ExampleName");
    CALL(11, (uintptr_t)"sample\nfile");
    uint32_t info[13];
    CALL(12, 8, (uintptr_t)info);
    char long_path[400];
    memset(long_path, 'x', sizeof long_path);
    strcpy(long_path + 384, "private-content");
    CALL(13, (uintptr_t)long_path);
    // NUL immediately before a guard page. The first bulk read will fail.
    size_t page = getpagesize();
    char *area = mmap(NULL, 2 * page, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    assert(area != MAP_FAILED && !mprotect(area + page, page, PROT_NONE));
    strcpy(area + page - 4, "end");
    CALL(14, (uintptr_t)(area + page - 4));
    assert(!munmap(area, 2 * page));
    uint64_t region[6];
    CALL(15, 0x82008, (uintptr_t)region, sizeof region);
    CALL(16, (uintptr_t)region);
    return 1;
}
int main(void) {
    w64_init();
    a64_cpu();
    error = (uint32_t *)(w64_teb() + 0x68);
    uint64_t callbacks[] = {(uintptr_t)callback, 0};
    static uint32_t image[128];
    image[0x3c / 4] = 64;
    image[(64 + 24 + 112 + 72) / 4] = 320;
    memcpy((char *)image + 320 + 24, &(uintptr_t){(uintptr_t)callbacks}, 8);
    static w64_mod mod = {.base = (uintptr_t)image, .size = sizeof image, .name = "example.dll"};
    assert(!attach_module(&mod, &(module_load){0}));
    assert(!w64_attach_error() && calls == 16);
    CALL(17, 0);
    return 0;
}
