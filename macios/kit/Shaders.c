/* A Mac game's compiled shaders (a metallib) hold Apple's intermediate code, which the device turns into code for its GPU.
 * That code is the same for a Mac and an iPhone. What differs is the name of the system in two places: the header, and the
 * target of each function, such as air64-apple-macosx10.13.0. iOS refuses both.
 *
 * The target is a record in LLVM's bitcode, where everything is packed in bits. A name of the same length takes the same
 * bits, so it is written over the old one and nothing else has to move. Zeros in the version make up the length. */
#include "Shaders.h"
#include <stdio.h>
#include <string.h>

typedef struct { uint8_t *d; uint64_t at, end; bool bad; } Bits;       // at, end: in bits

static uint64_t take(Bits *b, unsigned n) {
    if (b->bad || b->at + n > b->end) { b->bad = true; return 0; }
    uint64_t v = 0;
    for (unsigned i = 0; i < n; i++) v |= (uint64_t)(b->d[(b->at + i) >> 3] >> ((b->at + i) & 7) & 1) << i;
    b->at += n;
    return v;
}
static uint64_t vbr(Bits *b, unsigned n) {
    uint64_t v = 0;
    for (unsigned shift = 0; shift < 64; shift += n - 1) {
        uint64_t c = take(b, n);
        v |= (c & ((1u << (n - 1)) - 1)) << shift;
        if (!(c >> (n - 1))) return v;
    }
    b->bad = true;
    return 0;
}

/* The name of iOS in as many characters as the Mac's had, or false. */
static bool target(const char *old, char *made, bool simulator) {
    if (strncmp(old, "air64", 5) || !strstr(old, "-macos")) return false;
    int n = (int)strlen(old);
    // The vendor's name is not looked at, and with it the simulator's would be longer than an old Mac's
    const char *head = simulator ? "air64-a-ios" : "air64-apple-ios", *tail = simulator ? "16-simulator" : "16";
    int zeros = n - (int)(strlen(head) + strlen(tail));
    if (zeros < 0) return false;
    snprintf(made, 64, "%s%.*s%s", head, zeros, "00000000000000000000000000000000", tail);
    return (int)strlen(made) == n;
}

/* One module of bitcode. 1: changed, 0: nothing of a Mac, -1: not understood. */
static int module(uint8_t *d, size_t size, bool simulator) {
    Bits b = {d, 32, (uint64_t)size * 8, false};
    unsigned width = 2;
    bool inside = false;
    while (!b.bad) {
        uint64_t what = take(&b, width);
        if (what == 1) {                            // a block. The module is entered, the others are passed over
            uint64_t kind = vbr(&b, 8), wide = vbr(&b, 4);
            b.at = (b.at + 31) & ~31ull;
            uint64_t words = take(&b, 32);
            if (kind == 8 && !inside) { inside = true; width = (unsigned)wide; if (width < 2 || width > 32) return -1; }
            else b.at += words * 32;
        } else if (what == 3) {                     // a record with nothing left out
            uint64_t kind = vbr(&b, 6), n = vbr(&b, 6), from = b.at;
            char old[64] = "", made[64];
            bool plain = kind == 2 && inside && n < sizeof old;
            for (uint64_t i = 0; i < n && !b.bad; i++) { uint64_t v = vbr(&b, 6); if (plain) { if (v < 32 || v > 126) plain = false; else old[i] = (char)v; } }
            if (kind != 2 || !inside) continue;
            if (b.bad || !plain) return -1;
            if (!strstr(old, "-macos")) return 0;
            if (!target(old, made, simulator)) return -1;
            for (uint64_t i = 0; i < n; i++) {      // each character is two groups of six bits
                unsigned v = (unsigned char)made[i], x = (v & 31) | 32 | v >> 5 << 6;
                for (unsigned k = 0; k < 12; k++) { uint64_t p = from + 12 * i + k; d[p >> 3] = (uint8_t)((d[p >> 3] & ~(1u << (p & 7))) | (x >> k & 1) << (p & 7)); }
            }
            return 1;
        } else return -1;
    }
    return -1;
}

bool shaders_of_mac(const uint8_t *d, size_t size) { return size >= 88 && !memcmp(d, "MTLB", 4) && d[5] & 0x80; }

int shaders_for_ios(uint8_t *d, size_t size, bool simulator) {
    if (!shaders_of_mac(d, size)) return -1;
    uint64_t from, length;
    memcpy(&from, d + 72, 8);
    memcpy(&length, d + 80, 8);
    if (from > size || length > size - from) return -1;
    int changed = 0;
    for (uint64_t i = from, end = from + length; i + 4 <= end; i += 4) {        // each function's code starts at a multiple of 4
        if (memcmp(d + i, "BC\xC0\xDE", 4)) continue;
        int r = module(d + i, end - i, simulator);
        if (r < 0) return -1;
        changed += r;
    }
    d[5] &= 0x7F;
    if (d[11] & 0x80) d[11] = simulator ? 0x87 : 0x82;       // newer files name the system here too
    return changed;
}
