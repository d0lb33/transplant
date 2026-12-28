/* A 64-bit Direct3D 12 program whose shaders are not in the app: the app has to make them (w64/d3d12_made.h). Methods are called by their place in
   the Windows method tables. What needs a pipeline that is not ready yet is left out, so it asks again until the numbers are there. */
typedef unsigned U; typedef unsigned long long U64; typedef unsigned char B;
#define API(t) __declspec(dllimport) t
API(U) D3D12CreateDevice(void *, U, const B *, void **);
API(void *) GetStdHandle(U);
API(int) WriteFile(void *, const void *, U, U *, void *);
API(void) ExitProcess(U);
API(void) Sleep(U);
int _fltused;
void *memset(void *d, int c, U64 n) { volatile B *p = d; while (n--) *p++ = (B)c; return d; }
void *memcpy(void *d, const void *s, U64 n) { volatile B *p = d; const B *q = s; while (n--) *p++ = *q++; return d; }
#include "made.h"       /* the compiled shaders and their root signature */
#define CALL(type, object, slot, ...) ((type (*)(void *, __VA_ARGS__))(*(void ***)(object))[slot])
#define CALL0(type, object, slot) ((type (*)(void *))(*(void ***)(object))[slot])
static void say(const char *s) { U n = 0, w; while (s[n]) n++; WriteFile(GetStdHandle((U)-12), s, n, &w, 0); }
static const B device_id[16] = {0xf1, 0x19, 0x98, 0x18, 0xb6, 0x1d, 0x57, 0x4b, 0xbe, 0x54, 0x18, 0x21, 0x33, 0x9b, 0x85, 0xf7};
static void *d, *queue, *alloc, *list, *fence; static U64 turn;

static void *resource(U heap, U kind, U64 w, U h, U format, U flags, U state) {
    U hp[5] = {heap, 0, 0, 1, 1}; B r[56] = {0}; void *o = 0; *(U *)r = kind; *(U64 *)(r + 16) = w; *(U *)(r + 24) = h; r[28] = r[30] = 1; *(U *)(r + 32) = format; *(U *)(r + 36) = 1; *(U *)(r + 44) = kind == 1; *(U *)(r + 48) = flags;
    return CALL(U, d, 27, U *, U, void *, U, void *, const B *, void **)(d, hp, 0, r, state, 0, device_id, &o) ? 0 : o; }
static void barrier(void *r, U from, U to) { struct { U type, flags; void *r; U sub, from, to; } b = {0, 0, r, ~0u, from, to}; CALL(void, list, 26, U, void *)(list, 1, &b); }
static int done(void) {
    if (CALL0(U, list, 9)(list)) return 0;
    CALL(void, queue, 10, U, void **)(queue, 1, &list); CALL(U, queue, 14, void *, U64)(queue, fence, ++turn);
    for (int i = 0; i < 5000 && CALL0(U64, fence, 8)(fence) < turn; i++) Sleep(1);
    return CALL0(U64, fence, 8)(fence) >= turn; }

static int drawn(void) {
    void *rs = 0, *cs = 0, *ps = 0, *heap = 0; U qd[4] = {0};
    if (D3D12CreateDevice(0, 0xb000, device_id, &d) || !d) return 1;
    if (CALL(U, d, 8, U *, const B *, void **)(d, qd, device_id, &queue) || CALL(U, d, 9, U, const B *, void **)(d, 0, device_id, &alloc) || CALL(U, d, 36, U64, U, const B *, void **)(d, 0, 0, device_id, &fence)) return 2;
    if (CALL(U, d, 16, U, const void *, U64, const B *, void **)(d, 0, root, sizeof root, device_id, &rs)) return 3;
    struct { void *rs; const void *code; U64 n, rest[4]; } c = {rs, compute, sizeof compute};
    if (CALL(U, d, 11, void *, const B *, void **)(d, &c, device_id, &cs) || !cs) return 4;
    static B g[656]; *(void **)g = rs; *(const void **)(g + 8) = vertex; *(U64 *)(g + 16) = sizeof vertex; *(const void **)(g + 24) = pixel; *(U64 *)(g + 32) = sizeof pixel;
    for (int i = 0; i < 8; i++) g[128 + 40 * i + 36] = 15;
    *(U *)(g + 448) = ~0u; *(U *)(g + 452) = 3; *(U *)(g + 456) = 1; *(U *)(g + 476) = 1; *(U *)(g + 572) = 3; *(U *)(g + 576) = 1; *(U *)(g + 580) = 28; *(U *)(g + 616) = 1;
    if (CALL(U, d, 10, void *, const B *, void **)(d, g, device_id, &ps) || !ps) return 5;
    void *out = resource(1, 1, 256, 1, 0, 4, 8), *back = resource(3, 1, 256, 1, 0, 0, 0x400), *target = resource(1, 3, 64, 64, 28, 1, 4), *shown = resource(3, 1, 256 * 64, 1, 0, 0, 0x400);
    if (!out || !back || !target || !shown) return 6;
    U hd[4] = {2, 1}; U64 view = 0; if (CALL(U, d, 14, U *, const B *, void **)(d, hd, device_id, &heap)) return 7;
    CALL(void, heap, 9, U64 *)(heap, &view); CALL(void, d, 20, void *, void *, U64)(d, target, 0, view);
    if (CALL(U, d, 12, U, U, void *, void *, const B *, void **)(d, 0, 0, alloc, 0, device_id, &list)) return 8;
    struct { float at[2]; U times, add; } frame = {{0.5f, 0.2f}, 4, 7}; int wrong = 9;
    for (int again = 0; again < 60; again++) {
        U64 va = CALL0(U64, out, 11)(out);
        CALL(void, list, 25, void *)(list, cs); CALL(void, list, 29, void *)(list, rs); CALL(void, list, 35, U, U, const void *, U)(list, 0, 4, &frame, 0); CALL(void, list, 41, U, U64)(list, 1, va); CALL(void, list, 14, U, U, U)(list, 1, 1, 1);
        barrier(out, 8, 0x800); CALL(void, list, 17, void *, void *)(list, back, out); barrier(out, 0x800, 8);
        float port[6] = {0, 0, 64, 64, 0, 1}, black[4] = {0}; int box[4] = {0, 0, 64, 64};
        CALL(void, list, 25, void *)(list, ps); CALL(void, list, 30, void *)(list, rs); CALL(void, list, 36, U, U, const void *, U)(list, 0, 4, &frame, 0); CALL(void, list, 42, U, U64)(list, 1, va);
        CALL(void, list, 21, U, float *)(list, 1, port); CALL(void, list, 22, U, int *)(list, 1, box); CALL(void, list, 20, U)(list, 4); CALL(void, list, 46, U, U64 *, int, void *)(list, 1, &view, 0, 0); CALL(void, list, 48, U64, float *, U, void *)(list, view, black, 0, 0);
        CALL(void, list, 12, U, U, U, U)(list, 3, 1, 0, 0);
        barrier(target, 4, 0x800); struct { void *r; U type, pad; U64 at; U format, w, h, deep, pitch, more; } to = {shown, 1, 0, 0, 28, 64, 64, 1, 256}, from = {target, 0};
        CALL(void, list, 16, void *, U, U, U, void *, void *)(list, &to, 0, 0, 0, &from, 0); barrier(target, 0x800, 4);
        if (!done()) return 10;
        U *n = 0; B *p = 0; if (CALL(U, back, 8, U, void *, void **)(back, 0, 0, (void **)&n) || CALL(U, shown, 8, U, void *, void **)(shown, 0, 0, (void **)&p)) return 11;
        const B *left = p + 32 * 256 + 4 * 5, *right = p + 32 * 256 + 4 * 60;
        if (n[16] != 1) wrong = 12; else if (n[0] != 7 || n[1] != 13 || n[15] != 97 || !n[17] || n[17] % 16) return 13;
        else if (!left[3] || !left[0]) wrong = 14; else if (left[0] != 255 || left[1] || left[2] != 51 || right[0] != 51 || right[1] != 255 || right[2]) return 15; else return 0;
        Sleep(100); if (CALL0(U, alloc, 8)(alloc) || CALL(U, list, 10, void *, void *)(list, alloc, 0)) return 16;
    }
    return wrong;
}
void entry(void) {
    int f = drawn(); char end[] = "shaders12: failed at 00\n"; end[21] += (char)(f / 10); end[22] += (char)(f % 10);
    say(f ? end : "shaders12: passed\n"); Sleep(1000); ExitProcess((U)f);
}
