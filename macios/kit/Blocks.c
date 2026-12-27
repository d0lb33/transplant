/* Every Mac's GPU reads BC textures, and Mac games are full of them. iPhones have them since the A17 Pro. For the others
 * a texture is made with plain pixels, and what the game puts in it is decoded here. tests/ios/test_mac_kit.py holds this
 * against a Mac's own GPU. */
#include "Blocks.h"
#include <string.h>

int blocks_in(int kind) { return kind == 1 || kind == 4 || kind == 14 ? 8 : 16; }
int blocks_out(int kind) { return kind == 4 || kind == 14 ? 1 : kind == 5 || kind == 15 ? 2 : 4; }

static void colors(const uint8_t *b, uint8_t *o, bool three) {
    unsigned c0 = b[0] | b[1] << 8, c1 = b[2] | b[3] << 8;
    int p[4][4];
    for (int i = 0; i < 2; i++) {
        unsigned c = i ? c1 : c0;
        int r = c >> 11, g = c >> 5 & 63, l = c & 31;
        p[i][0] = r << 3 | r >> 2; p[i][1] = g << 2 | g >> 4; p[i][2] = l << 3 | l >> 2; p[i][3] = 255;
    }
    for (int k = 0; k < 3; k++) {
        if (c0 > c1 || !three) { p[2][k] = (2 * p[0][k] + p[1][k] + 1) / 3; p[3][k] = (p[0][k] + 2 * p[1][k] + 1) / 3; }
        else { p[2][k] = (p[0][k] + p[1][k] + 1) / 2; p[3][k] = 0; }
    }
    p[2][3] = 255; p[3][3] = c0 > c1 || !three ? 255 : 0;
    for (int i = 0; i < 16; i++) for (int k = 0; k < 4; k++) o[4 * i + k] = (uint8_t)p[b[4 + i / 4] >> 2 * (i & 3) & 3][k];
}
static void ramp(const uint8_t *b, uint8_t *o, int step, bool sign) {
    int p[8];
    int a = sign ? (int8_t)b[0] : b[0], c = sign ? (int8_t)b[1] : b[1], low = sign ? -127 : 0, high = sign ? 127 : 255;
    bool more = a > c;
    if (sign) { if (a < -127) a = -127; if (c < -127) c = -127; }
    p[0] = a; p[1] = c;
    #define MIX(n, i) (sign ? (int)(((n) - (i)) * a + (i) * c + (((n) - (i)) * a + (i) * c >= 0 ? (n) / 2 : -(n) / 2)) / (n) : (((n) - (i)) * a + (i) * c + (n) / 2) / (n))
    if (more) for (int i = 1; i < 7; i++) p[i + 1] = MIX(7, i);
    else { for (int i = 1; i < 5; i++) p[i + 1] = MIX(5, i); p[6] = low; p[7] = high; }
    uint64_t bits = 0;
    for (int i = 0; i < 6; i++) bits |= (uint64_t)b[2 + i] << 8 * i;
    for (int i = 0; i < 16; i++) o[i * step] = (uint8_t)p[bits >> 3 * i & 7];
}

// ---- BC7 -----------------------------------------------------------------------------------------------------------

static const uint16_t two[64] = {
    0xCCCC, 0x8888, 0xEEEE, 0xECC8, 0xC880, 0xFEEC, 0xFEC8, 0xEC80, 0xC800, 0xFFEC, 0xFE80, 0xE800, 0xFFE8, 0xFF00, 0xFFF0, 0xF000,
    0xF710, 0x008E, 0x7100, 0x08CE, 0x008C, 0x7310, 0x3100, 0x8CCE, 0x088C, 0x3110, 0x6666, 0x366C, 0x17E8, 0x0FF0, 0x718E, 0x399C,
    0xAAAA, 0xF0F0, 0x5A5A, 0x33CC, 0x3C3C, 0x55AA, 0x9696, 0xA55A, 0x73CE, 0x13C8, 0x324C, 0x3BDC, 0x6996, 0xC33C, 0x9966, 0x0660,
    0x0272, 0x04E4, 0x4E40, 0x2720, 0xC936, 0x936C, 0x39C6, 0x639C, 0x9336, 0x9CC6, 0x817E, 0xE718, 0xCCF0, 0x0FCC, 0x7744, 0xEE22};
static const uint32_t three[64] = {
    0xAA685050, 0x6A5A5040, 0x5A5A4200, 0x5450A0A8, 0xA5A50000, 0xA0A05050, 0x5555A0A0, 0x5A5A5050, 0xAA550000, 0xAA555500, 0xAAAA5500, 0x90909090, 0x94949494,
    0xA4A4A4A4, 0xA9A59450, 0x2A0A4250, 0xA5945040, 0x0A425054, 0xA5A5A500, 0x55A0A0A0, 0xA8A85454, 0x6A6A4040, 0xA4A45000, 0x1A1A0500, 0x0050A4A4, 0xAAA59090,
    0x14696914, 0x69691400, 0xA08585A0, 0xAA821414, 0x50A4A450, 0x6A5A0200, 0xA9A58000, 0x5090A0A8, 0xA8A09050, 0x24242424, 0x00AA5500, 0x24924924, 0x24499224,
    0x50A50A50, 0x500AA550, 0xAAAA4444, 0x66660000, 0xA5A0A5A0, 0x50A050A0, 0x69286928, 0x44AAAA44, 0x66666600, 0xAA444444, 0x54A854A8, 0x95809580, 0x96969600,
    0xA85454A8, 0x80959580, 0xAA141414, 0x96960000, 0xAAAA1414, 0xA05050A0, 0xA0A5A5A0, 0x96000000, 0x40804080, 0xA9A8A9A8, 0xAAAAAA44, 0x2A4A5254};
static const uint8_t anchor2[64] = {15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 2, 8, 2, 2, 8, 8, 15, 2, 8, 2, 2, 8, 8, 2, 2,
    15, 15, 6, 8, 2, 8, 15, 15, 2, 8, 2, 2, 2, 15, 15, 6, 6, 2, 6, 8, 15, 15, 2, 2, 15, 15, 15, 15, 15, 2, 2, 15};
static const uint8_t anchor3a[64] = {3, 3, 15, 15, 8, 3, 15, 15, 8, 8, 6, 6, 6, 5, 3, 3, 3, 3, 8, 15, 3, 3, 6, 10, 5, 8, 8, 6, 8, 5, 15, 15,
    8, 15, 3, 5, 6, 10, 8, 15, 15, 3, 15, 5, 15, 15, 15, 15, 3, 15, 5, 5, 5, 8, 5, 10, 5, 10, 8, 13, 15, 12, 3, 3};
static const uint8_t anchor3b[64] = {15, 8, 8, 3, 15, 15, 3, 8, 15, 15, 15, 15, 15, 15, 15, 8, 15, 8, 15, 3, 15, 8, 15, 8, 3, 15, 6, 10, 15, 15, 10, 8,
    15, 3, 15, 10, 10, 8, 9, 10, 6, 15, 8, 15, 3, 6, 6, 8, 15, 3, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 3, 15, 15, 8};
static const uint8_t weights[5][16] = {{0}, {0}, {0, 21, 43, 64}, {0, 9, 18, 27, 37, 46, 55, 64}, {0, 4, 9, 13, 17, 21, 26, 30, 34, 38, 43, 47, 51, 55, 60, 64}};
typedef struct { uint8_t parts, choose, turn, pick, color, alpha, each, shared, index, second; } Mode;
static const Mode modes[8] = {{3, 4, 0, 0, 4, 0, 1, 0, 3, 0}, {2, 6, 0, 0, 6, 0, 0, 1, 3, 0}, {3, 6, 0, 0, 5, 0, 0, 0, 2, 0}, {2, 6, 0, 0, 7, 0, 1, 0, 2, 0},
    {1, 0, 2, 1, 5, 6, 0, 0, 2, 3}, {1, 0, 2, 0, 7, 8, 0, 0, 2, 2}, {1, 0, 0, 0, 7, 7, 1, 0, 4, 0}, {2, 6, 0, 0, 5, 5, 1, 0, 2, 0}};
static unsigned take(const uint8_t *b, unsigned *at, unsigned n) {
    unsigned v = 0;
    for (unsigned i = 0; i < n; i++, (*at)++) v |= (unsigned)(b[*at >> 3] >> (*at & 7) & 1) << i;
    return v;
}
static void bc7(const uint8_t *b, uint8_t *o) {
    unsigned at = 0, m = 0;
    while (m < 8 && !take(b, &at, 1)) m++;
    if (m == 8) { memset(o, 0, 64); return; }
    const Mode *k = &modes[m];
    unsigned shape = take(b, &at, k->choose), turn = take(b, &at, k->turn), pick = take(b, &at, k->pick), ends = 2u * k->parts;
    unsigned e[6][4];
    for (int c = 0; c < 3; c++) for (unsigned i = 0; i < ends; i++) e[i][c] = take(b, &at, k->color);
    for (unsigned i = 0; i < ends; i++) e[i][3] = k->alpha ? take(b, &at, k->alpha) : 255;
    unsigned low[6] = {0};
    if (k->each) for (unsigned i = 0; i < ends; i++) low[i] = take(b, &at, 1);
    if (k->shared) for (unsigned i = 0; i < ends; i += 2) low[i] = low[i + 1] = take(b, &at, 1);
    unsigned extra = k->each || k->shared;
    for (unsigned i = 0; i < ends; i++) for (int c = 0; c < (k->alpha ? 4 : 3); c++) {
        unsigned n = (c < 3 ? k->color : k->alpha) + extra, v = extra ? e[i][c] << 1 | low[i] : e[i][c];
        v <<= 8 - n;
        e[i][c] = v | v >> n;
    }
    unsigned part[16], first[16], other[16] = {0};
    for (int i = 0; i < 16; i++) part[i] = k->parts == 1 ? 0 : k->parts == 2 ? two[shape] >> i & 1 : three[shape] >> 2 * i & 3;
    for (int i = 0; i < 16; i++) {
        bool anchor = !i || (k->parts == 2 && i == anchor2[shape]) || (k->parts == 3 && (i == anchor3a[shape] || i == anchor3b[shape]));
        first[i] = take(b, &at, k->index - anchor);
    }
    if (k->second) for (int i = 0; i < 16; i++) other[i] = take(b, &at, k->second - !i);
    for (int i = 0; i < 16; i++) {
        const unsigned *x = e[2 * part[i]], *y = e[2 * part[i] + 1];
        unsigned cw = weights[k->index][first[i]], aw = k->second ? weights[k->second][other[i]] : cw;
        if (pick) { unsigned t = cw; cw = aw; aw = t; }
        uint8_t *p = o + 4 * i;
        for (int c = 0; c < 4; c++) { unsigned w = c < 3 ? cw : aw; p[c] = (uint8_t)(((64 - w) * x[c] + w * y[c] + 32) >> 6); }
        if (turn) { uint8_t t = p[3]; p[3] = p[turn - 1]; p[turn - 1] = t; }
    }
}

void blocks_decode(int kind, const uint8_t *from, size_t from_row, uint8_t *to, size_t to_row, int width, int height) {
    int in = blocks_in(kind), size = blocks_out(kind);
    for (int y = 0; y < height; y += 4, from += from_row) for (int x = 0; x < width; x += 4) {
        const uint8_t *b = from + (size_t)(x / 4) * in;
        uint8_t o[64];
        switch (kind) {
            case 1: colors(b, o, true); break;
            case 2: colors(b + 8, o, false); for (int i = 0; i < 16; i++) o[4 * i + 3] = (b[i / 2] >> 4 * (i & 1) & 15) * 17; break;
            case 3: colors(b + 8, o, false); ramp(b, o + 3, 4, false); break;
            case 4: case 14: ramp(b, o, 1, kind == 14); break;
            case 5: case 15: ramp(b, o, 2, kind == 15); ramp(b + 8, o + 1, 2, kind == 15); break;
            default: bc7(b, o);
        }
        int w = width - x < 4 ? width - x : 4, h = height - y < 4 ? height - y : 4;
        for (int r = 0; r < h; r++) memcpy(to + (size_t)(y + r) * to_row + (size_t)x * size, o + 4 * r * size, (size_t)w * size);
    }
}
