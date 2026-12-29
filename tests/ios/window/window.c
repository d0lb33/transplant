/* A small game that changes between a window and full screen by itself, for tests/ios/window.sh. API is 9, 11 or 12. No C runtime.
 * Its picture has a white edge, a square in the middle and a mark at the last click, so that one can see whether it is whole, not stretched, and
 * whether the pointer is where the picture says. Each letter after "steps=" is one step of four seconds:
 *   w a window that can be resized   s one that cannot   b no frame, as large as the screen   f the swap chain's own full screen   . nothing   q quits */
typedef unsigned u32; typedef unsigned long long u64; typedef __UINTPTR_TYPE__ up; typedef __INTPTR_TYPE__ sp; typedef void *H;
#ifdef _WIN64
#define CC
#else
#define CC __stdcall
#endif
#define IMPORT(r) __declspec(dllimport) r CC
IMPORT(void) ExitProcess(u32); IMPORT(u32) GetTickCount(void); IMPORT(char *) GetCommandLineA(void); IMPORT(void) Sleep(u32);
IMPORT(int) WriteFile(H, const void *, u32, u32 *, void *); IMPORT(H) GetStdHandle(u32); IMPORT(H) GetModuleHandleA(const char *);
typedef struct { u32 style; sp (CC *proc)(H, u32, up, sp); int extra[2]; H inst, icon, cursor, back; const char *menu, *name; } CLASS;
typedef struct { H window; u32 message; up w; sp l; u32 time; int x, y; u32 more; } MESSAGE;
IMPORT(unsigned short) RegisterClassA(const CLASS *); IMPORT(sp) DefWindowProcA(H, u32, up, sp);
IMPORT(H) CreateWindowExA(u32, const char *, const char *, u32, int, int, int, int, H, H, H, void *);
IMPORT(int) PeekMessageA(MESSAGE *, H, u32, u32, u32); IMPORT(sp) DispatchMessageA(const MESSAGE *);
IMPORT(int) SetWindowPos(H, H, int, int, int, int, u32); IMPORT(int) GetSystemMetrics(int); IMPORT(int) GetClientRect(H, int *);
#ifdef _WIN64
IMPORT(sp) SetWindowLongPtrA(H, int, sp);
#else
IMPORT(int) SetWindowLongA(H, int, int);
#define SetWindowLongPtrA SetWindowLongA
#endif
#define CALL(o, slot, ...) ((u32 (CC *)())(*(void ***)(o))[slot])(o, ##__VA_ARGS__)
int _fltused;
void *memset(void *p, int c, __SIZE_TYPE__ n) { volatile char *q = p; while (n--) *q++ = (char)c; return p; }
void *memcpy(void *d, const void *s, __SIZE_TYPE__ n) { volatile char *q = d; const char *r = s; while (n--) *q++ = *r++; return d; }

static char line[200]; static int at;
static void put(const char *s) { while (*s && at < 190) line[at++] = *s++; }
static void num(int v) { char b[12]; int i = 0; if (v < 0) { put("-"); v = -v; } do b[i++] = (char)('0' + v % 10); while (v /= 10); while (i) { char c[2] = {b[--i], 0}; put(c); } }
static void say(void) { u32 n; put("\n"); WriteFile(GetStdHandle((u32)-12), line, at, &n, 0); at = 0; }
static void must(int ok, const char *what) { if (ok) return; put("window test: FAILED: "); put(what); say(); ExitProcess(1); }

static H win; static int W, Ht, resized, mx = -1, my, away;
static sp CC proc(H h, u32 m, up w, sp l) {
    if (m == 5) resized = 1;
    if (m == 0x1c) { put("window test: "); put(w ? "in front" : "behind"); say(); }
    if (m == 0x201) { mx = (short)l; my = (short)(l >> 16); put("window test: click at "); num(mx); put(" "); num(my); put(" of "); num(W); put("x"); num(Ht); say(); }
    if (m == 2) ExitProcess(0);
    (void)away; return DefWindowProcA(h, m, w, l);
}
typedef struct { int r[4]; u32 color; } BOX; static BOX box[7]; static int boxes;
static void add(int l, int t, int r, int b, u32 c) { if (l < 0) l = 0; if (t < 0) t = 0; if (r > W) r = W; if (b > Ht) b = Ht; if (l >= r || t >= b) return; box[boxes++] = (BOX){{l, t, r, b}, c}; }
static void picture(void) {
    int e = 20, s = Ht / 4; boxes = 0; add(0, 0, W, Ht, 0xff203040);
    add(0, 0, W, e, 0xffffffff); add(0, Ht - e, W, Ht, 0xffffffff); add(0, 0, e, Ht, 0xffffffff); add(W - e, 0, W, Ht, 0xffffffff);
    add(W / 2 - s, Ht / 2 - s, W / 2 + s, Ht / 2 + s, 0xffe08030); if (mx >= 0) add(mx - 10, my - 10, mx + 10, my + 10, 0xff30ff60);
}
static void size(void) { int r[4] = {0}; GetClientRect(win, r); W = r[2] > 0 ? r[2] : 1; Ht = r[3] > 0 ? r[3] : 1; }

#if API == 9
IMPORT(void *) Direct3DCreate9(u32);
static void *dev; typedef struct { u32 w, h, fmt, count, ms, quality, swap; H win; int windowed, depth; u32 dfmt, flags, hz, interval; } PP;
static PP pp(int full) { return (PP){W, Ht, 22, 1, 0, 0, 1, win, !full, 0, 0, 0, 0, 1}; }
static void start(void) { void *d = Direct3DCreate9(32); PP p = pp(0); must(d && !CALL(d, 16, 0, 1, win, 0x40, &p, &dev), "a Direct3D 9 device"); }
static void full(int on) { PP p = pp(on); must(!CALL(dev, 16, &p), "Reset"); }
static void fit(int on) { full(on); }
static void frame(void) { for (int i = 0; i < boxes; i++) CALL(dev, 43, 1, box[i].r, 1, box[i].color, 0, 0); CALL(dev, 17, 0, 0, 0, 0); }
#else
typedef struct { u32 a; unsigned short b, c; unsigned char d[8]; } ID;
typedef struct { u32 w, h, hz[2], fmt, line, scale, samples, quality, usage, count, pad; H win; int windowed; u32 effect, flags; } SD;
static void *swap;
static SD sd(u32 effect) { return (SD){W, Ht, {0, 0}, 28, 0, 0, 1, 0, 32, 2, 0, win, 1, effect, 2}; }
static void full(int on) { must(!CALL(swap, 10, on, (void *)0), "SetFullscreenState"); int is = 9; CALL(swap, 11, &is, (void *)0); must(is == on, "GetFullscreenState"); }
#if API == 11
IMPORT(u32) D3D11CreateDeviceAndSwapChain(void *, u32, H, u32, const u32 *, u32, u32, const SD *, void **, void **, u32 *, void **);
static void *dev, *ctx; static u32 px[4096 * 700];
static void start(void) { SD d = sd(0); must(!D3D11CreateDeviceAndSwapChain(0, 1, 0, 0, 0, 0, 7, &d, &swap, &dev, 0, &ctx), "a Direct3D 11 device"); }
static void fit(int on) { (void)on; must(!CALL(swap, 13, 0, W, Ht, 0, 2), "ResizeBuffers"); }
static void frame(void) {
    static const ID tex = {0x6f15aaf2, 0xd208, 0x4e89, {0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c}}; void *b = 0; must(!CALL(swap, 9, 0, &tex, &b), "GetBuffer");
    for (int i = 0; i < boxes; i++) { int *r = box[i].r, w = r[2] - r[0]; u32 c = box[i].color; c = (c & 0xff00ff00) | (c >> 16 & 255) | (c & 255) << 16;
        for (int y = r[1]; y < r[3]; y += 600) { int e = y + 600 < r[3] ? y + 600 : r[3]; for (int k = 0; k < w * (e - y); k++) px[k] = c; u32 where[6] = {r[0], y, 0, r[2], e, 1}; CALL(ctx, 48, b, 0, where, px, w * 4, 0); } }
    CALL(b, 2); CALL(swap, 8, 1, 0);
}
#else
IMPORT(u32) CreateDXGIFactory1(const ID *, void **); IMPORT(u32) D3D12CreateDevice(void *, u32, const ID *, void **);
#define G(n, a, b, c, ...) static const ID n = {a, b, c, {__VA_ARGS__}}
G(iFactory, 0x7b7166ec, 0x21c7, 0x44ae, 0xb2, 0x1a, 0xc9, 0xae, 0x32, 0x1a, 0xe3, 0x69); G(iDevice, 0x189819f1, 0x1db6, 0x4b57, 0xbe, 0x54, 0x18, 0x21, 0x33, 0x9b, 0x85, 0xf7);
G(iQueue, 0x0ec870a6, 0x5d7e, 0x4c22, 0x8c, 0xfc, 0x5b, 0xaa, 0xe0, 0x76, 0x16, 0xed); G(iAlloc, 0x6102dee4, 0xaf59, 0x4b09, 0xb9, 0x99, 0xb4, 0x4d, 0x73, 0xf0, 0x9b, 0x24);
G(iList, 0x5b160d0f, 0xac1b, 0x4185, 0x8b, 0xa8, 0xb3, 0xae, 0x42, 0xa5, 0xa4, 0x55); G(iHeap, 0x8efb471d, 0x616c, 0x4f49, 0x90, 0xf7, 0x12, 0x7b, 0xb7, 0x63, 0xfa, 0x51);
G(iFence, 0x0a753dcf, 0xc4d8, 0x4b91, 0xad, 0xf6, 0xbe, 0x5a, 0x60, 0xd9, 0x5a, 0x76); G(iRes, 0x696442be, 0xa72e, 0x4059, 0xbc, 0x79, 0x5b, 0x5c, 0x98, 0x04, 0x0f, 0xad);
G(iSwap3, 0x94d99bdb, 0xf1f8, 0x4ab0, 0xb2, 0x36, 0x7d, 0xa0, 0x17, 0x0e, 0xda, 0xb1);
static void *dev, *queue, *alloc, *list, *heap, *fence, *buf[2], *swap3; static u64 n; static up first; static u32 step;
static void wait(void) { CALL(queue, 14, fence, ++n); while (((u64 (*)(void *))(*(void ***)fence)[8])(fence) < n) Sleep(0); }
static void buffers(void) { for (int i = 0; i < 2; i++) { must(!CALL(swap, 9, i, &iRes, &buf[i]), "GetBuffer"); CALL(dev, 20, buf[i], (void *)0, first + i * (up)step); } }
static void start(void) {
    void *f; u32 qd[4] = {0}, hd[4] = {2, 2, 0, 0}; SD d = sd(4);
    must(!CreateDXGIFactory1(&iFactory, &f) && !D3D12CreateDevice(0, 0xb000, &iDevice, &dev), "a Direct3D 12 device");
    must(!CALL(dev, 8, qd, &iQueue, &queue) && !CALL(f, 10, queue, &d, &swap) && !CALL(swap, 0, &iSwap3, &swap3), "a swap chain");
    must(!CALL(dev, 9, 0, &iAlloc, &alloc) && !CALL(dev, 12, 0, 0, alloc, (void *)0, &iList, &list) && !CALL(list, 9), "a command list");
    hd[0] = 2; hd[1] = 2; must(!CALL(dev, 14, hd, &iHeap, &heap) && !CALL(dev, 36, (u64)0, 0, &iFence, &fence), "a heap and a fence");
    ((void (*)(void *, up *))(*(void ***)heap)[9])(heap, &first); step = CALL(dev, 15, 2); buffers();
}
static void fit(int on) { (void)on; wait(); CALL(buf[0], 2); CALL(buf[1], 2); must(!CALL(swap, 13, 0, W, Ht, 0, 2), "ResizeBuffers"); buffers(); }
static void turn(int i, u32 a, u32 b) { struct { u32 type, flags; void *r; u32 sub, a, b, pad; } t = {0, 0, buf[i], (u32)-1, a, b, 0}; CALL(list, 26, 1, &t); }
static void frame(void) {
    int i = CALL(swap3, 36) & 1; CALL(alloc, 8); CALL(list, 10, alloc, (void *)0); turn(i, 0, 4);
    for (int k = 0; k < boxes; k++) { u32 c = box[k].color; float v[4] = {(c >> 16 & 255) / 255.f, (c >> 8 & 255) / 255.f, (c & 255) / 255.f, 1}; CALL(list, 48, first + i * (up)step, v, 1, box[k].r); }
    turn(i, 4, 0); CALL(list, 9); CALL(queue, 10, 1, &list); CALL(swap, 8, 1, 0); wait();
}
#endif
#endif

static int own;      /* the swap chain has the screen */
static void leave(void) { if (own) { full(0); own = 0; } }
static void go(char c) {
    int sw = GetSystemMetrics(0), sh = GetSystemMetrics(1); put("window test: step "); char s[2] = {c, 0}; put(s); put(", the screen is "); num(sw); put("x"); num(sh); say();
    if (c == 'w' || c == 's') { leave(); SetWindowLongPtrA(win, -16, c == 'w' ? 0x10cf0000 : 0x10ca0000); SetWindowPos(win, 0, 0, 0, sw, sh, 0x24); }
    if (c == 'b') { leave(); SetWindowLongPtrA(win, -16, (int)0x90000000); SetWindowPos(win, 0, 0, 0, sw, sh, 0x24); }
    if (c == 'q') { put("window test: quits"); say(); ExitProcess(0); }
    if (c == 'f' && !own) { full(1); own = 1; }
}
void CC entry(void) {
    CLASS c = {.proc = proc, .inst = GetModuleHandleA(0), .name = "window test"}; must(RegisterClassA(&c), "a class");
    const char *s = GetCommandLineA(), *want = "steps=", *steps = 0;
    for (; *s && !steps; s++) { int i = 0; while (want[i] && s[i] == want[i]) i++; if (!want[i]) steps = s + i; }
    win = CreateWindowExA(0, "window test", "Window Test", steps && *steps == 'b' ? 0x90000000 : steps && *steps == 'w' ? 0x10cf0000 : 0x10ca0000, 0, 0, GetSystemMetrics(0), GetSystemMetrics(1), 0, 0, c.inst, 0);
    must(win != 0, "a window"); size(); start(); u32 next = GetTickCount(); int pw = 0, ph = 0;
    for (;;) {
        MESSAGE m; while (PeekMessageA(&m, 0, 0, 0, 1)) DispatchMessageA(&m);
        if (steps && *steps && *steps != ' ' && (int)(GetTickCount() - next) >= 0) { go(*steps++); next = GetTickCount() + 4000; if (!*steps || *steps == ' ') { put("window test: the last step"); say(); } }
        if (resized) { resized = 0; int ow = W, oh = Ht; size(); if (ow != W || oh != Ht) fit(own); }
        if (pw != W || ph != Ht) { pw = W; ph = Ht; put("window test: a picture of "); num(W); put("x"); num(Ht); say(); }
        picture(); frame();
#if API == 9
        Sleep(8);
#endif
    }
}
void (CC *moved)(void) = entry;      /* an address in its data, so that the 64-bit program can move: its own place is not always free */
