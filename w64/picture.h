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
