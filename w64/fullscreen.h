/* A swap chain that has the whole screen (part of d3d11.m, for Direct3D 11 and 12). On Windows the screen then takes the size the program chose: its window, what it
   is told of the screen and the pointer's place all count in that. In the app they went on counting in the app's own size, so a program that drew
   960 x 720 on a screen of 1720 x 1080 had its buttons elsewhere than under the pointer. w64_ios_screen_mode (user32.m) sets that size, and the picture
   keeps its shape. A program that chose the size the screen has already goes on following it (the automatic resolution), until its picture stays another. */
void w64_ios_screen_mode(int w, int h);      /* 0: the app's own again */
static struct { const void *who; uint32_t aw, ah, w, h, off; const void *asked; } g_full; static pthread_mutex_t g_fullmu = PTHREAD_MUTEX_INITIALIZER;
static int full_is(const void *s) { pthread_mutex_lock(&g_fullmu); int r = g_full.who == s; pthread_mutex_unlock(&g_fullmu); return r; }
static void full_mode(uint32_t w, uint32_t h, int now) { CGSize z = w64_ios_full(); if (!w || !h || w > 16384 || h > 16384) return; g_full.off = 0; if (!now && w == (uint32_t)z.width && h == (uint32_t)z.height) w = h = 0; if (w == g_full.w && h == g_full.h) return; g_full.w = w; g_full.h = h; w64_ios_screen_mode(w, h);
    if (w) fprintf(stderr, "d3d11: full screen in %ux%u\n", w, h); }
/* ResizeTarget: at once with the screen, else for when the program takes it */
static void full_target(const void *s, uint32_t w, uint32_t h) { pthread_mutex_lock(&g_fullmu); if (g_full.who == s) full_mode(w, h, 0); else { g_full.asked = s; g_full.aw = w; g_full.ah = h; } pthread_mutex_unlock(&g_fullmu); }
/* SetFullscreenState. w, h: the size of its picture, for a program that did not say */
static void full_set(const void *s, int on, uint32_t w, uint32_t h) { pthread_mutex_lock(&g_fullmu);
    if (on) { if (g_full.who != s) { g_full.who = s; if (g_full.asked == s && g_full.aw && g_full.ah) { w = g_full.aw; h = g_full.ah; } full_mode(w, h, 0); } g_full.asked = 0; }
    else if (g_full.who == s) { g_full.who = 0; g_full.off = 0; if (g_full.w) { g_full.w = g_full.h = 0; w64_ios_screen_mode(0, 0); } }
    pthread_mutex_unlock(&g_fullmu); }
static void full_gone(const void *s) { full_set(s, 0, 0, 0); pthread_mutex_lock(&g_fullmu); if (g_full.asked == s) g_full.asked = 0; pthread_mutex_unlock(&g_fullmu); }
/* once a frame, with the size of its picture */
static void full_frame(const void *s, uint32_t w, uint32_t h) { if (g_full.who != s) return; pthread_mutex_lock(&g_fullmu); if (g_full.who == s) { CGSize z = w64_ios_guest(); if (w == (uint32_t)z.width && h == (uint32_t)z.height) g_full.off = 0; else if (++g_full.off > 90) full_mode(w, h, 1); } pthread_mutex_unlock(&g_fullmu); }
