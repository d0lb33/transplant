// An image contains four 4 KiB Windows pages in one Apple silicon page.
#include "../../w64/natives.c"
#include <assert.h>
static w64_mod image;
uint8_t *w64_teb(void) { static uint8_t teb[8192]; return teb; }
const w64_mod *w64_mod_at(uint64_t a) { return a - image.base < image.size ? &image : NULL; }
int w64_va_at(uint64_t a, uint64_t *b, uint64_t *e) { return 0; }
int w64_codegen(uint64_t a, uint64_t n, uint32_t p, const char *name, uint64_t ret) { return 0; }
uint64_t w64_guest_ret(uint64_t ret) { return 0; }
static void check(void *p, unsigned mode, size_t bytes) {
    uint64_t info[6] = {0};
    assert(w_KERNEL32_VirtualQuery(p, info, sizeof info) == sizeof info);
    assert(info[0] == (uintptr_t)p && info[1] == image.base);
    assert(info[2] == 0x80 && (uint32_t)info[5] == 0x1000000);
    assert((info[4] >> 32) == mode && info[3] == bytes);
}
static void check_free(uintptr_t address, uint64_t bytes) {
    uint64_t info[6];
    memset(info, 0xff, sizeof info);
    uint32_t *error = (uint32_t *)(w64_teb() + 0x68);
    *error = 1222;
    assert(w_KERNEL32_VirtualQuery((void *)address, info, sizeof info) == sizeof info);
    assert(*error == 1222);
    assert(info[0] == (address & ~4095ull) && !info[1] && !(uint32_t)info[2]);
    assert(info[3] == bytes && info[4] == (0x10000ull | (1ull << 32)) && !(uint32_t)info[5]);
}
static void check_gap(void) {
    /* Make an unmapped hole between two pages, independent of the heap. */
    const size_t page = getpagesize(), gap = 0x90000;
    uint8_t *p = mmap(NULL, gap + 2 * page, PROT_READ, MAP_PRIVATE | MAP_ANON, -1, 0);
    assert(p != MAP_FAILED && !munmap(p + page, gap));
    uintptr_t end = (uintptr_t)p + page + gap;
    check_free(end - gap + 1, gap);
    check_free(end - 1, 4096);
    uint64_t info[6];
    assert(w_KERNEL32_VirtualQuery((void *)end, info, sizeof info) == sizeof info);
    assert(info[0] == end && (uint32_t)info[4] == 0x1000 && (info[4] >> 32) == 2);
    assert(!munmap(p, page) && !munmap((void *)end, page));
    uint32_t *error = (uint32_t *)(w64_teb() + 0x68);
    assert(!w_KERNEL32_VirtualQuery(info, info, 47) && *error == 24);
    check_free(0x7ffffffeffffull, 4096);
    assert(!w_KERNEL32_VirtualQuery((void *)0x7fffffff0000ull, info, 48) && *error == 87);
    assert(!w_KERNEL32_VirtualQuery((void *)UINTPTR_MAX, info, 48) && *error == 87);
}
int main(void) {
    check_gap();
    size_t size = 16384;
    uint8_t *p = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    assert(p != MAP_FAILED);
    image.base = (uintptr_t)p;
    image.size = size;
    uint32_t old, modes[] = {2, 4, 2, 2, 4}, previous[] = {4, 2, 4, 2, 2};
    for (int k = 0; k < 5; k++) {
        assert(w_KERNEL32_VirtualProtect(p + 4096, 256, modes[k], &old));
        assert(old == previous[k]);
    }
    assert(w_KERNEL32_VirtualProtect(p + 8191, 2, 2, &old) && old == 4);
    check(p, 4, 4096);
    check(p + 4096, 2, 8192);
    check(p + 8192, 2, 4096);
    check(p + 12288, 4, 4096);
    p[0] = p[12288] = 7;
    assert(w_KERNEL32_VirtualProtect(p + 8192, 4, 4, &old) && old == 2);
    check(p + 4096, 2, 4096);
    check(p + 8192, 4, 8192);
    assert(w_KERNEL32_VirtualProtect(p, size, 2, &old) && old == 4);
    assert(w_KERNEL32_VirtualProtect(p, size, 4, &old) && old == 2);
    check(p, 4, size);
    /* PE32+ header followed by code, a constant section, and writable data. */
    memcpy(p, "MZ", 2);
    *(uint32_t *)(p + 60) = 64;
    memcpy(p + 64, "PE\0\0", 4);
    *(uint16_t *)(p + 70) = 3;
    *(uint16_t *)(p + 84) = 240;
    *(uint16_t *)(p + 88) = 0x20b;
    *(uint32_t *)(p + 148) = 512;
    uint32_t flags[] = {0x60000020, 0x40000040, 0xc0000040};
    for (unsigned i = 0; i < 3; i++) {
        uint32_t *s = (uint32_t *)(p + 328 + i * 40);
        s[2] = 101;
        s[3] = (i + 1) * 4096;
        s[9] = flags[i];
    }
    w64_image_modes(&image);
    memset(p, 0, 512);  /* the query must use the original section flags */
    check(p, 2, 4096);
    check(p + 4096, 0x20, 4096);
    check(p + 8192, 2, 4096);
    check(p + 12288, 4, 4096);
    assert(w_KERNEL32_VirtualProtect(p + 4096, 1, 2, &old) && old == 0x20);
    check(p, 2, 12288);
    assert(w_KERNEL32_VirtualProtect(p + 4096, 1, 0x20, &old) && old == 2);
    check(p + 4096, 0x20, 4096);
    assert(!munmap(p, size));
    old = 99;
    assert(!w_KERNEL32_VirtualProtect(p, size, 2, &old) && old == 99);
}
