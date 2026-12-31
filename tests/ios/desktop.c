// The desktop size a game is told (ios/desktop.h), for the screens of real devices, either way up.
#include <stdio.h>
#include "../../ios/desktop.h"
static int bad;
static void expect(double w, double h, int lines, uint32_t ww, uint32_t hh) {
    for (int turn = 0; turn < 2; turn++) {
        uint32_t x = 0, y = 0;
        daisy_desktop_size(turn ? h : w, turn ? w : h, lines, &x, &y);
        if (x != ww || y != hh) { printf("%gx%g, %d lines: %ux%u, expected %ux%u\n", w, h, lines, x, y, ww, hh); bad = 1; }
    }
}
int main(void) {
    expect(466, 678, 0, 1024, 768);      // iPhone Duo, closed
    expect(402, 874, 0, 1280, 720);      // iPhone
    expect(1024, 1366, 0, 1024, 768);    // iPad 13-inch
    expect(1920, 1200, 0, 1280, 800);
    expect(0, 0, 0, 1024, 768);
    expect(402, 874, 1080, 1920, 1080);      // a chosen resolution, in the same shape
    expect(1024, 1366, 1440, 1920, 1440);
    expect(1800, 1130, 2261, 3618, 2260);
    return bad;
}
