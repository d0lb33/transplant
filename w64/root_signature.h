/* D3D12 serializes offsets from the start of RTS0, not pointers. The public
   descriptor and its nested arrays must live until the reader is released. */
#pragma once
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    uint32_t type;
    union {
        struct { uint32_t count; uint32_t *ranges; } table;
        uint32_t words[3];
    };
    uint32_t visibility;
} rs_param;
typedef struct {
    uint32_t count;
    rs_param *parameters;
    uint32_t sampler_count;
    uint32_t *samplers;
    uint32_t flags;
} rs_desc;
typedef struct { uint32_t version; rs_desc desc; } rs_versioned;
_Static_assert(sizeof(rs_param) == 32 && sizeof(rs_desc) == 40 && sizeof(rs_versioned) == 48, "Windows x64 root signature ABI");

typedef struct {
    const uint8_t *data;
    uint32_t bytes, version, count, samplers, ranges;
} rs_part;
static uint32_t rs_word(const uint8_t *p) {
    uint32_t v;
    memcpy(&v, p, sizeof v);
    return v;
}
static int rs_fits(rs_part r, uint32_t offset, uint32_t count, uint32_t stride) {
    return !(offset & 3) && offset <= r.bytes && count <= (r.bytes - offset) / stride;
}
static int rs_parse(const uint8_t *p, uint64_t n, rs_part *part) {
    if (!p || n < 36 || memcmp(p, "DXBC", 4)) return 0;
    uint32_t size = rs_word(p+24), parts = rs_word(p+28);
    if (size > n || size < 36 || parts > (size-32)/4) return 0;
    for (uint32_t i = 0; i < parts; i++) {
        uint32_t offset = rs_word(p+32+i*4);
        if (offset < 32 + 4*parts || offset > size-8) return 0;
        if (memcmp(p+offset, "RTS0", 4)) continue;
        uint32_t bytes = rs_word(p+offset+4);
        if (bytes < 24 || bytes > size-offset-8) return 0;
        const uint8_t *b = p+offset+8;
        rs_part r = {b, bytes, rs_word(b), rs_word(b+4), rs_word(b+12), 0};
        uint32_t params = rs_word(b+8);
        if (r.version < 1 || r.version > 3 || r.count > 64 || r.samplers > 2048 ||
            !rs_fits(r, params, r.count, 12) ||
            !rs_fits(r, rs_word(b+16), r.samplers, r.version == 3 ? 56 : 52)) return 0;
        uint32_t cost = 0;
        for (uint32_t j = 0; j < r.count; j++) {
            const uint8_t *q = b+params+j*12;
            uint32_t type = rs_word(q), body = rs_word(q+8);
            if (type > 4 || !rs_fits(r, body, 1, type == 0 || (type > 1 && r.version == 1) ? 8 : 12)) return 0;
            if (!type) {
                uint32_t nr = rs_word(b+body);
                if (!rs_fits(r, rs_word(b+body+4), nr, r.version == 1 ? 20 : 24) ||
                    nr > bytes/20 - r.ranges) return 0;
                r.ranges += nr;
                cost++;
            } else {
                uint32_t words = type == 1 ? rs_word(b+body+8) : 2;
                if (words > 64) return 0;
                cost += words;
            }
        }
        if (cost > 64) return 0;
        *part = r;
        return 1;
    }
    return 0;
}

/* Games may pass the pixel shader as the root signature for both stages.
   Compare the serialized signatures, since the two enclosing shaders differ. */
static int rs_same(const void *a, uint64_t an, const void *b, uint64_t bn) {
    rs_part x, y;
    return rs_parse(a, an, &x) && rs_parse(b, bn, &y) &&
           x.bytes == y.bytes && !memcmp(x.data, y.data, x.bytes);
}

/* Keep all requested versions in one allocation. Converting a 1.0 signature
   to 1.1 makes data and descriptors volatile, as required by 1.0 semantics. */
static rs_versioned *rs_decode(rs_part r, unsigned versions) {
    size_t stride = sizeof(rs_param)*r.count + 24ull*r.ranges + 56ull*r.samplers;
    rs_versioned *views = calloc(1, sizeof(*views)*versions + stride*versions);
    if (!views) return NULL;
    const uint8_t *b = r.data;
    for (unsigned v = 1; v <= versions; v++) {
        views[v-1].version = v;
        rs_desc *d = &views[v-1].desc;
        rs_param *params = (void *)((uint8_t *)(views+versions) + (v-1)*stride);
        uint32_t *ranges = (void *)(params+r.count);
        d->count = r.count;
        d->parameters = r.count ? params : NULL;
        d->flags = rs_word(b+20);
        for (unsigned i = 0; i < r.count; i++) {
            const uint8_t *q = b+rs_word(b+8)+12*i;
            const uint8_t *body = b+rs_word(q+8);
            rs_param *a = params+i;
            a->type = rs_word(q);
            a->visibility = rs_word(q+4);
            if (a->type) {
                memcpy(a->words, body, a->type == 1 || (v > 1 && r.version > 1) ? 12 : 8);
                if (a->type != 1 && v > 1 && r.version == 1) a->words[2] = 2;
                continue;
            }
            a->table.count = rs_word(body);
            a->table.ranges = a->table.count ? ranges : NULL;
            const uint8_t *g = b+rs_word(body+4);
            for (uint32_t j = 0; j < a->table.count; j++) {
                memcpy(ranges, g, 16);
                if (v > 1) ranges[4] = r.version > 1 ? rs_word(g+16) : (ranges[0] == 3 ? 1 : 3);
                ranges[v == 1 ? 4 : 5] = rs_word(g+(r.version == 1 ? 16 : 20));
                g += r.version == 1 ? 20 : 24;
                ranges += v == 1 ? 5 : 6;
            }
        }
        d->sampler_count = r.samplers;
        d->samplers = r.samplers ? ranges : NULL;
        for (unsigned i = 0; i < r.samplers; i++)
            memcpy(ranges+i*(v == 3 ? 14 : 13), b+rs_word(b+16)+i*(r.version == 3 ? 56 : 52),
                   v == 3 && r.version == 3 ? 56 : 52);
    }
    return views;
}
