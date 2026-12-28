/* Little Sprout: the small Windows game that comes with Transplant, so that someone can try it before adding a game of their own.
 * Catch the rain and the plant grows. Three sparks and it starts over. Arrow keys, A and D, or a controller.
 * make.sh builds it. kit.h is that of the test games: a Direct3D 9 picture made of rectangles, and no C runtime. */
#include "../../tests/ios/library/kit.h"

enum { SKY = 24, MAX = 400, DROPS = 7, GROUND = 610 };
static int rows[MAX][4], used;
static void flush(u32 color) { if (used) CALL(dev, 43, used, rows, 1, color, 0, 0); used = 0; }
static void row(int x, int y, int w, int h) {
    if (x < 0) w += x, x = 0;
    if (y < 0) h += y, y = 0;
    if (x + w > WIDE) w = WIDE - x;
    if (y + h > HIGH) h = HIGH - y;
    if (w <= 0 || h <= 0 || used == MAX) return;
    rows[used][0] = x; rows[used][1] = y; rows[used][2] = x + w; rows[used++][3] = y + h;
}
static int root(int n) { int r = 0; for (int b = 1 << 14; b; b >>= 1) if ((r + b) * (r + b) <= n) r += b; return r; }
static void disc(int x, int y, int r, u32 color) { for (int i = -r; i < r; i += 2) { int w = root(r * r - i * i); row(x - w, y + i, 2 * w, 2); } flush(color); }
static u32 mix(u32 a, u32 b, int at, int of) {
    u32 c = 0xff000000;
    for (int i = 0; i < 24; i += 8) { int p = a >> i & 255, q = b >> i & 255; c |= (u32)(p + (q - p) * at / of) << i; }
    return c;
}
/* A leaf from its stem at x, y: way is -1 or 1. Full in the middle, and it rises to its tip. */
static void leaf(int x, int y, int size, int way, u32 color) {
    for (int i = 0; i < size; i += 2) {
        int half = 2 * i * (size - i) / (size * 2) + 2, up = i * i / (2 * size) + i / 4;
        row(way > 0 ? x + i : x - i - 2, y - up - half, 2, 2 * half);
    }
    flush(color);
}
/* The controller's pad as a pot, with the plant that has grown in it so far. */
static void sprout(int x, int grown, u32 now) {
    int y = GROUND - 70, tall = 20 + (grown > 12 ? 12 : grown) * 15, sway = (int)(now / 300 % 8); sway = sway < 4 ? sway : 7 - sway;
    row(x - 4, y - tall, 8, tall); flush(0xff2f9e57);
    for (int i = 0; i <= grown / 3 && i < 5; i++) {
        int at = y - 14 - i * 38, size = 64 - i * 6 + sway;
        if (at < y - tall - 6) break;
        leaf(x, at, size, -1, 0xff3fbf63); leaf(x, at - 12, size + 10, 1, 0xff8fe356);
    }
    if (grown >= 12) { for (int i = 0; i < 5; i++) { static const int d[5][2] = {{0, -20}, {19, -6}, {12, 16}, {-12, 16}, {-19, -6}}; disc(x + d[i][0], y - tall + d[i][1], 14, 0xffff7fa8); } disc(x, y - tall, 12, 0xffffe08a); }
    row(x - 72, y, 144, 46); row(x - 23, y - 14, 46, 98); flush(0xff2b2647);
    for (int i = 0; i < 14; i++) { row(x - 58 + i, y + 23 - i, 1, 2 * i + 1); row(x + 57 - i, y + 23 - i, 1, 2 * i + 1); } flush(0xff8e84b8);
}

void __stdcall entry(void) {
    say("little sprout: started\n");
    open_game("Little Sprout");
    int x = WIDE / 2, grown = 0, sparks = 0, flash = 0; u32 score = 0, top = best(0), last = GetTickCount(), rest = 0;
    struct { int x, y, speed, hot; } drop[DROPS];
    seed = last | 1;
    for (int i = 0; i < DROPS; i++) { drop[i].x = 80 + chance(WIDE - 160); drop[i].y = -(int)chance(900); drop[i].speed = 4 + chance(3); drop[i].hot = 0; }
    for (;;) {
        u32 now = GetTickCount(); rest += now - last; last = now;
        if (rest > 100) rest = 100;
        for (; rest >= 16; rest -= 16) {                /* the same speed on a screen of any rate */
            PAD p = {0}; int go = 0;
            if (!XInputGetState(0, &p)) go = p.lx / 2300 + (p.buttons & 8 ? 14 : 0) - (p.buttons & 4 ? 14 : 0);
            if (GetAsyncKeyState(0x25) < 0 || GetAsyncKeyState('A') < 0) go -= 12;
            if (GetAsyncKeyState(0x27) < 0 || GetAsyncKeyState('D') < 0) go += 12;
            x += go > 14 ? 14 : go < -14 ? -14 : go;
            if (x < 90) x = 90;
            if (x > WIDE - 90) x = WIDE - 90;
            if (flash) flash--;
            for (int i = 0; i < DROPS; i++) {
                drop[i].y += drop[i].speed + (int)score / 25;
                int caught = drop[i].y > GROUND - 90 && drop[i].y < GROUND && drop[i].x > x - 92 && drop[i].x < x + 92;
                if (caught && drop[i].hot) { flash = 14; if (++sparks == 3) { top = best(score); score = 0; sparks = 0; grown = 0; } }
                else if (caught) { score++; grown++; beep(); }
                if (caught || drop[i].y > GROUND + 30) { drop[i].x = 80 + chance(WIDE - 160); drop[i].y = -40 - (int)chance(500); drop[i].speed = 4 + chance(4); drop[i].hot = !chance(5); }
            }
        }
        for (int i = 0; i < SKY; i++) CALL(dev, 43, 1, ((int[4]){0, i * HIGH / SKY, WIDE, (i + 1) * HIGH / SKY}), 1, mix(flash ? 0xffff5a4a : 0xffe8366f, 0xffffa05c, i, SKY), 0, 0);
        disc(WIDE / 2, 520, 250, 0xffffd98a);
        for (int i = 0; i < WIDE; i += 8) { int d = i - WIDE / 2; row(i, GROUND - 10 + d * d / 9000, 8, HIGH); } flush(0xff4a2a5c);
        for (int i = 0; i < DROPS; i++) {
            int a = drop[i].x, b = drop[i].y; u32 c = drop[i].hot ? 0xffffe9a0 : 0xffd8f4ff;
            if (b < -40) continue;
            for (int k = 0; k < 16; k += 2) row(a - k / 2, b - 26 + k, k + 1, 2);
            flush(c); disc(a, b, 11, c);
            if (drop[i].hot) disc(a, b + 1, 6, 0xffff5a3a);
        }
        sprout(x, grown, now);
        letters(60, 40, 7, 0xffffffff, "RAIN"); number(190, 40, 7, 0xffffffff, score);
        letters(WIDE - 330, 40, 7, 0xffffe0c8, "BEST"); number(WIDE - 200, 40, 7, 0xffffe0c8, top);
        for (int i = 0; i < 3; i++) disc(WIDE / 2 - 40 + 40 * i, 58, 12, i < 3 - sparks ? 0xff8fe356 : 0xff8a3a58);
        if (!score && !grown) letters(WIDE / 2 - 252, 150, 6, 0xffffffff, "CATCH THE RAIN AND GROW");
        next_frame();
    }
}
