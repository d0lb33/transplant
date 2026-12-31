// A swap chain that takes the whole screen in the app (w64/fullscreen.h), and the sizes a screen says it has (runtime/modes.h).
#undef NDEBUG
#include <assert.h>
#include <stdio.h>
#include <pthread.h>
#import <CoreGraphics/CoreGraphics.h>
#include "../../w64/picture.h"
#include "../../runtime/modes.h"
static CGSize own = {1720, 1080}, mode; static int calls;
CGSize w64_ios_full(void) { return own; }
CGSize w64_ios_guest(void) { return mode.width ? mode : own; }
#include "../../w64/fullscreen.h"
void w64_ios_screen_mode(int w, int h) { mode = CGSizeMake(w, h); calls++; }
static int is(int w, int h) { CGSize z = w64_ios_guest(); return z.width == w && z.height == h; }
/* where the pointer is for the program, at a part of the window */
static void at(double fx, double fy, double *x, double *y) { double bw = 1800, bh = 1130; *x = fx * bw; *y = fy * bh; CGSize g = w64_ios_guest(); picture_point(picture_fit(bw, bh, mode.width, mode.height), g.width, g.height, x, y); }
static void sizes(int W, int H) { uint32_t o[16][2]; int n = screen_modes(W, H, o, 16); for (int i = 0; i < n; i++) printf("%ux%u%s", o[i][0], o[i][1], i + 1 < n ? " " : "\n"); }

int main(void) { int a, b; double x, y;
    /* as Unreal does it: the size, the screen, the size again. The middle and the corners of the picture are those of the program */
    full_target(&a, 960, 720); assert(is(1720, 1080) && !calls); full_set(&a, 1, 1720, 1080); assert(full_is(&a) && is(960, 720)); full_target(&a, 960, 720); assert(calls == 1);
    at(.5, .5, &x, &y); assert((int)(x + .5) == 480 && (int)(y + .5) == 360); at(1, 1, &x, &y); assert(x == 959 && y == 719); full_target(&a, 1280, 720); assert(is(1280, 720)); full_set(&a, 0, 0, 0); assert(!full_is(&a) && is(1720, 1080));
    /* without a size: that of its picture */ full_set(&a, 1, 1146, 720); assert(is(1146, 720)); at(.25, .5, &x, &y); assert((int)(x + .5) >= 286 && (int)(x + .5) <= 287); full_gone(&a); assert(is(1720, 1080));
    /* a size that was asked for by another, or long ago, says nothing */ full_target(&b, 640, 480); full_set(&a, 1, 1720, 1080); assert(is(1720, 1080)); full_gone(&b); full_set(&b, 0, 0, 0); assert(full_is(&a));
    /* it has the screen's size: it follows the automatic resolution while it can, and holds its own when it does not */
    calls = 0; own = CGSizeMake(1434, 900); for (int i = 0; i < 60; i++) full_frame(&a, 1720, 1080); assert(!calls); full_frame(&a, 1434, 900); for (int i = 0; i < 90; i++) full_frame(&a, 1720, 1080); assert(!calls); for (int i = 0; i < 200; i++) full_frame(&a, 1720, 1080); assert(calls == 1 && is(1720, 1080)); full_frame(&b, 5, 5);
    full_set(&a, 1, 5, 5); full_target(&a, 0, 720); full_target(&a, 1 << 20, 720); assert(is(1720, 1080)); full_set(&a, 0, 0, 0); assert(is(1434, 900)); puts("screen ok");
    sizes(1146, 720); sizes(1440, 1080); sizes(1720, 1080); sizes(1920, 1080); sizes(2340, 1080); sizes(3840, 2160); sizes(720, 1280); sizes(861, 540); return 0; }
