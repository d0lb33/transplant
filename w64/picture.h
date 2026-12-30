#include <stdint.h>
/* Where the picture of a program that keeps its size is in a view of another shape: as large as fits, in the middle.
   A shape that is the same but for rounding fills the view. pw 0: the program follows the view, and fills it too. */
typedef struct { double x, y, w, h; } PictureRect;
static PictureRect picture_fit(double bw, double bh, double pw, double ph) {
    PictureRect r = {0, 0, bw, bh}; if (bw <= 0 || bh <= 0 || pw <= 0 || ph <= 0) return r;
    double k = bw / pw < bh / ph ? bw / pw : bh / ph, w = pw * k, h = ph * k;
    if (bw - w < bw * .005 && bh - h < bh * .005) return r;
    r.x = (bw - w) / 2; r.y = (bh - h) / 2; r.w = w; r.h = h; return r; }
/* a point of the view in the program's pixels, held to the picture */
static void picture_point(PictureRect r, double gw, double gh, double *x, double *y) {
    if (r.w <= 0 || r.h <= 0) return; if (gw <= 0) gw = r.w; if (gh <= 0) gh = r.h;
    double a = (*x - r.x) * gw / r.w, b = (*y - r.y) * gh / r.h;
    *x = a < 0 ? 0 : a > gw - 1 ? gw - 1 : a; *y = b < 0 ? 0 : b > gh - 1 ? gh - 1 : b; }
/* A movement in the view, in the program's pixels. It has no place, so nothing holds it: as a point beside the corner, every way up and left was 0. */
static void picture_move(PictureRect r, double gw, double gh, double *dx, double *dy) {
    if (r.w > 0 && gw > 0) *dx = *dx * gw / r.w; if (r.h > 0 && gh > 0) *dy = *dy * gh / r.h; }
/* The sizes a screen of W by H says it can have, smallest first: the usual ones that fit, in its own shape and in 16:9, and its own. Windows always has that one, and
   a program that is told only of others cannot fill the screen. */
static int screen_modes(int W, int H, uint32_t (*o)[2], int most) {
    static const int lines[] = {720, 900, 1080, 1440, 2160}; int n = 0; if (W < 1 || H < 1 || most < 1) return 0;
    for (int i = 0; i < 5 && lines[i] <= H; i++) { int l = lines[i], wide = l * 16 / 9, own = W > H ? 2 * (int)((double)W * l / H / 2 + .5) : 0, near = own - wide < 8 && wide - own < 8;
        int w[2] = {own && !near && own < wide ? own : wide, own && !near && own < wide ? wide : near ? 0 : own};
        for (int k = 0; k < 2; k++) if (w[k] && w[k] <= W && (w[k] != W || l != H) && n < most - 1) { o[n][0] = w[k]; o[n++][1] = l; } }
    o[n][0] = W; o[n++][1] = H; return n; }
