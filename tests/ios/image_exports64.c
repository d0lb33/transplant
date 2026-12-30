// Look up and call ordinary registered functions through the PE name table.
#include "w64.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

int w64_plugin_mode;
static int (*GetModuleHandleExW)(uint32_t, const void *, void **);
static void *(*GetProcAddress)(void *, const char *);
static uint64_t (*VirtualQuery)(const void *, uint64_t *, uint64_t);
void *w64_module(const char *);
void *w64_proc(void *, const char *);
uint32_t w64_native_size(uint64_t);
uint64_t w64_image_function(uint64_t);
W64(sample, Twice, uint64_t, uint64_t a) { return a + a; }
W64(sample, Add, uint64_t, uint64_t a, uint64_t b) { return a + b; }
W64(sample, WithoutThunk, uint64_t, void) { return 0; }
static void add(cpu_t *c) { c->r[0] = w_sample_Add(c->r[1], c->r[2]); }
static void twice(cpu_t *c) { c->r[0] = w_sample_Twice(c->r[1]); }
__attribute__((used, section("__DATA,a64thk"))) static const a64_thunk thunks[] = {
    {w_sample_Twice, twice, "Twice"}, {w_sample_Add, add, "Add"}
};
static void check_region(uint8_t *m, void *p, uint32_t protection, uint64_t bytes) {
    uint64_t info[6];
    memset(info, 0xff, sizeof info);
    assert(!VirtualQuery(p, info, 47));
    assert(VirtualQuery(p, info, sizeof info) == sizeof info);
    assert(info[0] == ((uintptr_t)p & ~4095ull) && info[1] == (uintptr_t)m);
    assert(info[2] == 0x80 && info[3] == bytes);
    assert(info[4] == (0x1000 | (uint64_t)protection << 32) && info[5] == 0x1000000);
    void *owner = NULL;
    assert(GetModuleHandleExW(6, p, &owner) && owner == m);
}
int main(void) {
    w64_init();
    a64_cpu();
    void *k = w64_module("kernel32");
    GetModuleHandleExW = w64_proc(k, "GetModuleHandleExW");
    GetProcAddress = w64_proc(k, "GetProcAddress");
    VirtualQuery = w64_proc(k, "VirtualQuery");
    assert(GetModuleHandleExW && GetProcAddress && VirtualQuery);
    uint8_t *m = w64_module("sample");
    assert(m && m == w64_module("SAMPLE.DLL"));
    check_region(m, m, 2, 8192);
    check_region(m, m + 4097, 2, 4096);
    uint8_t *nt = m + *(uint32_t *)(m+60), *oh = nt+24;
    assert(*(uint16_t *)(nt+6) == 2);
    uint32_t size = *(uint32_t *)(oh+56);
    assert(size == w64_native_size((uintptr_t)m) && size == 12288);
    uint32_t export_rva = *(uint32_t *)(oh+112);
    uint32_t *dir = (uint32_t *)(m+export_rva);
    assert(!strcmp((char *)m+dir[3], "sample.dll") && dir[5] == 2 && dir[6] == 2);
    uint32_t *rvas = (uint32_t *)(m+dir[7]), *names = (uint32_t *)(m+dir[8]);
    uint16_t *ord = (uint16_t *)(m+dir[9]);
    const char *expected[] = {"Add", "Twice"};
    for (int i = 0; i < 2; i++) {
        assert(!strcmp((char *)m + names[i], expected[i]) && ord[i] < 2);
        uint32_t rva = rvas[ord[i]];
        assert(rva >= export_rva + *(uint32_t *)(oh+116) && rva < size);
        uint64_t entry = (uintptr_t)m + rva;
        assert((uintptr_t)GetProcAddress(m, expected[i]) == entry);
        check_region(m, (void *)entry, 0x20, 4096);
        assert(!w64_image_function(entry+1));
        assert(w64_image_function(entry) == (uintptr_t)w64_proc(m, expected[i]));
        assert(a64_call64(entry, 2, (uint64_t[]){5,7}) == (i ? 10 : 12));
        assert(a64_once((void *)entry, 6, 8, 0) == (i ? 12 : 14));
    }
    assert(!w64_image_function((uintptr_t)m+size));
    assert(!w64_image_function((uintptr_t)m+dir[8]));
    assert(!GetProcAddress(m, "Absent"));
    void *owner = m;
    assert(!GetModuleHandleExW(6, (void *)1, &owner) && !owner);
}
