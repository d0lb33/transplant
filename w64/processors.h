#pragma once
#include <stdint.h>
#include <sys/sysctl.h>

/* One Windows processor group, with one bit per active logical processor. */
static inline int ncpu(void) {
    int n;
    size_t size = sizeof n;
    if (sysctlbyname("hw.logicalcpu", &n, &size, 0, 0) || n < 1) return 1;
    return n > 64 ? 64 : n;
}

static inline uint64_t processor_mask(int count) {
    return count == 64 ? UINT64_MAX : (1ull << count) - 1;
}
