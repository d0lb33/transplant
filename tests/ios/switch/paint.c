/* A 32-bit Direct3D 9 program for tests/ios/switch32.sh: a triangle of the fixed functions and one of a pixel shader, whose
 * colors are read back. No C runtime. */
typedef unsigned u32; typedef void *H;
#define IMPORT(r) __declspec(dllimport) r __stdcall
IMPORT(void) ExitProcess(u32); IMPORT(void) Sleep(u32); IMPORT(H) GetStdHandle(u32); IMPORT(int) WriteFile(H, const void *, u32, u32 *, void *);
IMPORT(unsigned short) RegisterClassA(const void *); IMPORT(u32) DefWindowProcA(H, u32, u32, u32);
IMPORT(H) CreateWindowExA(u32, const char *, const char *, u32, int, int, int, int, H, H, H, void *);
IMPORT(int) PeekMessageA(void *, H, u32, u32, u32); IMPORT(u32) DispatchMessageA(const void *); IMPORT(void *) Direct3DCreate9(u32);
#define CALL(o, slot, ...) ((u32 (__stdcall *)())(*(void ***)(o))[slot])(o, ##__VA_ARGS__)
int _fltused;
static void *dev, *target, *copy;
static void say(const char *s) { u32 n = 0; while (s[n]) n++; WriteFile(GetStdHandle((u32)-12), s, n, &n, 0); }
static u32 pixel(int x, int y) {
    struct { int pitch; char *at; } r;
    if (CALL(dev, 32, target, copy) || CALL(copy, 13, &r, 0, 16)) return 0xdeadbeef;
    u32 v = *(u32 *)(r.at + y * r.pitch + x * 4) & 0xffffff; CALL(copy, 14); return v;
}
static struct { float x, y, z, w; u32 color; } shape[3] = {{64, 4, .5f, 1, 0xffff8000}, {124, 124, .5f, 1, 0xffff8000}, {4, 124, .5f, 1, 0xffff8000}};
static void draw(void) { CALL(dev, 41); CALL(dev, 83, 4, 1, shape, 20); CALL(dev, 42); }
void __stdcall entry(void) {
    struct { u32 style; void *proc; u32 x[4], cursor, back; const char *menu, *name; } c = {0, DefWindowProcA, {0}, 0, 0, 0, "paint"};
    static const u32 code[] = {0xFFFF0200, 0x02000001, 0x800F0800, 0xA0E40000, 0xFFFF}; static const float blue[4] = {0, 0, 1, 1};     /* ps_2_0: mov oC0, c0 */
    RegisterClassA(&c); H win = CreateWindowExA(0, "paint", "paint", 0x90000000, 0, 0, 128, 128, 0, 0, 0, 0); void *d3d = Direct3DCreate9(32), *shader; int good = 1, frames = 0;
    u32 p[14] = {128, 128, 22, 1, 0, 0, 1, (u32)win, 1};
    if (!d3d || CALL(d3d, 16, 0, 1, win, 0x40, p, &dev) || CALL(dev, 38, 0, &target) || CALL(dev, 36, 128, 128, 22, 2, &copy, 0) || CALL(dev, 106, code, &shader)) { say("paint: FAILED to begin\n"); ExitProcess(1); }
    CALL(dev, 57, 137, 0); CALL(dev, 57, 22, 1); CALL(dev, 89, 0x44); CALL(dev, 109, 0, blue, 1);
    for (;;) {
        u32 m[7]; while (PeekMessageA(m, 0, 0, 0, 1)) DispatchMessageA(m);
        CALL(dev, 43, 0, 0, 1, 0x203040, 0, 0); CALL(dev, 107, 0); draw(); u32 fixed = pixel(64, 80), corner = pixel(2, 2);
        CALL(dev, 107, shader); draw(); u32 made = pixel(64, 80); CALL(dev, 17, 0, 0, 0, 0);
        if (++frames < 30) { Sleep(20); continue; }       /* the first ones can be without a shader that is still being made */
        if (frames == 30) say(fixed == 0xff8000 && corner == 0x203040 && made == 0x0000ff ? "paint: passed\n" : "paint: FAILED: other colors\n");
        Sleep(20);
    }
}
