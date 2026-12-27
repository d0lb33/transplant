// DrawStateW puts a bitmap where it is asked, as BitBlt does, whichever way up its rows are.
#import <Foundation/Foundation.h>
#include "../../w64/font.m"
void *w64_plug_root; uint32_t *w64_plug_fb; volatile uint32_t *w64_plug_seq;
int w64_plugin_mode;
#undef NDEBUG
#include <assert.h>
int main(void) { @autoreleasepool { enum { W = 60, H = 20, BW = 80, BH = 50 };
    for (int up = 0; up < 2; up++) for (int bpp = 24; bpp <= 32; bpp += 8) {
        gobj *p = bmp(W, up ? H : -H, bpp), *a = bmp(BW, -BH, 32), *b = bmp(BW, -BH, 32); for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) setpix(p, x, y, x * 4 | y * 9 << 8 | 0x330000);
        gdc *s = w_gdi32_CreateCompatibleDC(0), *da = w_gdi32_CreateCompatibleDC(0), *db = w_gdi32_CreateCompatibleDC(0); w_gdi32_SelectObject(s, p); w_gdi32_SelectObject(da, a); w_gdi32_SelectObject(db, b);
        assert(w_user32_DrawStateW(da, 0, 0, p, 0, 7, 11, 0, 0, 4) && w_gdi32_BitBlt(db, 7, 11, W, H, s, 0, 0, 0xcc0020));
        assert(!memcmp(a->bits, b->bits, a->stride * BH) && (pix(a, 7, 11) & 0xffffff) == 0x330000 && (pix(a, 66, 30) & 0xffffff) == (59 * 4 | 19 * 9 << 8 | 0x330000) && !(pix(a, 6, 11) & 0xffffff) && !(pix(a, 7, 31) & 0xffffff)); }
    gdc *d = w_gdi32_CreateCompatibleDC(0); assert(!w_user32_DrawStateW(d, 0, 0, 0, 0, 0, 0, 0, 0, 4)); puts("ok"); } return 0; }
