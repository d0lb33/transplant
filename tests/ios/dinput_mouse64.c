// The DirectInput mouse of a 64-bit program: how far it moved since the last question (w64/dinput.c).
#include "../../w64/dinput.c"
#undef NDEBUG
#include <assert.h>
static int down; static H int16_t async(int vk) { return vk == down ? (int16_t)0x8000 : 0; }
void *w64_native_fn(const char *dll, const char *name) { return !strcmp(name, "GetAsyncKeyState") ? (void *)async : 0; }
#define CALL(o, i, ...) ((H uint32_t (*)())(o)->vt[i])(o, ##__VA_ARGS__)
typedef H uint32_t (*make)(dobj *, const uint32_t *, dobj **, void *); typedef H uint32_t (*none)(dobj *); typedef H uint32_t (*get)(dobj *, uint32_t, void *); typedef H uint32_t (*prop)(dobj *, const void *, uint32_t *);
static void is(dobj *m, int x, int y, int z) { int32_t s[5]; assert(!((get)m->vt[9])(m, 20, s)); if (s[0] != x || s[1] != y || s[2] != z) { printf("%d %d %d, not %d %d %d\n", s[0], s[1], s[2], x, y, z); exit(1); } }
int main(void) {
    dobj *di = 0, *m = 0, *other = 0; const uint32_t mouse[4] = {0x6F1D2B60, 0x11CFD5A0, 0x4544C7BF, 0x5453}; w64_mouse_moved(1000, 1000, 120);
    assert(!w_DINPUT8_DirectInput8Create(0, 0x800, 0, (void **)&di, 0) && !((make)di->vt[3])(di, mouse, &m, 0) && !((make)di->vt[3])(di, mouse, &other, 0));
    w64_mouse_moved(50, 50, 0); assert(((none)m->vt[7])(m) == 0); is(m, 0, 0, 0);          /* nothing from before Acquire */
    w64_mouse_moved(3, -4, 0); w64_mouse_moved(2, -1, -120); assert(((none)m->vt[7])(m) == 1); is(m, 5, -5, -120); is(m, 0, 0, 0);
    is(other, 55, 45, -120);                                                                /* each device counts for itself */
    down = 2; uint8_t s[16]; assert(!((get)m->vt[9])(m, 16, s) && !s[12] && s[13] == 0x80 && !s[14] && !s[15]);
    down = 6; uint8_t b[20]; assert(!((get)m->vt[9])(m, 20, b) && !b[15] && b[16] == 0x80);
    assert(((none)m->vt[8])(m) == 0 && ((none)m->vt[8])(m) == 1); w64_mouse_moved(9, 9, 0); assert(((none)m->vt[7])(m) == 0); is(m, 0, 0, 0);
    uint32_t p[5] = {20, 16, 8, 1, 7}; assert(!((prop)m->vt[5])(m, (void *)3, p) && p[4] == 120); p[2] = 0; assert(!((prop)m->vt[5])(m, (void *)3, p) && p[4] == 1); assert(!((prop)m->vt[5])(m, (void *)2, p) && p[4] == 1);
    puts("ok"); return 0; }
