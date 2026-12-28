// A mouse button whose release AppKit kept to itself is let go (w64/mac_pointer.h). A Catalyst program with stand-ins for AppKit's classes.
#import <UIKit/UIKit.h>
#include <assert.h>
typedef struct { int n; } w64win; static w64win g_w; static int g_gcdown, g_mouse_lock = 1, g_hide, g_nocurs, g_raw, down[3], sent, pressed, view_down;
static w64win *input_window(void) { return &g_w; } static void pointer_turn(double x, double y) {} static void pointer_apply(void);
static void pointer_button(w64win *w, int b, int d, int twice) { assert(down[b] != d); down[b] = d; sent++; }
static UIView *w64_ios_host_view(void) { return nil; } static int w64_ios_wants_lock(void) { return 1; } static double g_mx, g_my; static int daisy_covered(void) { return 0; } static int sheet_up(void) { return 0; } static UIView *game_view(CGPoint *at) { return nil; } static void views_forget(void) {}
static int views_pressed(int let_go) { int n = view_down; if (let_go) view_down = 0; return n; }
#import <objc/runtime.h>
static unsigned long now_pressed(id c, SEL n) { return pressed; }
UP
#include "../../w64/mac_pointer.h"
static void pointer_apply(void) {}
static void event(int type) { mac_event(@{@"type": @(type), @"buttonNumber": @2}); }
static void run(double s) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }
int main(void) { @autoreleasepool {
    method_setImplementation(class_getClassMethod(NSClassFromString(@"NSEvent"), NSSelectorFromString(@"pressedMouseButtons")), (IMP)now_pressed);
    g_held = YES; pressed = 1; event(1); run(.4); assert(down[0]);                                  /* held for as long as it is */
    event(3); pressed = 3; run(.3); assert(down[0] && down[1]);
    pressed = 2; run(.3); assert(!down[0] && down[1] && g_gcdown == 2);                             /* its release never came */
    pressed = 0; event(4); assert(!down[1] && !g_gcdown); int n = sent; run(.3); assert(sent == n); /* one that came is not sent twice */
    pressed = 0; event(1); event(2); assert(!down[0]); run(.3); assert(sent == n + 2);              /* a quick click */
    view_down = 1; pressed = 1; mac_watch(); run(.3); assert(view_down); pressed = 0; run(.3); assert(!view_down);   /* the same for a click in a menu */
    puts("ok"); return 0; } }
