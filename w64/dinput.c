/* DirectInput 8 for 64-bit programs: the system keyboard and mouse, read from the window layer's key state. No game
   controllers are listed. The method tables follow the IDirectInput8 / IDirectInputDevice8 layouts (W and A have the same
   methods, and differ in the text of a DIDEVICEOBJECTINSTANCE). */
#include "w64.h"
#include "dinput_keys.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define H WINAPI64
void *w64_native_fn(const char *, const char *);

typedef struct { void **vt; uint32_t ref; int kind, wide, acquired; int32_t seen[3]; } dobj;   /* kind: 0 = the DirectInput object, 1 = keyboard, 2 = mouse; wide: the W interface */
static H uint32_t ok(void) { return 0; }
static H uint32_t notimpl(void) { return 0x80004001u; }
static H uint32_t qi(dobj *o, const void *iid, void **out) { o->ref++; *out = o; return 0; }
static H uint32_t addref(dobj *o) { return ++o->ref; }
static H uint32_t release(dobj *o) { uint32_t r = --o->ref; if (!r) free(o); return r; }

/* How far the mouse and its wheel have gone since the program started: user32.m adds to it. DirectInput tells a program how far that is
   since it last asked, whether or not the pointer could move (Halo: Reach turns its camera with it). */
static _Atomic int32_t g_moved[3];
void w64_mouse_moved(int x, int y, int wheel) { g_moved[0] += x; g_moved[1] += y; g_moved[2] += wheel; }
static void since(dobj *d, int32_t *o) { for (int i = 0; i < 3; i++) { int32_t now = g_moved[i]; if (o) o[i] = (int32_t)((uint32_t)now - (uint32_t)d->seen[i]); d->seen[i] = now; } }

static int16_t key(int vk) { static H int16_t (*f)(int); if (!f) f = w64_native_fn("USER32.dll", "GetAsyncKeyState"); return f ? f(vk) : 0; }
static uint32_t vsc(uint32_t vk) { static H uint32_t (*f)(uint32_t, uint32_t); if (!f) f = w64_native_fn("USER32.dll", "MapVirtualKeyW"); uint32_t s = f ? f(vk, 0) : 0;
    /* the keys that share a number with the keypad or the left side: DirectInput sets the high bit for them */
    return s && ((vk >= 0x21 && vk <= 0x28) || vk == 0x2d || vk == 0x2e || (vk >= 0x5b && vk <= 0x5d) || vk == 0x6f || vk == 0xa3 || vk == 0xa5) ? s | 0x80 : s; }

/* IDirectInputDevice8 */
static H uint32_t caps(dobj *d, uint32_t *c) { if (!c) return 0x80070057u; uint32_t n = c[0]; memset(c + 1, 0, n > 4 ? n - 4 : 0);
    c[1] = 5; c[2] = d->kind == 1 ? 0x13 : 0x12; c[3] = d->kind == 2 ? 3 : 0; c[4] = d->kind == 1 ? 128 : 4; return 0; }
static H uint32_t state(dobj *d, uint32_t n, uint8_t *o) {
    memset(o, 0, n);
    if (d->kind == 1) { for (int vk = 1; vk < 256; vk++) if (key(vk) & 0x8000) { uint32_t s = vsc(vk); if (s && s < n) o[s] = 0x80; } return 0; }
    if (d->kind == 2 && n >= 16) { o[12] = key(1) & 0x8000 ? 0x80 : 0; o[13] = key(2) & 0x8000 ? 0x80 : 0; o[14] = key(4) & 0x8000 ? 0x80 : 0; o[15] = key(5) & 0x8000 ? 0x80 : 0; if (n >= 20) o[16] = key(6) & 0x8000 ? 0x80 : 0;   /* DIMOUSESTATE, DIMOUSESTATE2 */
        int32_t m[3]; since(d, m); memcpy(o, m, sizeof m); return 0; }
    return 0; }
/* what moved before is not told; a program may call this in every frame, and then it changes nothing */
static H uint32_t acquire(dobj *d) { if (d->acquired) return 1; d->acquired = 1; since(d, 0); return 0; }
static H uint32_t unacquire(dobj *d) { if (!d->acquired) return 1; d->acquired = 0; return 0; }
static H uint32_t data(dobj *d, uint32_t sz, void *o, uint32_t *n, uint32_t f) { if (n) *n = 0; return 0; }   /* nothing buffered */
static H uint32_t info(dobj *d, uint32_t *i) { if (i && i[0] > 4) memset(i + 1, 0, i[0] - 4); return 0; }
/* A DIDEVICEOBJECTINSTANCE of a key, an axis or a button, by its place in the device's list. */
enum { OBJECT_A = 316, OBJECT_W = 576, OBJECT_FF = 24 };   /* OBJECT_FF: what DirectX 3's structure lacks at the end */
static unsigned objects(dobj *d) { return d->kind == 1 ? sizeof di_keys : 7; }   /* a mouse: X, Y, wheel and 4 buttons, as caps says */
static void object(dobj *d, unsigned i, uint32_t *o) {
    int key = d->kind == 1, axis = !key && i < 3; uint32_t n = key ? di_keys[i] : axis ? i : i - 3; char name[32];
    memset(o, 0, d->wide ? OBJECT_W : OBJECT_A); o[0] = d->wide ? OBJECT_W : OBJECT_A;
    o[1] = key ? 0x55728220 : axis ? 0xa36d02e0 + i : 0xa36d02f0; o[2] = key ? 0x11cfd33c : 0x11cfc9f3; o[3] = 0x4544c7bf; o[4] = 0x5453;
    o[5] = key ? n : axis ? i * 4 : 12 + n; o[6] = n << 8 | (axis ? 1 : 4); o[7] = axis ? 0x100 : 0;
    if (key) strcpy(name, di_key_name(n)); else if (axis) snprintf(name, sizeof name, "%c Axis", 'X' + i); else snprintf(name, sizeof name, "Button %u", n);
    if (d->wide) for (int k = 0; name[k]; k++) ((uint16_t *)(o + 8))[k] = (uint8_t)name[k]; else strcpy((char *)(o + 8), name); }
/* The object that a program names by its place in the state (how 1) or by its type and number (how 2). */
static int find_object(dobj *d, uint32_t what, uint32_t how, uint32_t *o) {
    for (unsigned i = 0; i < objects(d); i++) { object(d, i, o);
        if (how == 1 ? o[5] == what : how == 2 && o[6] >> 8 == (what >> 8 & 0xffff) && (o[6] & what & 255)) return 1; }
    return 0; }
static H uint32_t enum_objects(dobj *d, void *cb, void *ref, uint32_t type) {
    if (!cb) return 0x80070057u; uint32_t o[OBJECT_W / 4];
    for (unsigned i = 0; i < objects(d); i++) { object(d, i, o); if (type && !(type & o[6] & 255)) continue;
        if (!GCALL(int, ((WINAPI64 int (*)(const void *, void *))cb), 2, o, ref)) break; }
    return 0; }
static H uint32_t object_info(dobj *d, uint32_t *out, uint32_t what, uint32_t how) {
    uint32_t o[OBJECT_W / 4], full = d->wide ? OBJECT_W : OBJECT_A, n = out ? out[0] : 0;
    if (n != full && n != full - OBJECT_FF) return 0x80070057u;
    if (!find_object(d, what, how, o)) return 0x80070002u;   /* DIERR_OBJECTNOTFOUND */
    o[0] = n; memcpy(out, o, n); return 0; }
static H uint32_t get_property(dobj *d, const void *which, uint32_t *p) {
    if (!p) return 0x80070057u;
    if ((uintptr_t)which == 20) {   /* DIPROP_KEYNAME: a DIPROPSTRING, whose text is wide in both interfaces */
        uint32_t o[OBJECT_W / 4]; if (p[0] != 536 || p[1] != 16) return 0x80070057u;
        if (!find_object(d, p[2], p[3], o)) return 0x80070002u;
        uint16_t *t = (uint16_t *)(p + 4); int k = 0;
        do t[k] = d->wide ? ((uint16_t *)(o + 8))[k] : ((uint8_t *)(o + 8))[k]; while (t[k++]);
        return 0; }
    if (d->kind == 2 && p[0] == 20 && ((uintptr_t)which == 2 || (uintptr_t)which == 3)) {   /* DIPROP_AXISMODE: relative. DIPROP_GRANULARITY: a notch of the wheel is 120 */
        if ((uintptr_t)which == 2) p[4] = 1; else { uint32_t o[OBJECT_W / 4]; p[4] = p[3] && find_object(d, p[2], p[3], o) && o[5] == 8 ? 120 : 1; } return 0; }
    return p[0] == 536 ? 0x80004001u : 0; }   /* no other text, and not success with nothing written */
static H uint32_t poll(dobj *d) { return 1; }   /* DI_NOEFFECT */
static void *dev_vt[32];

/* IDirectInput8 */
static H uint32_t create_device(dobj *o, const uint32_t *guid, dobj **out, void *u) {
    int k = guid && guid[0] == 0x6F1D2B61 ? 1 : guid && guid[0] == 0x6F1D2B60 ? 2 : 0;   /* GUID_SysKeyboard / GUID_SysMouse */
    if (!k) { *out = 0; return 0x80040154u; }   /* DIERR_DEVICENOTREG: no other devices */
    dobj *d = calloc(1, sizeof *d); d->vt = dev_vt; d->ref = 1; d->kind = k; d->wide = o->wide; since(d, 0); *out = d; return 0; }
static H uint32_t enum_devices(dobj *o, uint32_t type, void *cb, void *ref, uint32_t fl) { return 0; }   /* no controllers to list */
static H uint32_t device_status(dobj *o, const uint32_t *guid) { return guid && (guid[0] == 0x6F1D2B61 || guid[0] == 0x6F1D2B60) ? 0 : 1; }
static void *di_vt[11];

W64(DINPUT8, DirectInput8Create, uint32_t, void *h, uint32_t v, const void *iid, void **o, void *u) {
    if (!di_vt[0]) {
        void *d[11] = {qi, addref, release, create_device, enum_devices, device_status, notimpl, ok, notimpl, notimpl, notimpl}; memcpy(di_vt, d, sizeof d);
        void *e[32] = {qi, addref, release, caps, enum_objects, get_property, ok, acquire, unacquire, state, data, ok, ok, ok, object_info, info};
        for (int i = 16; i < 32; i++) e[i] = notimpl; e[17] = ok; e[25] = poll; memcpy(dev_vt, e, sizeof e);
    }
    if (!o) return 0x80070057u; dobj *d = calloc(1, sizeof *d); d->vt = di_vt; d->ref = 1; d->wide = iid && *(const uint32_t *)iid == 0xbf798031u;   /* IID_IDirectInput8W */
    *o = d; return 0; }
