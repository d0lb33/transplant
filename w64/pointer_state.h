#pragma once
/* What a finger, a mouse and a program's cursor calls mean together. Plain C with no system calls, shared by
   w64/user32.m and ios/user32_uikit.m and tested alone (tests/ios/pointer.c). */
#include <math.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>

/* ---- the program's cursor calls: does it want a position, or only movement? */
enum { PointerFree, PointerConfined, PointerLocked };
typedef struct {
    int hidden, clipped; int32_t clip[4];   /* ShowCursor or SetCursor(NULL), ClipCursor (left, top, right, bottom) */
    int x, y, count; double last, moved;    /* SetCursorPos to one place again and again; the first movement since */
} PointerSeen;
/* A clip this small holds the pointer still. SDL asks for two pixels each way, centre - 1 to centre + 1. */
static inline int pointer_still(const int32_t *r) { return (int64_t)r[2] - r[0] <= 2 && (int64_t)r[3] - r[1] <= 2; }
static inline int pointer_point(const PointerSeen *s) { return s->clipped && pointer_still(s->clip); }
/* A hidden cursor alone locks nothing: a game played with a controller hides it and still has menus to tap. */
static inline int pointer_mode(const PointerSeen *s) {
    if (s->hidden && (pointer_point(s) || s->count >= 4)) return PointerLocked;
    return s->clipped ? PointerConfined : PointerFree; }
/* A game can switch to raw mouse deltas and hide the cursor without ever moving it back.
   A raw registration alone is common in menus. Keep taps independent of hardware capture. */
static inline int pointer_mouse_lock(const PointerSeen *s, int raw_mouse) {
    return pointer_mode(s) == PointerLocked || (s->hidden && raw_mouse); }
static inline void pointer_set(PointerSeen *s, int x, int y, double now) {
    int same = s->count && abs(x - s->x) <= 2 && abs(y - s->y) <= 2 && (s->count >= 4 || now - s->last < .5);
    s->count = same ? s->count + (s->count < 4) : 1; s->x = x; s->y = y; s->last = now; s->moved = 0; }
/* The pointer moved. A program that still holds it in place puts it back within a few frames. */
static inline void pointer_moved(PointerSeen *s, double now) {
    if (!s->moved) s->moved = now; else if (now - s->moved > .5) s->count = 0; }

/* ---- one finger as a mouse. Places are the view's points; the caller carries out the steps in out[0..n) and sets n to 0.
   The pointer goes to the finger, the program gets time to see it there, then the button goes down and stays down long
   enough to be read once a frame. frames counts the pictures shown, 0 when nobody counts them.
   A program that draws a pointer of its own and moves it by the mouse's movement never says where it is. With reach set
   after finger_begin, a tap there first pushes that pointer into the top left corner (Home), where it stops, and then
   moves it to the finger (Reach). The program has to read the two apart, or they add up to one movement. */
enum { FingerPlace = 1, FingerDrag, FingerTurn, FingerDown, FingerUp, FingerHome, FingerReach };   /* Turn: x and y are a movement */
enum { FingerIdle, FingerAim, FingerHeld };
typedef struct { int what, button; double x, y; } FingerStep;
typedef struct {
    int phase, button, lifted, dragging, relative, second, twice, reach, n;
    double x0, y0, x, y, began, since; uint64_t frame;
    FingerStep out[8];
} FingerMouse;
#define FINGER_SLOP 8.0
static inline void finger_step(FingerMouse *f, int what, double x, double y) {
    if (f->n < 8) f->out[f->n++] = (FingerStep){what, f->button, x, y}; }
static inline int finger_waits(const FingerMouse *f) {
    return f->phase == FingerAim ? f->lifted || !(f->second || f->relative) : f->phase == FingerHeld && f->lifted; }
/* 1: this finger is now the mouse. 0: it is a second finger, which makes the tap a right click if it came in time. */
static inline int finger_begin(FingerMouse *f, double x, double y, int relative, int twice, double now, uint64_t frames) {
    if (f->phase && !f->lifted) { if (f->phase == FingerAim && !f->dragging) f->second = 1; return 0; }
    if (f->phase == FingerAim && f->reach) f->phase = FingerIdle;        /* its pointer is not there yet: no click elsewhere */
    if (f->phase == FingerAim) finger_step(f, FingerDown, f->x, f->y);   /* the tap before this one, not finished yet */
    if (f->phase) finger_step(f, FingerUp, f->x, f->y);
    f->phase = FingerAim; f->button = 1; f->lifted = f->dragging = f->second = f->reach = 0; f->relative = relative; f->twice = twice;
    f->x0 = f->x = x; f->y0 = f->y = y; f->began = f->since = now; f->frame = frames;
    if (!relative) finger_step(f, FingerPlace, x, y);
    return 1; }
/* The other finger is on the on-screen controls (on), or turned out to be no part of a tap (off). 1: it is a right click now. */
static inline int finger_second(FingerMouse *f, int on, double now) {
    if (!on) { if (f->second == 2) f->second = 0; return 0; }
    if (f->phase != FingerAim || f->lifted || f->dragging || f->second || now - f->began > .15) return 0;
    f->second = 2; return 1; }
static inline void finger_move(FingerMouse *f, double x, double y) {
    if (!f->phase || f->lifted || f->second == 1) return;
    if (!f->dragging) {
        if (hypot(x - f->x0, y - f->y0) < FINGER_SLOP) return;   /* a tap is never quite still */
        f->dragging = 1; f->second = 0; if (f->relative) { f->x = x; f->y = y; return; } }
    double dx = x - f->x, dy = y - f->y; f->x = x; f->y = y;
    if (f->relative) finger_step(f, FingerTurn, dx, dy);
    else if (f->phase == FingerHeld) finger_step(f, FingerDrag, x, y); }
static inline void finger_end(FingerMouse *f, double now) {
    if (!f->phase || f->lifted) return;
    if (f->second) f->button = 2;
    else if (f->relative && (f->dragging || now - f->began > .4)) { f->phase = FingerIdle; return; }
    f->lifted = 1; }
static inline void finger_cancel(FingerMouse *f) {
    if (f->phase == FingerHeld) finger_step(f, FingerUp, f->x, f->y);
    f->phase = FingerIdle; }
static inline void finger_tick(FingerMouse *f, double now, uint64_t frames) {
    if (!finger_waits(f)) return;
    double t = now - f->since; int seen = !frames || frames >= f->frame + 2;   /* the frame under way may have read its input */
    if (f->phase == FingerAim) {
        if (f->reach != 1 && (t < .03 || (!seen && t < .12))) return;
        if (f->reach) {                                                  /* 1: a tap to place, 2: it is in the corner */
            finger_step(f, f->reach == 1 ? FingerHome : FingerReach, f->x0, f->y0);
            f->reach = f->reach == 1 ? 2 : 0; f->since = now; f->frame = frames; return; }
        finger_step(f, FingerDown, f->x0, f->y0);
        if (f->dragging) finger_step(f, FingerDrag, f->x, f->y);
        f->phase = FingerHeld; f->since = now; f->frame = frames;
    } else if (t >= .05 && (seen || t >= .15)) { finger_step(f, FingerUp, f->x, f->y); f->phase = FingerIdle; } }

/* ---- who holds a key or a button: a real keyboard or mouse and a finger on the game, the on-screen keyboard and the touch
   pad's keyboard mode, the deck (ios/TouchDeck.m). The program sees it go down with the first of them and up with the last. */
enum { ByHand = 1, ByKeyboard = 2, ByDeck = 4 };
static inline int held_by(uint8_t *who, int by, int down) {      /* 1: the program has to hear of it */
    int others = *who & ~by; *who = (uint8_t)(down ? *who | by : others); return !others; }

/* ---- a character as a key of the US layout: its virtual key, 0 when no key types it */
static inline int key_of_char(unsigned c, int *shift) {
    static const char plain[] = "1234567890-=[]\\;',./`", held[] = "!@#$%^&*()_+{}|:\"<>?~";
    static const uint8_t vk[] = {'1','2','3','4','5','6','7','8','9','0',0xbd,0xbb,0xdb,0xdd,0xdc,0xba,0xde,0xbc,0xbe,0xbf,0xc0};
    *shift = 0;
    if (c >= 'a' && c <= 'z') return (int)c - 32;
    if (c >= 'A' && c <= 'Z') { *shift = 1; return (int)c; }
    if (c == '\n' || c == '\r') return 13;
    if (c == ' ' || c == '\t') return (int)c;
    for (int i = 0; c && i < (int)sizeof vk; i++) { if ((unsigned)plain[i] == c) return vk[i]; if ((unsigned)held[i] == c) { *shift = 1; return vk[i]; } }
    return 0; }
static inline unsigned char_with_shift(unsigned c) {
    static const char plain[] = "1234567890-=[]\\;',./`", held[] = "!@#$%^&*()_+{}|:\"<>?~";
    if (c >= 'a' && c <= 'z') return c - 32;
    const char *p = c && c < 128 ? strchr(plain, (int)c) : 0; return p ? (unsigned)held[p - plain] : c; }
