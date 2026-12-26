/* Deck Test: a small Windows game that tells what the mouse and keyboard do, in its log and in its picture (deck_game.sh).
 * It logs window messages, raw input and GetAsyncKeyState apart, as "deck: ...": a game may use any of them. The square is at
 * the pointer, blue with the left button down and red with the right. R takes the pointer: hidden, and put back in the middle
 * every frame, as a game does that turns its view with the mouse; the square is then where the movements add up to. */
#ifdef _WIN64
#define API(t) __declspec(dllimport) t
typedef unsigned long long W; typedef long long L;
#else
#define API(t) __declspec(dllimport) t __stdcall
typedef unsigned W; typedef int L;
#endif
typedef unsigned U; typedef void *H; typedef unsigned char B;
int _fltused;
API(H) GetStdHandle(U); API(int) WriteFile(H, const void *, U, U *, void *); API(void) ExitProcess(U);
typedef struct { U style; L (__stdcall *proc)(H, U, W, L); int extra[2]; H instance, icon, cursor, back; const char *menu, *name; } CLASS;
typedef struct { H window; U message; W w; L l; U time; int x, y; } MESSAGE;
API(unsigned short) RegisterClassA(const CLASS *); API(L) DefWindowProcA(H, U, W, L); API(H) CreateWindowExA(U, const char *, const char *, U, int, int, int, int, H, H, H, void *);
API(int) PeekMessageA(MESSAGE *, H, U, U, U); API(L) DispatchMessageA(const MESSAGE *); API(int) TranslateMessage(const MESSAGE *); API(short) GetAsyncKeyState(int);
API(int) GetCursorPos(int *); API(int) SetCursorPos(int, int); API(int) ShowCursor(int);
typedef struct { unsigned short page, usage; U flags; H window; } RAWDEVICE;
API(int) RegisterRawInputDevices(const RAWDEVICE *, U, U); API(U) GetRawInputData(H, U, void *, U *, U);
void *memset(void *d, int c, __SIZE_TYPE__ n) { volatile B *p = d; while (n--) *p++ = (B)c; return d; }

static char line[200]; static U at;
static void text(const char *s) { while (*s && at < 190) line[at++] = *s++; }
static void num(int v) { char s[12]; int n = 0; U u = v < 0 ? 0u - (U)v : (U)v; if (v < 0) text("-"); do s[n++] = (char)('0' + u % 10); while (u /= 10); while (n) { char c[2] = {s[--n], 0}; text(c); } }
static void say(const char *what, int a, int b, int c) { at = 0; text("deck: "); text(what); text(" "); num(a); text(" "); num(b); text(" "); num(c); text("\n"); U n; WriteFile(GetStdHandle((U)-12), line, at, &n, 0); }

static int locked, rawx, rawy, wheel;
static L __stdcall proc(H w, U m, W wp, L lp) {
    int x = (short)(lp & 0xffff), y = (short)(lp >> 16 & 0xffff);
    switch (m) {
    case 0x100: say("keydown", (int)wp, (int)(lp >> 16 & 0x1ff), (int)(lp >> 30 & 1)); break;
    case 0x101: say("keyup", (int)wp, (int)(lp >> 16 & 0x1ff), 0); break;
    case 0x104: case 0x105: say(m == 0x104 ? "keydown" : "keyup", (int)wp, (int)(lp >> 16 & 0x1ff), 0); return 0;
    case 0x102: say("char", (int)wp, 0, 0); break;
    case 0x201: say("leftdown", x, y, (int)wp); break; case 0x202: say("leftup", x, y, (int)wp); break; case 0x203: say("leftdouble", x, y, (int)wp); break;
    case 0x204: say("rightdown", x, y, (int)wp); break; case 0x205: say("rightup", x, y, (int)wp); break;
    case 0x207: say("middledown", x, y, (int)wp); break; case 0x208: say("middleup", x, y, (int)wp); break;
    case 0x20a: wheel += (short)(wp >> 16); say("wheel", (short)(wp >> 16), 0, 0); break;
    case 0xff: {
        static union { U kind; B bytes[64]; L align; } r; U n = sizeof r, head = sizeof(void *) == 8 ? 24 : 16;
        if (GetRawInputData((H)lp, 0x10000003, &r, &n, head) != (U)-1 && r.kind == 0) {
            const B *p = r.bytes + head; rawx += *(int *)(p + 12); rawy += *(int *)(p + 16);
            if (*(unsigned short *)(p + 4)) say("rawbutton", *(unsigned short *)(p + 4), *(short *)(p + 6), 0);
        }
        break; }
    }
    return DefWindowProcA(w, m, wp, lp);
}
static int px = 640, py = 360, back;
static H make(void) {
    CLASS c = {0}; c.style = 8; c.proc = proc; c.name = "Deck"; RegisterClassA(&c);
    H w = CreateWindowExA(0, "Deck", "Deck Test", 0x90000000, 0, 0, 1280, 720, 0, 0, 0, 0);
    RAWDEVICE raw = {1, 2, 0, w}; say("raw input", RegisterRawInputDevices(&raw, 1, sizeof raw), 0, 0);
    return w;
}
/* One frame of it. What GetAsyncKeyState says is told when it changes; a place when it rests. */
static void step(void) {
    static B was[256]; static int sx, sy, rx, ry, turnx, turny, told; int p[2];
    MESSAGE m; while (PeekMessageA(&m, 0, 0, 0, 1)) { TranslateMessage(&m); DispatchMessageA(&m); }
    for (int k = 1; k < 256; k++) { B d = GetAsyncKeyState(k) < 0; if (d != was[k]) { say("async", k, d, 0); if (d && k == 'R') { locked = !locked; ShowCursor(!locked); say("locked", locked, 0, 0); if (locked) SetCursorPos(640, 360); turnx = turny = 0; px = 640; py = 360; } } was[k] = d; }
    GetCursorPos(p);
    if (locked) { turnx += p[0] - 640; turny += p[1] - 360; SetCursorPos(640, 360); px = 640 + turnx; py = 360 + turny; } else { px = p[0]; py = p[1]; }
    if (px == sx && py == sy && rawx == rx && rawy == ry) { if (!told) { say(locked ? "turned" : "pointer", locked ? turnx : px, locked ? turny : py, 0); say("raw", rawx, rawy, 0); told = 1; } } else told = 0;
    sx = px; sy = py; rx = rawx; ry = rawy; back = was[1] ? 0xff2060e0 : was[2] ? 0xffc03030 : 0xffe0e0e0;
}
#ifdef _WIN64
API(U) D3D11CreateDeviceAndSwapChain(H, int, H, U, H, U, U, U *, void **, void **, void *, void **);
#include "orbit_made.h"
#define CALL(type, object, slot, ...) ((type (*)(void *, __VA_ARGS__))(*(void ***)(object))[slot])
void entry(void) {      /* with the shaders of Orbit Test: the ship is the pointer, the star turns the wheel, the marks are the buttons */
    H win = make(); void *chain = 0, *d = 0, *x = 0, *buf = 0, *view = 0, *vs = 0, *ps = 0, *cb = 0;
    struct { U mode[7], samples[2], usage, count; H window; U windowed, effect, flags; } s = {{1280, 720, 60, 1, 28, 0, 0}, {1, 0}, 0x20, 2, win, 1, 0, 0};
    static const B texture2d[16] = {0xf2, 0xaa, 0x15, 0x6f, 0x08, 0xd2, 0x89, 0x4e, 0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c};
    U buffer[6] = {48, 0, 4, 0, 0, 0}; float port[6] = {0, 0, 1280, 720, 0, 1};
    if (!win || D3D11CreateDeviceAndSwapChain(0, 1, 0, 0, 0, 0, 7, (U *)&s, &chain, &d, 0, &x) || CALL(U, chain, 9, U, const B *, void **)(chain, 0, texture2d, &buf) || CALL(U, d, 9, void *, void *, void **)(d, buf, 0, &view)
        || CALL(U, d, 12, const void *, W, void *, void **)(d, vertex, sizeof vertex, 0, &vs) || CALL(U, d, 15, const void *, W, void *, void **)(d, pixel, sizeof pixel, 0, &ps) || CALL(U, d, 3, U *, void *, void **)(d, buffer, 0, &cb)) { say("FAILED", 0, 0, 0); ExitProcess(1); }
    for (U frames = 0;; frames++) {
        step();
        float f[12] = {(px - 640) / 360.f, (360 - py) / 360.f, back == (int)0xffe0e0e0 ? .03f : .07f, 0, 1.2f, wheel / 1200.f, .04f, 0, back == (int)0xff2060e0 ? 1 : back == (int)0xffc03030 ? 2 : 0, 0, 1280 / 720.f, 0};
        CALL(void, x, 48, void *, U, void *, const void *, U, U)(x, cb, 0, 0, f, 0, 0);
        CALL(void, x, 33, U, void **, void *)(x, 1, &view, 0); CALL(void, x, 44, U, float *)(x, 1, port); CALL(void, x, 24, U)(x, 4);
        CALL(void, x, 11, void *, void *, U)(x, vs, 0, 0); CALL(void, x, 9, void *, void *, U)(x, ps, 0, 0); CALL(void, x, 16, U, U, void **)(x, 0, 1, &cb);
        CALL(void, x, 13, U, U)(x, 3, 0); CALL(U, chain, 8, U, U)(chain, 1, 0);
        if (frames == 60) say("ready", 64, 0, 0);
    }
}
#else
API(void *) Direct3DCreate9(U);
#define CALL(o, slot, ...) ((U (__stdcall *)())(*(void ***)(o))[slot])(o, ##__VA_ARGS__)
static void *dev;
static void box(int x, int y, int w, int h, U color) { int r[4] = {x < 0 ? 0 : x, y < 0 ? 0 : y, x + w > 1280 ? 1280 : x + w, y + h > 720 ? 720 : y + h}; if (r[0] < r[2] && r[1] < r[3]) CALL(dev, 43, 1, r, 1, color, 0, 0); }
void __stdcall entry(void) {
    H win = make(); void *d3d = Direct3DCreate9(32); U p[14] = {1280, 720, 22, 1, 0, 0, 1, (U)win, 0, 0, 0, 0, 0, 1};
    if (!win || !d3d || CALL(d3d, 16, 0, 1, win, 0x40, p, &dev)) { say("FAILED", 0, 0, 0); ExitProcess(1); }
    for (U frames = 0;; frames++) {
        step();
        CALL(dev, 43, 0, 0, 1, 0xff20303a, 0, 0);
        for (int i = 80; i < 1280; i += 80) { box(i, 0, 1, 720, 0xff304450); box(0, i, 1280, 1, 0xff304450); }
        box(1250, 340 - wheel / 6, 20, 40, 0xff69efcc); box(px - 9, py - 9, 18, 18, (U)back);
        CALL(dev, 17, 0, 0, 0, 0);
        if (frames == 60) say("ready", 32, 0, 0);
    }
}
#endif
