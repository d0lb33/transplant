// UIKit owns the controls. Only the small value snapshot crosses to guest threads.
#import <UIKit/UIKit.h>
#import <os/lock.h>
#include <stdatomic.h>
#import "LaunchOptions.h"
#import "TouchController.h"
#include "MacWindow.h"
#import "TouchState.h"
#import "PerfMonitor.h"
#import "PadMenu.h"
#import "Glass.h"
#import "Launcher.h"
#import "ControlsUI.h"
#import "TouchDeck.h"
#import "Ease.h"
#include "../runtime/Background.h"
#include "../w64/pointer_state.h"
#ifdef DAISY_IOS_DIAGNOSTICS
#import "Diagnostics.h"
#endif

static os_unfair_lock padLock = OS_UNFAIR_LOCK_INIT;
static TouchState state;
static NSString *const ready = @"DaisyTouchReady";
typedef NS_ENUM(NSInteger, PadMode) { Always, Fades, Touched, Hidden };
static BOOL logging;
static xpad recent;
static double recentTime;

// Player one is always there on an iPhone or iPad, for the controls on the screen. On a Mac it is there while those are in use or
// a controller is connected: a game that finds one may hide its pointer.
static _Atomic BOOL offered = !TARGET_OS_MACCATALYST;
static BOOL offers(DaisyProfile *p) { return !TARGET_OS_MACCATALYST || (p.pad && p.mode != Hidden); }
// Player one came or went. The runtimes tell the game as Windows does, with WM_DEVICECHANGE: many games look for a controller
// that was not there only after it.
static void counted(void) {              // main thread
    static int before = -1;
    int now = offered || daisy_pad_here();
    if (before >= 0 && now != before) [NSNotificationCenter.defaultCenter postNotificationName:@"DaisyPlayerOne" object:nil];
    before = now;
}
static void asked(void) {                // the game reads a controller, so the settings offer one
    static atomic_flag once = ATOMIC_FLAG_INIT;
    if (!atomic_flag_test_and_set(&once)) dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:ready object:nil];
    });
}

uint32_t daisy_touch_poll(xpad physical, uint32_t *packet, xpad *out) {
    if (!offered && !daisy_pad_here()) { asked(); return 1167; }      // ERROR_DEVICE_NOT_CONNECTED
    if (!out) return 0; // capability and vibration queries must not consume taps
    os_unfair_lock_lock(&padLock);
    // A menu has the controller. What was pressed to leave it stays unseen until every button is up. View and Menu together
    // open the settings (ios/PadMenu.m), so the game gets neither.
    static BOOL menus;
    if (daisy_pad_menu()) menus = YES;
    else if (menus && !touch_bits(physical)) menus = NO;
    if (menus) physical = (xpad){0};
    else if ((physical.b & 0x30) == 0x30) physical.b &= (uint16_t)~0x30;
    uint32_t before = state.packet;
    xpad p = touch_sample(&state, physical, CACurrentMediaTime());
    uint32_t number = state.packet;
    BOOL trace = logging && before != number;
    if (trace && (touch_bits(p) || p.lx || p.ly || p.rx || p.ry)) {
        recent = p;
        recentTime = CACurrentMediaTime();
    }
    os_unfair_lock_unlock(&padLock);
    *out = p;
    if (packet) *packet = number;
    asked();
    if (trace) fprintf(stderr, "DAISY controller P1 #%u buttons=%04x LT=%u RT=%u L=%d,%d R=%d,%d\n",
                       number, p.b, p.lt, p.rt, p.lx, p.ly, p.rx, p.ry);
    return 0;
}

static UIColor *ink(unsigned rgb, CGFloat opacity) {
    return [UIColor colorWithRed:(rgb >> 16)/255.0 green:((rgb >> 8)&255)/255.0
                            blue:(rgb&255)/255.0 alpha:opacity];
}
static UIColor *accent(void) { return ink(0x69efcc, 1); }
static CGRect box(CGFloat x, CGFloat y, CGFloat w, CGFloat h) {
    return CGRectMake(x-w/2, y-h/2, w, h);
}
static void disc(CGRect r, UIColor *fill, UIColor *edge, CGFloat width) {
    UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:r cornerRadius:MIN(r.size.width,r.size.height)/2];
    [fill setFill]; [path fill];
    path.lineWidth = width;
    [edge setStroke]; [path stroke];
}
static BOOL haptics;
static void tap(CGFloat strength) {
    static UIImpactFeedbackGenerator *motor;
    if (!haptics || !UIApplication.sharedApplication) return;
    if (!motor) motor = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [motor impactOccurredWithIntensity:strength];
    [motor prepare];
}
static UIImage *symbol(NSString *name, CGFloat size) {
    return [UIImage systemImageNamed:name withConfiguration:
        [UIImageSymbolConfiguration configurationWithPointSize:size weight:UIImageSymbolWeightSemibold]];
}

// The runtime's own replace these: w64/user32.m and ios/user32_uikit.m.
__attribute__((weak)) void daisy_key(int vk, int down, int ch) { (void)vk; (void)down; (void)ch; }
__attribute__((weak)) int daisy_tap(UIWindow *from, CGPoint point, int right) { (void)from; (void)point; (void)right; return 0; }
__attribute__((weak)) int daisy_second(int on) { (void)on; return 0; }
__attribute__((weak)) int daisy_scroll(UIWindow *from, CGPoint point, double by) { (void)from; (void)point; (void)by; return 0; }
#ifdef DAISY_LIBRARY_HOST       // the app has the runtimes of 32-bit and 64-bit games
#import "Engine64.h"
#import "MacControls.h"
#define daisy_key(vk, down, ch) (daisy_mac ? daisy_mac->key(vk, down, ch) : daisy_wide ? daisy_engine64.key(vk, down, ch) : daisy_key(vk, down, ch))
#define daisy_tap(from, point, right) (daisy_mac ? daisy_mac->tap(from, point, right) : daisy_wide ? daisy_engine64.tap(from, point, right) : daisy_tap(from, point, right))
#define daisy_second(on) (daisy_mac ? 0 : daisy_wide ? daisy_engine64.second(on) : daisy_second(on))
#define daisy_scroll(from, point, by) (daisy_mac ? daisy_mac->scroll(from, point, by) : daisy_wide ? daisy_engine64.scroll(from, point, by) : daisy_scroll(from, point, by))
#endif

typedef NS_ENUM(NSInteger, PadPart) {
    Left, Right, Cross, AKey, BKey, XKey, YKey, LT, LB, RB, RT, Back, Start, Count
};
static NSString *const names[] = {
    @"Left stick", @"Right stick", @"D-pad", @"A", @"B", @"X", @"Y",
    @"LT", @"LB", @"RB", @"RT", @"View", @"Menu"
};
static const uint16_t masks[] = {
    64, 128, 0, 4096, 8192, 16384, 32768, 0, 256, 512, 0, 32, 16
};

@interface DaisyKey : UIControl
@property PadPart part;
@property CGPoint offset;
@property uint16_t bits;
@property BOOL down;
@property double lastTap;
@property BOOL flash;
@property CGPoint start;
@property BOOL moved;                      // farther than a tap
@property CGPoint home;                    // where it rests
@property CGSize usual;                    // its size by default
@property BOOL floats;                     // sticks: the center goes to the finger, and follows one that drifts away
@property BOOL held;                       // a finger began here, which may have slid to another button since
@property(weak) DaisyKey *slid;            // that button
// Two fingers that land together are the game's: a tap is a right click, a drag scrolls. A stick may have both of them,
// or one while the other stick or the game has the other.
@property BOOL two;                        // another finger came with this one, whose tap is the right click
@property BOOL second;                     // this is the other finger: its tap is part of that click
@property BOOL joined;                     // the game has the first finger
@property(weak) DaisyKey *pair;            // the other stick
@property(weak) UITouch *finger;           // the one that is tracked
@property CGFloat scrolled;
@property(nonatomic) UIImageView *thumb;   // sticks: moved, not redrawn, while a finger drags
@end

// How far the thumb moves, and its size, as parts of the ring's radius. It may cross the rim, so it is a view of its
// own: drawn inside the ring's view it was cut off at the edge.
static const CGFloat travel = .56, thumbSize = .5;
// Ring radii from the center at which a floating stick starts to follow the finger. Full tilt is at .64, so turning back
// from there is quick.
static const CGFloat leash = 1.3;
static const double together = .15;
static double played;                      // when a control last did something in the game

@implementation DaisyKey
- (CGFloat)ring { return MIN(self.bounds.size.width,self.bounds.size.height)/2 - 5; }
- (void)drawThumb {
    CGFloat r = [self ring]*thumbSize, side = 2*r+16;
    if (_part > Right || r <= 0) return;
    if (!_thumb) { _thumb = [UIImageView new]; [self addSubview:_thumb]; }
    UIColor *edge = _down ? accent() : ink(0xffffff,.9);
    BOOL pressed = _bits != 0;
    UIGraphicsImageRenderer *draw = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side,side)];
    _thumb.image = [draw imageWithActions:^(UIGraphicsImageRendererContext *c) {
        CGContextRef ctx = c.CGContext;
        CGFloat m = side/2;
        CGContextSaveGState(ctx);
        CGContextSetShadowWithColor(ctx, CGSizeMake(0,2), 5, ink(0,.6).CGColor);
        disc(box(m,m,2*r,2*r), ink(pressed ? 0x13866f : 0x485362,1), UIColor.clearColor, 0);
        CGContextRestoreGState(ctx);
        disc(box(m,m,2*r-1.5,2*r-1.5), UIColor.clearColor, edge, 1.5);
        disc(box(m,m,r*1.56,r*1.56), ink(0x101822,.38), ink(0xffffff,.2), 1);
    }];
    _thumb.bounds = CGRectMake(0,0,side,side);
    [self moveThumb];
}
- (void)moveThumb {
    CGFloat r = [self ring]*travel;
    _thumb.center = CGPointMake(CGRectGetMidX(self.bounds)+_offset.x*r, CGRectGetMidY(self.bounds)+_offset.y*r);
}
- (void)layoutSubviews {
    [super layoutSubviews];
    if (_part <= Right && _thumb.bounds.size.width != 2*[self ring]*thumbSize+16) [self drawThumb];
}
// How far a point of the pad is from the control. The pad gives a touch to the nearest one.
- (CGFloat)gap:(CGPoint)point {
    CGFloat w = self.bounds.size.width/2, h = self.bounds.size.height/2;
    CGFloat x = fabs(point.x-self.center.x), y = fabs(point.y-self.center.y);
    return _part <= YKey ? MAX(0,hypot(x,y)-w) : hypot(MAX(0,x-w),MAX(0,y-h));
}
- (void)drawRect:(CGRect)rect {
    CGFloat x = self.bounds.size.width/2, y = self.bounds.size.height/2;
    BOOL stick = _part <= Right, face = _part >= AKey && _part <= YKey;
    CGFloat r = MIN(x,y) - (face ? 3 : 5);
    UIColor *rim = ink(0xffffff, .57), *light = ink(0xffffff, .96);
    UIColor *fill = ink(0x0a101b, .81);
    if (face) {
        unsigned palette[] = {0x72f5a6, 0xff807d, 0x73bdff, 0xffd463};
        light = ink(palette[_part-AKey], 1);
        rim = [light colorWithAlphaComponent:.8];
    }
    BOOL lit = _down || _flash;
    if (lit && !face) light = accent();
    CGRect shell = box(x,y,2*(x-y+r),2*r);
    if (stick || _part == Cross) shell = box(x,y,2*r,2*r);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSaveGState(ctx);
    CGContextSetShadowWithColor(ctx, CGSizeMake(0,2), 4, ink(0, .75).CGColor);
    disc(shell, lit && !stick && _part != Cross ? light : fill, lit ? light : rim, 1.4);
    CGContextRestoreGState(ctx);
    disc(CGRectInset(shell, 3, 3), ink(0xffffff,.045), ink(0xffffff,.13), .8);
    if (stick) {
        for (int i=0; i<32; i++) {
            CGFloat a = M_PI*i/16, len = i%8 ? 1.8 : 5;
            UIBezierPath *mark = [UIBezierPath bezierPath];
            [mark moveToPoint:CGPointMake(x+(r-7)*cos(a), y+(r-7)*sin(a))];
            [mark addLineToPoint:CGPointMake(x+(r-7-len)*cos(a), y+(r-7-len)*sin(a))];
            mark.lineWidth = i%8 ? 1 : 2;
            [rim setStroke]; [mark stroke];
        }
    } else if (_part == Cross) {
        CGContextSaveGState(ctx);
        CGContextTranslateCTM(ctx,x,y);
        uint16_t directions[] = {1,8,2,4};
        for (int i=0; i<4; ++i) {
            BOOL active = _bits & directions[i];
            UIBezierPath *arm = [UIBezierPath bezierPathWithRoundedRect:box(0,-r*.55,r*.56,r*.67) cornerRadius:5];
            [(active ? accent() : ink(0xffffff,.14)) setFill]; [arm fill];
            UIBezierPath *arrow = [UIBezierPath bezierPath];
            [arrow moveToPoint:CGPointMake(-r*.115,-r*.52)];
            [arrow addLineToPoint:CGPointMake(0,-r*.64)];
            [arrow addLineToPoint:CGPointMake(r*.115,-r*.52)];
            arrow.lineWidth=2.6; arrow.lineJoinStyle=kCGLineJoinRound; arrow.lineCapStyle=kCGLineCapRound;
            [(active ? fill : ink(0xffffff,.96)) setStroke]; [arrow stroke];
            CGContextRotateCTM(ctx,M_PI_2);
        }
        CGContextRestoreGState(ctx);
    } else if (_part >= Back) {
        UIImage *icon = symbol(_part == Start ? @"line.3.horizontal" : @"rectangle.on.rectangle", 15*self.bounds.size.height/46);
        [[icon imageWithTintColor:lit ? fill : light] drawAtPoint:CGPointMake(x-icon.size.width/2,y-icon.size.height/2)];
    } else {
        UIFont *font = [UIFont systemFontOfSize:face ? r*.91 : 15*self.bounds.size.height/49 weight:UIFontWeightHeavy];
        NSDictionary *attrs = @{NSFontAttributeName:font, NSForegroundColorAttributeName:lit ? fill : light};
        CGSize size = [names[_part] sizeWithAttributes:attrs];
        [names[_part] drawAtPoint:CGPointMake(x-size.width/2,y-size.height/2) withAttributes:attrs];
    }
}

- (void)track:(UITouch *)touch {
    CGPoint pt = [touch locationInView:self.superview];
    CGFloat r = self.bounds.size.width/2 - 5;
    double x = (pt.x-self.center.x)/r, y = (pt.y-self.center.y)/r;
    double length = hypot(x,y);
    if (_floats && length > leash) {
        x *= leash/length; y *= leash/length; length = leash;
        self.center = CGPointMake(pt.x-x*r, pt.y-y*r);
    }
    uint16_t before = _bits;
    if (_part == Cross) {
        _bits = 0;
        if (length > .17) {
            if (fabs(x) > .4*length) _bits |= x > 0 ? 8 : 4;
            if (fabs(y) > .4*length) _bits |= y > 0 ? 2 : 1;
        }
    } else if (_part <= Right) {
        _offset = CGPointMake(x/MAX(.64,length),y/MAX(.64,length));
        [self moveThumb];
    }
    if (_part == Cross && _bits != before) {
        [self setNeedsDisplay];
        if (_bits & ~before) tap(.45);
    }
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}
- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    CGPoint at = [touch locationInView:self.superview];
    BOOL again = touch.timestamp-_lastTap <= .3 && hypot(at.x-_start.x,at.y-_start.y) < 70;     // L3 or R3
    _start = at;
    _moved = _two = _second = _joined = NO;
    _pair = nil;
    _held = YES;
    if (_part <= Right) { daisy_ease_stop(self); self.center = _floats ? at : _home; }        // it may still be on its way home
    [self push:touch.timestamp];
    if (_part <= Right && !again) _bits = 0;
    if (_part > Cross || _bits) tap(.7);       // a button, or a stick's L3 or R3
    [self drawThumb];
    [self track:touch];
    if (_part > Right || _bits) return YES;
    for (DaisyKey *other in self.superview.subviews)
        if (other != self && other.part <= Right && !other.second && [other fresh:touch.timestamp]) {
            other.two = _second = YES;
            other.pair = self; _pair = other;
        }
    [self join:touch.timestamp];
    return YES;
}
// A finger that lands now came together with the stick's.
- (BOOL)fresh:(double)time {
    return _part <= Right && _held && !_moved && !_bits && fabs(time-_lastTap) < together;
}
- (void)join:(double)time {
    if (!_second && !_two && [self fresh:time] && daisy_second(1)) _second = _joined = YES;
}
// A stick takes a second finger and follows the first alone, which UIControl does not promise.
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_part > Right) { [super touchesBegan:touches withEvent:event]; return; }
    for (UITouch *touch in touches) {
        if (!_finger) { _finger = touch; [self beginTrackingWithTouch:touch withEvent:event]; }
        else if (!_second && [self fresh:touch.timestamp]) _two = YES;
    }
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_part > Right) [super touchesMoved:touches withEvent:event];
    else if (_finger && _held && [touches containsObject:_finger]) [self continueTrackingWithTouch:_finger withEvent:event];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_part > Right) { [super touchesEnded:touches withEvent:event]; return; }
    if (!_finger || ![touches containsObject:_finger]) return;
    if (_held) [self endTrackingWithTouch:_finger withEvent:event];
    _finger = nil;
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_part > Right) { [super touchesCancelled:touches withEvent:event]; return; }
    if (!_finger || ![touches containsObject:_finger]) return;
    if (_held) [self cancelTrackingWithEvent:event];
    _finger = nil;
}
- (void)push:(double)time {
    _down = YES;
    _bits = masks[_part];
    _lastTap = time;
    if (_part > Cross) {
        _flash = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100*NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (self.lastTap == time) { self.flash = NO; [self setNeedsDisplay]; }
        });
    }
    [self setNeedsDisplay];
    [self press:YES];
}
// A thumb rolls from one of A, B, X and Y to another without leaving the screen.
- (void)slide:(CGPoint)at time:(double)time {
    DaisyKey *from = _slid ?: self, *to = nil;
    if (_part < AKey || _part > YKey || [from gap:at] <= 0) return;
    for (DaisyKey *key in self.superview.subviews)
        if (key.part >= AKey && key.part <= YKey && !key.down && [key gap:at] <= 0) to = key;
    if (!to) return;
    [from releaseKey];
    _held = YES;
    _slid = to == self ? nil : to;
    [to push:time];
    tap(.7);
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}
- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    CGPoint at = [touch locationInView:self.superview];
    if (!_moved && hypot(at.x-_start.x,at.y-_start.y) > FINGER_SLOP) {
        _moved = YES;
        _scrolled = _start.y;
        if (_joined) { daisy_second(0); _second = _joined = NO; }       // a stick after all: the game's finger is alone
    }
    if (_two && !_pair) {                      // both fingers are here
        if (!_moved) return _held;
        if (_held && daisy_scroll(self.window,[self.superview convertPoint:_start toView:self.window],at.y-_scrolled)) { _scrolled = at.y; return YES; }
        _two = NO;
    }
    if (_down && _part <= Cross) [self track:touch];
    else if (_held) [self slide:at time:touch.timestamp];
    return _held;
}
- (void)press:(BOOL)in {
    if (_part <= Cross) return;
    daisy_ease(@[self],in ? 0 : .16,0,^{ self.transform = in ? CGAffineTransformMakeScale(.92,.92) : CGAffineTransformIdentity; },nil);
}
- (void)releaseKey {
    BOOL was = _down;
    _down = _held = NO; _bits = 0; _offset = CGPointZero;
    DaisyKey *slid = _slid;
    _slid = nil;
    [slid releaseKey];
    [self setNeedsDisplay];
    if (!was) return;
    [self press:NO];
    [self drawThumb];
}
// A stick does nothing with a short, still tap, and often covers a menu. The game gets it: at once in a menu, and while
// the controls are in use when it can't become L3 or R3 any more.
- (void)passTap:(UITouch *)touch {
    CGPoint at = [touch locationInView:self.superview];
    BOOL paired = !_pair.moved, right = _two && paired;
    if (_part > Right || _bits || _moved || touch.timestamp-_lastTap > (right ? .4 : .25)) return;
    UIWindow *window = self.window;
    CGPoint point = [self.superview convertPoint:at toView:window];
    if (right || (_second && paired)) {
        if (right) daisy_tap(window, point, 1);
        _lastTap = 0;                          // the next tap is no double tap
        return;
    }
    double time = _lastTap;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, CACurrentMediaTime()-played < 3 ? 300*NSEC_PER_MSEC : 0), dispatch_get_main_queue(), ^{
        if (self.lastTap == time) daisy_tap(window, point, 0);
    });
}
- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    [self passTap:touch];
    [self releaseKey];
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}
- (void)cancelTrackingWithEvent:(UIEvent *)event {
    [self releaseKey];
    [super cancelTrackingWithEvent:event];
    [self sendActionsForControlEvents:UIControlEventTouchCancel];
}
@end

// What belongs to the controls themselves is in the profile that the game uses (ios/ControlProfiles.h).
static NSString *const traceKey = @"DaisyPadTrace", *const fpsKey = @"DaisyPadFPS",
    *const restKey = @"DaisyRestBetweenFrames", *const spinKey = @"DaisyRestWaitingThreads",
    *const statsKey = @"DaisyPerfDetails", *const firstKey = @"DaisyDrawFirst", *const quickKey = @"DaisyQuickSwitch";
static NSString *const linesKey = @"DaisyResolution";
int daisy_screen_lines(void) {
    CGSize s = UIScreen.mainScreen.bounds.size;
#if TARGET_OS_MACCATALYST
    double w, h;
    if (daisy_mac_whole(&w, &h)) s = CGSizeMake(w, h);       // without the menu bar's strip beside the camera
#endif
    return (int)lround(MIN(s.width, s.height) * UIScreen.mainScreen.scale);
}
NSArray<NSString *> *daisy_line_names(NSArray<NSNumber *> **values, NSUserDefaults *settings, NSInteger *chosen) {
    int screen = daisy_screen_lines(), all[DAISY_LINE_CHOICES], n = daisy_line_choices(screen, all);
    NSInteger set = [settings integerForKey:linesKey];
    NSMutableArray *names = [NSMutableArray array], *each = [NSMutableArray array];
    *chosen = set >= screen ? n - 1 : 0;                     // chosen on a larger screen: this one's own is the nearest
    for (int i = 0; i < n; i++) {
        if (all[i] == set) *chosen = i;
        [each addObject:@(all[i])];
        [names addObject:all[i] == DAISY_LINES_SCREEN ? [NSString stringWithFormat:@"Native (%dp)", screen] : all[i] ? [NSString stringWithFormat:@"%dp", all[i]] : @"Auto"];
    }
    *values = each;
    return names;
}
static NSString *const rateKey = @"DaisyFrameRate";
#if TARGET_OS_MACCATALYST
#define DAISY_UNCAPPED_SAYS "Uncapped has no limit. Some older games run too fast above 60, and some use the new limit the next time they start."
#else
#define DAISY_UNCAPPED_SAYS "Uncapped goes as high as the screen can show. Both use more battery and heat the device. Some older games run too fast above 60, and some use the new limit the next time they start."
#endif
static const int rateChoices[] = {0, 30, 40, 60, 120, DAISY_UNCAPPED};

// The runtime's own replace these where a game waiting on the clock (k32_core.c), or a thread waiting for another in a
// loop (arm64/spin.h), can be given rests.
__attribute__((weak)) int pe2_clock_rest(int on) { (void)on; return 0; }
__attribute__((weak)) int pe2_spin_rest(int on) { (void)on; return 0; }
#ifdef DAISY_LIBRARY_HOST
#define pe2_clock_rest(on) (daisy_mac || daisy_wide ? 0 : pe2_clock_rest(on))
#define pe2_spin_rest(on) (daisy_mac ? 0 : daisy_wide ? daisy_engine64.spin_rest(on) : pe2_spin_rest(on))
#endif

// The app has a program, with the options of its build (AppHost.m, AppHost64.m).
__attribute__((weak)) const char *daisy_built_options(void) { return NULL; }

// The numbers behind the frame rate, for any renderer, with the latest frames as a graph. It takes no touches.
@interface DaisyStats : UIView
- (void)show:(const daisy_perf_stats *)stats;
@end
@implementation DaisyStats {
    UILabel *_text;
    CAShapeLayer *_line, *_mark;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.backgroundColor = ink(0x071018,.72);
    self.layer.cornerRadius = 11;
    self.clipsToBounds = YES;
    _text = [UILabel new];
    _text.numberOfLines = 4;
    _text.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
    _text.textColor = ink(0xffffff,.94);
    [self addSubview:_text];
    _mark = [CAShapeLayer layer];
    _line = [CAShapeLayer layer];
    for (CAShapeLayer *shape in @[_mark,_line]) {
        shape.fillColor = nil;
        shape.lineWidth = 1;
        shape.actions = @{@"path":NSNull.null, @"strokeColor":NSNull.null};
        [self.layer addSublayer:shape];
    }
    _mark.strokeColor = ink(0xffffff,.22).CGColor;
    _line.strokeColor = accent().CGColor;
    return self;
}
- (void)show:(const daisy_perf_stats *)s {
    NSArray *heat = @[@"cool",@"warm",@"hot",@"very hot"];
    NSString *room = s->available ? [NSString stringWithFormat:@", %.1f left",s->available/1024.] : @"";
    NSString *size = s->width ? [NSString stringWithFormat:@"%u×%u   ",s->width,s->height] : @"";
    _text.text = [NSString stringWithFormat:@"%.0f fps   limit: %s\n%.1f ms   1%% low %.0f fps   GPU %.1f ms\nCPU %.1f ms   %.1f cores   %.1f GHz\n%@%.1f GB%@   %@",
        s->fps,s->limit,s->frame,s->low,s->gpu,s->thread,s->cores,s->ghz,size,s->memory/1024.,room,heat[MIN(MAX(s->thermal,0),3)]];
    CGRect area = CGRectInset(self.bounds,10,7);
    _text.frame = CGRectMake(area.origin.x,area.origin.y,area.size.width,58);
    // 50 ms fills the graph; the lines mark 16.7 and 33.3
    CGFloat bottom = CGRectGetMaxY(area), height = bottom-CGRectGetMaxY(_text.frame)-3;
    UIBezierPath *marks = [UIBezierPath bezierPath], *line = [UIBezierPath bezierPath];
    for (int i=1; i<3; i++) {
        CGFloat y = bottom-height*i/3;
        [marks moveToPoint:CGPointMake(area.origin.x,y)];
        [marks addLineToPoint:CGPointMake(CGRectGetMaxX(area),y)];
    }
    for (int i=0; i<s->count; i++) {
        CGPoint p = CGPointMake(area.origin.x+area.size.width*i/(DAISY_GRAPH-1.),bottom-height*MIN(s->times[i],50)/50);
        if (i) [line addLineToPoint:p]; else [line moveToPoint:p];
    }
    _mark.path = marks.CGPath;
    _line.path = line.CGPath;
}
@end

// The system keyboard as a Windows one. Each character goes to the game as the key a US keyboard types it with and as text;
// one that no key types goes as text alone. Keys are sent one after another, each down long enough to be read.
@interface DaisyKeyboard : UIView <UIKeyInput>
@property(nonatomic,copy) void (^changed)(void);          // opened or closed
- (void)press:(int)vk;
- (void)letGo;
- (void)paste:(id)sender;
- (void)control:(int)vk;                                  // Ctrl with it
@end
typedef struct { int vk, shift, ch, ctrl; } Typed;
enum { Ctrl, Shift, Alt, Modifiers };
enum { Off, Once, Locked };
static const int modifierKeys[] = {0x11, 0x10, 0x12};
@implementation DaisyKeyboard {
    UIInputView *_bar;
    UIButton *_mods[Modifiers];
    int _held[Modifiers];
    double _tapped[Modifiers];
    NSMutableArray<NSValue *> *_queue;
    BOOL _busy, _ownShift, _ownCtrl;
    unsigned _run;                // counts letGo, so that a wait from before it ends there
    Typed _now;
    NSString *_hard;              // typed on a hardware keyboard, which the game has had already
    double _hardTime, _pasted;
}
@synthesize autocorrectionType, autocapitalizationType, spellCheckingType, smartQuotesType, smartDashesType, smartInsertDeleteType, inlinePredictionType, keyboardAppearance;
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _queue = [NSMutableArray array];
    self.autocorrectionType = UITextAutocorrectionTypeNo;
    self.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.spellCheckingType = UITextSpellCheckingTypeNo;
    self.smartQuotesType = UITextSmartQuotesTypeNo;
    self.smartDashesType = UITextSmartDashesTypeNo;
    self.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
    self.inlinePredictionType = UITextInlinePredictionTypeNo;
    return self;
}
- (BOOL)canBecomeFirstResponder { return YES; }
- (BOOL)hasText { return YES; }                          // the game knows; Backspace always works
- (BOOL)becomeFirstResponder {
    BOOL open = [super becomeFirstResponder];
    if (_changed) _changed();
    return open;
}
- (BOOL)resignFirstResponder {
    BOOL closed = [super resignFirstResponder];
    if (closed) {
        [self letGo]; if (_changed) _changed();
        UIViewController *game = self.window.rootViewController;     // a keyboard with keys plays the game again
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self.isFirstResponder && !game.presentedViewController) [game becomeFirstResponder];
        });
    }
    return closed;
}

- (void)send:(Typed)key {
    [_queue addObject:[NSValue valueWithBytes:&key objCType:@encode(Typed)]];
    if (!_busy) [self next];
}
- (void)next {
    if (!_queue.count) { _busy = NO; return; }
    _busy = YES;
    [_queue.firstObject getValue:&_now size:sizeof _now];
    [_queue removeObjectAtIndex:0];
    _ownShift = _now.shift && !_held[Shift];
    if (_ownShift) daisy_key(0x10,1,0);
    _ownCtrl = _now.ctrl && !_held[Ctrl];
    if (_ownCtrl) daisy_key(0x11,1,0);
    BOOL command = _held[Ctrl] || _held[Alt];              // Ctrl+C is a command, not a C
    daisy_key(_now.vk,1,command && _now.vk ? 0 : _now.ch);
    double start = CACurrentMediaTime();
    [self wait:start frames:daisy_frames() then:@selector(lift)];
}
- (void)lift {
    if (_now.vk) daisy_key(_now.vk,0,0);
    if (_ownShift) daisy_key(0x10,0,0);
    if (_ownCtrl) daisy_key(0x11,0,0);
    _ownShift = _ownCtrl = NO; _now.vk = 0;
    for (int i=0; i<Modifiers; i++) if (_held[i] == Once) [self hold:i as:Off];
    if (!_queue.count) { _busy = NO; return; }
    [self wait:CACurrentMediaTime() frames:daisy_frames() then:@selector(next)];    // up for as long: "ll" is two presses
}
- (void)wait:(double)start frames:(uint64_t)frames then:(SEL)step {
    __weak typeof(self) weak = self;
    unsigned run = _run;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8*NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        typeof(self) me = weak;
        if (!me || me->_run != run) return;
        double t = CACurrentMediaTime()-start;
        uint64_t now = daisy_frames();
        if (t < .03 || (now && now < frames+2 && t < .1)) { [me wait:start frames:frames then:step]; return; }
        if (step == @selector(lift)) [me lift]; else [me next];
    });
}
- (void)press:(int)vk { [self send:(Typed){vk,0,0}]; }
- (void)control:(int)vk { [self send:(Typed){.vk = vk, .ctrl = 1}]; }

- (void)insertText:(NSString *)text {
    if (_hard.length && [text isEqualToString:_hard] && CACurrentMediaTime()-_hardTime < .1) { _hard = nil; return; }
    for (NSUInteger i=0; i<text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (_held[Shift]) c = char_with_shift(c);
        int shift, vk = key_of_char(c,&shift);
        [self send:(Typed){vk, shift, c < 32 ? 0 : c}];    // Return and Tab: the runtime makes the character
    }
}
// What was copied is typed, so it reaches programs that know no clipboard too.
- (BOOL)canPerformAction:(SEL)action withSender:(id)sender { return action == @selector(paste:) || [super canPerformAction:action withSender:sender]; }
- (void)paste:(id)sender {
    if (CACurrentMediaTime()-_pasted < .1) return;         // Command+V can come as the action and as a press
    NSString *text = [UIPasteboard.generalPasteboard.string stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    _pasted = CACurrentMediaTime(); _hard = nil;           // after iOS has asked whether it may be read
    if (text.length) [self insertText:text];
}
- (void)deleteBackward {
    if ([_hard isEqualToString:@"\b"] && CACurrentMediaTime()-_hardTime < .1) { _hard = nil; return; }
    [self press:8];
}
// The app's root controller takes hardware keys, and this view isn't below it.
- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    [self.window.rootViewController pressesBegan:presses withEvent:event];
    for (UIPress *press in presses) if (press.key) {
        _hard = press.key.keyCode == UIKeyboardHIDUsageKeyboardDeleteOrBackspace ? @"\b" :
                press.key.keyCode == UIKeyboardHIDUsageKeyboardReturnOrEnter ? @"\n" : press.key.characters;
        _hardTime = CACurrentMediaTime();
    }
}
- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    [self.window.rootViewController pressesEnded:presses withEvent:event];
}
- (void)pressesCancelled:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    [self.window.rootViewController pressesCancelled:presses withEvent:event];
}

- (void)hold:(int)i as:(int)state {
    if (!_held[i] != !state) daisy_key(modifierKeys[i],state != Off,0);
    _held[i] = state;
    UIButtonConfiguration *look = state ? UIButtonConfiguration.filledButtonConfiguration : UIButtonConfiguration.grayButtonConfiguration;
    look.title = _mods[i].configuration.title;
    look.contentInsets = _mods[i].configuration.contentInsets;
    if (state == Locked) {
        look.image = [UIImage systemImageNamed:@"lock.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithScale:UIImageSymbolScaleSmall]];
        look.imagePadding = 4;
    }
    _mods[i].configuration = look;
    _mods[i].selected = state != Off;
    _mods[i].accessibilityValue = state == Locked ? @"Locked" : state ? @"Held for one key" : nil;
}
- (void)modifier:(UIButton *)button {
    int i = (int)button.tag;
    double now = CACurrentMediaTime();
    [self hold:i as:_held[i] == Off ? Once : _held[i] == Once && now-_tapped[i] < .4 ? Locked : Off];
    _tapped[i] = now;
}
- (void)letGo {                                            // nothing stays down once the keyboard is gone
    [_queue removeAllObjects];
    _run++;
    if (_now.vk) daisy_key(_now.vk,0,0);
    if (_ownShift) daisy_key(0x10,0,0);
    if (_ownCtrl) daisy_key(0x11,0,0);
    _now.vk = 0; _ownShift = _ownCtrl = NO; _busy = NO;
    for (int i=0; i<Modifiers; i++) if (_held[i]) [self hold:i as:Off];
}
- (void)barKey:(UIButton *)button { [self press:(int)button.tag]; }
- (void)done { [self resignFirstResponder]; }

- (UIButton *)barButton:(NSString *)title icon:(NSString *)icon label:(NSString *)label tag:(int)tag action:(SEL)action {
    UIButtonConfiguration *look = UIButtonConfiguration.grayButtonConfiguration;
    look.title = title;
    if (icon) look.image = [UIImage systemImageNamed:icon withConfiguration:[UIImageSymbolConfiguration configurationWithScale:UIImageSymbolScaleSmall]];
    look.contentInsets = NSDirectionalEdgeInsetsMake(6,12,6,12);
    UIButton *button = [UIButton buttonWithConfiguration:look primaryAction:nil];
    button.tag = tag;
    button.accessibilityLabel = label;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [button.widthAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    return button;
}
- (UIView *)inputAccessoryView {
    if (_bar) return _bar;
    _bar = [[UIInputView alloc] initWithFrame:CGRectMake(0,0,320,50) inputViewStyle:UIInputViewStyleKeyboard];
    _bar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    UIStackView *keys = [UIStackView new];
    keys.spacing = 6;
    SEL key = @selector(barKey:), modifier = @selector(modifier:);
    [keys addArrangedSubview:[self barButton:@"Esc" icon:nil label:@"Escape" tag:0x1b action:key]];
    [keys addArrangedSubview:[self barButton:@"Tab" icon:nil label:@"Tab" tag:9 action:key]];
    [keys addArrangedSubview:[self barButton:nil icon:@"doc.on.clipboard" label:@"Paste" tag:0 action:@selector(paste:)]];
    NSArray *titles = @[@"Ctrl",@"Shift",@"Alt"], *labels = @[@"Control",@"Shift",@"Alt"];
    for (int i=0; i<Modifiers; i++) {
        _mods[i] = [self barButton:titles[i] icon:nil label:labels[i] tag:i action:modifier];
        _mods[i].accessibilityHint = @"Holds for the next key. Double-tap quickly to lock.";
        [keys addArrangedSubview:_mods[i]];
    }
    NSArray *arrows = @[@"left",@"up",@"right",@"down"];     // 0x25 to 0x28
    for (int i=0; i<4; i++) [keys addArrangedSubview:[self barButton:nil icon:[@"arrow." stringByAppendingString:arrows[i]]
        label:[arrows[i] stringByAppendingString:@" arrow"].capitalizedString tag:0x25+i action:key]];
    for (int i=1; i<=12; i++) {
        NSString *name = [NSString stringWithFormat:@"F%d",i];
        [keys addArrangedSubview:[self barButton:name icon:nil label:name tag:0x6f+i action:key]];
    }
    UIScrollView *scroll = [UIScrollView new];
    scroll.showsHorizontalScrollIndicator = NO;
    UIButton *done = [self barButton:@"Done" icon:nil label:@"Close keyboard" tag:0 action:@selector(done)];
    UIButtonConfiguration *look = UIButtonConfiguration.plainButtonConfiguration;
    look.title = @"Done";
    done.configuration = look;
    [done setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    for (UIView *view in @[scroll,done]) { view.translatesAutoresizingMaskIntoConstraints = NO; [_bar addSubview:view]; }
    keys.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:keys];
    UILayoutGuide *safe = _bar.safeAreaLayoutGuide, *inside = scroll.contentLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor], [scroll.trailingAnchor constraintEqualToAnchor:done.leadingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:_bar.topAnchor], [scroll.heightAnchor constraintEqualToConstant:50],
        [done.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-8], [done.centerYAnchor constraintEqualToAnchor:scroll.centerYAnchor],
        [keys.leadingAnchor constraintEqualToAnchor:inside.leadingAnchor constant:8], [keys.trailingAnchor constraintEqualToAnchor:inside.trailingAnchor constant:-8],
        [keys.topAnchor constraintEqualToAnchor:inside.topAnchor constant:6], [keys.bottomAnchor constraintEqualToAnchor:inside.bottomAnchor constant:-6],
        [keys.heightAnchor constraintEqualToConstant:38]]];
    return _bar;
}
@end

// A settings list with fixed rows: each group is a title, its cells and a note.
#ifdef DAISY_MODS
#import "Mods.h"
#import "ModsUI.h"
#endif
@interface DaisySettings : DaisyPadTable
@property NSArray<NSArray *> *groups;
@property UITableViewCell *share, *record, *mods, *layout, *reset, *home, *resume, *profile, *own, *quick;
@property(copy) void (^edit)(void), (^pair)(void), (^restore)(void), (^leave)(BOOL home), (^separate)(void), (^again)(DaisySettings *list);
@end
@implementation DaisySettings
- (void)viewWillAppear:(BOOL)animated {            // another profile may have been chosen on the page over this one
    [super viewWillAppear:animated];
    if (self.again) { self.again(self); [self.tableView reloadData]; }
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)table { return self.groups.count; }
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section { return [self.groups[section][1] count]; }
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = self.groups[path.section][1][path.row];
    daisy_roomy(cell);
    return cell;
}
- (NSString *)tableView:(UITableView *)table titleForHeaderInSection:(NSInteger)section { return self.groups[section][0]; }
- (NSString *)tableView:(UITableView *)table titleForFooterInSection:(NSInteger)section { return [self.groups[section][2] length] ? self.groups[section][2] : nil; }
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table deselectRowAtIndexPath:path animated:YES];
    UITableViewCell *cell = [table cellForRowAtIndexPath:path];
    if (cell && (cell == self.home || cell == self.resume)) { self.leave(cell == self.home); return; }
    if (cell && cell == self.layout) self.edit();
    if (cell && cell == self.own) self.separate();
    if (cell && cell == self.quick) self.pair();
    if (cell && cell == self.profile) [self.navigationController pushViewController:daisy_controls_picker(daisy_controls_playing()) animated:YES];
    if (self.reset && [table cellForRowAtIndexPath:path] == self.reset) self.restore();
#ifdef DAISY_MODS
    if ([table cellForRowAtIndexPath:path] == self.mods && daisy_mod_root())
        [self.navigationController pushViewController:daisy_mod_controller(daisy_mod_root()) animated:YES];
#endif
    if (cell && cell == self.record) {      // w64/d3d12_record.h and d3d11_record.h look for it
        NSString *logs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES).firstObject stringByAppendingPathComponent:@"DAISY Logs"];
        BOOL asked = [@"1\n" writeToFile:[logs stringByAppendingPathComponent:@"record"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        UIListContentConfiguration *text = (UIListContentConfiguration *)cell.contentConfiguration;
        text.text = asked ? @"Recording a Frame…" : @"Could Not Record"; cell.contentConfiguration = text;
    }
#ifdef DAISY_IOS_DIAGNOSTICS
    if ([table cellForRowAtIndexPath:path] == self.share) daisy_logs_share(self.share,self);
#endif
}
@end

static BOOL covered;
int daisy_covered(void) { return covered; }
// How far the picture slides so that a point at y stays in sight above edge: to the middle of what is left, never past the keyboard's height.
static CGFloat daisy_slide(CGFloat y, CGFloat edge, CGFloat height) {
    return y <= edge-44 ? 0 : MIN(height-edge, y-edge/2);
}

// What the player can move, resize and hide. A, B, X and Y stay together.
enum { Faces = Cross+1, Shoulders, Pieces = Shoulders+6 };
static NSString *const pieces[Pieces] = {
    @"Left Stick", @"Right Stick", @"D-pad", @"A, B, X and Y", @"LT", @"LB", @"RB", @"RT", @"View", @"Menu"
};
static int piece_of(PadPart part) { return part <= Cross ? part : part <= YKey ? Faces : Shoulders+part-LT; }
// The center is a part of the safe area's width and height. Wide and narrow screens have a layout each.
typedef struct { CGFloat x, y, size; BOOL moved, hidden; } Place;
static const CGFloat smallest = .6, largest = 1.6;

@interface DaisyTouchPad : UIView <UIAdaptivePresentationControllerDelegate, UITextFieldDelegate>
@end

@implementation DaisyTouchPad {
    DaisyKey *_keys[Count];
    UIView *_controls;
    UIButton *_gear, *_type, *_quick;               // quick: to another profile and back. Held: all of them
    int _loose;                      // 1 and the piece that is looking for a place
    UITableViewCell *_partner;            // the row that says which one, in the sheet
    UIView *_told;                   // the name of the profile that came, for a moment
    DaisyKeyboard *_keyboard;
    __weak UIViewController *_over;  // what the settings sheet covers
    CGPoint _touched;                // the last touch that went to the game, and when
    double _touchedTime;
    BOOL _offered;                   // the keyboard opened by itself, for a text field
    UILabel *_status, *_percent, *_fps;
    UITextField *_options;           // the launch options, in the sheet over the launcher
    __weak UITableViewCell *_reset;
    DaisyStats *_details;
    DaisyDeck *_deck;                // the trackpad and keys of the profile
    DaisyProfile *_profile;          // what the controls are like now
    BOOL _writing;                   // the change that is announced is this pad's
    BOOL _alone;                     // what is edited becomes this game's own
    __weak DaisySettings *_list;
    UISwitch *_gamepad, *_float, *_debug, *_counter, *_haptics, *_rest, *_spin, *_stats, *_metal, *_first;
    UISlider *_opacity;
    UISegmentedControl *_mode, *_lines, *_rate;
    NSArray<NSNumber *> *_lineValues;
    NSInteger _linesSet;                // the choice that is stored
    BOOL _held;                      // the game waits while the settings are open
    BOOL _asleep, _dim, _open, _pad, _touchKeys, _menuEscape, _menuDown;
    Place _places[2][Pieces];
    BOOL _narrow;
    CGFloat _zoneTop;                // sticks float below this
    CGPoint _usual[Pieces];          // where each belongs by default
    int _preview;                    // counts the times the hidden controls showed themselves
    BOOL _previewing, _editing;
    int _chosen;                     // the piece being edited, or -1
    CGPoint _grab;
    UIView *_shade;
    UIVisualEffectView *_editor;
    UILabel *_editorName;
    UISlider *_editorSize;
    UIButton *_editorHide;
    UIStackView *_editorRows, *_editorTools;
    UIView *_deckTools;              // the deck's own rows, while one of its controls is chosen
    CAShapeLayer *_outline;
    xpad _sent;                      // previous touch state for keyboard transitions
    CGRect _safe;
    NSTimer *_timer, *_fpsTimer;
    uint64_t _framesBefore;
    double _framesTime;
}

- (UISwitch *)toggle:(NSString *)key {
    UISwitch *toggle = [UISwitch new];
    if (daisy_mac_look()) toggle.preferredStyle = UISwitchStyleSliding;
    toggle.on = [NSUserDefaults.standardUserDefaults boolForKey:key];
    [toggle addTarget:self action:@selector(changed) forControlEvents:UIControlEventValueChanged];
    return toggle;
}

- (UIButton *)button:(NSString *)icon label:(NSString *)label action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.accessibilityLabel = label;
    button.tintColor = UIColor.whiteColor;
    [button setImage:symbol(icon,18) forState:UIControlStateNormal];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    button.backgroundColor = ink(0x101722,.73);
    button.layer.cornerRadius = 22;
    button.layer.borderWidth = 1;
    button.layer.borderColor = ink(0xffffff,.42).CGColor;
    [self addSubview:button];
    return button;
}

// The switches hold the settings, so they exist before the sheet that shows them.
- (void)buildSettings {
    NSUserDefaults *prefs = NSUserDefaults.standardUserDefaults;
    DaisyProfile *now = _profile;
    _mode = [[UISegmentedControl alloc] initWithItems:@[@"Always", @"Auto", @"Minimal", @"Off"]];
    _mode.selectedSegmentIndex = now.mode;
    [_mode addTarget:self action:@selector(modeChanged) forControlEvents:UIControlEventValueChanged];
    _gamepad = [self toggle:@""];
    _float = [self toggle:@""];
    _haptics = [self toggle:@""];
    _gamepad.on = now.pad; _float.on = now.floats; _haptics.on = now.haptics;
    _counter = [self toggle:fpsKey];
    _stats = [self toggle:statsKey];
    _first = [self toggle:firstKey];
    _metal = [self toggle:DaisyMetalHUDKey];
    _debug = [self toggle:traceKey];
    if (pe2_clock_rest([prefs boolForKey:restKey])) _rest = [self toggle:restKey];
    if (pe2_spin_rest([prefs boolForKey:spinKey])) _spin = [self toggle:spinKey];
    NSArray<NSNumber *> *lines;
    _lines = [[UISegmentedControl alloc] initWithItems:daisy_line_names(&lines, daisy_game_defaults(), &_linesSet)];
    _lineValues = lines;
    _lines.selectedSegmentIndex = _linesSet;
    [_lines addTarget:self action:@selector(changed) forControlEvents:UIControlEventValueChanged];
    _rate = [[UISegmentedControl alloc] initWithItems:@[@"Auto", @"30 fps", @"40 fps", @"60 fps", @"120 fps", @"Uncapped"]];
    _rate.selectedSegmentIndex = 0;
    for (int i = 1; i < 6; i++) if (rateChoices[i] == [daisy_game_defaults() integerForKey:rateKey]) _rate.selectedSegmentIndex = i;
    [_rate addTarget:self action:@selector(changed) forControlEvents:UIControlEventValueChanged];
    _percent = [UILabel new];
    _percent.font = [UIFont monospacedDigitSystemFontOfSize:[UIFont preferredFontForTextStyle:UIFontTextStyleBody].pointSize weight:UIFontWeightRegular];
    _percent.textColor = UIColor.secondaryLabelColor;
    _percent.textAlignment = NSTextAlignmentRight;
    _opacity = [UISlider new];
    if (daisy_mac_look()) _opacity.preferredBehavioralStyle = UIBehavioralStylePad;        // the Mac one draws under its name
    _opacity.accessibilityLabel = @"Controller opacity";
    _opacity.minimumValue = .05;
    _opacity.value = now.opacity;
    [_opacity addTarget:self action:@selector(changed) forControlEvents:UIControlEventValueChanged];
}

- (UITableViewCell *)row:(NSString *)name with:(UIView *)control {
    UITableViewCell *cell = [UITableViewCell new];
    UIListContentConfiguration *text = UIListContentConfiguration.cellConfiguration;
    text.text = name;
    cell.contentConfiguration = text;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.accessoryView = control;
    control.accessibilityLabel = name;
    return cell;
}

- (UITableViewCell *)opacityRow {
    UITableViewCell *cell = [UITableViewCell new];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UILabel *name = [UILabel new];
    name.text = @"Opacity";
    name.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    [name setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *line = [[UIStackView alloc] initWithArrangedSubviews:@[name,_opacity,_percent]];
    line.spacing = 14;
    line.alignment = UIStackViewAlignmentCenter;
    line.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:line];
    UILayoutGuide *edge = cell.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [line.leadingAnchor constraintEqualToAnchor:edge.leadingAnchor], [line.trailingAnchor constraintEqualToAnchor:edge.trailingAnchor],
        [line.topAnchor constraintEqualToAnchor:edge.topAnchor], [line.bottomAnchor constraintEqualToAnchor:edge.bottomAnchor],
        [_percent.widthAnchor constraintEqualToConstant:52]]];
    return cell;
}

// Only the launcher shows these: a program reads its options once, when it starts.
- (NSArray *)optionsFor:(DaisySettings *)list {
    _options = daisy_options_field();
    _options.text = daisy_own_options() ?: daisy_options_line(daisy_built_list());
    _options.delegate = self;
    [_options addTarget:self action:@selector(optionsChanged) forControlEvents:UIControlEventEditingChanged];
    _options.translatesAutoresizingMaskIntoConstraints = NO;
    UITableViewCell *line = [UITableViewCell new];
    line.selectionStyle = UITableViewCellSelectionStyleNone;
    [line.contentView addSubview:_options];
    UILayoutGuide *edge = line.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_options.leadingAnchor constraintEqualToAnchor:edge.leadingAnchor], [_options.trailingAnchor constraintEqualToAnchor:edge.trailingAnchor],
        [_options.topAnchor constraintEqualToAnchor:line.contentView.topAnchor], [_options.bottomAnchor constraintEqualToAnchor:line.contentView.bottomAnchor],
        [_options.heightAnchor constraintGreaterThanOrEqualToConstant:44]]];
    list.reset = _reset = [self row:@"Reset" with:nil];
    list.reset.accessibilityTraits = UIAccessibilityTraitButton;
    __weak typeof(self) weak = self;
    list.restore = ^{ [weak resetOptions]; };
    [self showReset];
    NSString *built = daisy_options_line(daisy_built_list());
    return @[@"Launch Options", @[line, list.reset], [[NSString stringWithFormat:
        @"Used the next time you press Play. Put quotes around an option with spaces. %@", built.length ?
        [@"Reset goes back to the build’s own: " stringByAppendingString:built] : @"The build has none of its own."] stringByAppendingString:daisy_starter_note(NSBundle.mainBundle.infoDictionary)]];
}
- (void)showReset {
    UITableViewCell *cell = _reset;
    BOOL own = daisy_own_options() != nil;
    UIListContentConfiguration *text = (UIListContentConfiguration *)cell.contentConfiguration;
    text.textProperties.color = own ? UIColor.tintColor : UIColor.tertiaryLabelColor;
    cell.contentConfiguration = text;
    cell.userInteractionEnabled = own;
    cell.selectionStyle = own ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    cell.accessibilityTraits = UIAccessibilityTraitButton | (own ? 0 : UIAccessibilityTraitNotEnabled);
}
- (void)optionsChanged { daisy_keep_options(_options.text); [self showReset]; }
- (void)resetOptions {
    [_options resignFirstResponder];
    daisy_keep_options(nil);
    _options.text = daisy_options_line(daisy_built_list());
    [self showReset];
}
- (BOOL)textFieldShouldReturn:(UITextField *)field { [field resignFirstResponder]; return NO; }
- (BOOL)textField:(UITextField *)field shouldChangeCharactersInRange:(NSRange)range replacementString:(NSString *)text {
    return !text.length || field.text.length - range.length + text.length <= daisyOptionsLongest;
}

// A cell that does something, or leads on.
- (UITableViewCell *)row:(NSString *)name icon:(NSString *)icon {
    UITableViewCell *cell = [self row:name with:nil];
    UIListContentConfiguration *item = (UIListContentConfiguration *)cell.contentConfiguration;
    item.image = [UIImage systemImageNamed:icon];
    item.textProperties.color = UIColor.tintColor;
    cell.contentConfiguration = item;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.accessibilityTraits = UIAccessibilityTraitButton;
    return cell;
}

// ---- The profile the game uses. What the sheet and the editor change goes into it.
- (BOOL)shared {                     // other games have it too
#ifdef DAISY_LIBRARY_HOST
    if ([_profile.ident isEqual:DaisyGlobal]) return YES;
    NSArray *games = [daisy_controls() gamesOf:_profile.ident];
    return !_profile.fixed && games.count > ([games containsObject:daisy_controls_playing().ident] ? 1 : 0);
#else
    return NO;
#endif
}
- (NSString *)others {
#ifdef DAISY_LIBRARY_HOST
    if ([_profile.ident isEqual:DaisyGlobal]) return @"every game that uses Global";
#endif
    NSMutableArray *names = [NSMutableArray array];
    for (NSString *g in [daisy_controls() gamesOf:_profile.ident]) if (![g isEqual:daisy_controls_playing().ident]) [names addObject:[daisy_controls() titleOf:g]];
    return names.count > 3 ? [NSString stringWithFormat:@"%lu other games", (unsigned long)names.count] : [names componentsJoinedByString:@", "];
}
- (void)showProfile {                // in the open sheet; its rows stay, as one of them may be under a finger
    [self showQuick];
    UITableViewCell *cell = _list.profile;
    if (!cell) return;
    UIListContentConfiguration *item = UIListContentConfiguration.subtitleCellConfiguration;
    item.text = [@"Profile: " stringByAppendingString:daisy_controls_of(daisy_controls_playing())];
    item.image = [UIImage systemImageNamed:@"square.stack"];
    item.secondaryTextProperties.color = UIColor.secondaryLabelColor;
    item.secondaryText = self.shared ? [NSString stringWithFormat:@"What you change here also changes %@.", self.others] :
        _profile.fixed ? @"It comes with Transplant and stays as it is. What you change is kept as a new profile for this game." : nil;
    cell.contentConfiguration = item;
}
- (void)keep:(DaisyProfile *)p {     // a changed copy of the one in use
    DaisyControlGame *game = daisy_controls_playing();
    _writing = YES;
    if (p.fixed || _alone) {
        // A second copy for the same game says what it came from, so that the two can be told apart
        NSString *name = game.title, *kind = p.fixed ? p.name : nil;
        if (!daisy_launch_home) name = kind ? [@"My " stringByAppendingString:kind] : p.name;
        else if (kind && [[daisy_controls().made valueForKey:@"name"] containsObject:name]) name = [NSString stringWithFormat:@"%@: %@",name,kind];
        p = [daisy_controls() add:p named:name];
        [daisy_controls() choose:p.ident for:game.ident title:game.title];
    } else [daisy_controls() keep:p];
    _writing = NO;
    _profile = [daisy_controls() profile:p.ident] ?: _profile;
    [self showProfile];
}
// ---- The quick switch: a tap goes to the other profile of this game, and the next one back. Held, it has all of them.
- (BOOL)quick { return [NSUserDefaults.standardUserDefaults boolForKey:quickKey]; }
- (DaisyProfile *)other { DaisyControlGame *g = daisy_controls_playing(); return [daisy_controls() otherOf:g.ident start:g.start]; }
- (void)showQuick {
    _quick.hidden = !self.quick;
    _quick.accessibilityValue = _profile.name;
    _quick.accessibilityHint = [NSString stringWithFormat:@"Changes to %@. Hold to choose another one.", self.other.name];
    [self showPartner];
    _quick.menu = [self quickMenu];
}
- (void)swap { [self go:self.other.ident]; }
- (void)go:(NSString *)ident {
    DaisyControlGame *g = daisy_controls_playing();
    if (_editing || [ident isEqual:_profile.ident]) return;
    tap(.8);
    [daisy_controls() switch:ident for:g.ident title:g.title start:g.start];       // use: comes from what that announces
    [self layoutIfNeeded];           // the button is where it belongs beside the new controls
    [self tell:_profile];
    if (self.drawn && _mode.selectedSegmentIndex == Touched) [self preview:2.5];
}
- (void)tell:(DaisyProfile *)p {     // the controls that come say it too, but not which of two that look alike
    [_told removeFromSuperview];
    NSString *name = p.mode == Hidden ? [p.name stringByAppendingString:@", hidden"] : p.name;
    UIImageView *icon = [[UIImageView alloc] initWithImage:symbol(daisy_controls_symbol(p),15)];
    icon.tintColor = accent();
    UILabel *label = [UILabel new];
    label.text = name;
    label.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    label.textColor = UIColor.whiteColor;
    CGSize i = icon.intrinsicContentSize, l = label.intrinsicContentSize;
    CGFloat wide = MIN(ceil(l.width),MAX(60,_safe.size.width-80-i.width));
    UIView *card = _told = [[UIView alloc] initWithFrame:box(_gear.center.x,CGRectGetMaxY(_gear.frame)+(_narrow && !_fps.hidden ? 50 : 26),i.width+wide+36,36)];
    card.backgroundColor = ink(0x101722,.9);
    card.layer.cornerRadius = 18;
    card.layer.borderWidth = 1; card.layer.borderColor = ink(0xffffff,.3).CGColor;
    card.userInteractionEnabled = NO;
    icon.frame = CGRectMake(14,18-i.height/2,i.width,i.height);
    label.frame = CGRectMake(22+i.width,0,wide,36);
    [card addSubview:icon]; [card addSubview:label];
    [self addSubview:card];
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification,name);
    __weak UIView *shown = card;
    daisy_ease(@[card],.35,1.3,^{ shown.alpha = 0; },^{ [shown removeFromSuperview]; });
}
- (NSArray<DaisyProfile *> *)everyProfile {
    DaisyControls *all = daisy_controls();
    NSMutableArray *list = [NSMutableArray arrayWithObject:all.global];
    [list addObjectsFromArray:all.made];
    for (DaisyProfile *p in all.fixed) if (![p same:all.global] || [p.ident isEqual:_profile.ident] || [p.ident isEqual:self.other.ident]) [list addObject:p];     // not the same one twice
    return list;
}
- (UIMenu *)quickMenu {              // made each time it opens
    __weak typeof(self) weak = self;
    NSMutableArray *all = [NSMutableArray array];
    NSString *other = self.other.ident;
    for (DaisyProfile *p in self.everyProfile) {
        UIAction *a = [UIAction actionWithTitle:p.name image:[UIImage systemImageNamed:daisy_controls_symbol(p)] identifier:nil handler:^(UIAction *x) { [weak go:p.ident]; }];
        a.state = [p.ident isEqual:_profile.ident] ? UIMenuElementStateOn : UIMenuElementStateOff;
        if ([p.ident isEqual:other]) a.subtitle = @"One tap away";
        [all addObject:a];
    }
    UIMenuElement *edit;
    UIImage *hand = [UIImage systemImageNamed:@"hand.draw"];
    UIAction *(^start)(NSString *, UIImage *, BOOL) = ^(NSString *title, UIImage *image, BOOL alone) {
        return [UIAction actionWithTitle:title image:image identifier:nil handler:^(UIAction *x) { typeof(self) me = weak; if (me && !me->_open && !me->_editing) { me->_alone = alone; [me startEditing]; } }];
    };
    if (!self.shared) edit = start(@"Edit Layout",hand,NO);
    else edit = [UIMenu menuWithTitle:@"Edit Layout" image:hand identifier:nil options:0 children:@[start(@"Only for This Game",nil,YES),
        start([_profile.ident isEqual:DaisyGlobal] ? @"Change Global" : @"Change All of Them",nil,NO)]];
    return [UIMenu menuWithChildren:@[[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:all], edit]];
}
- (void)showPartner {
    if (!_partner) return;
    UIListContentConfiguration *item = UIListContentConfiguration.valueCellConfiguration;
    item.text = @"Quick Switch";
    item.secondaryText = self.quick ? self.other.name : @"Off";
    _partner.contentConfiguration = item;
}
- (void)pair:(NSString *)ident {
    [NSUserDefaults.standardUserDefaults setBool:ident != nil forKey:quickKey];
    if (ident) [daisy_controls() set:daisy_controls_playing().ident switchesTo:ident];
    [self showQuick];
    _safe = CGRectNull; [self setNeedsLayout];           // the numbers beside the button take its place, or leave it
}
- (void)separate {                   // from now on this game has its own
    DaisyControlGame *game = daisy_controls_playing();
    DaisyProfile *p = [daisy_controls() add:_profile named:game.title];
    [daisy_controls() choose:p.ident for:game.ident title:game.title];      // use: comes from what that announces
}
- (void)use:(DaisyProfile *)p {
    [self reset];                    // nothing stays held of the controls that go away
    _profile = p;
    _mode.selectedSegmentIndex = p.mode;
    _gamepad.on = p.pad; _float.on = p.floats; _haptics.on = p.haptics;
    _opacity.value = p.opacity;
    [self readLayout];
    _deck.layout = p.deck;
    [self changed];
    _safe = CGRectNull;              // the buttons at the top make room for Menu, or do not
    [self setNeedsLayout];
    [self showProfile];
    if (!self.hidden && !_open) [self wake];
}
- (void)profilesChanged {
    if (_writing || _editing) return;
    DaisyProfile *p = daisy_controls_playing().used;
    if ([p.ident isEqual:_profile.ident] && [p same:_profile]) { _profile = p; [self showProfile]; return; }
    [self use:p];
}
- (BOOL)drawn { return _pad && (_editing ? _gamepad.on : _profile.pad); }              // the gamepad is there
- (BOOL)any { return self.drawn || !_deck.empty; }

- (DaisySettings *)settings {
    DaisySettings *list = [[DaisySettings alloc] initWithStyle:UITableViewStyleInsetGrouped];
    list.title = @"Settings";
    list.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
        target:self action:@selector(closeSettings)];
    _list = list;
    [self fill:list];
    __weak typeof(self) weak = self;
    NSString *was = _profile.ident;
    __block NSString *shown = was;
    list.again = ^(DaisySettings *l) { typeof(self) me = weak; if (me && ![shown isEqual:me->_profile.ident]) { shown = me->_profile.ident; [me fill:l]; } };
    return list;
}
- (void)fill:(DaisySettings *)list {
    NSMutableArray *groups = [NSMutableArray array];
    if (daisy_launch_home) {                         // one of many games: the way back to them comes first
        list.home = [self row:@"Back to Library" icon:@"square.grid.2x2.fill"];
        NSMutableArray *rows = [NSMutableArray arrayWithObject:list.home];
        if (!self.hidden) [rows insertObject:list.resume = [self row:@"Resume Game" icon:@"play.fill"] atIndex:0];
        __weak typeof(self) weak = self;
        list.leave = ^(BOOL home) { [weak closeSettings:home ? daisy_launch_home : nil]; };
        [groups addObject:@[daisy_launch_name ?: [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?: @"Game", rows,
            self.hidden ? @"" : @"The game waits where it is while you are in the library. With a controller, hold View and Menu together to open this."]];
    }
    if (self.hidden && daisy_built_options()) [groups addObject:[self optionsFor:list]];
    {
        __weak typeof(self) weak = self;
        list.profile = [self row:@"Profile" with:nil];
        list.profile.selectionStyle = UITableViewCellSelectionStyleDefault;
        list.profile.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        list.profile.accessibilityTraits = UIAccessibilityTraitButton;
        _list = list;
        [self showProfile];
        NSMutableArray *rows = [NSMutableArray arrayWithObject:list.profile];
        if (self.shared) {
            [rows addObject:list.own = [self row:@"Make One for This Game" icon:@"plus"]];
            list.separate = ^{ typeof(self) me = weak; [me separate]; [me fill:me->_list]; [me->_list.tableView reloadData]; };
        } else list.own = nil;
        list.quick = _partner = [self row:@"Quick Switch" with:nil];
        _partner.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        _partner.selectionStyle = UITableViewCellSelectionStyleDefault;
        _partner.accessibilityTraits = UIAccessibilityTraitButton;
        list.pair = ^{
            typeof(self) me = weak;
            [me->_list.navigationController pushViewController:daisy_controls_switch(me.everyProfile, me.quick ? me.other.ident : nil, ^(NSString *ident) { [weak pair:ident]; }) animated:YES];
        };
        [self showPartner];
        [rows addObject:_partner];
        // A game that never asked for a controller has no use for the gamepad, but the trackpad and keys work in every game.
        [rows addObject:[self row:@"Show" with:daisy_mac_look() ? daisy_menu_of(_mode) : _mode]];
        if (_pad || self.hidden) [rows addObjectsFromArray:@[[self row:@"Gamepad" with:_gamepad], [self row:@"Floating Sticks" with:_float]]];
        [rows addObjectsFromArray:@[[self opacityRow], [self row:@"Haptics" with:_haptics]]];
        if (!self.hidden) {                          // not in the launcher: the pad comes with the game
            [rows addObject:list.layout = [self row:@"Edit Layout…" icon:@"hand.draw"]];
            list.edit = ^{ [weak askToEdit]; };
        }
        NSString *show = @"Auto fades the controls 10 seconds after your last touch. Minimal keeps the D-pad and A, B, X and Y, and shows the rest as you press it. Off leaves the whole screen to the game. Quick Switch is the button with two arrows at the top of the game: a tap goes to that profile and back, and holding it shows them all. Edit Layout can put gamepad buttons, a trackpad and keys such as T or G side by side. ";
        [groups addObject:@[@"Controls", rows, !_pad ? show : [show stringByAppendingString:_touchKeys ?
            @"A floating stick starts where your thumb lands. Left stick moves with WASD. D-pad sends arrows. Menu confirms (Enter), B goes back (Esc). A sends Space, X and Y click left and right. LB holds Shift, RB holds Space. Triggers hold S and W. Right stick uses the number pad." :
            @"Floating sticks start where your thumb lands, on that side of the screen. Double-tap a stick for L3 or R3."]]];
    }
#ifdef DAISY_LIBRARY_HOST
    if (!self.hidden) {                              // they are on the game's page, and the game has read them by now
        NSMutableArray *rows = [NSMutableArray array];
        for (NSArray *one in @[@[@"Launch Options", @"terminal"], @[@"Mods", @"shippingbox"], @[@"Game Files", @"doc.zipper"]]) {
            UIImageView *lock = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"lock.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithScale:UIImageSymbolScaleSmall]]];
            lock.tintColor = UIColor.secondaryLabelColor;
            UITableViewCell *cell = [self row:one[0] with:lock];
            UIListContentConfiguration *item = (UIListContentConfiguration *)cell.contentConfiguration;
            item.image = [UIImage systemImageNamed:one[1]];
            item.textProperties.color = item.imageProperties.tintColor = UIColor.secondaryLabelColor;
            cell.contentConfiguration = item;
            cell.accessibilityTraits |= UIAccessibilityTraitNotEnabled;
            [rows addObject:cell];
        }
        [groups addObject:@[@"Locked while playing", rows, @"The game read these when it started. To change them, go back to the library, open this game’s page and close the game."]];
    }
#elif defined(DAISY_MODS) && !TARGET_OS_MACCATALYST       // the Transplant app has them on a Mac
    if (daisy_mod_root()) {
        list.mods = [UITableViewCell new];
        UIListContentConfiguration *item = list.mods.defaultContentConfiguration;
        item.image = [UIImage systemImageNamed:@"shippingbox"];
        item.text = @"Manage Mods";
        list.mods.contentConfiguration = item;
        list.mods.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        [groups addObject:@[@"Mods", @[list.mods], @""]];
    }
#endif
    NSString *even = @"Frame rate Auto holds the highest rate that stays even, which looks smoother and keeps the device cooler. It goes up to 60. 40 and 120 need a 120 Hz screen. " DAISY_UNCAPPED_SAYS;
    if (daisy_lines_used()) {
        NSMutableArray *rows = [NSMutableArray arrayWithObjects:[self row:@"Frame Rate" with:daisy_menu_of(_rate)], [self row:@"Highest Resolution" with:daisy_menu_of(_lines)], nil];
        daisy_perf_stats now;
        daisy_perf_read(&now);
        if (now.width && now.height) {
            UITableViewCell *drawn = [self row:@"The Game Draws" with:nil];
            UIListContentConfiguration *size = UIListContentConfiguration.valueCellConfiguration;
            size.text = @"The Game Draws";
            size.secondaryText = [NSString stringWithFormat:@"%u × %u",now.width,now.height];
            drawn.contentConfiguration = size;
            [rows addObject:drawn];
        }
        [groups addObject:@[@"Picture", rows, [NSString stringWithFormat:@"%@\n\n%@", even, [self aboutLines]]]];
    }
    else [groups addObject:@[@"Picture", @[[self row:@"Frame Rate" with:daisy_menu_of(_rate)]], even]];
    [groups addObject:@[@"Performance", @[[self row:@"FPS Counter" with:_counter], [self row:@"Performance Details" with:_stats],
        [self row:@"Metal HUD" with:_metal], [self row:@"Draw First" with:_first]],
        [[@"Details show what limits the frame rate. The Metal HUD is Apple's own and covers what the graphics chip does." stringByAppendingString:
            daisy_metal_hud_waits() ? @" It appears the next time the game starts." : @""]
            stringByAppendingString:@"\n\nDraw First is a test: the part of the game that draws gets its turn before the rest. Turn it off if the game feels less even."]]];
    NSMutableArray *rests = [NSMutableArray array];
    if (_rest) [rests addObject:[self row:@"Rest Between Frames" with:_rest]];
    if (_spin) [rests addObject:[self row:@"Rest Waiting Threads" with:_spin]];
    if (rests.count) [groups addObject:@[@"Cooling", rests,
        @"Resting lets the processor cool down while the game waits. Turn one off if the game feels less smooth."]];
    NSMutableArray *logs = [NSMutableArray arrayWithObject:[self row:@"Input Log" with:_debug]];
    list.record = nil;
    if (getenv("W64_ROOT")) {               // a 64-bit game
        UITableViewCell *record = [self row:@"Record a Frame" with:nil];
        UIListContentConfiguration *words = (UIListContentConfiguration *)record.contentConfiguration;
        words.textProperties.color = UIColor.tintColor;
        words.image = [UIImage systemImageNamed:@"record.circle"];
        record.contentConfiguration = words;
        record.selectionStyle = UITableViewCellSelectionStyleDefault;
        record.accessibilityTraits = UIAccessibilityTraitButton;
        [logs addObject:record];
        list.record = record;
    }
#ifdef DAISY_IOS_DIAGNOSTICS
    UITableViewCell *share = [self row:@"Share Logs…" with:nil];
    UIListContentConfiguration *text = (UIListContentConfiguration *)share.contentConfiguration;
    text.textProperties.color = UIColor.tintColor;
    text.image = [UIImage systemImageNamed:@"square.and.arrow.up"];
    share.contentConfiguration = text;
    share.selectionStyle = UITableViewCellSelectionStyleDefault;
    share.accessibilityTraits = UIAccessibilityTraitButton;
    [logs addObject:share];
    list.share = share;
#endif
    [groups addObject:@[@"Diagnostics", logs, _touchKeys ? @"The input log shows keys and mouse buttons sent by the touch controls." : @"The input log shows what the game reads from the controller."]];
    list.groups = groups;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [NSUserDefaults.standardUserDefaults registerDefaults:@{restKey:@YES,spinKey:@YES,quickKey:@(!TARGET_OS_MACCATALYST)}];
    _touchKeys = [[NSBundle.mainBundle objectForInfoDictionaryKey:@"DaisyTouchInput"] isEqual:@"keyboard"];
    _menuEscape = [[NSBundle.mainBundle objectForInfoDictionaryKey:@"DaisyMenuEscape"] boolValue];
    _pad = _touchKeys;
    _chosen = -1;
    _profile = daisy_controls_playing().used;
    offered = offers(_profile);
    counted();
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(padsCounted) name:@"DaisyPadsChanged" object:nil];
    [self readLayout];
    _controls = [UIView new];
    [self addSubview:_controls];
    for (int i=0; i<Count; i++) {
        DaisyKey *key = [DaisyKey new];
        key.part = i;
        key.multipleTouchEnabled = i <= Right;
        key.opaque = NO;
        key.backgroundColor = UIColor.clearColor;
        key.contentMode = UIViewContentModeRedraw;
        key.accessibilityLabel = names[i];
        key.isAccessibilityElement = YES;
        key.accessibilityTraits = UIAccessibilityTraitButton;
        [key addTarget:self action:@selector(input:) forControlEvents:UIControlEventValueChanged];
        [key addTarget:self action:@selector(cancel:) forControlEvents:UIControlEventTouchCancel];
        [_controls addSubview:key];
        _keys[i] = key;
    }
    __weak typeof(self) weak = self;
    _deck = [[DaisyDeck alloc] initWithFrame:self.bounds];      // over the gamepad and where sticks float, under the two buttons
    _deck.layout = _profile.deck;
    _deck.chose = ^{ [weak deckChose]; };
    [self addSubview:_deck];
    _gear = [self button:@"gearshape.fill" label:@"Controller settings" action:@selector(menu)];
    _type = [self button:@"keyboard" label:@"Keyboard" action:@selector(typing)];
    _quick = [self button:@"arrow.left.arrow.right" label:@"Switch controls" action:@selector(swap)];
    _quick.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _quick.contextMenuInteractionEnabled = YES;             // held it opens; a tap is still the action
    _deck.hasPiece = ^BOOL(NSInteger piece) { typeof(self) me = weak; return me && me.drawn && !me->_places[me->_narrow][piece].hidden; };
    _deck.solid = ^NSArray *{
        typeof(self) me = weak;
        NSMutableArray *all = [NSMutableArray array];
        for (DaisyKey *k in me.drawn ? me->_controls.subviews : @[]) if (!k.hidden) [all addObject:[NSValue valueWithCGRect:CGRectInset(k.frame,k.frame.size.width*.12,k.frame.size.height*.12)]];
        return all;
    };
    _deck.flipPiece = ^(NSInteger piece) { [weak flipPiece:(int)piece]; };
    _deck.taken = ^NSArray *{ return [weak taken]; };
    _keyboard = [DaisyKeyboard new];
    [self addSubview:_keyboard];
    _keyboard.changed = ^{ [weak typingChanged]; };
    _status = [UILabel new];
    _status.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightMedium];
    _status.layer.cornerRadius = 9;
    _status.clipsToBounds = YES;
    _status.backgroundColor = ink(0x071018,.86);
    _status.textColor = accent();
    _status.textAlignment = NSTextAlignmentCenter;
    _status.numberOfLines = 2;
    [self addSubview:_status];
    _fps = [UILabel new];
    _fps.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightSemibold];
    _fps.layer.cornerRadius = 11;
    _fps.clipsToBounds = YES;
    _fps.backgroundColor = ink(0x071018,.72);
    _fps.textAlignment = NSTextAlignmentCenter;
    [self addSubview:_fps];
    _details = [DaisyStats new];
    [self addSubview:_details];
    [self buildSettings];
    [self showQuick];
    self.hidden = YES;
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self selector:@selector(activate) name:ready object:nil];
    [nc addObserver:self selector:@selector(appear) name:@"DaisyFirstFrame" object:nil];
    [nc addObserver:self selector:@selector(reset) name:UIApplicationWillResignActiveNotification object:nil];
    [nc addObserver:self selector:@selector(reset) name:UISceneWillDeactivateNotification object:nil];
    [nc addObserver:_keyboard selector:@selector(letGo) name:UIApplicationWillResignActiveNotification object:nil];
    [nc addObserver:self selector:@selector(profilesChanged) name:DaisyControlsChanged object:nil];
    [nc addObserver:self selector:@selector(field:) name:@"DaisyTextField" object:nil];
    [nc addObserver:self selector:@selector(padConnected) name:@"GCControllerDidConnectNotification" object:nil];
    [nc addObserver:self selector:@selector(settingsKey) name:@"DaisyOpenSettings" object:nil];
    [nc addObserver:self selector:@selector(wake) name:@"DaisyMouseFreed" object:nil];
    [nc addObserver:self selector:@selector(keyboardMoved:) name:UIKeyboardWillChangeFrameNotification object:nil];
    return self;
}

- (void)activate {
    _pad = YES;
    _safe = CGRectNull;              // the keyboard button makes room for Menu
    [self setNeedsLayout];
    [self appear];
}
// A game that never reads a controller still gets the settings, the numbers, and a trackpad and keys.
- (void)appear {
    if (self.hidden && !_editing) [self profilesChanged];    // the launch options it started with may recommend another one
    self.hidden = NO;
    [self changed];
    [self wake];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect area = UIEdgeInsetsInsetRect(self.bounds, self.safeAreaInsets);
    if (CGRectEqualToRect(_safe, area)) return;
    _safe = area;
    [self reset];
    for (int i=0; i<Count; i++) { daisy_ease_stop(_keys[i]); _keys[i].transform = CGAffineTransformIdentity; }     // a frame means nothing to a view of another size
    _controls.frame = _deck.frame = self.bounds;
    _deck.safe = area;
    CGFloat w=area.size.width, h=area.size.height;
    CGFloat left=CGRectGetMinX(area), right=CGRectGetMaxX(area), center=CGRectGetMidX(area);
    CGFloat top=CGRectGetMinY(area)+30, bottom=CGRectGetMaxY(area)-10;
    CGFloat scale=MIN(1.15,MAX(.8,MIN(w/820,h/435)));
    BOOL narrow = _narrow = w < 580;
    CGFloat reach = 92*scale, inner = narrow ? reach : 213*scale;
    CGFloat upper = bottom - (narrow ? 224 : 162)*scale;
    CGFloat lower = bottom - 65*scale;
    CGFloat size = 123*scale, face = MAX(44,53*scale), step = face*.82;
    _keys[Left].frame = box(left+reach,upper,size,size);
    _keys[Cross].frame = box(left+inner,lower,size,size);
    _keys[Right].frame = box(right-inner,lower,size,size);
    CGFloat fx=right-reach;
    _keys[AKey].frame = box(fx,upper+step,face,face);
    _keys[BKey].frame = box(fx+step,upper,face,face);
    _keys[XKey].frame = box(fx-step,upper,face,face);
    _keys[YKey].frame = box(fx,upper-step,face,face);
    CGFloat row = narrow ? top+58 : top;
    CGFloat width = MAX(56,73*scale);
    for (int i=0;i<2;i++) {
        CGFloat dist=10+width/2+i*(width+2);
        _keys[LT+i].frame = box(left+dist,row,width,49);
        _keys[RT-i].frame = box(right-dist,row,width,49);
    }
    _keys[Back].frame = box(center-54,top,54,46);
    _keys[Start].frame = box(center+54,top,54,46);
    _zoneTop = narrow ? CGRectGetMidY(area) : row+30;
    for (int i=0; i<Count; i++) {
        _keys[i].home = _keys[i].center;
        _keys[i].usual = _keys[i].bounds.size;
        if (i <= Cross || i >= LT) _usual[piece_of(i)] = _keys[i].center;
    }
    _usual[Faces] = CGPointMake(fx,upper);
    for (int i=0; i<Pieces; i++) [self place:i];
    [self present];
    _gear.frame = box(center,top,44,44);
    // View and Menu are between them on a gamepad. Without one they stay where the other profile has them, so that a second tap in the same place goes back.
    CGFloat beside = self.drawn || (self.quick && _pad && self.other.pad) ? 108 : 52;
    _type.frame = box(center+beside,top,44,44);
    _status.frame = box(center,row+52,MIN(340,w),41);
    _quick.frame = box(center-beside,top,44,44);
    // The rate is beside the buttons, or under them where the shoulder buttons or the edge leave it no room.
    _fps.frame = !self.quick ? box(center-116,top,62,22) : w < 640 ? box(center,top+36,62,22) : box(center-beside-57,top,62,22);
    [self makeRoom];
    [self placeDetails];
    if (_editing) { [self placeEditor]; [self choose:-1]; }
}
// Buttons and keys that were put together with the screen held one way are not to lie on each other the other way.
- (void)makeRoom {
    if (!self.drawn || _deck.empty) return;
    for (int i=0; i<Pieces; i++) {
        Place *p = &_places[_narrow][i];
        if (p->hidden || p->moved || !_places[!_narrow][i].moved) continue;
        CGRect at = [self frameOf:i];
        _loose = i+1;
        BOOL clear = [self clear:at];
        CGPoint was = CGPointMake(CGRectGetMidX(at),CGRectGetMidY(at)), to = clear ? was : [_deck roomFor:at.size near:was];
        _loose = 0;
        for (int k=0; k<Count; k++) if (piece_of(k) == i) _keys[k].center = _keys[k].home = CGPointMake(_keys[k].center.x+to.x-was.x,_keys[k].center.y+to.y-was.y);
        if (_editing) [self put:i at:to];
    }
    [_deck giveWay];
}
- (BOOL)clear:(CGRect)at {
    BOOL clear = [_deck clear:at];
    for (NSValue *v in [self taken]) clear &= !CGRectIntersectsRect(v.CGRectValue,CGRectInset(at,2,2));
    return clear;
}
- (void)put:(int)piece at:(CGPoint)to {
    Place *p = &_places[_narrow][piece];
    p->moved = YES;
    p->x = (to.x-_safe.origin.x)/MAX(1,_safe.size.width); p->y = (to.y-_safe.origin.y)/MAX(1,_safe.size.height);
}

// Puts a piece where the player wants it, inside the screen whatever its size.
- (void)place:(int)piece {
    Place p = _places[_narrow][piece];
    CGFloat size = p.size ?: 1;
    CGPoint usual = _usual[piece];
    CGPoint to = p.moved ? CGPointMake(_safe.origin.x+p.x*_safe.size.width,_safe.origin.y+p.y*_safe.size.height) : usual;
    CGRect all = CGRectNull;
    CGPoint offset[Count];
    for (int i=0; i<Count; i++) if (piece_of(i) == piece) {
        // A key's place in its piece. Only A, B, X and Y have one.
        CGFloat step = _keys[AKey].usual.width*.82;
        offset[i] = piece != Faces ? CGPointZero : CGPointMake(i == BKey ? step : i == XKey ? -step : 0, i == AKey ? step : i == YKey ? -step : 0);
        CGSize s = _keys[i].usual;
        all = CGRectUnion(all,box(offset[i].x*size,offset[i].y*size,s.width*size,s.height*size));
    }
    CGRect room = CGRectInset(_safe,2,2);
    if (p.moved || size != 1) {
        to.x = MIN(MAX(to.x,CGRectGetMinX(room)-CGRectGetMinX(all)),CGRectGetMaxX(room)-CGRectGetMaxX(all));
        to.y = MIN(MAX(to.y,CGRectGetMinY(room)-CGRectGetMinY(all)),CGRectGetMaxY(room)-CGRectGetMaxY(all));
    }
    for (int i=0; i<Count; i++) if (piece_of(i) == piece) {
        DaisyKey *key = _keys[i];
        key.bounds = CGRectMake(0,0,key.usual.width*size,key.usual.height*size);
        key.center = key.home = CGPointMake(to.x+offset[i].x*size,to.y+offset[i].y*size);
        key.hidden = p.hidden;
    }
    if (piece == _chosen) [self outline];
}
- (void)readLayout {                 // of the profile, which has nothing out of range in it
    memset(_places,0,sizeof _places);
    for (int n=0; n<2; n++) {
        NSDictionary *layout = _profile.layout[n ? @"narrow" : @"wide"];
        for (int i=0; i<Pieces; i++) {
            NSDictionary *p = layout[pieces[i]];
            if (!p) continue;
            double size = [p[@"size"] doubleValue];
            _places[n][i] = (Place){[p[@"x"] doubleValue],[p[@"y"] doubleValue],size ? MIN(MAX(size,smallest),largest) : 1,p[@"x"] && p[@"y"],[p[@"hidden"] boolValue]};
        }
    }
}
- (NSDictionary *)layoutNow {
    NSMutableDictionary *saved = [NSMutableDictionary dictionary];
    for (int n=0; n<2; n++) {
        NSMutableDictionary *layout = [NSMutableDictionary dictionary];
        for (int i=0; i<Pieces; i++) {
            Place p = _places[n][i];
            NSMutableDictionary *d = [NSMutableDictionary dictionary];
            if (p.moved) { d[@"x"] = @(p.x); d[@"y"] = @(p.y); }
            if (p.size && p.size != 1) d[@"size"] = @(p.size);
            if (p.hidden) d[@"hidden"] = @YES;
            if (d.count) layout[pieces[i]] = d;
        }
        if (layout.count) saved[n ? @"narrow" : @"wide"] = layout;
    }
    return saved.count ? saved : nil;
}

- (void)placeDetails {           // under the settings button, or under the input log while that shows
    CGFloat top = _debug.on ? CGRectGetMaxY(_status.frame)+4 : CGRectGetMinY(_status.frame)-2;
    _details.frame = CGRectMake(_status.center.x-134,top,268,100);
}
// DirectInput games can poll held keys or consume buffered transitions. Merge sources
// before sending edges, so a trigger and a stick can hold the same key independently.
- (void)sendKeys:(xpad)p {
    static const uint8_t vk[] = {0x26,0x28,0x25,0x27,13,9,0x65,0x60,16,32,0,0,32,27,1,2};
    BOOL held[256] = {0}, previous[256] = {0};
    for (int i=0; i<2; i++) {
        xpad t = i ? p : _sent;
        BOOL *keys = i ? held : previous;
        for (int j=0; j<16; j++) if (vk[j] && (t.b & (1u<<j))) keys[vk[j]] = YES;
        keys['W'] = t.ly > 10000 || t.rt;
        keys['S'] = t.ly < -10000 || t.lt;
        keys['A'] = t.lx < -10000;
        keys['D'] = t.lx > 10000;
        keys[0x68] = t.ry > 10000;
        keys[0x62] = t.ry < -10000;
        keys[0x64] = t.rx < -10000;
        keys[0x66] = t.rx > 10000;
    }
    _sent = p;
    for (int down=0; down<=1; down++) for (int key=1; key<256; key++) {
        if (previous[key] == held[key] || held[key] != down) continue;
        daisy_key(key, down, 0);
        if (_debug.on) fprintf(stderr, "DAISY touch VK %02x %s\n", key, down ? "down" : "up");
    }
}
- (void)reset {
    _menuDown = NO;
    [_deck releaseAll];
    if (_touchKeys) [self sendKeys:(xpad){0}];
    for (int i=0; i<Count; i++) {
        [_keys[i] releaseKey];
        [_keys[i].layer removeAllAnimations];
        _keys[i].center = _keys[i].home;
        _keys[i].lastTap = 0;
        _keys[i].flash = NO;
    }
    os_unfair_lock_lock(&padLock);
    touch_reset(&state);
    os_unfair_lock_unlock(&padLock);
}

- (void)updateStatus {
    os_unfair_lock_lock(&padLock);
    TouchState s = state;
    xpad p = recent;
    double age = CACurrentMediaTime() - recentTime;
    os_unfair_lock_unlock(&padLock);
    if (_touchKeys) {
        _status.text = [NSString stringWithFormat:@"Keyboard + mouse  ·  %04x\nL %6d %6d     R %6d %6d",
                        _sent.b, _sent.lx, _sent.ly, _sent.rx, _sent.ry];
        return;
    }
    NSString *last = @"Ready";
    if (age < 2) {
        NSArray *labels = @[@"↑",@"↓",@"←",@"→",@"Menu",@"View",@"L3",@"R3",@"LB",@"RB",
                            @"Guide",@"",@"A",@"B",@"X",@"Y",@"LT",@"RT"];
        NSMutableArray *pressed = [NSMutableArray array];
        for (int i=0; i<18; i++) if (touch_bits(p) & (1u<<i)) [pressed addObject:labels[i]];
        if (p.lx || p.ly) [pressed addObject:@"LS"];
        if (p.rx || p.ry) [pressed addObject:@"RS"];
        last = [pressed componentsJoinedByString:@" + "];
    }
    _status.text = [NSString stringWithFormat:@"P1  ·  %llu reads   #%u   %@\nL %6d %6d     R %6d %6d",
                    s.reads,s.packet,last,s.last.lx,s.last.ly,s.last.rx,s.last.ry];
}
- (void)updateFPS {
    uint64_t frames = daisy_frames();
    double now = CACurrentMediaTime(), rate = _framesTime ? (frames-_framesBefore)/(now-_framesTime) : 0;
    _framesBefore = frames; _framesTime = now;
    _fps.text = frames ? [NSString stringWithFormat:@"%.0f fps",rate] : @"– fps";   // not every renderer counts
    if (_stats.on) {
        daisy_perf_stats stats;
        daisy_perf_read(&stats);
        [_details show:&stats];
    }
    _fps.textColor = rate >= 27 ? accent() : rate >= 18 ? ink(0xffd463,1) : ink(0xff807d,1);
}
// The resolution chosen for this game. Told before it starts: a game asks for the sizes of the screen once.
- (void)applyLines {
    int most = daisy_screen_lines();
    if (most > 0) daisy_set_lines(_lineValues[MAX(0, _lines.selectedSegmentIndex)].intValue, most);
}
- (NSString *)aboutLines {
    NSString *takes = daisy_lines_fixed() ? @"This game takes a new one when it starts: close it and open it again." :
        @"Some games follow a new one at once, with a short pause. Others need a restart: close the game and open it again.";
    return [NSString stringWithFormat:@"Many games have a resolution of their own. If this one draws less than the highest you allow here, raise it in the game's settings. %@ A higher resolution needs more graphics power and memory. %@",
        takes, daisy_lines_fixed() ? @"Auto leaves it to the game." : @"Auto lowers it when the graphics chip can't keep up and raises it when there is room."];
}
- (void)changed {
    NSUserDefaults *prefs = NSUserDefaults.standardUserDefaults;
    DaisyProfile *p = [_profile copy];
    p.mode = (int)_mode.selectedSegmentIndex;
    p.pad = _editing ? _profile.pad : _gamepad.on;          // the editor's own until Done
    p.floats = _float.on; p.haptics = _haptics.on;
    p.opacity = _opacity.value;
    if (![p same:_profile]) {
        BOOL gamepad = p.pad != _profile.pad;
        [self keep:p];
        if (gamepad) { [self reset]; _safe = CGRectNull; [self setNeedsLayout]; }
    }
    [prefs setBool:_debug.on forKey:traceKey];
    [prefs setBool:_counter.on forKey:fpsKey];
    haptics = _deck.haptics = _haptics.on;
    _deck.opacity = _opacity.value;
    if (_rest) { [prefs setBool:_rest.on forKey:restKey]; pe2_clock_rest(_rest.on); }
    if (_spin) { [prefs setBool:_spin.on forKey:spinKey]; pe2_spin_rest(_spin.on); }
    if (_lines.selectedSegmentIndex != _linesSet) {              // else one that was chosen on another screen stays as it is
        _linesSet = _lines.selectedSegmentIndex;
        [daisy_game_defaults() setInteger:_lineValues[MAX(0, _linesSet)].integerValue forKey:linesKey];
    }
    [self applyLines];
    int rate = rateChoices[MAX(0, _rate.selectedSegmentIndex)];
    [daisy_game_defaults() setInteger:rate forKey:rateKey];
    daisy_set_rate(rate);
    [prefs setBool:_first.on forKey:firstKey];
    daisy_draw_first(_first.on);
    [prefs setBool:_stats.on forKey:statsKey];
    [prefs setBool:_metal.on forKey:DaisyMetalHUDKey];
    daisy_metal_hud(_metal.on);
    _opacity.enabled = _mode.selectedSegmentIndex != Hidden;
    _gamepad.enabled = _mode.selectedSegmentIndex != Hidden;
    _float.enabled = _mode.selectedSegmentIndex != Hidden && _gamepad.on;
    // In keyboard mode the right stick is the number pad, and a drag there turns the view as the mouse.
    _keys[Left].floats = _float.on;
    _keys[Right].floats = _float.on && !_touchKeys;
    _percent.text = [NSString stringWithFormat:@"%.0f%%",_opacity.value*100];
    [self present];
    if (!_dim && !_editing) _gear.alpha = _type.alpha = _quick.alpha = [self buttons];
    os_unfair_lock_lock(&padLock);
    logging = _debug.on;
    if (!logging) recentTime = 0;
    os_unfair_lock_unlock(&padLock);
    _status.hidden = !_debug.on;
    _fps.hidden = !_counter.on;
    _details.hidden = !_stats.on;
    [self placeDetails];
    BOOL numbers = _counter.on || _stats.on;
    if (numbers && !_fpsTimer) {
        _framesTime = 0;
        [self updateFPS];
        __weak typeof(self) weak = self;
        _fpsTimer = [NSTimer scheduledTimerWithTimeInterval:.5 repeats:YES block:^(NSTimer *t) { [weak updateFPS]; }];
    } else if (!numbers) {
        [_fpsTimer invalidate]; _fpsTimer = nil;
    }
    if (_debug.on && !_timer) {
        __weak typeof(self) weak = self;
        _timer = [NSTimer scheduledTimerWithTimeInterval:.15 repeats:YES block:^(NSTimer *t) {
            [weak updateStatus];
        }];
    } else if (!_debug.on) {
        [_timer invalidate]; _timer = nil;
    }
}
- (void)modeChanged {
    [self changed];
    if (_mode.selectedSegmentIndex == Touched) [self preview:4];         // behind the sheet too, to see what it does
}
- (void)padsCounted { counted(); }
- (void)present {
    PadMode mode = _mode.selectedSegmentIndex;
    offered = offers(_profile);
    counted();
    _controls.hidden = !self.drawn;
    _controls.alpha = !_editing && (mode == Hidden || _asleep) ? 0 : 1;
    _deck.hidden = mode == Hidden && !_editing;
    _deck.alpha = _asleep && !_editing ? .02 : 1;            // gone to the eye. At 0 UIKit would give it no touches
    for (int i=0; i<Count; i++) {
        BOOL hidden = _places[_narrow][piece_of(i)].hidden;
        _keys[i].hidden = hidden;                            // in the editor too: Add brings it back
        _keys[i].alpha = _editing ? 1 : [self shows:_keys[i]];
    }
}
// How much of a control is seen. Each has its own opacity, so that a pressed button can stand out of a faint pad, and
// a stick that floats onto the D-pad or A, B, X and Y stays under them.
- (CGFloat)shows:(DaisyKey *)key {
    CGFloat opacity = _opacity.value;
    if (key.down && key.part > Right) return MAX(opacity,.5);
    BOOL stays = key.part >= Cross && key.part <= YKey;      // a thumb looking for the stick has to see these
    return _mode.selectedSegmentIndex == Touched && !stays && !key.down && !_previewing ? 0 : opacity;
}
// Shows controls that are only seen when pressed for a moment, so the player knows where they are.
- (void)preview:(double)seconds {
    int turn = ++_preview;
    _previewing = YES;
    [self present];
    __weak typeof(self) weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds*NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) me = weak;
        if (!me || me->_preview != turn) return;
        me->_previewing = NO;
        daisy_ease(me.faders,.4,0,^{ [me present]; },nil);
    });
}
- (NSArray<UIView *> *)faders {
    NSMutableArray *all = [NSMutableArray arrayWithObjects:_controls,_deck,_gear,_type,_quick,nil];
    for (int i=0; i<Count; i++) [all addObject:_keys[i]];
    return all;
}
// After a touch: what is up fades if it should, and a stick that floated goes home.
- (void)settle:(DaisyKey *)key {
    if (_editing) return;
    CGFloat shows = [self shows:key];
    if (key.down) { if (fabs(key.alpha-shows) > .001) { daisy_ease_stop(key); key.alpha = shows; } return; }
    BOOL fades = shows == 0;
    BOOL away = key.part <= Right && !CGPointEqualToPoint(key.center,key.home);
    BOOL changes = fabs(key.alpha-shows) > .001;
    if (!changes && !(away && !fades)) return;
    daisy_ease(@[key],changes ? .3 : .18,changes ? .08 : 0,^{
        if (changes) key.alpha = shows;
        if (away && !fades) key.center = key.home;
    },^{ if (fades && !key.down) key.center = key.home; });
}
- (void)dealloc { [_timer invalidate]; [_fpsTimer invalidate]; }

- (void)typing {
    _offered = NO;
    if (_keyboard.isFirstResponder) [_keyboard resignFirstResponder]; else [_keyboard becomeFirstResponder];
}
- (void)typingChanged {
    BOOL open = _keyboard.isFirstResponder;
    _type.tintColor = open ? accent() : UIColor.whiteColor;
    _type.accessibilityValue = open ? @"Open" : nil;
    if (!open) _offered = NO;
    [self cover:open || _open];
}
- (void)cover:(BOOL)on {
    if (covered == on) return;
    covered = on;
    [NSNotificationCenter.defaultCenter postNotificationName:@"DaisyCovered" object:nil];
}
// A text field of the program's took or lost the focus. After a tap the keyboard comes by itself, as in any app.
- (void)field:(NSNotification *)note {
    BOOL on = [note.object boolValue];
    if (on && !_open && !_keyboard.isFirstResponder) {
        if (CACurrentMediaTime()-_touchedTime < 1) _offered = [_keyboard becomeFirstResponder];
        else { [self wake]; _type.tintColor = accent(); }
    } else if (!on) {
        if (_offered) [_keyboard resignFirstResponder];
        else if (!_keyboard.isFirstResponder) _type.tintColor = UIColor.whiteColor;
    }
}
// The picture slides up when the keyboard would cover what was tapped last. It keeps its size, and so the game's resolution.
- (void)keyboardMoved:(NSNotification *)note {
    UIView *view = self.window.rootViewController.view;
    if (!view) return;
    CGRect to = [self convertRect:[note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue] fromCoordinateSpace:self.window.screen.coordinateSpace];
    CGFloat edge = _keyboard.isFirstResponder && CGRectGetMaxY(to) >= CGRectGetMaxY(self.bounds)-1 ? CGRectGetMinY(to) : CGRectGetMaxY(self.bounds);
    CGFloat up = daisy_slide(_touched.y,edge,self.bounds.size.height);
    CGRect bounds = view.bounds;
    if (bounds.origin.y == up) return;
    bounds.origin.y = up;
    [UIView animateWithDuration:[note.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue] animations:^{ view.bounds = bounds; }];
}

- (void)menu { [self settingsOver:self.window.rootViewController]; }
- (void)settingsKey { if (_open) [self closeSettings]; else if (!_editing) [self menu]; }     // Command and comma
- (void)settingsOver:(UIViewController *)root {
    [_keyboard resignFirstResponder];
    if (!root || root.presentedViewController) return;
    [self reset];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [self changed];
    _open = YES;
    [self cover:YES];
    _over = root;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[self settings]];
    if (daisy_launch_home && !self.hidden) {             // it is this game's menu in the library: the game waits meanwhile
        nav.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        nav.viewControllers.firstObject.view.backgroundColor = ink(0x15171c,1);   // a clear sheet over a bright game cannot be read
        _held = YES;
        daisy_hold(1);
    }
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    nav.preferredContentSize = daisy_mac_look() ? CGSizeMake(580,700) : CGSizeMake(480,560);
    UISheetPresentationController *sheet = nav.sheetPresentationController;
    sheet.detents = @[UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent];
    sheet.prefersGrabberVisible = YES;
    sheet.prefersEdgeAttachedInCompactHeight = YES;           // a phone held sideways: a sheet, not a full screen
    sheet.widthFollowsPreferredContentSizeWhenEdgeAttached = YES;
    nav.presentationController.delegate = self;
    // The pad sits in the window beside the game's view, so it could cover the sheet or take its touches.
    self.userInteractionEnabled = NO;
    void (^raise)(void) = ^{
        UIView *over = nav.presentationController.containerView;
        while (over && over.superview != self.superview) over = over.superview;
        [over.superview bringSubviewToFront:over];
    };
    [root presentViewController:nav animated:YES completion:raise];
    raise();
}
- (void)closeSettings { [self closeSettings:nil]; }
- (void)closeSettings:(dispatch_block_t)then {
    [_over dismissViewControllerAnimated:YES completion:^{
        if (then) self->_held = NO;                       // it stays held in the library
        [self settingsClosed];
        if (then) then();
    }];
}
- (void)presentationControllerDidDismiss:(UIPresentationController *)controller { [self settingsClosed]; }
- (void)settingsClosed {
    _open = NO;
    if (_held) { _held = NO; daisy_hold(0); }
    self.userInteractionEnabled = YES;
    if (_editing) return;
    [self cover:NO];
    [self wake];
    if (self.drawn && _mode.selectedSegmentIndex == Touched) [self preview:2.5];
}
- (void)sleepPad {
    if (_open || _editing) return;
    for (int i=0; i<Count; i++) if (_keys[i].down) return;
    if (_deck.held) { [self performSelector:@selector(sleepPad) withObject:nil afterDelay:2]; return; }
    BOOL quiet = self.any && _mode.selectedSegmentIndex >= Touched;         // nothing on the picture: the two buttons almost too
    _asleep = _mode.selectedSegmentIndex != Touched;
    if (_asleep) [self reset];
    _dim = YES;
    daisy_ease(self.faders,.32,0,^{
        [self present];
        self->_gear.alpha = self->_type.alpha = self->_quick.alpha = MIN(quiet ? .2 : .48,[self buttons]);
    },nil);
}
// The gear and the keyboard button are as faint as the pad, but never lost.
- (CGFloat)buttons { return self.any && _mode.selectedSegmentIndex != Hidden ? MAX(.2,_opacity.value) : 1; }
- (void)wake {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    if (_editing) return;
    _asleep = _dim = NO;
    _gear.alpha = _type.alpha = _quick.alpha = [self buttons];
    [self present];
    if (!self.any || _mode.selectedSegmentIndex != Always)
        [self performSelector:@selector(sleepPad) withObject:nil afterDelay:10];
}
- (void)padConnected {               // a real controller: the drawn one leaves the picture
    if (_pad && _mode.selectedSegmentIndex == Fades) dispatch_async(dispatch_get_main_queue(), ^{ [self sleepPad]; });
}
// How close to a control still counts. A, B, X and Y leave no hole in their middle: a third of a button from each of them,
// it was the stick's, which then lay above A instead of pressing it.
- (CGFloat)reach:(DaisyKey *)key {
    if (key.part >= AKey && key.part <= YKey) return MAX(12,key.bounds.size.width*.38);
    return key.part <= Cross ? 12 : 8;
}
// The nearest control a finger is on, or close to: a thumb is not precise. A finger on a button means the button, whatever
// stick lies there. One close to it does too if the stick only floated there, also while that one is on its way home.
- (DaisyKey *)keyAt:(CGPoint)point {
    DaisyKey *best = nil;
    CGFloat least = 0;
    for (int i=0; i<Count; i++) {
        DaisyKey *key = _keys[i];       // a stick on its way home is there already
        CGPoint off = key.part <= Right && !key.down ? CGPointMake(key.center.x-key.home.x,key.center.y-key.home.y) : CGPointZero;
        CGFloat gap = [key gap:CGPointMake(point.x+off.x,point.y+off.y)];
        if (_keys[i].hidden || gap > [self reach:_keys[i]]) continue;
        BOOL over = i > Right && best && best.part <= Right && (gap <= 0 || !CGPointEqualToPoint(best.center,best.home));
        if (best && gap >= least && !over) continue;
        best = _keys[i]; least = gap;
    }
    return best;
}
// The stick that floats on this side of the screen. The middle and the top stay with the game.
- (DaisyKey *)stickAt:(CGPoint)point event:(UIEvent *)event {
    if (event.buttonMask) return nil;    // a mouse
    CGFloat middle = CGRectGetMidX(_safe), reach = _safe.size.width*.44;
    BOOL left = point.x < middle;
    if (point.y < _zoneTop || (left ? point.x > CGRectGetMinX(_safe)+reach : point.x < CGRectGetMaxX(_safe)-reach)) return nil;
    DaisyKey *best = nil;
    for (int i=Left; i<=Right; i++) {
        DaisyKey *key = _keys[i];
        if (!key.floats || key.hidden || (key.home.x < middle) != left) continue;
        if (!best || hypot(point.x-key.home.x,point.y-key.home.y) < hypot(point.x-best.home.x,point.y-best.home.y)) best = key;
    }
    return best.held && !(event && [best fresh:event.timestamp]) ? nil : best;     // a later finger there is the game's
}
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *target = [super hitTest:point withEvent:event];
    if (_editing) {                  // the panel lies under the controls, which are dragged over it, but its buttons come first
        if (!_shade || _shade.hidden) return nil;
        UIView *tool = [_editor hitTest:[self convertPoint:point toView:_editor] withEvent:event];
        if (tool) return tool;
        CGFloat gap;
        [self pieceAt:point gap:&gap];
        return [_deck gapAt:point] > gap ? self : [_deck hitTest:[self convertPoint:point toView:_deck] withEvent:event] ?: self;
    }
    if (!self.userInteractionEnabled || self.hidden) return nil;
    BOOL ours = target == self || [target isDescendantOfView:_controls];
    // A key takes a finger that lands beside it, but not one that is on a button of the gamepad or nearer to it.
    if ([target isDescendantOfView:_deck] && !_asleep && self.drawn && _mode.selectedSegmentIndex != Hidden) {
        CGFloat gap = [_deck gapAt:point];
        DaisyKey *key = gap > 0 ? [self keyAt:point] : nil;
        if (key && [key gap:point] < gap) ours = YES;
    }
    if (!ours && [target isDescendantOfView:_deck] && event.type == UIEventTypeTouches) dispatch_async(dispatch_get_main_queue(), ^{ if (!self->_open) [self wake]; });
    if (target && !ours) return target;
    if (self.drawn && _mode.selectedSegmentIndex != Hidden && !_keyboard.isFirstResponder) {
        DaisyKey *key = _asleep ? nil : [self keyAt:point];
        if (!key && (key = [self stickAt:point event:event]) && _asleep && _deck.mode != 1) {
            DaisyKey *button = [self keyAt:point];      // faded, but the thumb knows where it is. Where the game shows a pointer, a menu may be there
            if (button.part > Right) key = button;
        }
        if (key) {
            if (key.part <= Right) [self touched:point event:event];
            return key;
        }
    }
    [self touched:point event:event];
    if (self.drawn && event.type == UIEventTypeTouches && !event.buttonMask) {
        double time = event.timestamp;       // once the game and the sticks have their fingers
        dispatch_async(dispatch_get_main_queue(), ^{ for (int i=Left; i<=Right; i++) [self->_keys[i] join:time]; });
    }
    // The gaps belong to the guest canvas, even on the first tap after a fade.
    // Defer revealing buttons until UIKit has assigned this touch to the canvas.
    if ((_asleep || _dim) && event.type == UIEventTypeTouches) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if ((self->_asleep || self->_dim) && !self->_open) [self wake];
        });
    }
    return nil;
}
- (void)touched:(CGPoint)point event:(UIEvent *)event {
    if (event.type != UIEventTypeTouches) return;
    _touched = CGPointMake(point.x,point.y+self.window.rootViewController.view.bounds.origin.y);
    _touchedTime = CACurrentMediaTime();
}

// ---- The layout editor: the game waits behind a shade, and every control can be dragged, resized or hidden.
- (void)askToEdit {
    if (!self.shared) { [self editLayout]; return; }
    __weak typeof(self) weak = self;
    BOOL global = [_profile.ident isEqual:DaisyGlobal];
    NSString *others = self.others;
    daisy_ask(_list, [NSString stringWithFormat:@"Edit %@?", _profile.name], [NSString stringWithFormat:@"This also changes the controls of %@.", others], @[
        [DaisyAnswer named:@"Only for This Game" kind:AnswerPlain does:^{ typeof(self) me = weak; if (me) { me->_alone = YES; [me editLayout]; } }],
        [DaisyAnswer named:global ? @"Change Global" : @"Change All of Them" kind:AnswerPlain does:^{ [weak editLayout]; }],
        [DaisyAnswer named:@"Cancel" kind:AnswerCancel does:nil]]);
}
- (void)editLayout {
    _editing = YES;                  // before the sheet is gone, so that the game stays covered
    [_over dismissViewControllerAnimated:YES completion:^{ [self settingsClosed]; [self startEditing]; }];
}
- (UIButton *)editorButton:(NSString *)title action:(SEL)action strong:(BOOL)strong {
    UIButtonConfiguration *look = strong ? UIButtonConfiguration.filledButtonConfiguration : UIButtonConfiguration.grayButtonConfiguration;
    look.title = title;
    look.buttonSize = UIButtonConfigurationSizeSmall;
    look.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    if (strong) { look.baseBackgroundColor = accent(); look.baseForegroundColor = ink(0x071018,1); }
    else look.baseForegroundColor = UIColor.whiteColor;
    UIButton *button = [UIButton buttonWithConfiguration:look primaryAction:nil];
    button.preferredBehavioralStyle = UIBehavioralStylePad;      // the Mac would draw its own grey button
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}
- (void)buildEditor {
    _shade = [UIView new];
    _shade.backgroundColor = ink(0x05090f,.62);
    _shade.userInteractionEnabled = NO;
    [self insertSubview:_shade atIndex:0];
    _editor = daisy_glass_card(28);                          // only while the layout is edited: glass over a game that runs costs it frames
    _editor.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [self insertSubview:_editor aboveSubview:_shade];
    _editorName = [UILabel new];
    _editorName.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    _editorName.textColor = UIColor.whiteColor;
    _editorName.textAlignment = NSTextAlignmentCenter;
    _editorName.adjustsFontSizeToFitWidth = YES;
    _editorSize = [UISlider new];
    _editorSize.preferredBehavioralStyle = UIBehavioralStylePad;        // with the look of a Mac, UIKit throws for the colour below
    _editorSize.minimumValue = smallest; _editorSize.maximumValue = largest;
    _editorSize.minimumTrackTintColor = accent();
    _editorSize.accessibilityLabel = @"Size";
    _editorSize.minimumValueImage = [symbol(@"minus.magnifyingglass",13) imageWithTintColor:UIColor.whiteColor renderingMode:UIImageRenderingModeAlwaysOriginal];
    _editorSize.maximumValueImage = [symbol(@"plus.magnifyingglass",13) imageWithTintColor:UIColor.whiteColor renderingMode:UIImageRenderingModeAlwaysOriginal];
    [_editorSize addTarget:self action:@selector(resized) forControlEvents:UIControlEventValueChanged];
    _editorHide = [self editorButton:@"Remove" action:@selector(hidePiece) strong:NO];
    UIStackView *tools = [[UIStackView alloc] initWithArrangedSubviews:@[_editorSize,_editorHide]];
    tools.spacing = 12;
    [_editorHide.widthAnchor constraintEqualToConstant:88].active = YES;
    UIStackView *ends = [[UIStackView alloc] initWithArrangedSubviews:@[[self editorButton:@"Cancel" action:@selector(cancelEditing) strong:NO],
        [self editorButton:@"Reset" action:@selector(resetLayout) strong:NO], [self editorButton:@"Done" action:@selector(finishEditing) strong:YES]]];
    ends.spacing = 8;
    ends.distribution = UIStackViewDistributionFillEqually;
    UIButton *more = [self editorButton:@"Add Buttons or Keys" action:@selector(addToDeck) strong:NO];
    UIButtonConfiguration *plus = more.configuration;
    plus.image = symbol(@"plus",12); plus.imagePadding = 6;
    more.configuration = plus;
    UIStackView *rows = [[UIStackView alloc] initWithArrangedSubviews:@[_editorName,tools,more,ends]];
    rows.axis = UILayoutConstraintAxisVertical;
    rows.spacing = 8;
    for (UIView *row in rows.arrangedSubviews) [row.heightAnchor constraintEqualToConstant:row == _editorName ? 20 : 34].active = YES;
    _editorRows = rows;
    _editorTools = tools;
    [_editor.contentView addSubview:rows];
    _outline = [CAShapeLayer layer];
    _outline.fillColor = nil;
    _outline.strokeColor = accent().CGColor;
    _outline.lineWidth = 2;
    _outline.lineDashPattern = @[@6,@4];
    [_controls.layer addSublayer:_outline];
}
- (void)startEditing {
    [_keyboard resignFirstResponder];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    _editing = YES;
    _asleep = NO;
    [self reset];
    [self cover:YES];
    if (!_editor) [self buildEditor];
    _deck.editing = YES;
    _shade.hidden = _editor.hidden = NO;
    _gear.alpha = _type.alpha = _quick.alpha = .4;  // they stay where they are, and on top of a control put there
    [self placeEditor];
    [self choose:-1];
    [self present];
}
- (void)placeEditor {
    _shade.frame = self.bounds;
    CGFloat own = _deckTools ? _deckTools.frame.size.height : 62, high = 10+own+8+34+8+34+12;
    _editorRows.frame = _deckTools ? CGRectMake(14,10+own+8,272,76) : CGRectMake(14,10,272,own+84);
    // Above or below, wherever it covers less of the controls: what is behind it can't be dragged.
    CGRect best = CGRectZero;
    CGFloat least = CGFLOAT_MAX;
    for (int n=0; n<3; n++) {
        CGFloat y = n == 0 ? CGRectGetMinY(_safe)+(_narrow ? 128 : 62) : n == 1 ? CGRectGetMaxY(_safe)-high-8 : CGRectGetMidY(_safe)-high/2;
        CGRect panel = CGRectMake(CGRectGetMidX(_safe)-150,y,300,high);
        CGFloat covered = 0;
        for (int i=0; i<Pieces && self.drawn; i++) if (!_places[_narrow][i].hidden) {
            CGRect r = CGRectIntersection(panel,[self frameOf:i]);
            if (!CGRectIsNull(r)) covered += r.size.width*r.size.height;
        }
        for (UIView *v in _deck.subviews) {
            CGRect r = v.hidden || v.bounds.size.width >= _safe.size.width ? CGRectNull : CGRectIntersection(panel,v.frame);
            if (!CGRectIsNull(r)) covered += r.size.width*r.size.height;
        }
        if (covered < least) { best = panel; least = covered; }
    }
    _editor.frame = _deck.avoid = best;
}
// One of the deck's controls was picked, or none is any more: its own rows take the place of these.
- (void)deckChose {
    UIView *tools = _editing ? _deck.tools : nil;
    if (tools) [self choose:-1];
    if (tools == _deckTools) { if (tools) [self placeEditor]; return; }
    if (_deckTools.superview == _editor.contentView) [_deckTools removeFromSuperview];
    _deckTools = tools;
    _editorName.hidden = _editorTools.hidden = tools != nil;
    if (tools) {
        tools.frame = CGRectMake(14,10,tools.frame.size.width,tools.frame.size.height);
        [_editor.contentView addSubview:tools];
    }
    [self placeEditor];
}
- (void)addToDeck {
    UIViewController *root = self.window.rootViewController;
    if (!root || root.presentedViewController) return;
    [self choose:-1];
    [_deck unchoose];
    _deck.pieces = _pad ? [NSArray arrayWithObjects:pieces count:Pieces] : nil;       // a game that never asked for a controller has no use for them
    [_deck addFrom:root];
    UIView *over = root.presentedViewController.presentationController.containerView;       // the pad lies beside the game's view, so it could cover the list
    while (over && over.superview != self.superview) over = over.superview;
    [over.superview bringSubviewToFront:over];
}
// Where the gamepad is in the editor. What is added goes beside it.
- (NSArray<NSValue *> *)taken {
    NSMutableArray *all = [NSMutableArray array];
    for (int i=0; i<Pieces && self.drawn; i++) if (i+1 != _loose && !_places[_narrow][i].hidden) [all addObject:[NSValue valueWithCGRect:[self frameOf:i]]];
    for (UIView *v in @[_gear,_type,_quick]) if (!v.hidden) [all addObject:[NSValue valueWithCGRect:v.frame]];
    return all;
}
// From the list: a piece of the gamepad comes or goes. The first one into a profile of keys comes alone.
- (void)flipPiece:(int)piece {
    if (!_editing || !_pad) return;
    BOOL was = self.drawn, there = was && !_places[_narrow][piece].hidden;
    if (there) { [self takeOff:piece]; return; }
    if (!was) {
        for (int n=0; n<2; n++) for (int i=0; i<Pieces; i++) _places[n][i].hidden = YES;
        _gamepad.on = YES;
        _safe = CGRectNull; [self setNeedsLayout]; [self layoutIfNeeded];             // the buttons at the top make room for View and Menu
    }
    CGRect at = [self frameOf:piece];
    CGPoint to = CGPointMake(CGRectGetMidX(at),CGRectGetMidY(at));
    if (![self clear:at]) to = [_deck roomFor:at.size near:to];
    for (int n=0; n<2; n++) _places[n][piece].hidden = NO;
    [self put:piece at:to];
    [self place:piece];
    [self present];
    [self choose:piece];
}
- (void)choose:(int)piece {
    _chosen = piece;
    if (piece >= 0) [_deck unchoose];
    BOOL any = piece >= 0;
    Place p = any ? _places[_narrow][piece] : (Place){0};
    _editorName.text = any ? pieces[piece] : [_alone ? @"This game" : _profile.name stringByAppendingString:@": drag to move, tap to change"];
    _editorSize.enabled = _editorHide.enabled = any;
    _editorSize.value = p.size ?: 1;
    [self outline];
}
- (CGRect)frameOf:(int)piece {
    CGRect all = CGRectNull;
    for (int i=0; i<Count; i++) if (piece_of(i) == piece) all = CGRectUnion(all,box(_keys[i].center.x,_keys[i].center.y,_keys[i].bounds.size.width,_keys[i].bounds.size.height));
    return all;
}
- (void)outline {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _outline.hidden = _chosen < 0 || !_editing;
    if (_chosen >= 0) _outline.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset([self frameOf:_chosen],-5,-5) cornerRadius:16].CGPath;
    [CATransaction commit];
}
- (void)resized {
    if (_chosen < 0) return;
    CGFloat size = _editorSize.value;
    if (fabs(size-1) < .04) size = 1;
    Place *p = &_places[_narrow][_chosen];
    if (size == 1 && p->size && p->size != 1) tap(.4);
    p->size = size;
    [self place:_chosen];
}
- (void)hidePiece {
    if (_chosen < 0) return;
    [self takeOff:_chosen];
}
// A gamepad alone has a layout for each way to hold the screen. Keys come and go in both, so beside them its pieces do too.
- (void)takeOff:(int)piece {
    _places[_narrow][piece].hidden = YES;
    if (!_deck.empty) _places[!_narrow][piece].hidden = YES;
    [self choose:-1];
    [self present];
}
- (void)resetLayout {
    memset(_places[_narrow],0,sizeof _places[_narrow]);
    [_deck unchoose];
    DaisyProfile *base = [daisy_controls() profile:_profile.base];
    _deck.layout = base.deck;        // the trackpad and keys that the profile began with, and the gamepad if it had one
    if (base && _gamepad.on != base.pad) { _gamepad.on = base.pad; _safe = CGRectNull; [self setNeedsLayout]; }
    [UIView animateWithDuration:.2 animations:^{ for (int i=0; i<Pieces; i++) [self place:i]; }];
    [self choose:-1];
    [self present];
}
- (void)cancelEditing { [_deck unchoose]; _gamepad.on = _profile.pad; [self readLayout]; _deck.layout = _profile.deck; [self endEditing]; }
- (void)finishEditing {
    [_deck unchoose];
    DaisyProfile *p = [_profile copy];
    BOOL any = NO;
    for (int n=0; n<2; n++) for (int i=0; i<Pieces; i++) any |= !_places[n][i].hidden;
    if (!any) for (int n=0; n<2; n++) for (int i=0; i<Pieces; i++) _places[n][i].hidden = NO;
    p.pad = _gamepad.on = _gamepad.on && any;               // the last piece was taken off: the switch brings them all back
    p.layout = [self layoutNow];
    p.deck = _deck.empty ? nil : _deck.layout;
    if (![p same:_profile]) [self keep:p];
    [self endEditing];
}
- (void)endEditing {
    _editing = _deck.editing = _alone = NO;
    [self deckChose];
    _chosen = -1;
    for (int i=0; i<Pieces; i++) [self place:i];
    [self outline];
    _safe = CGRectNull; [self setNeedsLayout]; [self layoutIfNeeded];     // the gamepad may have come or gone
    _shade.hidden = _editor.hidden = YES;
    [self cover:NO];
    [self wake];
    if (self.drawn && _mode.selectedSegmentIndex == Touched) [self preview:2.5];
}
- (int)pieceAt:(CGPoint)at gap:(CGFloat *)far {
    int best = -1;
    CGFloat least = 16;
    for (int i=0; i<Pieces && self.drawn; i++) if (!_places[_narrow][i].hidden) {
        CGRect r = [self frameOf:i];
        CGFloat gap = hypot(MAX(0,fabs(at.x-CGRectGetMidX(r))-r.size.width/2),MAX(0,fabs(at.y-CGRectGetMidY(r))-r.size.height/2));
        if (gap < least) { best = i; least = gap; }
    }
    *far = best < 0 ? CGFLOAT_MAX : least;
    return best;
}
- (void)grab:(CGPoint)at {
    CGFloat gap;
    int best = [self pieceAt:at gap:&gap];
    [_deck unchoose];
    [self choose:best];
    if (best < 0) return;
    CGRect r = [self frameOf:best];
    _grab = CGPointMake(CGRectGetMidX(r)-at.x,CGRectGetMidY(r)-at.y);
    tap(.5);
}
- (void)drag:(CGPoint)at {
    if (_chosen < 0 || _safe.size.width <= 0 || _safe.size.height <= 0) return;
    CGPoint to = CGPointMake(at.x+_grab.x,at.y+_grab.y), usual = _usual[_chosen];
    Place *p = &_places[_narrow][_chosen];
    BOOL home = hypot(to.x-usual.x,to.y-usual.y) < 10;           // it snaps back to its own place
    if (home && p->moved) tap(.6);
    p->moved = !home;
    p->x = (to.x-_safe.origin.x)/_safe.size.width;
    p->y = (to.y-_safe.origin.y)/_safe.size.height;
    [self place:_chosen];
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_editing) [self grab:[touches.anyObject locationInView:self]]; else [super touchesBegan:touches withEvent:event];
}
- (void)dropped { [UIView animateWithDuration:.2 animations:^{ [self placeEditor]; }]; }
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_editing) [self dropped]; else [super touchesEnded:touches withEvent:event];
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_editing) [self dropped]; else [super touchesCancelled:touches withEvent:event];
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_editing) [self drag:[touches.anyObject locationInView:self]]; else [super touchesMoved:touches withEvent:event];
}
- (void)cancel:(DaisyKey *)key {
    os_unfair_lock_lock(&padLock);
    touch_reset(&state);
    os_unfair_lock_unlock(&padLock);
    [self input:key];
}
- (void)input:(DaisyKey *)key {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    xpad p = {0};
    BOOL held = NO;
    for (int i=0; i<Count; i++) {
        held |= _keys[i].down;
        p.b |= _keys[i].bits;
    }
    p.lt = _keys[LT].down ? 255 : 0;
    p.rt = _keys[RT].down ? 255 : 0;
    int16_t x,y;
    touch_stick(_keys[Left].offset.x,_keys[Left].offset.y,&x,&y);
    p.lx=x; p.ly=y;
    touch_stick(_keys[Right].offset.x,_keys[Right].offset.y,&x,&y);
    p.rx=x; p.ry=y;
    if (_menuEscape) {
        BOOL down = (p.b & 16) != 0;
        if (down && !_menuDown) [_keyboard press:0x1b];
        _menuDown = down;
        p.b &= ~16;
    }
    if (_touchKeys) [self sendKeys:p];
#ifdef DAISY_LIBRARY_HOST
    else if (daisy_mac) daisy_mac->pad((TransplantPad){p.b,p.lt,p.rt,p.lx,p.ly,p.rx,p.ry});
#endif
    else {
        os_unfair_lock_lock(&padLock);
        touch_publish(&state,p,CACurrentMediaTime());
        os_unfair_lock_unlock(&padLock);
    }
    if (touch_bits(p) || p.lx || p.ly || p.rx || p.ry) played = CACurrentMediaTime();
    if (!held || _asleep) [self wake];
    for (int i=0; i<Count; i++) [self settle:_keys[i]];
}
@end

/* What a game needs a new build for, told over its picture (w64/d3d12_own.h). */
void daisy_needs_build(const char *title, const char *text) {
    NSString *t = @(title), *m = @(text);
    dispatch_async(dispatch_get_main_queue(), ^{
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState != UISceneActivationStateForegroundActive) continue;
            UIViewController *over = ((UIWindowScene *)scene).keyWindow.rootViewController;
            if (over && !over.presentedViewController) { daisy_tell(over,t,m); return; }
        }
    });
}


static __weak DaisyTouchPad *installed;
void daisy_touch_install(UIWindow *window) {
    [installed reset];
    [installed removeFromSuperview];                // another game was chosen before (ios/Library.m)
    DaisyTouchPad *pad = [[DaisyTouchPad alloc] initWithFrame:window.bounds];
    static UIViewController *owner;                 // iOS opens no menu from a view that has none (Quick Switch, and a trackpad's options)
    owner = [UIViewController new];
    owner.view = pad;
    [window addSubview:pad];
    installed = pad;
    [pad applyLines];
    daisy_metal_hud([NSUserDefaults.standardUserDefaults boolForKey:DaisyMetalHUDKey]);         // also read before this, for a Mac (PerfMonitor.m)
}
void daisy_touch_settings(UIViewController *over) { [installed settingsOver:over]; }
NSSet<UIPress *> *daisy_touch_command(NSSet<UIPress *> *presses) {
    const UIKeyModifierFlags others = UIKeyModifierControl | UIKeyModifierAlternate | UIKeyModifierShift;
    for (UIPress *press in presses) {
        if (!installed || !press.key || (press.key.modifierFlags & (UIKeyModifierCommand | others)) != UIKeyModifierCommand) continue;
        DaisyKeyboard *keys = [installed valueForKey:@"_keyboard"];
        switch (press.key.keyCode) {
        case UIKeyboardHIDUsageKeyboardV: [keys paste:nil]; break;
        case UIKeyboardHIDUsageKeyboardA: [keys control:'A']; break;
        case UIKeyboardHIDUsageKeyboardC: [keys control:'C']; break;
        case UIKeyboardHIDUsageKeyboardX: [keys control:'X']; break;
        case UIKeyboardHIDUsageKeyboardZ: [keys control:'Z']; break;
        default: continue;
        }
        NSMutableSet *left = [presses mutableCopy]; [left removeObject:press]; return left;
    }
    return presses;
}
