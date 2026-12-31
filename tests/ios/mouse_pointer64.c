// The mouse as pointer messages (w64/mouse_pointer.h)
#undef NDEBUG
#include <assert.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
typedef struct { void *h; uint32_t m, pad; uint64_t w; int64_t l; uint32_t t; int32_t x, y; } msg64;
static int last; static void u32err(int e) { last = e; }
#define U(n, r, ...) static r n(__VA_ARGS__)
#include "../../w64/mouse_pointer.h"
static int win; static msg64 give(uint32_t m, uint64_t w) { msg64 o = {.h = &win, .m = m, .w = w, .l = 20 << 16 | 10, .t = 77}; as_pointer(&o, 110, -5); return o; }
#define FLAGS(o) ((uint32_t)((o).w >> 16))
int main(void) {
    uint8_t info[96]; msg64 o = give(0x201, 1), was; assert(!asked_for(0x200, 0x245, 0x24f) && o.m == 0x201 && o.w == 1 && !IsMouseInPointerEnabled() && !GetPointerInfo(1, info) && last == 87);   /* nothing changes for one that does not ask */
    assert(EnableMouseInPointer(1) && IsMouseInPointerEnabled() && EnableMouseInPointer(1)); assert(!EnableMouseInPointer(0) && last == 5 && IsMouseInPointerEnabled());
    assert(asked_for(0x200, 0x245, 0x24f) && asked_for(0x100, 0x100, 0x109) && !asked_for(0x200, 0x100, 0x109));
    o = give(0x200, 0); assert(o.m == 0x245 && (o.w & 0xffff) == 1 && FLAGS(o) == 0x2002 && (int16_t)o.l == 110 && (int16_t)(o.l >> 16) == -5);
    o = give(0x201, 1); assert(o.m == 0x246 && FLAGS(o) == 0x2016);
    assert(GetPointerInfo(1, info)); uint32_t v[24]; memcpy(v, info, 96); assert(v[0] == 4 && v[1] == 1 && v[3] == 0x12016 && v[8] == 110 && (int32_t)v[9] == -5 && v[16] == 77 && v[17] == 1 && v[22] == 1); void *w; memcpy(&w, info + 24, 8); assert(w == &win);
    assert(!GetPointerInfo(2, info));
    o = give(0x204, 3); assert(o.m == 0x245 && FLAGS(o) == 0x2036);       /* a second button is an update */
    o = give(0x205, 1); assert(o.m == 0x245 && FLAGS(o) == 0x2016);
    msg64 up = give(0x202, 0); assert(up.m == 0x247 && FLAGS(up) == 0x2002);
    o = give(0x203, 1); assert(o.m == 0x246); assert(from_pointer(&win, o.m, o.w, o.l, &was) && was.m == 0x203 && was.w == 1 && was.l == (20 << 16 | 10));
    assert(from_pointer(&win, up.m, up.w, up.l, &was) && was.m == 0x202); assert(!from_pointer(&win, 0x247, 99, 0, &was));
    o = give(0x20b, 0x20 | 1 << 16); assert(o.m == 0x246 && FLAGS(o) == 0x2086); o = give(0x20b, 0x60 | 2 << 16); assert(o.m == 0x245 && FLAGS(o) == 0x2186); o = give(0x20c, 2 << 16); assert(o.m == 0x247);
    o = give(0x20a, 1 | (uint64_t)(uint16_t)-120 << 16); assert(o.m == 0x24e && (int16_t)(o.w >> 16) == -120 && (o.w & 0xffff) == 1); o = give(0x20e, 120 << 16); assert(o.m == 0x24f && (int16_t)(o.w >> 16) == 120);
    o = give(0x100, 65); assert(o.m == 0x100); puts("ok"); return 0; }
