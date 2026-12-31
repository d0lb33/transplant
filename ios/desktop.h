/* The desktop size a game is told, from the screen it runs on. */
#pragma once
#include <math.h>
#include <stdint.h>

/* A game that has no settings yet often opens at the size of the desktop. The screen's own size will not do for that:
   it is in points, it is upright while the phone is held upright, and no display mode has it. So this is the usual
   desktop whose shape is nearest to the screen held sideways, among sizes every game knows. lines: the Resolution that was chosen, for the same shape in that size; 0 for the usual one. */
static inline void daisy_desktop_size(double width, double height, int lines, uint32_t *w, uint32_t *h) {
    static const uint32_t sizes[][2] = {{1024, 768}, {1280, 800}, {1280, 720}};
    double shape = width > 0 && height > 0 ? fmax(width, height) / fmin(width, height) : 4. / 3, best = INFINITY;
    for (int i = 0; i < 3; i++) {
        double off = fabs(log(shape * sizes[i][1] / sizes[i][0]));
        if (off < best) { best = off; *w = sizes[i][0]; *h = sizes[i][1]; }
    }
    if (lines > 0) { *w = 2 * (uint32_t)((double)lines * *w / *h / 2 + .5); *h = (uint32_t)lines & ~1u; }
}
