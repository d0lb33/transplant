/* 64-bit runtime: loads modules that pe64.py placed at fixed addresses. */
#pragma once
#include <stdint.h>
#include <stddef.h>
/* First address above the Windows application range reported by GetSystemInfo. */
#define W64_USER_END 0x7fffffff0000ull
#ifdef __OBJC__
#include <TargetConditionals.h>
#include <CoreGraphics/CoreGraphics.h>
#if TARGET_OS_IOS
#import <UIKit/UIKit.h>
/* The program's screen is the app's view, measured in the lines the player chose (user32.m), not in points: a phone has
   too few points for a sharp picture. */
CGSize w64_ios_guest(void);
CGSize w64_ios_full(void);      /* without the size a program chose for the whole screen */
CGSize w64_ios_largest(void);   /* what the screen may become */
CGRect w64_ios_picture(CGRect bounds);
void w64_ios_keep_size(int w, int h);
static inline CGSize w64_screen(void) { return w64_ios_guest(); }
#else
#include <dispatch/dispatch.h>
#include <math.h>
#include <stdlib.h>
/* Win32 sees one primary display. In Retina mode its coordinates are backing
   pixels, while AppKit and CoreGraphics cursor positions stay in points.
   Query the display mode without calling AppKit on a guest thread. Keep the
   scale stable for the session, including while a window changes screens.
   W64_RETINA=1 is the display's own 2; W64_SCALE is a number between 1 and 2,
   for a screen with room for 1920 x 1080 whose windows do not get small. */
static inline CGFloat w64_backing_scale(void) {
    static dispatch_once_t once;
    static CGFloat scale = 1;
    dispatch_once(&once, ^{
        const char *v = getenv("W64_RETINA"), *s = getenv("W64_SCALE");
        double want = s ? atof(s) : v && atoi(v) ? 2 : 1;
        if (!(want > 1)) return;
        CGDisplayModeRef m = CGDisplayCopyDisplayMode(CGMainDisplayID());
        if (!m) return;
        size_t w = CGDisplayModeGetWidth(m);
        if (w && CGDisplayModeGetPixelWidth(m) >= w * 2) scale = want < 2 ? want : 2;
        CGDisplayModeRelease(m);
    });
    return scale;
}
/* Points at the top of the main display that the camera's notch and the menu bar beside it take (user32.m). The
   program's screen begins below them: a full-screen game lost its first lines there. AppKit counts from the bottom,
   so only positions that CoreGraphics counts from the top need to add it: w64_cg_point. */
double w64_notch(void);
static inline CGSize w64_screen(void) {
    CGSize z = CGDisplayBounds(CGMainDisplayID()).size;
    CGFloat k = w64_backing_scale();
    return CGSizeMake(z.width * k, (z.height - w64_notch()) * k);
}
static inline CGPoint w64_guest_point(CGPoint p) {
    CGFloat k = w64_backing_scale();
    return CGPointMake(p.x * k, p.y * k);
}
static inline CGPoint w64_host_point(CGFloat x, CGFloat y) {
    CGFloat k = w64_backing_scale();
    return CGPointMake(x / k, y / k);
}
static inline CGPoint w64_cg_point(CGFloat x, CGFloat y) {
    CGPoint p = w64_host_point(x, y);
    return CGPointMake(p.x, p.y + w64_notch());
}
static inline CGRect w64_host_rect(CGFloat x, CGFloat y, CGFloat w, CGFloat h) {
    CGFloat k = w64_backing_scale();
    /* AppKit rounds fractional frame edges outwards. Align the origin first
       so centering on an odd guest coordinate never adds a row or column. */
    return CGRectMake(round(x / k), round((w64_screen().height - y - h) / k), w / k, h / k);
}
#endif
#endif
#ifdef DAISY_W32
#include "w32.h"
#else
/* W64_LIFTED: the program's own code runs as lifted arm64 (a cpu_t holds its registers). Not for a .NET program,
   whose code is compiled for the Mac directly. */
#if defined(__aarch64__) && !defined(DAISY_MANAGED)
#define W64_LIFTED 1
#else
#define W64_LIFTED 0
#endif
#if defined(DAISY_MANAGED)
/* a .NET program compiled ahead of time (tools/daisynet.py): its imports call these functions directly with the Mac's
   own convention, so they carry no Windows convention and are global (the link names each one after its Windows
   import). Its callbacks (window procedures, enumerators) are compiled code with the Mac convention too. */
#define WINAPI64
/* weak: a function two sources define (a fuller one added later beside an early one) is taken from the first source
   in link order, the same one the section lookup (find_native) answers with in a game's build */
#define W64_LINK __attribute__((weak))
#include <stdarg.h>                              /* the C runtime's variadic functions take the Mac's own va_list */
#define __builtin_ms_va_list va_list
#define __builtin_ms_va_start(a, last) va_start(a, last)
#define __builtin_ms_va_end(a) va_end(a)
#define __builtin_ms_va_copy(d, s) va_copy(d, s)
#define __builtin_ms_va_arg(a, T) va_arg(a, T)
#elif defined(__aarch64__)
#include "a64.h"                                 /* lifted code: WINAPI64, WCALL and GCALL for arm64 */
#define W64_LINK static
#else
#define WINAPI64 __attribute__((ms_abi))
#define W64_LINK static
#endif
#ifdef DAISY_LIBRARY_HOST
/* a program's end is not the app's (ios/AppHost64.m). _Exit still is */
#include <stdlib.h>
#include <unistd.h>
__attribute__((noreturn)) void w64_ended(int code);
#define exit(code) w64_ended(code)
#define _exit(code) w64_ended(code)
#endif
typedef struct { uint64_t base, size, entry, slot; char name[]; } w64_mod;
typedef struct { const char *dll, *name; void *fn; } w64_native;
#define W64(dll, nm, ret, ...) W64_LINK WINAPI64 ret w_##dll##_##nm(__VA_ARGS__); \
    __attribute__((used, section("__DATA,w64nat"))) static const w64_native r_##dll##_##nm = {#dll ".dll", #nm, (void *)w_##dll##_##nm}; \
    W64_LINK WINAPI64 ret w_##dll##_##nm(__VA_ARGS__)
#define W64ADDR(dll, nm, sym) __attribute__((used, section("__DATA,w64nat"))) static const w64_native r_##dll##_##nm = {#dll ".dll", #nm, (void *)(sym)};
#define W64ALIAS(dll, dll2, nm) __attribute__((used, section("__DATA,w64nat"))) static const w64_native r_##dll2##_##nm = {#dll2 ".dll", #nm, (void *)w_##dll##_##nm};
void w64_seh_init(void); void w64_seh_thread(void); int w64_run(const w64_mod *m, int argc, char **argv);
#define W64ADDRN(dll, nm, sym, n) W64ADDR(dll, nm, sym)
#ifdef DAISY_MANAGED
/* a function registered by table entry (W64ADDR, W64ALIAS) also gets a global pointer, p_<dll>_<name>: a .NET program
   binds its imports at link time (daisynet) and jumps through it */
#undef W64ADDR
#undef W64ALIAS
#define W64ADDR(dll, nm, sym) __attribute__((used, section("__DATA,w64nat"))) static const w64_native r_##dll##_##nm = {#dll ".dll", #nm, (void *)(sym)}; \
    __attribute__((weak, used)) void *const p_##dll##_##nm = (void *)(sym);
#define W64ALIAS(dll, dll2, nm) __attribute__((used, section("__DATA,w64nat"))) static const w64_native r_##dll2##_##nm = {#dll2 ".dll", #nm, (void *)w_##dll##_##nm}; \
    __attribute__((weak, used)) void *const p_##dll2##_##nm = (void *)w_##dll##_##nm;
#endif
/* calls into the program's own code; the 32-bit build (w32.h) and arm64 (a64.h) route these through the runtime */
#if !defined(__aarch64__) || defined(DAISY_MANAGED)
#define WCALL(p, h, m, wp, lp) ((wndproc)(p))((void *)(h), (m), (wp), (lp))
#define GCALL(type, f, n, ...) (f)(__VA_ARGS__)
#define A64_FN(p) (p)                            /* the program's code is callable as it is */
#define A64_ONCE(p, a, b, c) ((WINAPI64 uint64_t (*)(uint64_t, uint64_t, uint64_t))(p))((uint64_t)(uintptr_t)(a), (uint64_t)(b), (uint64_t)(uintptr_t)(c))
#endif
#define W32_PROC(p) (p)
#define W32_LOW(p, n) (p)
#define DAISY_W32_TID 0x48                       /* thread id in the 64-bit TEB */
#endif
/* a C function whose Windows name is the same as the macOS one */
void  w64_init(void);                       /* once, main thread */
void  w64_thread_attach(void);              /* each thread, before it runs Windows code */
int   w64_load(const w64_mod *m);           /* bind imports, TLS, DllMain; 0 on success */
void  w64_prepare(const w64_mod *m, int argc, char **argv);   /* the program's module and arguments, before loading */
void *w64_export(const w64_mod *m, const char *name);
const char *w64_tmpdir(void);              /* this user's own temporary folder, ends in '/' */
uint8_t *w64_teb(void);
#define W64_TEB_TLSGEN(teb) ((uint32_t *)((teb) + 0x1a00))   /* ours, past what Windows has there: the generation each of the first 64 TLS slots was set in (k32.c) */
