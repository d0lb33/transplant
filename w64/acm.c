/* The Audio Compression Manager (msacm32.dll): Windows' own PCM converter, between rates, 8 and 16 bits, mono and stereo.
   Compressed formats are answered "not possible", as on a Windows that has no codec for them. */
#include "w64.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define A(n, ...) W64(MSACM32, n, uint32_t, __VA_ARGS__)
enum { BAD_HANDLE = 5, NO_MEMORY = 7, BAD_FLAG = 10, BAD_PARAMETER = 11, NOT_POSSIBLE = 512, UNPREPARED = 514, PREPARED = 0x20000, DONE = 0x10000 };
#pragma pack(push, 1)
typedef struct { uint16_t tag, channels; uint32_t rate, per_second; uint16_t align, bits, extra; } wave;
#pragma pack(pop)
typedef struct { uint32_t size, status; uint64_t user; const uint8_t *src; uint32_t src_n, src_used; uint64_t src_user; uint8_t *dst; uint32_t dst_n, dst_used; uint64_t dst_user; } header;
typedef struct { uint32_t tag; wave s, d; uint64_t at; int16_t last[2]; int begun; } stream;   /* at: where the next frame lies in the input to come, in parts of the output's rate */
#define TAG 0x6d636120u
static int plain(const wave *w) { return w && w->tag == 1 && (w->channels == 1 || w->channels == 2) && (w->bits == 8 || w->bits == 16) && w->rate && w->rate <= 1000000 && w->align == w->channels * w->bits / 8; }
static stream *its(void *h) { stream *s = h; return s && s->tag == TAG ? s : 0; }
static void get(const wave *w, const uint8_t *p, int16_t o[2]) {
    for (int c = 0; c < 2; c++) { int k = c < w->channels ? c : 0; if (w->bits == 8) o[c] = (int16_t)((p[k] - 128) * 256); else memcpy(&o[c], p + 2 * k, 2); } }
static void put(const wave *w, uint8_t *p, const int32_t v[2]) {
    for (int c = 0; c < w->channels; c++) { int16_t x = (int16_t)(w->channels == 1 ? (v[0] + v[1]) / 2 : v[c]); if (w->bits == 8) p[c] = (uint8_t)((x >> 8) + 128); else memcpy(p + 2 * c, &x, 2); } }

A(acmFormatSuggest, void *driver, const wave *s, wave *d, uint32_t n, uint32_t flags) {
    if (!s || !d || n < 16) return BAD_PARAMETER; if (flags & ~0xf0000u) return BAD_FLAG; if (!plain(s)) return NOT_POSSIBLE;
    wave o = {1, flags & 0x20000 ? d->channels : s->channels, flags & 0x40000 ? d->rate : s->rate, 0, 0, flags & 0x80000 ? d->bits : s->bits, 0};
    o.align = (uint16_t)(o.channels * o.bits / 8); o.per_second = o.rate * o.align; if ((flags & 0x10000 && d->tag != 1) || !plain(&o)) return NOT_POSSIBLE;
    memcpy(d, &o, n < sizeof o ? 16 : sizeof o); return 0; }
A(acmStreamOpen, void **h, void *driver, const wave *s, const wave *d, void *filter, uint64_t callback, uint64_t instance, uint32_t flags) {
    if (!s || !d || (!h && !(flags & 1))) return BAD_PARAMETER; if (h) *h = 0; if (filter || (flags & 2) || !plain(s) || !plain(d)) return NOT_POSSIBLE;   /* 2: converted later, on another thread */
    if (flags & 1) return 0; stream *x = calloc(1, sizeof *x); if (!x) return NO_MEMORY; x->tag = TAG; memcpy(&x->s, s, 16); memcpy(&x->d, d, 16); *h = x; return 0; }
A(acmStreamClose, void *h, uint32_t flags) { stream *s = its(h); if (!s) return BAD_HANDLE; s->tag = 0; free(s); return 0; }
A(acmStreamReset, void *h, uint32_t flags) { stream *s = its(h); if (!s) return BAD_HANDLE; s->at = 0; s->begun = 0; return 0; }
A(acmStreamSize, void *h, uint32_t in, uint32_t *out, uint32_t flags) {
    stream *s = its(h); if (!s) return BAD_HANDLE; if (!out) return BAD_PARAMETER; *out = 0; if (flags > 1) return BAD_FLAG;
    uint64_t r = flags ? (uint64_t)(in / s->d.align) * s->s.rate / s->d.rate * s->s.align : ((uint64_t)(in / s->s.align) * s->d.rate + s->s.rate - 1) / s->s.rate * s->d.align;
    if (!r || r > UINT32_MAX) return NOT_POSSIBLE; *out = (uint32_t)r; return 0; }
A(acmStreamPrepareHeader, void *h, header *b, uint32_t flags) { if (!its(h)) return BAD_HANDLE; if (!b || b->size < sizeof *b || !b->src || !b->dst) return BAD_PARAMETER; b->status = (b->status & ~(uint32_t)DONE) | PREPARED; return 0; }
A(acmStreamUnprepareHeader, void *h, header *b, uint32_t flags) { if (!its(h)) return BAD_HANDLE; if (!b || b->size < sizeof *b) return BAD_PARAMETER; if (!(b->status & PREPARED)) return UNPREPARED; b->status &= ~(uint32_t)PREPARED; return 0; }
A(acmStreamConvert, void *h, header *b, uint32_t flags) {
    stream *s = its(h); if (!s) return BAD_HANDLE; if (!b || b->size < sizeof *b) return BAD_PARAMETER; if (!(b->status & PREPARED)) return UNPREPARED;
    if (flags & 0x10) { s->at = 0; s->begun = 0; }   /* a new sound starts here */
    uint64_t n = b->src_n / s->s.align, room = b->dst_n / s->d.align, k = 0, dr = s->d.rate, sr = s->s.rate, at = s->at, end = n * dr; int same = dr == sr;
    if (n && !s->begun) { get(&s->s, b->src, s->last); s->begun = 1; }
    for (; at < end && k < room; at += sr, k++) {   /* between the frame before and this one: the next buffer is not here yet */
        uint64_t i = at / dr; int64_t f = (int64_t)(at % dr); int16_t p[2], q[2]; int32_t v[2]; get(&s->s, b->src + i * s->s.align, q); if (i) get(&s->s, b->src + (i - 1) * s->s.align, p); else memcpy(p, s->last, 4);
        for (int c = 0; c < 2; c++) v[c] = same ? q[c] : (int32_t)(p[c] + (q[c] - p[c]) * f / (int64_t)dr);
        put(&s->d, b->dst + k * s->d.align, v); }
    uint64_t used = at / dr < n ? at / dr : n; if (used) get(&s->s, b->src + (used - 1) * s->s.align, s->last); s->at = at - used * dr;
    b->src_used = (uint32_t)(used * s->s.align); b->dst_used = (uint32_t)(k * s->d.align); b->status |= DONE; return 0; }
