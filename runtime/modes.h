#pragma once
#include <stdint.h>
/* The sizes that a program is told a screen can have, for every version of Direct3D, DirectDraw and Windows' own calls. The Resolution of the app's settings is
   the most. Auto (0) offers what it always did, 1080 lines or 1200: some old programs have room for so many entries and no more. */
#ifdef DAISY_TOUCH_CONTROLLER
#ifdef __cplusplus
extern "C"
#endif
int daisy_lines_told(void);     /* the lines that were chosen, or 0. A launcher always gets 0 (ios/GuestLauncher.m) */
#else
#define daisy_lines_told() 0
#endif
enum { MODES_D3D = 1, MODES_DDRAW = 2, MODES_ROOM = 24 };
/* For programs that know the usual sizes: those that fit, smallest first, and with MODES_D3D the screen's own (W by H, or 0) in its place. A small choice
   still leaves everything up to 1024 x 768, without which old programs do not start. */
static inline int usual_modes(int W, int H, int chosen, int who, uint32_t (*o)[2]) {
    static const uint16_t all[][3] = {{320, 200, 2}, {320, 240, 2}, {640, 400, 2}, {640, 480, 3}, {800, 600, 3}, {1024, 768, 3}, {1152, 864, 3}, {1280, 720, 3}, {1280, 768, 1}, {1280, 800, 3},
        {1280, 960, 3}, {1280, 1024, 3}, {1360, 768, 1}, {1366, 768, 2}, {1440, 900, 1}, {1600, 900, 3}, {1600, 1200, 3}, {1680, 1050, 3}, {1920, 1080, 3}, {2560, 1440, 3}, {3840, 2160, 3}};
    int n = 0, most = !chosen ? 1200 : chosen < 768 ? 768 : chosen, own = who & MODES_D3D && W > 0 && H > 0;
    for (unsigned i = 0; i < sizeof all / sizeof *all; i++) { int w = all[i][0], h = all[i][1]; if (!(all[i][2] & who) || h > most || (h > 1200 && who & MODES_D3D && w > W)) continue;
        if (own && (W < w || (W == w && H <= h))) { own = 0; o[n][0] = (uint32_t)W; o[n++][1] = (uint32_t)H; if (W == w && H == h) continue; }
        o[n][0] = (uint32_t)w; o[n++][1] = (uint32_t)h; }
    if (own) { o[n][0] = (uint32_t)W; o[n++][1] = (uint32_t)H; } return n; }
/* For DXGI (Direct3D 10 to 12): the lines that fit a screen of W by H, in its own shape and in 16:9, and its own size. Windows always has that one, and
   a program that is told only of others cannot fill the screen. */
static inline int screen_modes(int W, int H, uint32_t (*o)[2], int most) {
    static const int lines[] = {720, 900, 1080, 1440, 2160}; int n = 0; if (W < 1 || H < 1 || most < 1) return 0;
    for (int i = 0; i < 5 && lines[i] <= H; i++) { int l = lines[i], wide = l * 16 / 9, own = W > H ? 2 * (int)((double)W * l / H / 2 + .5) : 0, near = own - wide < 8 && wide - own < 8;
        int w[2] = {own && !near && own < wide ? own : wide, own && !near && own < wide ? wide : near ? 0 : own};
        for (int k = 0; k < 2; k++) if (w[k] && w[k] <= W && (w[k] != W || l != H) && n < most - 1) { o[n][0] = w[k]; o[n++][1] = l; } }
    o[n][0] = W; o[n++][1] = H; return n; }
