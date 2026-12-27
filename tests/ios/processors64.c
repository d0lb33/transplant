/* Read the Win64 byte layouts independently of the runtime's record definitions. */
#include "w64.h"
#include <assert.h>
#include <mach-o/getsect.h>
#include <mach-o/ldsyms.h>
#include <string.h>
#include <sys/sysctl.h>

const w64_mod *w64_main;
__thread char *a64_va;
int w64_argc;
char **w64_argv;
static uint32_t teb[2048];
uint8_t *w64_teb(void) { return (uint8_t *)teb; }
#define LAST teb[0x68 / 4]

static int logical, physical;
int probe_sysctl(const char *key, void *dst, size_t *size, void *val, size_t len) {
    int n = !strcmp(key, "hw.logicalcpu") ? logical : !strcmp(key, "hw.physicalcpu") ? physical : -1;
    if (n < 0) return -1;
    assert(*size >= sizeof n);
    memcpy(dst, &n, sizeof n);
    *size = sizeof n;
    return 0;
}

static void *lookup(const char *name) {
    unsigned long bytes;
    const w64_native *table = (void *)getsectiondata(&_mh_execute_header, "__DATA", "w64nat", &bytes);
    void *found = NULL;
    for (int i = 0; i < bytes / sizeof *table; ++i)
        if (!strcmp(table[i].dll, "KERNEL32.dll") && !strcmp(table[i].name, name)) {
            assert(!found);
            found = table[i].fn;
        }
    assert(found);
    return found;
}
#define API(name, ret, ...) ((ret (*)(__VA_ARGS__))lookup(#name))
#define query API(GetLogicalProcessorInformationEx, int, uint32_t, void *, uint32_t *)
#define legacy API(GetLogicalProcessorInformation, int, void *, uint32_t *)
static uint16_t word(const void *p) { uint16_t v; memcpy(&v, p, 2); return v; }
static uint32_t dword(const void *p) { uint32_t v; memcpy(&v, p, 4); return v; }
static uint64_t qword(const void *p) { uint64_t v; memcpy(&v, p, 8); return v; }

static void check(int threads, int cores) {
    uint64_t mask = UINT64_MAX >> (64 - threads), process, system, old[2], info[6];
    API(GetSystemInfo, void, uint32_t *)((uint32_t *)info);
    assert(info[3] == mask && (uint32_t)info[4] == threads);
    assert(API(GetProcessAffinityMask, int, void *, uint64_t *, uint64_t *)(NULL, &process, &system));
    assert(process == mask && system == mask);
    assert(API(GetActiveProcessorGroupCount, uint16_t, void)() == 1);
    assert(API(GetActiveProcessorCount, uint32_t, uint16_t)(0) == threads);
    assert(API(GetActiveProcessorCount, uint32_t, uint16_t)(0xffff) == threads);
    assert(!API(GetActiveProcessorCount, uint32_t, uint16_t)(1) && LAST == 87);
    const uint64_t affinity_request[2] = {1, 0};
    assert(API(SetThreadGroupAffinity, int, void *, const uint64_t *, uint64_t *)(NULL, affinity_request, old));
    assert(old[0] == mask && old[1] == 0);
    assert(API(GetNumaNodeProcessorMaskEx, int, uint16_t, uint64_t *)(0, old));
    assert(old[0] == mask && old[1] == 0);

    uint8_t fixed[32 * (64 * 4 + 3)], storage[16384];
    uint32_t bytes = 0;
    assert(!legacy(NULL, &bytes) && LAST == 122 && bytes == 32 * (cores * 4 + 3));
    assert(legacy(fixed, &bytes));
    const int counts[] = {cores, 1, cores * 3 + 1, 1, 1};
    const unsigned sizes[] = {48, 48, 56, 48, 80};
    const unsigned filters[] = {0, 1, 2, 3, 4, 6, 0xffff};
    for (int i = 0; i < sizeof filters / sizeof *filters; ++i) {
        unsigned filter = filters[i], want = filter == 6 ? 1 : filter;
        uint32_t need = 0, n = 0;
        for (int j = 0; j < 5; j++) if (want == j || want == 0xffff) need += sizes[j] * counts[j];
        assert(!query(filter, NULL, &n) && LAST == 122 && n == need);
        memset(storage, 0xcc, sizeof storage);
        uint8_t *out = storage + 1;  /* unaligned, with sentinels */
        n--;
        assert(!query(filter, out, &n) && LAST == 122 && n == need);
        for (int j = 0; j < sizeof storage; j++) assert(storage[j] == 0xcc);
        if (filter == 0xffff) n = sizeof storage - 1;  /* also accept an oversized buffer */
        assert(query(filter, out, &n) && n == need && storage[0] == 0xcc && out[n] == 0xcc);
        int seen[5] = {0};
        uint64_t union_mask = 0;
        unsigned offset = 0, index = 0;
        while (offset < n) {
            uint8_t *p = out + offset;
            unsigned rel = dword(p), size = dword(p + 4);
            assert(rel < 5 && (want == 0xffff || rel == want));
            assert(size == sizes[rel] && offset + size <= n);
            offset += size;
            seen[rel]++;
            if (rel == 4) {
                assert(word(p + 8) == 1 && word(p + 10) == 1);
                assert(p[32] >= threads && p[33] == threads && qword(p + 72) == mask);
                continue;
            }
            const uint8_t *affinity = p + size - 16;
            uint64_t bits = qword(affinity);
            assert(bits && !(bits & ~mask) && word(affinity - 2) == 1 && !qword(affinity + 8));
            if (rel == 0) {
                assert(!(union_mask & bits) && p[8] == (__builtin_popcountll(bits) > 1));
                union_mask |= bits;
            } else if (rel == 2) {
                assert(p[8] >= 1 && p[8] <= 3 && word(p + 10) == 64 && dword(p + 12));
            } else assert(bits == mask && !dword(p + 8));
            if (want == 0xffff) {
                const uint8_t *record = fixed + 32 * index++;
                assert(qword(record) == bits && dword(record + 8) == rel);
                assert(!memcmp(record + 16, p + 8, 12));
            }
        }
        if (seen[0]) assert(union_mask == mask);
        for (int j = 0; j < 5; j++) assert(seen[j] == ((want == j || want == 0xffff) ? counts[j] : 0));
    }
}

int main(void) {
    uint32_t n = 0;
    assert(!query(99, NULL, &n) && LAST == 87);
    assert(!query(4, NULL, NULL) && LAST == 87);
    logical = physical = -1; check(1, 1);
    logical = physical = 0; check(1, 1);
    logical = physical = 8; check(8, 8);
    logical = 16; check(16, 8);
    logical = 10; physical = 6; check(10, 6);
    logical = 64; physical = 1; check(64, 1);
    logical = physical = 96; check(64, 64);
}
