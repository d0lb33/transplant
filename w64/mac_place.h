#pragma once
/* The Mac's pointer and the place that a program has for it, in a Mac Catalyst app. Shared by w64/mac_pointer.h and
   ios/CatalystMouse.inc. While a program holds the mouse its pointer stands still, and afterwards the Mac's is where the
   program has its own: Windows has only one, and two that differ make the next movement a jump. Main thread. */
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
static double mac_warped;                         /* when the pointer was last put somewhere, 0 once the mouse has moved since */
static CGPoint mac_pointer(void) { CGPoint p = CGPointZero; CGEventRef e = CGEventCreate(NULL); if (e) { p = CGEventGetLocation(e); CFRelease(e); } return p; }
/* the app's largest window, in the desktop's points from the top left */
static BOOL mac_window(CGRect *out) {
    CFArrayRef all = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID); CGRect mine = CGRectZero;
    for (CFIndex i = 0; all && i < CFArrayGetCount(all); i++) {
        CFDictionaryRef w = CFArrayGetValueAtIndex(all, i), bounds = CFDictionaryGetValue(w, kCGWindowBounds); CFNumberRef a = CFDictionaryGetValue(w, kCGWindowOwnerPID), b = CFDictionaryGetValue(w, kCGWindowLayer);
        int pid = 0, layer = 0; CGRect r; if (a) CFNumberGetValue(a, kCFNumberIntType, &pid); if (b) CFNumberGetValue(b, kCFNumberIntType, &layer);
        if (pid != getpid() || layer || !bounds || !CGRectMakeWithDictionaryRepresentation(bounds, &r)) continue;
        if (r.size.width * r.size.height > mine.size.width * mine.size.height) mine = r; }
    if (all) CFRelease(all);
    *out = mine; return !CGRectIsEmpty(mine); }
/* A point of the UIWindow on the desktop, and back. Its scale can differ from the window's, and a title bar is above it. */
static CGPoint mac_out(CGRect f, CGSize s, CGPoint p) { double k = f.size.width / s.width; return CGPointMake(f.origin.x + p.x * k, CGRectGetMaxY(f) - (s.height - p.y) * k); }
static CGPoint mac_in(CGRect f, CGSize s, CGPoint p) { double k = f.size.width / s.width; return CGPointMake((p.x - f.origin.x) / k, s.height - (CGRectGetMaxY(f) - p.y) / k); }
static BOOL mac_warp(CGPoint p) { if (CGWarpMouseCursorPosition(p) != kCGErrorSuccess) return NO; mac_warped = CACurrentMediaTime(); return YES; }
/* The first movement made after a warp has the warp's distance in it. One made before, and only now read, has not. */
static BOOL mac_first(double made) { if (!mac_warped || made < mac_warped) return NO; mac_warped = 0; return YES; }
/* The program takes the mouse. A pointer over its picture stays there, so that nothing moves; any other goes to the middle, where clicks reach the game. */
static BOOL mac_take(UIView *v) {
    CGRect f; if (!mac_window(&f)) return NO;
    UIWindow *w = v.window; CGSize s = w.bounds.size; if (s.width > 0 && s.height > 0) {
        CGPoint p = mac_in(f, s, mac_pointer());
        if (CGRectContainsPoint(CGRectInset(w.bounds, 8, 8), p) && [w hitTest:p withEvent:nil] == v) return YES; }
    return mac_warp(CGPointMake(CGRectGetMidX(f), CGRectGetMidY(f))); }
/* The Mac's pointer goes to a point of the program's view. macOS would keep the mouse still for a moment after a warp: the last call ends that. */
static void mac_put(UIView *v, CGPoint p) {
    CGRect f; UIWindow *w = v.window; CGSize s = w.bounds.size; if (!w || s.width <= 0 || s.height <= 0 || !mac_window(&f)) return;
    p = CGPointMake(MAX(0, MIN(p.x, v.bounds.size.width - 1)), MAX(0, MIN(p.y, v.bounds.size.height - 1)));
    CGPoint to = mac_out(f, s, [v convertPoint:p toView:nil]), at = mac_pointer();
    if (hypot(to.x - at.x, to.y - at.y) > 1.5 && mac_warp(to)) CGAssociateMouseAndMouseCursorPosition(true); }
/* Where the Mac's pointer is in the view's points, also outside of the window: there UIKit reports nothing. */
static BOOL mac_over(UIView *v, CGPoint *p) {
    CGRect f; UIWindow *w = v.window; CGSize s = w.bounds.size; if (!w || s.width <= 0 || s.height <= 0 || !mac_window(&f)) return NO;
    *p = [v convertPoint:mac_in(f, s, mac_pointer()) fromView:nil]; return YES; }
/* How far a point is outside of the view, each way, and the closest point that is in it */
static CGPoint mac_beyond(CGSize b, CGPoint p, CGPoint *in) { *in = CGPointMake(MAX(0, MIN(p.x, b.width)), MAX(0, MIN(p.y, b.height))); return CGPointMake(p.x - in->x, p.y - in->y); }
