/* The mouse as Windows' newer pointer messages, for a program that asks for that (EnableMouseInPointer), as Unity 6 does. Its input code
   reads the buttons and the place from these alone, so with the older messages its menus could not be clicked. Each mouse message becomes
   one of these as the program takes it out of its queue. One that the program does not handle goes back to the older message in
   DefWindowProc, as in Windows. Included by win.h; tests/ios/test_mouse_pointer64.py. */
enum { PTR_ID = 1, PTR_NEW = 1, PTR_RANGE = 2, PTR_CONTACT = 4, PTR_FIRST = 0x10, PTR_PRIMARY = 0x2000, PTR_DOWN = 0x10000, PTR_UPDATE = 0x20000, PTR_UP = 0x40000 };
static _Atomic int g_inptr;
static pthread_mutex_t g_ptrm = PTHREAD_MUTEX_INITIALIZER;
static struct { msg64 was, is; } g_ptrold[16]; static uint32_t g_nptr;      /* the last ones, for DefWindowProc */
static struct { void *w; int32_t x, y; uint32_t flags, time, frame, keys, change; } g_ptr;
/* whether a queued message is in the range that a program asks its queue for: the mouse is there still under its older number */
static int asked_for(uint32_t m, uint32_t lo, uint32_t hi) { return (m >= lo && m <= hi) || (g_inptr && m >= 0x200 && m <= 0x20e && lo <= 0x24f && hi >= 0x245); }
static uint32_t ptr_buttons(uint64_t mk) { return (mk & 1 ? 0x10 : 0) | (mk & 2 ? 0x20 : 0) | (mk & 0x10 ? 0x40 : 0) | (mk & 0x20 ? 0x80 : 0) | (mk & 0x40 ? 0x100 : 0); }
/* a mouse message with its window's own place, and that place on the screen */
static void as_pointer(msg64 *o, int sx, int sy) {
    if (!g_inptr || o->m < 0x200 || o->m > 0x20e) return;
    msg64 was = *o; uint32_t b = ptr_buttons(o->w), flags = PTR_RANGE | PTR_PRIMARY | b | (b ? PTR_CONTACT : 0), change = 0, what = 0; int wheel = o->m == 0x20a || o->m == 0x20e;
    if (!wheel && o->m > 0x200) { int up = o->m == 0x20c || (o->m < 0x20b && (o->m - 0x201) % 3 == 1), n = o->m <= 0x203 ? 0 : o->m <= 0x206 ? 1 : o->m <= 0x209 ? 2 : o->w >> 16 & 2 ? 4 : 3;
        change = 1 + 2 * n + up; uint32_t others = b & ~(0x10u << n); if (!others) what = up ? PTR_UP : PTR_DOWN; }      /* only the first button down and the last one up: the rest are updates */
    o->m = o->m == 0x20a ? 0x24e : o->m == 0x20e ? 0x24f : what == PTR_DOWN ? 0x246 : what == PTR_UP ? 0x247 : 0x245;
    o->w = PTR_ID | (wheel ? was.w & 0xffff0000 : (uint64_t)flags << 16); o->l = (int64_t)(int32_t)((uint32_t)(uint16_t)sy << 16 | (uint16_t)sx);
    pthread_mutex_lock(&g_ptrm); g_ptrold[g_nptr % 16].was = was; g_ptrold[g_nptr++ % 16].is = *o;
    g_ptr.w = o->h; g_ptr.x = sx; g_ptr.y = sy; g_ptr.flags = flags | (what ? what : PTR_UPDATE); g_ptr.time = o->t; g_ptr.frame++; g_ptr.keys = was.w & 0xc; g_ptr.change = change; pthread_mutex_unlock(&g_ptrm); }
/* the older message again. 0: none of the last ones is this */
static int from_pointer(void *w, uint32_t m, uint64_t wp, int64_t lp, msg64 *was) { int ok = 0; pthread_mutex_lock(&g_ptrm);
    for (uint32_t i = 0; i < 16 && i < g_nptr && !ok; i++) { uint32_t k = (g_nptr - 1 - i) % 16; msg64 *x = &g_ptrold[k].is; if (x->h == w && x->m == m && x->w == wp && x->l == lp) { *was = g_ptrold[k].was; ok = 1; } }
    pthread_mutex_unlock(&g_ptrm); return ok; }
U(IsMouseInPointerEnabled, int, void) { return g_inptr; }
/* once for a program: Windows refuses to take it back */
U(EnableMouseInPointer, int, int on) { static _Atomic int asked; if (!asked) { asked = 1; g_inptr = on != 0; } else if (g_inptr != (on != 0)) { u32err(5); return 0; } return 1; }
/* POINTER_INFO, 96 bytes */
U(GetPointerInfo, int, uint32_t id, uint8_t *o) {
    if (!g_inptr || id != PTR_ID || !o || !g_ptr.frame) { u32err(87); return 0; } memset(o, 0, 96); pthread_mutex_lock(&g_ptrm);
    uint32_t head[4] = {4 /* PT_MOUSE */, id, g_ptr.frame, g_ptr.flags}; int32_t at[2] = {g_ptr.x, g_ptr.y}, fine[2] = {(int32_t)(at[0] * 2540ll / 96), (int32_t)(at[1] * 2540ll / 96)};
    memcpy(o, head, 16); memcpy(o + 24, &g_ptr.w, 8); memcpy(o + 32, at, 8); memcpy(o + 40, fine, 8); memcpy(o + 48, at, 8); memcpy(o + 56, fine, 8);
    uint32_t tail[4] = {g_ptr.time, 1, 0, g_ptr.keys}; memcpy(o + 64, tail, 16); uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 100; memcpy(o + 80, &t, 8); memcpy(o + 88, &g_ptr.change, 4);
    pthread_mutex_unlock(&g_ptrm); return 1; }
