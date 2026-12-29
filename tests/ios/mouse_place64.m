// The Mac's pointer and the program's own stay one (w64/mac_place.h, w64/mac_pointer.h). A Catalyst program with stand-ins for the desktop: nothing here moves the real pointer.
#import <UIKit/UIKit.h>
#include <assert.h>
static CGPoint desk = {500, 400}; static int warps, apart_now; static CGRect frame = {{100, 50}, {800, 628}};       /* a title bar of 28 over a picture of 800 by 600 */
static CGError warp(CGPoint p) { desk = p; warps++; return kCGErrorSuccess; } static CGError associate(boolean_t on) { apart_now = !on; return kCGErrorSuccess; }
static CFArrayRef windows(CGWindowListOption o, CGWindowID w) {
    NSDictionary *r = [(NSDictionary *)CGRectCreateDictionaryRepresentation(frame) autorelease];
    return (CFArrayRef)[@[@{(id)kCGWindowOwnerPID: @(getpid()), (id)kCGWindowLayer: @0, (id)kCGWindowBounds: r}, @{(id)kCGWindowOwnerPID: @1, (id)kCGWindowLayer: @0, (id)kCGWindowBounds: @{@"X": @0, @"Y": @0, @"Width": @9000, @"Height": @9000}}] retain]; }
#define CGWarpMouseCursorPosition warp
#define CGAssociateMouseAndMouseCursorPosition associate
#define CGWindowListCopyWindowInfo windows
#define CGEventCreate(x) ((CGEventRef)CFRetain(CFSTR("e")))
#define CGEventGetLocation(e) desk
typedef struct { int n; } w64win; static w64win g_w; static int g_gcdown, g_mouse_lock, g_hide, g_nocurs, g_raw = 1, covered, forgot; static double g_mx, g_my, turned; static UIWindow *win; static UIView *view, *over;
static w64win *input_window(void) { return &g_w; } static void pointer_turn(double x, double y) { turned += x; } static void pointer_apply(void); static void buttons_up(int w) {}
static void pointer_button(w64win *w, int b, int d, int twice) {} static int views_pressed(int l) { return 0; } static void views_forget(void) { forgot++; }
static UIView *w64_ios_host_view(void) { return view; } static int daisy_covered(void) { return covered; } static int sheet_up(void) { return 0; } static int w64_ios_wants_lock(void) { return g_mouse_lock && !covered; }
static UIView *game_view(CGPoint *at) { if (at) *at = CGPointMake(g_mx / 2, g_my / 2); return view; }                /* the program has two pixels to a point */
#include "../../w64/mac_pointer.h"
static void pointer_apply(void) { mac_hold(); }
/* the game's view, with its handlers from w64/user32.m */
static int pushed, state = UIGestureRecognizerStateChanged; static CGPoint hover;
static void rawpush(int k, int dx, int dy, uint32_t b, uint32_t wh, uint32_t vk, uint32_t sc, int up) { pushed += abs(dx) + abs(dy); } static void mouse(w64win *w, uint32_t m, int vk, int d, uint32_t r, uint64_t x) { pushed++; } static void (*w64_input_tap)(int, int, int);
@interface Hover : NSObject @end
@implementation Hover - (int)state { return state; } - (CGPoint)locationInView:(id)v { return hover; } - (CGPoint)translationInView:(id)v { return hover; } - (void)setTranslation:(CGPoint)p inView:(id)v {} @end
@interface Handlers : UIView { @public w64win *w; CGPoint lastPt; int hasLast, hovers, follows, mouseDown; } @end
@implementation Handlers
- (CGPoint)mapPoint:(CGPoint)p { return p; }
- (void)put:(CGPoint)p { lastPt = p; hasLast = 1; g_mx = p.x; g_my = p.y; }
- (UIWindow *)window { return win; } - (CGPoint)convertPoint:(CGPoint)p fromView:(UIView *)v { return p; }
- (int)scroll:(double)by { pushed++; return 1; }
HANDLERS
@end
#import <objc/runtime.h>
/* a UIWindow needs an app with a scene */
@interface Window : UIView @end
@implementation Window - (BOOL)isKeyWindow { return YES; } @end
static int ready;
@interface Picture : UIView @end
@implementation Picture - (UIWindow *)window { return ready ? win : nil; } - (CGPoint)convertPoint:(CGPoint)p toView:(UIView *)v { return [super convertPoint:p toView:v ?: win]; } @end
@interface App : NSObject @end
@implementation App + (id)sharedApplication { static App *a; return a ?: (a = [App new]); } - (BOOL)isActive { return YES; } @end
static void moved(double x, double at) { mac_event(@{@"type": @5, @"deltaX": @(x), @"deltaY": @0, @"timestamp": @(at)}); }
static void take(int on) { g_mouse_lock = on; mac_hold(); }
static void at(double x, double y) { if (hypot(desk.x - x, desk.y - y) > .01) { fprintf(stderr, "the pointer is at %g,%g and not %g,%g\n", desk.x, desk.y, x, y); abort(); } }
static void run(void) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]]; }
int main(void) { @autoreleasepool {
    Class app = NSClassFromString(@"NSApplication"); if (app) { method_setImplementation(class_getClassMethod(app, @selector(sharedApplication)), class_getMethodImplementation(object_getClass(App.class), @selector(sharedApplication))); }
    win = (UIWindow *)[[Window alloc] initWithFrame:CGRectMake(0, 0, 800, 600)]; view = [[Picture alloc] initWithFrame:win.bounds]; [win addSubview:view]; ready = 1;
    double now = CACurrentMediaTime();
    take(1); assert(g_held && apart_now && !warps); at(500, 400);                       /* over the game: it stays */
    moved(5, now); assert(turned == 5);                                                 /* and the first movement counts */
    g_mx = 200; g_my = 100; take(0); assert(!g_held && !apart_now && warps == 1 && forgot); at(200, 128);   /* let go: where the program has it, 100 + 200 / 2 and 50 + 28 + 100 / 2 */
    take(1); assert(warps == 1); take(0); assert(warps == 1);                           /* a click that takes it and gives it back moves nothing */
    mac_set(400, 200); run(); at(300, 178); assert(warps == 2 && !apart_now && g_mx == 400);              /* SetCursorPos */
    mac_set(10, 10); mac_set(800, 400); run(); at(500, 278); assert(warps == 3);        /* two in a row: the last */
    take(1); mac_set(20, 20); run(); at(500, 278); g_mx = g_my = 20; take(0); at(110, 88);   /* while it is held: afterwards */
    desk = CGPointMake(300, 60); int n = warps; turned = 0; mac_warped = 0; take(1); at(500, 364); assert(warps == n + 1);    /* the title bar: the middle */
    moved(3, mac_warped - 1); assert(turned == 3); moved(900, mac_warped + 1); assert(turned == 3); moved(4, CACurrentMediaTime()); assert(turned == 7);   /* only the warp's own distance is left out */
    covered = 1; mac_hold(); assert(!g_held); at(500, 364); mac_set(0, 0); run(); at(500, 364); covered = 0;    /* the settings sheet is up: the pointer is the person's */
    over = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 100, 100)]; [win addSubview:over]; desk = CGPointMake(150, 100); mac_hold(); assert(g_held); at(500, 364);   /* a button of the app: clicks have to reach the game */
    g_mx = 9000; g_my = -9; take(0); at(899, 78);                                       /* outside the picture: its edge */
    frame = CGRectMake(0, 0, 1600, 1200); g_mx = g_my = 200; take(1); take(0); at(200, 200);                /* a window twice as large as UIKit has it */
    Handlers *h = [Handlers new]; h->w = &g_w; id by = [Hover new];
    hover = CGPointMake(10, 10); [h onHover:by]; hover.x = 30; pushed = 0; [h onHover:by]; assert(pushed == 21); [h onScroll:by]; assert(pushed == 22);
    take(1); mac_free(1); assert(!g_held && g_freed); pushed = 0; hover.x = 300; [h onHover:by]; [h onScroll:by]; hover.x = 90; [h onHover:by]; assert(!pushed);   /* Control+Command: the camera stands still */
    mac_free(0); assert(g_held); take(0); [h onHover:by]; assert(pushed == 1);                              /* given back: no jump from where it was */
    /* the pointer leaves the window: the program is told where it is, as in Windows, and not the last place at the edge */
    frame = CGRectMake(100, 50, 800, 628); h.frame = win.bounds; hover = CGPointMake(799, 300); [h onHover:by]; assert(g_mx == 799);
    desk = CGPointMake(950, 378); state = UIGestureRecognizerStateEnded; pushed = 0; [h onHover:by]; assert(g_mx >= 850 && g_my == 300 && pushed);
    desk = CGPointMake(20, 10); run(); run(); assert(g_mx <= -80 && g_my <= -68);                           /* and goes on being told */
    pushed = 0; run(); run(); assert(!pushed);                                                          /* it stands still */
    covered = 1; desk = CGPointMake(2000, 378); run(); run(); assert(g_mx <= -80); covered = 0; run(); run(); assert(g_mx >= 1900);
    take(1); double x = g_mx; desk.x = 3000; run(); run(); assert(g_mx == x); take(0);                      /* a held mouse has no place */
    state = UIGestureRecognizerStateChanged; hover = CGPointMake(400, 300); desk = CGPointMake(3000, 378); [h onHover:by]; run(); run(); assert(g_mx == 400);   /* back in the window */
    puts("ok"); return 0; } }
