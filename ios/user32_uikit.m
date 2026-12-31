/* user32 + UIKit / CAMetalLayer / touch / pointer / keyboard host for DAISY iOS / iPadOS. */
#include "../runtime/refresh.h"
#include "../runtime/modes.h"
#import "daisy_ios.h"
#import <CoreFoundation/CoreFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <QuartzCore/CAMetalLayer.h>
#include "input.h"
#include "desktop.h"
#include "MacWindow.h"
#include "../w64/pointer_state.h"
#include "../runtime/key_repeat.h"
#define FILE_PANEL DaisyFilePanel
#import "../runtime/file_panel.h"
#import "PerfMonitor.h"
#include <math.h>
#include <pthread.h>
#include <stdlib.h>

/* ---- shared DirectInput / Win32 input state (runtime/input.h) ---- */
uint8_t pe2_dik[256], pe2_vk[256], pe2_mouse_btn[8], pe2_mouse_press[8];
int32_t pe2_mouse_dx, pe2_mouse_dy, pe2_mouse_dz;
int     pe2_mouse_captured;

typedef struct { uint8_t scan, down; uint32_t time, seq; } DikEvent;
static DikEvent g_kb[256];
static uint32_t g_kh, g_kt, g_kseq;
static pthread_mutex_t g_input_lock = PTHREAD_MUTEX_INITIALIZER;

static uint32_t nowMs(void) { return (uint32_t)(NSProcessInfo.processInfo.systemUptime * 1000.0); }

void pe2_dik_event(uint8_t scan, int down) {
    pthread_mutex_lock(&g_input_lock);
    if ((g_kt + 1) % 256 == g_kh) g_kh = (g_kh + 1) % 256;
    g_kb[g_kt] = (DikEvent){scan, (uint8_t)(down ? 1 : 0), nowMs(), g_kseq++};
    g_kt = (g_kt + 1) % 256;
    pthread_mutex_unlock(&g_input_lock);
}
int pe2_dik_pop(uint8_t *scan, int *down, uint32_t *time, uint32_t *seq) {
    pthread_mutex_lock(&g_input_lock);
    if (g_kh == g_kt) { pthread_mutex_unlock(&g_input_lock); return 0; }
    DikEvent e = g_kb[g_kh];
    g_kh = (g_kh + 1) % 256;
    pthread_mutex_unlock(&g_input_lock);
    *scan = e.scan; *down = e.down; *time = e.time; *seq = e.seq;
    return 1;
}
void pe2_pump_events(void) { /* UIKit pumps events on the main runloop; guest runs on its own thread. */ }
static void requestMouseMode(void);
/* DirectInput's exclusive mouse. Windows hides the pointer and holds it still, and the program moves a cursor of its own. */
void pe2_set_mouse_capture(int on) {
    if (!on == !pe2_mouse_captured) return;
    pe2_mouse_captured = on ? 1 : 0;
    requestMouseMode();
}

/* ---- Win32 constants & tables ---- */
enum {
    WM_CREATE = 1, WM_DESTROY = 2, WM_SIZE = 5, WM_ACTIVATE = 6, WM_SETFOCUS = 7,
    WM_PAINT = 15, WM_CLOSE = 16, WM_QUIT = 18, WM_SHOWWINDOW = 24, WM_ACTIVATEAPP = 28,
    WM_SETFONT = 48, WM_NCCREATE = 129, WM_NCDESTROY = 130,
    WM_KEYDOWN = 256, WM_KEYUP = 257, WM_CHAR = 258, WM_COMMAND = 273, WM_TIMER = 275,
    WM_MOUSEMOVE = 0x200, WM_LBUTTONDOWN = 0x201, WM_LBUTTONUP = 0x202,
    WM_RBUTTONDOWN = 0x204, WM_RBUTTONUP = 0x205,
    WM_MBUTTONDOWN = 0x207, WM_MBUTTONUP = 0x208, WM_MOUSEWHEEL = 0x20a
};
enum { windowBase = 0x10010, fontBase = 0x20000, desktopHwnd = 0x10000 };
static const uint32_t childStyle = 0x40000000u, visibleStyle = 0x10000000u;

typedef struct {
    NSString *name;
    uint32_t proc, instance, style, cursor;
} WindowClass;

typedef struct {
    uint32_t handle, proc, instance, style, exstyle, userdata, parent, font;
    int32_t x, y, width, height;
    bool visible, destroying;
} GuestWindow;

typedef struct {
    uint32_t window, message, wparam, lparam, time;
    int32_t x, y;
} GuestMessage;

static WindowClass g_classes[64];
static unsigned g_class_count;
static GuestWindow g_windows[64];
static UIFont *g_fonts[2048];
static NSUInteger g_font_count;
static uint32_t g_screen_w = 1024, g_screen_h = 768;
static uint32_t g_display_w = 1024, g_display_h = 768;
static uint32_t g_active_hwnd;

static int32_t g_cursor_x, g_cursor_y;
static bool g_lbtn_down, g_lbtn_pressed, g_rbtn_down, g_rbtn_pressed, g_mbtn_down;
static int32_t g_cursor_show_count;
static uint8_t g_button_by[5], g_key_by[256];        // held_by; keys by their scan code. Main thread.
static int g_by = ByHand;
static PointerSeen g_seen;            /* what the game's cursor calls ask for; under g_qlock */

static GuestMessage g_queue[512];
static size_t g_qcount;
static pthread_mutex_t g_qlock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_qready = PTHREAD_COND_INITIALIZER;

static UIView *g_root_view;
static NSMutableDictionary<NSNumber *, UIView *> *g_views;
static NSMutableDictionary<NSNumber *, UILabel *> *g_paint_labels;
static CADisplayLink *g_display_link;

static void postMessage(GuestMessage msg);
static uint32_t mapKey(uint32_t code, uint32_t type);
static void updatePointer(uint32_t handle, CGPoint point, uint32_t msg);
static void turnPointer(uint32_t handle, double dx, double dy);
static void movePointer(uint32_t handle, double dx, double dy, bool inside);
static void turnWheel(uint32_t handle, int notches);
static uint32_t heldButtons(void);
uint32_t pe2_wait_handles(uint32_t n, const uint32_t *handles, int all, uint32_t ms);   /* k32_core.c */
int pe2_child_wait(uint32_t n, const uint32_t *handles, uint32_t ms);   /* process.inc */
extern volatile int pe2_over;   /* tstate.h */
#include "RawMouse32.inc"
#include "CatalystMouse.inc"
static bool pointerLocked(void) {
    pthread_mutex_lock(&g_qlock);
    g_seen.hidden = cursorHidden(g_cursor_show_count);
    bool locked = pointer_mode(&g_seen) == PointerLocked;
    pthread_mutex_unlock(&g_qlock);
    return locked;
}

/* ---- UIKit views: CAMetalLayer-backed canvas supports GDI, DirectDraw, and D3D9 ---- */
@interface DaisyGuestCanvas : UIView <UIPointerInteractionDelegate>
@property(nonatomic) uint32_t guestHandle;
- (int)tapAt:(CGPoint)point right:(int)right;
- (int)second:(int)on;
@end

/* DaisyTapPointer: how much mouse movement takes the game's own pointer one pixel further, 0 when a tap leaves it alone.
   Not while someone steers with a stick, where that movement would turn the view. */
extern double pe2_steered;      /* runtime/xinput.m */
static double tapScale(void) {
    static double scale;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ scale = [[NSBundle.mainBundle objectForInfoDictionaryKey:@"DaisyTapPointer"] doubleValue]; });
    return scale;
}
static BOOL tapPlaces(void) { return tapScale() > 0 && (!pe2_steered || CACurrentMediaTime() - pe2_steered > 2); }

static __weak DaisyGuestCanvas *g_touched;      // the last one with a finger on it

@implementation DaisyGuestCanvas {
    FingerMouse _finger; BOOL _rightDown, _indirectDown, _middleDown;
    UITouch *_first;          // the finger that is the mouse
    BOOL _ticking, _havePoint, _hovers, _follows;
    CGPoint _lastPoint;
}
+ (Class)layerClass { return CAMetalLayer.class; }

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.multipleTouchEnabled = YES;
        self.backgroundColor = UIColor.blackColor;
        UIHoverGestureRecognizer *hover = [[UIHoverGestureRecognizer alloc] initWithTarget:self action:@selector(handleHover:)];
        [self addGestureRecognizer:hover];
        [self addInteraction:[[UIPointerInteraction alloc] initWithDelegate:self]];
#if !TARGET_OS_MACCATALYST
        UIPanGestureRecognizer *wheel = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleWheel:)];
        wheel.allowedScrollTypesMask = UIScrollTypeMaskAll;
        wheel.allowedTouchTypes = @[];              // scrolling only, never a finger
        [self addGestureRecognizer:wheel];
#endif
    }
    return self;
}

- (UIPointerStyle *)pointerInteraction:(UIPointerInteraction *)interaction styleForRegion:(UIPointerRegion *)region {
    return (mouseLock || mouseHidden) && self.guestHandle==pointerWindow ? UIPointerStyle.hiddenPointerStyle : nil;
}
- (void)physicalMove:(CGPoint)p {
    if (mouseIsLocked() || mouseHeld || mouseFreed) { _havePoint=NO; return; }
    CGPoint last=_lastPoint;
    BOOL have=_havePoint;
    _lastPoint=p; _havePoint=YES;
    if (relativeMouse()) {
        if (!have || !mouseActive) return;
        if (!mouseLock) { turnPointer(self.guestHandle,p.x-last.x,p.y-last.y); return; }
        // A windowed scene may deny lock yet deliver both hover and GCMouse.
        // Prefer the hardware deltas, using hover only when that stream is idle.
        CFTimeInterval now=CACurrentMediaTime();
        if (now-lastGameMotion<0.04) return;
        unsigned generation=mouseGeneration;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,16000000),dispatch_get_main_queue(),^{
            if (generation==mouseGeneration && !mouseIsLocked() && lastGameMotion<now)
                turnPointer(self.guestHandle,p.x-last.x,p.y-last.y);
        });
    } else updatePointer(self.guestHandle,p,WM_MOUSEMOVE);
}
#if !TARGET_OS_MACCATALYST
- (void)handleWheel:(UIPanGestureRecognizer *)rec {   // while the pointer is locked the wheel comes from GCMouse
    if (mouseIsLocked()) return;
    CGFloat y = [rec translationInView:self].y;
    [rec setTranslation:CGPointZero inView:self];
    scrolled(y, rec.state == UIGestureRecognizerStateBegan, rec.state == UIGestureRecognizerStateEnded);
}
#endif
- (void)handleHover:(UIHoverGestureRecognizer *)rec {
    if (rec.state==UIGestureRecognizerStateBegan) _havePoint=NO;
    _hovers=rec.state==UIGestureRecognizerStateBegan || rec.state==UIGestureRecognizerStateChanged;
    if (_hovers) [self physicalMove:[rec locationInView:self]];
    else {
        _havePoint=NO;
#if TARGET_OS_MACCATALYST
        [self followOut];
#endif
    }
}
#if TARGET_OS_MACCATALYST
/* The pointer went out of the window. Windows goes on telling a program where it is. The last place in the window would be at
   its edge, and a game that scrolls there would never stop. The same as onLeft in w64/user32.m. */
- (void)followOut {
    if (_follows || _hovers || !self.window) return;
    CGPoint at,in;
    if (self.guestHandle==pointerWindow && !mouseHeld && !mouseIsLocked() && !mouseFreed && !relativeMouse() && !heldButtons()
#ifdef DAISY_TOUCH_CONTROLLER
        && !daisy_covered()
#endif
        && mac_over(self,&at)) {
        CGPoint out=mac_beyond(self.bounds.size,at,&in);
        int32_t x=(int32_t)floor(at.x)+(out.x>0), y=(int32_t)floor(at.y)+(out.y>0);
        pthread_mutex_lock(&g_qlock);
        pe2_mouse_dx+=x-g_cursor_x; pe2_mouse_dy+=y-g_cursor_y;
        g_cursor_x=x; g_cursor_y=y;
        pthread_mutex_unlock(&g_qlock);
    }
    _follows=YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,50*NSEC_PER_MSEC),dispatch_get_main_queue(),^{ self->_follows=NO; [self followOut]; });
}
#endif

/* w64/pointer_state.h decides what fingers do, this carries it out. */
- (void)act {
    for (int i = 0; i < _finger.n; i++) {
        FingerStep a = _finger.out[i];
        CGPoint p = CGPointMake(a.x, a.y);
        if (a.what == FingerTurn) { turnPointer(self.guestHandle, a.x, a.y); continue; }
        if (a.what == FingerHome) { turnPointer(self.guestHandle, -30000, -30000); continue; }
        if (a.what == FingerReach) {
            turnPointer(self.guestHandle, a.x * tapScale(), a.y * tapScale());
            pthread_mutex_lock(&g_qlock);
            g_cursor_x = (int32_t)a.x; g_cursor_y = (int32_t)a.y;      // the click's message says the same place
            pthread_mutex_unlock(&g_qlock);
            continue;
        }
        if ((a.what == FingerDown || a.what == FingerUp) && _finger.relative) p = CGPointMake(g_cursor_x, g_cursor_y);
        updatePointer(self.guestHandle, p, a.what == FingerDown ? a.button == 2 ? WM_RBUTTONDOWN : WM_LBUTTONDOWN :
                      a.what == FingerUp ? a.button == 2 ? WM_RBUTTONUP : WM_LBUTTONUP : WM_MOUSEMOVE);
    }
    _finger.n = 0;
    if (_ticking || !finger_waits(&_finger)) return;
    _ticking = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        self->_ticking = NO;
        finger_tick(&self->_finger, CACurrentMediaTime(), daisy_frames());
        [self act];
    });
}
- (int)tapAt:(CGPoint)p right:(int)right {
    bool locked = pointerLocked();
    int reach = locked && tapPlaces();
    if ((locked && !right && !reach) || !finger_begin(&_finger, p.x, p.y, locked, 0, CACurrentMediaTime(), daisy_frames())) return 0;
    _finger.reach = reach;
    _finger.second = right;
    finger_end(&_finger, CACurrentMediaTime());
    [self act];
    return 1;
}
- (int)second:(int)on {
    int joined = _first ? finger_second(&_finger, on, CACurrentMediaTime()) : 0;
    [self act];
    return joined;
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    g_touched = self;
    for (UITouch *t in touches) {
        CGPoint p = [t locationInView:self];
        if (t.type == UITouchTypeIndirectPointer) {     // a real mouse is already there
            if (mouseIsLocked()) continue;
            if (mouseFreed) { freeMouse(NO); continue; }    // this click only gives the mouse back
            if ((event.buttonMask & UIEventButtonMaskForButtonNumber(3)) && !(event.buttonMask & (UIEventButtonMaskPrimary | UIEventButtonMaskSecondary))) {
                _middleDown = YES;
                middleButton(YES);
                continue;
            }
            if (relativeMouse()) p=CGPointMake(g_cursor_x,g_cursor_y);
            _indirectDown=YES;
            _rightDown = (event.buttonMask & UIEventButtonMaskSecondary) != 0;
            updatePointer(self.guestHandle, p, _rightDown ? WM_RBUTTONDOWN : WM_LBUTTONDOWN);
        }
        else if (finger_begin(&_finger, p.x, p.y, pointerLocked(), 0, CACurrentMediaTime(), daisy_frames())) {
            _first = t;
            _finger.reach = _finger.relative && tapPlaces();
        }
    }
    [self act];
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *t in touches) {
        CGPoint p = [t locationInView:self];
        if (t.type == UITouchTypeIndirectPointer) [self physicalMove:p];
        else if (t == _first) finger_move(&_finger, p.x, p.y);
    }
    [self act];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *t in touches) {
        if (t.type == UITouchTypeIndirectPointer) {
            if (_middleDown) { _middleDown = NO; middleButton(NO); continue; }
            // A menu click can enter capture before UIKit sends the release.
            if (!_indirectDown) continue;
            _indirectDown=NO;
            CGPoint pt=relativeMouse()?CGPointMake(g_cursor_x,g_cursor_y):[t locationInView:self];
            updatePointer(self.guestHandle,pt,_rightDown?WM_RBUTTONUP:WM_LBUTTONUP);
        }
        else if (t == _first) { _first = nil; finger_end(&_finger, CACurrentMediaTime()); }
    }
    [self act];
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_first && [touches containsObject:_first]) { _first = nil; finger_cancel(&_finger); }
    [self touchesEnded:touches withEvent:event];
}
@end

@interface DaisyGuestPanel : UIView
@property(nonatomic) uint32_t guestHandle;
@property(nonatomic, strong) DaisyGuestCanvas *canvas;
@property(nonatomic) CGSize guestSize;
@property(nonatomic, strong) UIImageView *frameView;
@end

@implementation DaisyGuestPanel
- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize sz = self.guestSize;
    if (sz.width <= 0 || sz.height <= 0) return;
    CGFloat scale = MIN(self.bounds.size.width / sz.width, self.bounds.size.height / sz.height);
    self.canvas.transform = CGAffineTransformMakeScale(MAX(scale, 0.01), MAX(scale, 0.01));
    self.canvas.center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
}
@end

@interface DaisyGdiPresenter : NSObject
- (void)presentFrames:(CADisplayLink *)link;
@end

@implementation DaisyGdiPresenter
- (void)presentFrames:(CADisplayLink *)link {
    float rate = daisy_refresh();
    if (link.preferredFrameRateRange.preferred != rate) link.preferredFrameRateRange = CAFrameRateRangeMake(30, rate, rate);
    for (UIView *view in g_views.objectEnumerator) {
        if (view.hidden || ![view isKindOfClass:DaisyGuestPanel.class]) continue;
        DaisyGuestPanel *panel = (DaisyGuestPanel *)view;
        CGImageRef frame = pe2_ios_copy_gdi_frame(panel.guestHandle);
        if (!frame) continue;
        panel.frameView.image = [UIImage imageWithCGImage:frame];
        CGImageRelease(frame);
    }
}
@end

/* ---- Cross-module host hooks ---- */
void pe2_display_size(uint32_t *w, uint32_t *h) {
    if (w) *w = g_display_w;
    if (h) *h = g_display_h;
}

/* the screen itself, whatever size the program gave it */
void pe2_screen_size(uint32_t *w, uint32_t *h) { *w = g_screen_w; *h = g_screen_h; }

static GuestWindow *windowFor(uint32_t handle) {
    if (handle < windowBase || handle - windowBase >= sizeof(g_windows) / sizeof(*g_windows)) return NULL;
    GuestWindow *w = &g_windows[handle - windowBase];
    return w->handle == handle ? w : NULL;
}

bool pe2_ios_client_size(uint32_t handle, int32_t *width, int32_t *height) {
    GuestWindow *w = windowFor(handle);
    if (!w) return false;
    if (width) *width = w->width;
    if (height) *height = w->height;
    return w->width > 0 && w->height > 0;
}

void pe2_window_size(gp h, int *cw, int *ch) {
    GuestWindow *w = windowFor(h);
    if (cw) *cw = w && w->width > 0 ? w->width : (int)g_display_w;
    if (ch) *ch = w && w->height > 0 ? w->height : (int)g_display_h;
}

#if TARGET_OS_MACCATALYST
/* With every frame, from any thread: whether the game has the screen for itself, which the Mac's window follows (MacWindow.h). A window without a frame that is
   as large as the screen counts as well as an exclusive one. */
void pe2_shown(gp h, int exclusive) {
    GuestWindow *w = windowFor(h);
    daisy_mac_asks(exclusive || (w && !w->parent && (w->style & 0xc00000) != 0xc00000 && w->width >= (int)g_display_w - 2 && w->height >= (int)g_display_h - 2));
}
#endif

void pe2_set_mode(gp h, int mw, int mh) {
    if (mw <= 0 || mh <= 0) return;
    g_display_w = (uint32_t)mw;
    g_display_h = (uint32_t)mh;
    GuestWindow *w = windowFor(h);
    if (w) {
        /* A game may hand Direct3D a hidden one-pixel popup, expecting
           exclusive fullscreen mode to make its rendering surface visible. */
        bool reveal = !w->visible && w->width == 1 && w->height == 1 &&
                      (w->style & 0x80000000u) && !(w->style & childStyle);
        if (reveal) {
            w->visible = true;
            w->style |= visibleStyle;
        }
        w->width = mw;
        w->height = mh;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIView *v = g_views[@(h)];
            if ([v isKindOfClass:DaisyGuestPanel.class]) {
                DaisyGuestPanel *p = (DaisyGuestPanel *)v;
                if (reveal) p.hidden = NO;
                p.guestSize = CGSizeMake(mw, mh);
                p.canvas.bounds = CGRectMake(0, 0, mw, mh);
                [p setNeedsLayout];
            }
        });
    }
}

void pe2_autoclick_frame(uint64_t f) { (void)f; }

UIView *pe2_hwnd_view(uint32_t h) {
    __block UIView *res = nil;
    void (^lookup)(void) = ^{
        UIView *v = h ? g_views[@(h)] : nil;
        if (!v) {
            for (UIView *cand in g_views.objectEnumerator) {
                if ([cand isKindOfClass:DaisyGuestPanel.class]) { v = cand; break; }
            }
        }
        if ([v isKindOfClass:DaisyGuestPanel.class]) res = ((DaisyGuestPanel *)v).canvas;
        else res = v;
    };
    if (pthread_main_np()) lookup();
    else dispatch_sync(dispatch_get_main_queue(), lookup);
    return res;
}

CAMetalLayer *pe2_window_layer(gp h) {
    UIView *v = pe2_hwnd_view(h);
    if (!v) return nil;
    __block CAMetalLayer *ly = nil;
    void (^get)(void) = ^{
        if ([v.layer isKindOfClass:CAMetalLayer.class]) {
            DaisyGuestPanel *panel = (DaisyGuestPanel *)v.superview;
            if ([panel isKindOfClass:DaisyGuestPanel.class]) {
                panel.hidden = NO;
                GuestWindow *w = windowFor(panel.guestHandle);
                if (w) { w->visible = true; w->style |= visibleStyle; }
                [panel setNeedsLayout];
                [panel layoutIfNeeded];
            }
            pointerWindow=h;
            setupGameMouse();
            ly = (CAMetalLayer *)v.layer;
            ly.contentsScale = 1.0;
        }
    };
    if (pthread_main_np()) get();
    else dispatch_sync(dispatch_get_main_queue(), get);
    return ly;
}

void pe2_ios_attach_windows(UIView *root) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{              // a gamepad came or went: WM_DEVICECHANGE, DBT_DEVNODES_CHANGED, to every main window
        [NSNotificationCenter.defaultCenter addObserverForName:@"DaisyPlayerOne" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
            for (unsigned i = 0; i < sizeof g_windows / sizeof *g_windows; ++i)
                if (g_windows[i].handle && !(g_windows[i].style & childStyle)) postMessage((GuestMessage){.window = g_windows[i].handle, .message = 0x219, .wparam = 7});
        }];
    });
    g_root_view = root;
    g_views = [NSMutableDictionary new];
    g_paint_labels = [NSMutableDictionary new];
    CGSize sz = UIScreen.mainScreen.bounds.size;
    daisy_desktop_size(sz.width, sz.height, daisy_lines_told(), &g_screen_w, &g_screen_h);
    g_display_w = g_screen_w; g_display_h = g_screen_h;
    fprintf(stderr, "pe2: the desktop is %ux%u, on a screen of %.0fx%.0f points\n", g_screen_w, g_screen_h, sz.width, sz.height);
    g_display_link = [CADisplayLink displayLinkWithTarget:[DaisyGdiPresenter new] selector:@selector(presentFrames:)];
    g_display_link.preferredFrameRateRange = CAFrameRateRangeMake(30, 60, 60);
    g_display_link.paused = YES;
    [g_display_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

UIView *pe2_ios_window_container(void) { return g_root_view; }

void pe2_ios_remove_windows(void) {
    mouseFocus(NO);
    pointerWindow=0;
    [g_display_link invalidate];
    g_display_link = nil;
    pe2_ios_close_movie();
    g_root_view = nil;        // what the program still asks for shows nothing
    for (UIView *v in g_views.allValues) [v removeFromSuperview];
    [g_views removeAllObjects];
    [g_paint_labels removeAllObjects];
    memset(g_windows, 0, sizeof(g_windows));
    g_class_count = 0;
    g_active_hwnd = 0;
    pthread_mutex_lock(&g_qlock);
    g_qcount = 0;
    raw_enabled=false; raw_target=raw_flags=0;
    memset(g_button_by, 0, sizeof g_button_by); memset(g_key_by, 0, sizeof g_key_by);
    cursorShape=0x30000+32512; g_seen=(PointerSeen){0};
    pthread_mutex_unlock(&g_qlock);
}

/* ---- Hardware keyboard (UIKey -> Windows VK + DirectInput scancode) ---- */
static bool hidToWin(UIKeyboardHIDUsage code, uint8_t *vk, uint8_t *scan) {
    static const struct { uint8_t code, vk, scan; } more[] = {
        {0x39,0x14,58}, {0x46,0x2c,0xb7}, {0x47,0x91,70}, {0x48,0x13,0xc5}, {0x49,0x2d,0xd2}, {0x4a,0x24,0xc7}, {0x4b,0x21,0xc9},     // Caps Lock, Print Screen, Scroll Lock, Pause, Insert, Home, Page Up
        {0x4c,0x2e,0xd3}, {0x4d,0x23,0xcf}, {0x4e,0x22,0xd1}, {0x65,0x5d,0xdd},                                                     // Delete, End, Page Down, Menu
        {0x53,0x90,69}, {0x54,0x6f,0xb5}, {0x55,0x6a,55}, {0x56,0x6d,74}, {0x57,0x6b,78}, {0x58,0x0d,0x9c},                          // the keypad: Num Lock / * - + Enter, 1 to 9, 0 and the point
        {0x59,0x61,79}, {0x5a,0x62,80}, {0x5b,0x63,81}, {0x5c,0x64,75}, {0x5d,0x65,76}, {0x5e,0x66,77}, {0x5f,0x67,71}, {0x60,0x68,72}, {0x61,0x69,73}, {0x62,0x60,82}, {0x63,0x6e,83},
        {0x32,0xdc,43}, {0x64,0xe2,86}};                                                                                             // the two keys that a US keyboard does not have
    if (code >= UIKeyboardHIDUsageKeyboardA && code <= UIKeyboardHIDUsageKeyboardZ) {
        static const uint8_t kScan[26] = {30,48,46,32,18,33,34,35,23,36,37,38,50,49,24,25,16,19,31,20,22,47,17,45,21,44};
        NSInteger idx = code - UIKeyboardHIDUsageKeyboardA;
        *vk = (uint8_t)('A' + idx); *scan = kScan[idx]; return true;
    }
    if (code >= UIKeyboardHIDUsageKeyboard1 && code <= UIKeyboardHIDUsageKeyboard9) {
        NSInteger idx = code - UIKeyboardHIDUsageKeyboard1;
        *vk = (uint8_t)('1' + idx); *scan = (uint8_t)(2 + idx); return true;
    }
    switch (code) {
        case UIKeyboardHIDUsageKeyboard0: *vk = '0'; *scan = 11; return true;
        case UIKeyboardHIDUsageKeyboardReturnOrEnter: *vk = 0x0D; *scan = 28; return true;
        case UIKeyboardHIDUsageKeyboardEscape: *vk = 0x1B; *scan = 1; return true;
        case UIKeyboardHIDUsageKeyboardDeleteOrBackspace: *vk = 0x08; *scan = 14; return true;
        case UIKeyboardHIDUsageKeyboardTab: *vk = 0x09; *scan = 15; return true;
        case UIKeyboardHIDUsageKeyboardSpacebar: *vk = 0x20; *scan = 57; return true;
        case UIKeyboardHIDUsageKeyboardLeftArrow: *vk = 0x25; *scan = 0xCB; return true;
        case UIKeyboardHIDUsageKeyboardRightArrow: *vk = 0x27; *scan = 0xCD; return true;
        case UIKeyboardHIDUsageKeyboardDownArrow: *vk = 0x28; *scan = 0xD0; return true;
        case UIKeyboardHIDUsageKeyboardUpArrow: *vk = 0x26; *scan = 0xC8; return true;
        case UIKeyboardHIDUsageKeyboardHyphen: *vk = 0xBD; *scan = 12; return true;
        case UIKeyboardHIDUsageKeyboardEqualSign: *vk = 0xBB; *scan = 13; return true;
        case UIKeyboardHIDUsageKeyboardOpenBracket: *vk = 0xDB; *scan = 26; return true;
        case UIKeyboardHIDUsageKeyboardCloseBracket: *vk = 0xDD; *scan = 27; return true;
        case UIKeyboardHIDUsageKeyboardSemicolon: *vk = 0xBA; *scan = 39; return true;
        case UIKeyboardHIDUsageKeyboardQuote: *vk = 0xDE; *scan = 40; return true;
        case UIKeyboardHIDUsageKeyboardGraveAccentAndTilde: *vk = 0xC0; *scan = 41; return true;
        case UIKeyboardHIDUsageKeyboardBackslash: *vk = 0xDC; *scan = 43; return true;
        case UIKeyboardHIDUsageKeyboardComma: *vk = 0xBC; *scan = 51; return true;
        case UIKeyboardHIDUsageKeyboardPeriod: *vk = 0xBE; *scan = 52; return true;
        case UIKeyboardHIDUsageKeyboardSlash: *vk = 0xBF; *scan = 53; return true;
        case UIKeyboardHIDUsageKeyboardLeftShift: *vk = 0x10; *scan = 42; return true;
        case UIKeyboardHIDUsageKeyboardRightShift: *vk = 0x10; *scan = 54; return true;
        case UIKeyboardHIDUsageKeyboardLeftControl: *vk = 0x11; *scan = 29; return true;
        case UIKeyboardHIDUsageKeyboardRightControl: *vk = 0x11; *scan = 0x9d; return true;
        case UIKeyboardHIDUsageKeyboardLeftAlt: *vk = 0x12; *scan = 56; return true;
        case UIKeyboardHIDUsageKeyboardRightAlt: *vk = 0x12; *scan = 0xb8; return true;
        default:
            if (code >= UIKeyboardHIDUsageKeyboardF1 && code <= UIKeyboardHIDUsageKeyboardF12) {
                NSInteger idx = code - UIKeyboardHIDUsageKeyboardF1;
                *vk = (uint8_t)(0x70 + idx);
                *scan = (uint8_t)(idx < 10 ? 59 + idx : (idx == 10 ? 87 : 88));
                return true;
            }
            for (size_t i = 0; i < sizeof more / sizeof *more; i++) if (more[i].code == code) { *vk = more[i].vk; *scan = more[i].scan; return true; }
            return false;
    }
}

static uint32_t sendKey(uint8_t vk, uint8_t scan, BOOL down, int by) {      // returns the message's lParam
    if (!held_by(&g_key_by[scan], by, down)) return 1u | ((uint32_t)(scan & 0x7f) << 16) | ((scan & 0x80) ? (1u << 24) : 0);
    pe2_dik[scan] = down ? 0x80 : 0;
    if (vk >= 0x10 && vk <= 0x12) {            // Shift, Ctrl, Alt: one of the two keys, and either of them
        static const uint8_t sides[3][2] = {{42,54},{29,0x9d},{56,0xb8}};
        const uint8_t *s = sides[vk - 0x10];
        pe2_vk[0xa0 + 2 * (vk - 0x10) + (scan == s[1])] = down ? 0x80 : 0;
        pe2_vk[vk] = (pe2_dik[s[0]] | pe2_dik[s[1]]) & 0x80;
    } else pe2_vk[vk] = down ? 0x80 : 0;
    pe2_dik_event(scan, down ? 1 : 0);
    uint32_t lp = 1u | ((uint32_t)(scan & 0x7f) << 16) | ((scan & 0x80) ? (1u << 24) : 0) | (down ? 0 : (3u << 30));
    if (g_active_hwnd) postMessage((GuestMessage){.window = g_active_hwnd, .message = down ? WM_KEYDOWN : WM_KEYUP, .wparam = vk, .lparam = lp});
    return lp;
}

/* The character of a real key, or 0. TranslateMessage makes none here. UIKit has words for those of arrows and their like. */
static uint32_t typedWith(uint8_t vk, NSString *text, BOOL ctrl) {
    if (ctrl) return vk >= 'A' && vk <= 'Z' ? vk - 64 : vk == 13 ? 10 : vk == 8 ? 127 : vk == 27 ? 27 : 0;
    if (vk == 8 || vk == 9 || vk == 13 || vk == 27) return vk;
    unichar ch = text.length == 1 ? [text characterAtIndex:0] : 0;
    return ch >= 0x20 && ch != 0x7f && ch < 0xf700 ? ch : 0;
}
/* A key that stays down, real or of the deck: its message and character again. DirectInput tells of it once. */
static void heldKey(uint8_t vk, uint8_t scan, BOOL down, uint32_t lp, uint32_t ch) {
    key_repeats(scan, down, vk >= 0x10 && vk <= 0x14, ^{
        if (!g_key_by[scan] || !g_active_hwnd) return 0;
        postMessage((GuestMessage){.window = g_active_hwnd, .message = WM_KEYDOWN, .wparam = vk, .lparam = lp | 1u << 30});
        if (ch) postMessage((GuestMessage){.window = g_active_hwnd, .message = WM_CHAR, .wparam = ch, .lparam = lp | 1u << 30});
        return 1;
    });
}

/* A key of the on-screen keyboard or its toolbar (ios/TouchController.m). ch is the character typed with it, or 0; vk is 0
   for a character no key has. TranslateMessage makes no characters here, so Ctrl's and Return's are made as well. */
void daisy_key(int vk, int down, int ch) {
    if (vk == 1 || vk == 2) {
        g_by = ByKeyboard;
        updatePointer(g_active_hwnd, CGPointMake(g_cursor_x, g_cursor_y),
                      vk == 1 ? (down ? WM_LBUTTONDOWN : WM_LBUTTONUP) : (down ? WM_RBUTTONDOWN : WM_RBUTTONUP));
        g_by = ByHand;
        return;
    }
    if (vk >= 0x60 && vk <= 0x69) {
        static const uint8_t keypad[] = {82,79,80,81,75,76,77,71,72,73};
        sendKey(vk, keypad[vk-0x60], down, ByKeyboard);
        return;
    }
    uint32_t lp = 1;
    for (int code = UIKeyboardHIDUsageKeyboardA; vk && code <= UIKeyboardHIDUsageKeyboardRightAlt; code++) {
        uint8_t key = 0, scan = 0;
        if (!hidToWin(code, &key, &scan) || key != vk) continue;
        lp = sendKey(key, scan, down, ByKeyboard);
        break;
    }
    if (!ch && (vk == 8 || vk == 9 || vk == 13 || vk == 27)) ch = vk;
    if (!ch && vk >= 'A' && vk <= 'Z' && pe2_vk[0x11]) ch = vk - 64;
    if (down && ch && g_active_hwnd) postMessage((GuestMessage){.window = g_active_hwnd, .message = WM_CHAR, .wparam = (uint16_t)ch, .lparam = lp});
}

/* ---- the deck's trackpad, buttons and keys (ios/TouchDeck.m). Main thread. */
static uint32_t deckWindow(void) { return windowFor(pointerWindow) ? pointerWindow : g_active_hwnd; }
static UIView *deckCanvas(void) {
    UIView *v = g_views[@(deckWindow())];
    return [v isKindOfClass:DaisyGuestPanel.class] ? ((DaisyGuestPanel *)v).canvas : nil;
}
static void deckPlace(void) {                      // a pointer that never was anywhere starts in the middle, not under the corner of the glass
    static bool placed;
    UIView *canvas = placed ? nil : deckCanvas();
    if (!canvas) return;
    placed = true;
    pthread_mutex_lock(&g_qlock);
    if (!g_cursor_x && !g_cursor_y && !pointer_point(&g_seen)) { g_cursor_x = canvas.bounds.size.width / 2; g_cursor_y = canvas.bounds.size.height / 2; }
    pthread_mutex_unlock(&g_qlock);
}
/* vk: a virtual key, 0xa0 to 0xa5 for the left and right Shift, Ctrl and Alt, 0x100 more for the keypad's Enter; 1, 2 and 4 are the
   mouse's buttons. As with a real keyboard a key's character comes along. */
void daisy_deck_key(int vk, int down, int twice) {
    (void)twice;
    if (vk == 1 || vk == 2 || vk == 4) {
        deckPlace();
        g_by = ByDeck;
        updatePointer(deckWindow(), CGPointMake(g_cursor_x, g_cursor_y), vk == 1 ? (down ? WM_LBUTTONDOWN : WM_LBUTTONUP) :
                      vk == 2 ? (down ? WM_RBUTTONDOWN : WM_RBUTTONUP) : (down ? WM_MBUTTONDOWN : WM_MBUTTONUP));
        g_by = ByHand;
        return;
    }
    static const uint8_t sides[] = {42,54,29,0x9d,56,0xb8};
    uint8_t key = 0, scan = 0;
    if (vk >= 0xa0 && vk <= 0xa5) { key = 0x10 + (vk - 0xa0) / 2; scan = sides[vk - 0xa0]; }
    else if (vk == 0x5b) { key = vk; scan = 0xdb; }
    else if (vk == 0x10d) { key = 0x0d; scan = 0x9c; }
    else for (int code = UIKeyboardHIDUsageKeyboardA; code <= UIKeyboardHIDUsageKeyboardRightAlt; code++)
        if (hidToWin(code, &key, &scan) && key == vk) break; else key = 0;
    if (!key) return;
    uint32_t lp = sendKey(key, scan, down, ByDeck);
    if (!down) heldKey(key, scan, NO, lp, 0);
    if (!down || !g_active_hwnd) return;
    BOOL shift = pe2_vk[0x10] != 0, letter = key >= 'A' && key <= 'Z';
    uint32_t ch = key >= 0x60 && key <= 0x69 ? '0' + key - 0x60 : key >= 0x6a && key <= 0x6f ? (uint32_t)"*+\0-./"[key - 0x6a] : mapKey(key, shift && !letter ? 5 : 2);
    if (letter && pe2_vk[0x11]) ch -= 64;
    else if (letter && !shift) ch += 32;
    heldKey(key, scan, YES, lp, ch);
    if (ch) postMessage((GuestMessage){.window = g_active_hwnd, .message = WM_CHAR, .wparam = ch, .lparam = lp});
}
void daisy_deck_move(double dx, double dy) {       // points of the screen, as a finger that drags on the game
    UIView *canvas = deckCanvas();
    if (canvas) {
        CGPoint from = [canvas convertPoint:CGPointZero fromView:nil], to = [canvas convertPoint:CGPointMake(dx, dy) fromView:nil];
        dx = to.x - from.x; dy = to.y - from.y;
    }
    deckPlace();
    movePointer(deckWindow(), dx, dy, true);
}
void daisy_deck_wheel(int notches) { turnWheel(deckWindow(), notches); }
int daisy_deck_pointer(UIWindow *to, CGPoint *at) {        // 0: the game shows none, 1: it is at this point of the window, 2: the game holds it
    if (pe2_mouse_captured || pointerLocked()) return 2;
    UIView *canvas = deckCanvas();
    pthread_mutex_lock(&g_qlock);
    BOOL hidden = cursorHidden(g_cursor_show_count);
    CGPoint p = CGPointMake(g_cursor_x, g_cursor_y);
    pthread_mutex_unlock(&g_qlock);
    if (hidden || !canvas.window || canvas.superview.hidden) return 0;
    *at = [canvas convertPoint:p toView:to];
    return 1;
}

int daisy_second(int on) { return [g_touched second:on]; }
int daisy_tap(UIWindow *from, CGPoint point, int right) {
    UIView *v = [g_root_view hitTest:[g_root_view convertPoint:point fromView:from] withEvent:nil];
    return [v isKindOfClass:DaisyGuestCanvas.class] ? [(DaisyGuestCanvas *)v tapAt:[v convertPoint:point fromView:from] right:right] : 0;
}

NSSet<UIPress *> *pe2_ios_handle_presses(NSSet<UIPress *> *presses, BOOL down) {
    uint32_t target = g_active_hwnd;
    NSMutableSet<UIPress *> *others = [presses mutableCopy];
    for (UIPress *p in presses) {
        UIKey *k = p.key;
        if (!k) continue;
#if !TARGET_OS_MACCATALYST
        if (mouseKey(k, down)) { [others removeObject:p]; continue; }
#endif
        uint8_t vk = 0, scan = 0;
        if (!hidToWin(k.keyCode, &vk, &scan)) continue;
        if (down && (k.modifierFlags & UIKeyModifierCommand)) continue;     // a shortcut of the system
        [others removeObject:p];
        uint32_t lp = sendKey(vk, scan, down, ByHand);
        uint32_t ch = down ? typedWith(vk, k.characters, pe2_vk[0x11] && !pe2_vk[0x12]) : 0;
        if (target && ch) postMessage((GuestMessage){.window = target, .message = WM_CHAR, .wparam = ch, .lparam = lp});
        heldKey(vk, scan, down, lp, ch);
    }
    return others;
}

/* ---- Message queue ---- */
static void postMessage(GuestMessage msg) {
    msg.time = nowMs();
    pthread_mutex_lock(&g_qlock);
    if (msg.message == WM_PAINT) {
        for (size_t i = 0; i < g_qcount; ++i) {
            if (g_queue[i].message == WM_PAINT && g_queue[i].window == msg.window) {
                pthread_mutex_unlock(&g_qlock);
                return;
            }
        }
    }
    if (msg.message == WM_MOUSEMOVE && g_qcount && g_queue[g_qcount - 1].message == WM_MOUSEMOVE &&
        g_queue[g_qcount - 1].window == msg.window) {
        g_queue[g_qcount - 1] = msg;
    } else if (g_qcount < sizeof(g_queue) / sizeof(*g_queue)) {
        g_queue[g_qcount++] = msg;
        pthread_cond_broadcast(&g_qready);
    }
    pthread_mutex_unlock(&g_qlock);
}

void pe2_ios_post_window_message(uint32_t handle, uint32_t msg, uint32_t wp, uint32_t lp) {
    postMessage((GuestMessage){.window = handle, .message = msg, .wparam = wp, .lparam = lp});
}

static bool validatePaint(uint32_t handle) {
    pthread_mutex_lock(&g_qlock);
    for (size_t i = 0; i < g_qcount; ++i) {
        if (g_queue[i].window == handle && g_queue[i].message == WM_PAINT) {
            --g_qcount;
            memmove(g_queue + i, g_queue + i + 1, (g_qcount - i) * sizeof(*g_queue));
            pthread_mutex_unlock(&g_qlock);
            return true;
        }
    }
    pthread_mutex_unlock(&g_qlock);
    return false;
}

static uint32_t heldButtons(void) { return (g_lbtn_down ? 1u : 0u) | (g_rbtn_down ? 2u : 0u) | (g_mbtn_down ? 16u : 0u); }
static void updatePointer(uint32_t handle, CGPoint point, uint32_t msg) {
    int32_t x = (int32_t)point.x, y = (int32_t)point.y;
    int which = msg == WM_LBUTTONDOWN || msg == WM_LBUTTONUP ? 1 : msg == WM_RBUTTONDOWN || msg == WM_RBUTTONUP ? 2 : msg == WM_MBUTTONDOWN || msg == WM_MBUTTONUP ? 4 : 0;
    if (which && !held_by(&g_button_by[which], g_by, msg == WM_LBUTTONDOWN || msg == WM_RBUTTONDOWN || msg == WM_MBUTTONDOWN)) msg = WM_MOUSEMOVE;
    uint16_t button = msg==WM_LBUTTONDOWN?1:msg==WM_LBUTTONUP?2:msg==WM_RBUTTONDOWN?4:msg==WM_RBUTTONUP?8:msg==WM_MBUTTONDOWN?16:msg==WM_MBUTTONUP?32:0;
    if (button) mousePacket(handle,0,0,button,0);
    pthread_mutex_lock(&g_qlock);
    pe2_mouse_dx += x - g_cursor_x;
    pe2_mouse_dy += y - g_cursor_y;
    g_cursor_x = x;
    g_cursor_y = y;
    if (msg == WM_LBUTTONDOWN) { g_lbtn_down = g_lbtn_pressed = true; pe2_mouse_btn[0] = pe2_mouse_press[0] = 0x80; pe2_vk[1] = 0x80; }
    if (msg == WM_LBUTTONUP)   { g_lbtn_down = false; pe2_mouse_btn[0] = 0; pe2_vk[1] = 0; }
    if (msg == WM_RBUTTONDOWN) { g_rbtn_down = g_rbtn_pressed = true; pe2_mouse_btn[1] = pe2_mouse_press[1] = 0x80; pe2_vk[2] = 0x80; }
    if (msg == WM_RBUTTONUP)   { g_rbtn_down = false; pe2_mouse_btn[1] = 0; pe2_vk[2] = 0; }
    if (msg == WM_MBUTTONDOWN) { g_mbtn_down = true; pe2_mouse_btn[2] = pe2_mouse_press[2] = 0x80; pe2_vk[4] = 0x80; }
    if (msg == WM_MBUTTONUP)   { g_mbtn_down = false; pe2_mouse_btn[2] = 0; pe2_vk[4] = 0; }
    bool suppressLegacy=raw_enabled && (raw_flags&0x30)==0x30;
    uint32_t buttons = heldButtons();
    pthread_mutex_unlock(&g_qlock);
    if (!suppressLegacy) postMessage((GuestMessage){
        .window = handle, .message = msg, .wparam = buttons,
        .lparam = (uint16_t)x | ((uint32_t)(uint16_t)y << 16), .x = x, .y = y
    });
}

static void turnWheel(uint32_t handle, int notches) {                 // up, away from the hand, is more than 0
    int d = 120 * MAX(-20, MIN(20, notches));
    mousePacket(handle, 0, 0, 0x400, (int16_t)d);
    pthread_mutex_lock(&g_qlock);
    pe2_mouse_dz += d;
    int32_t x = g_cursor_x, y = g_cursor_y;
    bool suppressLegacy = raw_enabled && (raw_flags & 0x30) == 0x30;
    uint32_t buttons = heldButtons();
    pthread_mutex_unlock(&g_qlock);
    if (!suppressLegacy) postMessage((GuestMessage){
        .window = handle, .message = WM_MOUSEWHEEL, .wparam = buttons | (uint32_t)(uint16_t)d << 16,
        .lparam = (uint16_t)x | ((uint32_t)(uint16_t)y << 16), .x = x, .y = y
    });
}

// Movement without a place, for a game that holds the pointer. inside: it may show the pointer too, which then stays in the window.
static void movePointer(uint32_t handle, double dx, double dy, bool inside) {
    static double fx, fy;
    fx += dx; fy += dy;
    int x = (int)fx, y = (int)fy;
    if (!x && !y) return;
    fx -= x; fy -= y;
    mousePacket(handle,x,y,0,0);
    pthread_mutex_lock(&g_qlock);
    bool held = cursorStays(pointer_point(&g_seen), g_seen.count);
    bool wasRecentering=g_seen.count>=4;
    pointer_moved(&g_seen, CACurrentMediaTime());
    if (wasRecentering && g_seen.count<4) requestMouseMode();
    int32_t cx = g_cursor_x, cy = g_cursor_y;
    if (pe2_mouse_captured || inside) {                                // DirectInput sees all of it, the place ends at the screen's edge
        GuestWindow *w = pe2_mouse_captured ? NULL : windowFor(handle);
        int32_t wide = w && w->width > 0 ? w->width : (int32_t)g_display_w, high = w && w->height > 0 ? w->height : (int32_t)g_display_h;
        pe2_mouse_dx += x; pe2_mouse_dy += y;
        if (!held) {
            cx = g_cursor_x = MAX(0, MIN(wide - 1, cx + x));
            cy = g_cursor_y = MAX(0, MIN(high - 1, cy + y));
        }
    } else if (held) { pe2_mouse_dx += x; pe2_mouse_dy += y; }                // the pointer stays, DirectInput still sees movement
    else { cx += x; cy += y; }
    pthread_mutex_unlock(&g_qlock);
    updatePointer(handle, CGPointMake(cx, cy), WM_MOUSEMOVE);
}

static void turnPointer(uint32_t handle, double dx, double dy) { movePointer(handle, dx, dy, false); }

static bool readMessage(GuestMessage *out, const uint32_t *args, bool remove, bool wait) {
    pthread_mutex_lock(&g_qlock);
    do {
        for (size_t i = 0; i < g_qcount; ++i) {
            GuestMessage m = g_queue[i];
            if (m.message != WM_QUIT &&
                ((args[1] && m.window != args[1]) ||
                 ((args[2] || args[3]) && (m.message < args[2] || m.message > args[3])))) continue;
            *out = m;
            if (remove) {
                --g_qcount;
                memmove(g_queue + i, g_queue + i + 1, (g_qcount - i) * sizeof(*g_queue));
            }
            pthread_mutex_unlock(&g_qlock);
            return true;
        }
        if (wait) pthread_cond_wait(&g_qready, &g_qlock);
    } while (wait);
    pthread_mutex_unlock(&g_qlock);
    return false;
}

/* RegisterClass may take the imported default procedure itself. These two
   addresses are native import thunks, outside the guest modules. */
static uint64_t n_user32_DefWindowProcA(uint32_t *a);
static bool isDefaultProc(uint32_t proc) {
    return proc && (proc == pe2_native_addr("user32.dll", "DefWindowProcA") ||
                    proc == pe2_native_addr("user32.dll", "DefWindowProcW"));
}
static uint32_t sendWindowMessage(GuestWindow *w, uint32_t msg, uint32_t wp, uint32_t lp) {
    if (!w || !w->proc) return 0;
    uint32_t args[4] = {w->handle, msg, wp, lp};
    if (isDefaultProc(w->proc)) return (uint32_t)n_user32_DefWindowProcA(args);
    return (uint32_t)pe2_callback(w->proc, args, 4);
}

static NSString *ansiText(uint32_t addr, int32_t len) {
    if (!addr) return @"";
    const char *bytes = P(addr);
    size_t count = len < 0 ? strlen(bytes) : (size_t)len;
    NSStringEncoding big5 = CFStringConvertEncodingToNSStringEncoding(kCFStringEncodingBig5);
    return [[NSString alloc] initWithBytes:bytes length:count encoding:NSUTF8StringEncoding]
        ?: [[NSString alloc] initWithBytes:bytes length:count encoding:big5]
        ?: [[NSString alloc] initWithBytes:bytes length:count encoding:NSISOLatin1StringEncoding]
        ?: @"";
}

static NSString *wideText(uint32_t addr, int32_t len) {
    if (!addr) return @"";
    const unichar *chars = P(addr);
    NSUInteger count = 0;
    if (len < 0) while (chars[count]) ++count;
    else count = (NSUInteger)len;
    return [NSString stringWithCharacters:chars length:count];
}

/* ---- Fonts (shared with ios/gdi_uikit.m) ---- */
UIFont *pe2_font_for_handle(uint32_t handle) {
    uint32_t idx=handle-fontBase;
    return (idx < g_font_count ? g_fonts[idx] : nil) ?: [UIFont systemFontOfSize:12];
}
uint32_t pe2_ios_create_font(int32_t height, const char *face) {
    NSUInteger limit = sizeof(g_fonts) / sizeof(*g_fonts);
    NSUInteger slot = 0;
    while (slot < g_font_count && g_fonts[slot]) ++slot;
    if (slot == limit) { set_last_error(8); return 0; }
    double sz = fabs((double)height);
    NSString *name = face && face[0] ? [NSString stringWithUTF8String:face] : nil;
    g_fonts[slot] = (name ? [UIFont fontWithName:name size:sz ?: 12] : nil) ?: [UIFont systemFontOfSize:sz ?: 12];
    // A positive LOGFONT height specifies the whole cell, including leading.
    if (height > 0) {
        UIFont *f = g_fonts[slot];
        CGFloat cell = f.ascender-f.descender;
        if (cell > 0) g_fonts[slot] = [f fontWithSize:height*f.pointSize/cell];
    }
    if (slot == g_font_count) ++g_font_count;
    return fontBase + (uint32_t)slot;
}
uint32_t pe2_ios_select_font(uint32_t hwnd, uint32_t hfont) {
    GuestWindow *w = windowFor(hwnd);
    uint32_t idx = hfont - fontBase;
    if (!w || idx >= g_font_count || !g_fonts[idx]) return 0;
    uint32_t old = w->font;
    w->font = hfont;
    return old;
}
uint32_t pe2_ios_delete_font(uint32_t hfont) {
    uint32_t idx = hfont - fontBase;
    if (idx >= g_font_count || !g_fonts[idx]) return 0;
    for (size_t i = 0; i < sizeof(g_windows) / sizeof(*g_windows); ++i)
        if (g_windows[i].handle && g_windows[i].font == hfont) return 0;
    g_fonts[idx] = nil;
    return 1;
}

NATIVE(gdi32, CreateFontA, 14) {
    NSString *face = ansiText(a[13], -1);
    return pe2_ios_create_font((int32_t)a[0], face.UTF8String);
}
NATIVE(gdi32, CreateFontW, 14) {
    NSString *face = wideText(a[13], -1);
    return pe2_ios_create_font((int32_t)a[0], face.UTF8String);
}

/* ---- Window classes & creation ---- */
static bool classMatches(unsigned idx, uint32_t ident, NSString *name) {
    if (ident < 0x10000) return ident == 0xc001u + idx;
    return [g_classes[idx].name caseInsensitiveCompare:name] == NSOrderedSame;
}

static uint32_t registerClassImpl(uint32_t proc, uint32_t instance, uint32_t style, uint32_t cursor, NSString *name) {
    if (getenv("PE2_TRACE")) fprintf(stderr, "UIKit RegisterClass %s proc=%#x default=%d instance=%#x\n", name.UTF8String, proc, isDefaultProc(proc), instance);
    if (!proc || (!pe2_is_program_code(proc) && !isDefaultProc(proc)) || !name.length) { set_last_error(87); return 0; }
    for (unsigned i = 0; i < g_class_count; ++i) {
        if ([g_classes[i].name caseInsensitiveCompare:name] == NSOrderedSame && g_classes[i].instance == instance) {
            set_last_error(1410);
            return 0;
        }
    }
    if (g_class_count == sizeof(g_classes) / sizeof(*g_classes)) { set_last_error(8); return 0; }
    WindowClass *e = &g_classes[g_class_count++];
    e->name = name; e->proc = proc; e->instance = instance; e->style = style; e->cursor = cursor;
    return 0xc000u + g_class_count;
}

NATIVE(user32, RegisterClassA, 1) {
    if (!a[0]) { set_last_error(87); return 0; }
    const uint32_t *c = P(a[0]);
    if (c[9] < 0x10000) { set_last_error(87); return 0; }
    return registerClassImpl(c[1], c[4], c[0], c[6], ansiText(c[9], -1));
}
NATIVE(user32, RegisterClassW, 1) {
    if (!a[0]) { set_last_error(87); return 0; }
    const uint32_t *c = P(a[0]);
    if (c[9] < 0x10000) { set_last_error(87); return 0; }
    return registerClassImpl(c[1], c[4], c[0], c[6], wideText(c[9], -1));
}
NATIVE(user32, RegisterClassExA, 1) {
    if (!a[0]) { set_last_error(87); return 0; }
    const uint32_t *c = P(a[0]);
    if (c[0] != 48 || c[10] < 0x10000) { set_last_error(87); return 0; }
    return registerClassImpl(c[2], c[5], c[1], c[7], ansiText(c[10], -1));
}
NATIVE(user32, RegisterClassExW, 1) {
    if (!a[0]) { set_last_error(87); return 0; }
    const uint32_t *c = P(a[0]);
    if (c[0] != 48 || c[10] < 0x10000) { set_last_error(87); return 0; }
    return registerClassImpl(c[2], c[5], c[1], c[7], wideText(c[10], -1));
}
NATIVE(user32, UnregisterClassA, 2) { return 1; }
NATIVE(user32, UnregisterClassW, 2) { return 1; }

static uint32_t createWindowImpl(const uint32_t *a, bool wide) {
    bool isAtom = a[1] < 0x10000;
    NSString *name = isAtom ? @"" : (wide ? wideText(a[1], -1) : ansiText(a[1], -1));
    bool isButton = a[1] == 0x80 || [name caseInsensitiveCompare:@"Button"] == NSOrderedSame;
    WindowClass *cls = NULL;
    for (unsigned i = 0; i < g_class_count; ++i) {
        if (classMatches(i, a[1], name) && (!a[10] || !g_classes[i].instance || g_classes[i].instance == a[10])) {
            cls = &g_classes[i];
            break;
        }
    }
    bool child = (a[3] & childStyle) != 0;
    if (child && !windowFor(a[8])) { set_last_error(1400); return 0; }
    if (child ? (!isButton && !cls) : !cls) {
        set_last_error(1407);
        return 0;
    }
    size_t idx = 0;
    while (idx < sizeof(g_windows) / sizeof(*g_windows) && g_windows[idx].handle) ++idx;
    if (idx == sizeof(g_windows) / sizeof(*g_windows)) { set_last_error(8); return 0; }

    GuestWindow *w = &g_windows[idx];
    uint32_t handle = windowBase + (uint32_t)idx;
    int32_t width = (int32_t)a[6], height = (int32_t)a[7];
    if (!child && (width == INT32_MIN || width <= 0)) width = (int32_t)g_display_w;
    if (!child && (height == INT32_MIN || height <= 0)) height = (int32_t)g_display_h;
    int32_t x = (int32_t)a[4] == INT32_MIN ? 0 : (int32_t)a[4];
    int32_t y = (int32_t)a[5] == INT32_MIN ? 0 : (int32_t)a[5];
    *w = (GuestWindow){
        .handle = handle, .proc = cls ? cls->proc : 0, .instance = a[10],
        .style = a[3], .exstyle = a[0], .parent = child ? a[8] : 0,
        .x = x, .y = y, .width = MAX(1, width), .height = MAX(1, height)
    };

    if (cls) {
        uint32_t *cs = lo_alloc(12 * sizeof(*cs), 0);
        if (!cs) { *w = (GuestWindow){0}; set_last_error(8); return 0; }
        uint32_t fields[12] = {a[11], a[10], a[9], a[8], (uint32_t)w->height, (uint32_t)w->width,
                               (uint32_t)w->y, (uint32_t)w->x, a[3], a[2], a[1], a[0]};
        memcpy(cs, fields, sizeof(fields));
        bool ok = sendWindowMessage(w, WM_NCCREATE, 0, A32(cs)) != 0 &&
                  sendWindowMessage(w, WM_CREATE, 0, A32(cs)) != UINT32_MAX;
        lo_free(cs);
        if (!ok || !w->handle) { *w = (GuestWindow){0}; return 0; }
    }

    GuestWindow model = *w;
    NSString *title = wide ? wideText(a[2], -1) : ansiText(a[2], -1);
    uint32_t controlID = a[9] & 0xffffu;
    bool visible = (a[3] & visibleStyle) != 0;
    w->visible = visible;
    if (!child) g_active_hwnd = handle;

    dispatch_async(dispatch_get_main_queue(), ^{
        CGRect rect = CGRectMake(model.x, model.y, model.width, model.height);
        if (child && isButton && !cls) {
            UIView *parent = g_views[@(model.parent)];
            if ([parent isKindOfClass:DaisyGuestPanel.class]) parent = ((DaisyGuestPanel *)parent).canvas;
            UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
            btn.frame = rect;
            btn.backgroundColor = UIColor.tertiarySystemFillColor;
            btn.layer.cornerRadius = 6;
            [btn setTitle:title forState:UIControlStateNormal];
            btn.titleLabel.adjustsFontSizeToFitWidth = YES;
            [btn addAction:[UIAction actionWithHandler:^(UIAction *action) {
                postMessage((GuestMessage){.window = model.parent, .message = WM_COMMAND, .wparam = controlID, .lparam = handle});
            }] forControlEvents:UIControlEventTouchUpInside];
            btn.hidden = !visible;
            g_views[@(handle)] = btn;
            [parent addSubview:btn];
        } else {
            DaisyGuestPanel *panel = [[DaisyGuestPanel alloc] initWithFrame:g_root_view.bounds];
            panel.guestHandle = handle;
            panel.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            panel.backgroundColor = UIColor.blackColor;
            panel.accessibilityLabel = title;
            panel.guestSize = CGSizeMake(MAX(1, model.width), MAX(1, model.height));
            DaisyGuestCanvas *canvas = [[DaisyGuestCanvas alloc] initWithFrame:(CGRect){CGPointZero, panel.guestSize}];
            canvas.guestHandle = handle;
            panel.canvas = canvas;
            panel.frameView = [[UIImageView alloc] initWithFrame:canvas.bounds];
            panel.frameView.contentMode = UIViewContentModeScaleAspectFit;
            panel.frameView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [canvas addSubview:panel.frameView];
            [panel addSubview:canvas];
            panel.hidden = !visible;
            g_views[@(handle)] = panel;
            [g_root_view addSubview:panel];
            g_display_link.paused = NO;
        }
    });
    if (visible && !child) postMessage((GuestMessage){.window = handle, .message = WM_PAINT});
    return handle;
}

NATIVE(user32, CreateWindowExA, 12) { return createWindowImpl(a, false); }
NATIVE(user32, CreateWindowExW, 12) { return createWindowImpl(a, true); }

/* ---- Window state, geometry, and messages ---- */
NATIVE(user32, GetSystemMetrics, 1) {
    switch (a[0]) {
        case 0: return g_display_w;
        case 1: return g_display_h;
        case 16: return g_display_w;
        case 17: return g_display_h;
        case 78: return g_display_w;
        case 79: return g_display_h;
        default: return 0;
    }
}
/* One monitor, whatever handle a program has for it. MONITORINFO, and MONITORINFOEX with the device's name */
static uint32_t monitorInfo(uint32_t p, BOOL wide) {
    uint32_t *o = p ? P(p) : NULL;
    if (!o || o[0] < 40) { set_last_error(87); return 0; }
    const uint32_t v[9] = {0, 0, g_display_w, g_display_h, 0, 0, g_display_w, g_display_h, 1};   // monitor, work area, primary
    memcpy(o + 1, v, sizeof v);
    static const char name[] = "\\\\.\\DISPLAY1";
    if (o[0] >= (wide ? 104 : 72)) for (size_t i = 0; i < sizeof name; ++i) { if (wide) ((uint16_t *)(o + 10))[i] = name[i]; else ((char *)(o + 10))[i] = name[i]; }
    return 1;
}
NATIVE(user32, GetMonitorInfoA, 2) { return monitorInfo(a[1], NO); }
NATIVE(user32, GetMonitorInfoW, 2) { return monitorInfo(a[1], YES); }
NATIVE(user32, MonitorFromWindow, 2) { return 0x50000; }
NATIVE(user32, MonitorFromPoint, 3) { return 0x50000; }
NATIVE(user32, MonitorFromRect, 2) { return 0x50000; }

static int32_t *rectAt(uint32_t p) { return p ? P(p) : NULL; }
static uint32_t putRect(uint32_t p, int32_t l, int32_t t, int32_t r, int32_t b) { int32_t *o = rectAt(p); if (!o) return 0; o[0] = l; o[1] = t; o[2] = r; o[3] = b; return 1; }
NATIVE(user32, SetRect, 5) { return putRect(a[0], a[1], a[2], a[3], a[4]); }
NATIVE(user32, SetRectEmpty, 1) { return putRect(a[0], 0, 0, 0, 0); }
NATIVE(user32, CopyRect, 2) { const int32_t *r = rectAt(a[1]); return r ? putRect(a[0], r[0], r[1], r[2], r[3]) : 0; }
NATIVE(user32, OffsetRect, 3) { const int32_t *r = rectAt(a[0]); int32_t x = a[1], y = a[2]; return r ? putRect(a[0], r[0] + x, r[1] + y, r[2] + x, r[3] + y) : 0; }
NATIVE(user32, InflateRect, 3) { const int32_t *r = rectAt(a[0]); int32_t x = a[1], y = a[2]; return r ? putRect(a[0], r[0] - x, r[1] - y, r[2] + x, r[3] + y) : 0; }
static BOOL emptyRect(const int32_t *r) { return !r || r[2] <= r[0] || r[3] <= r[1]; }
NATIVE(user32, IsRectEmpty, 1) { return emptyRect(rectAt(a[0])); }
NATIVE(user32, EqualRect, 2) { return a[0] && a[1] && !memcmp(P(a[0]), P(a[1]), 16); }
NATIVE(user32, PtInRect, 3) { const int32_t *r = rectAt(a[0]); int32_t x = a[1], y = a[2]; return r && x >= r[0] && x < r[2] && y >= r[1] && y < r[3]; }
NATIVE(user32, IntersectRect, 3) {
    const int32_t *x = rectAt(a[1]), *y = rectAt(a[2]);
    if (!x || !y) return 0;
    int32_t r[4] = {MAX(x[0], y[0]), MAX(x[1], y[1]), MIN(x[2], y[2]), MIN(x[3], y[3])};
    if (emptyRect(x) || emptyRect(y) || emptyRect(r)) { putRect(a[0], 0, 0, 0, 0); return 0; }
    return putRect(a[0], r[0], r[1], r[2], r[3]);
}
NATIVE(user32, UnionRect, 3) {
    const int32_t *x = rectAt(a[1]), *y = rectAt(a[2]);
    if (emptyRect(x)) x = y;
    if (emptyRect(y)) y = x;
    if (emptyRect(x)) { putRect(a[0], 0, 0, 0, 0); return 0; }
    return putRect(a[0], MIN(x[0], y[0]), MIN(x[1], y[1]), MAX(x[2], y[2]), MAX(x[3], y[3]));
}
NATIVE(user32, GetParent, 1) { GuestWindow *w = windowFor(a[0]); if (!w) set_last_error(1400); return w ? w->parent : 0; }
NATIVE(user32, GetDesktopWindow, 0) { return desktopHwnd; }
NATIVE(user32, GetActiveWindow, 0) { return g_active_hwnd; }
NATIVE(user32, GetForegroundWindow, 0) { return g_active_hwnd; }
NATIVE(user32, SetForegroundWindow, 1) { if (windowFor(a[0])) g_active_hwnd = a[0]; return 1; }
NATIVE(user32, SetActiveWindow, 1) { uint32_t old = g_active_hwnd; if (windowFor(a[0])) g_active_hwnd = a[0]; return old; }
NATIVE(user32, SetFocus, 1) { uint32_t old = g_active_hwnd; if (windowFor(a[0])) g_active_hwnd = a[0]; return old; }
NATIVE(user32, GetFocus, 0) { return g_active_hwnd; }
NATIVE(user32, IsWindow, 1) { return windowFor(a[0]) != NULL; }
NATIVE(user32, IsWindowVisible, 1) { GuestWindow *w = windowFor(a[0]); return w ? w->visible : 0; }
NATIVE(user32, IsIconic, 1) { return 0; }
NATIVE(user32, SetWindowTextA, 2) { return windowFor(a[0]) != NULL; }
NATIVE(user32, SetWindowTextW, 2) { return windowFor(a[0]) != NULL; }
NATIVE(user32, AdjustWindowRect, 3) { return 1; }
NATIVE(user32, AdjustWindowRectEx, 4) { return 1; }
NATIVE(user32, SetCapture, 1) { return a[0]; }
NATIVE(user32, ReleaseCapture, 0) { return 1; }
NATIVE(user32, ClipCursor, 1) {
    pthread_mutex_lock(&g_qlock);
    g_seen.clipped = a[0] != 0;
    if (a[0]) memcpy(g_seen.clip, P(a[0]), sizeof g_seen.clip);
    pthread_mutex_unlock(&g_qlock);
    requestMouseMode();
    return 1;
}
NATIVE(user32, SetCursor, 1) {
    pthread_mutex_lock(&g_qlock);
    uint32_t prev=cursorShape;
    cursorShape=a[0];
    pthread_mutex_unlock(&g_qlock);
    if (prev!=a[0] && getenv("PE2_TRACE_MOUSE")) fprintf(stderr,"mouse: cursor shape=%#x\n",a[0]);
    if (prev!=a[0]) requestMouseMode();
    return prev;
}
NATIVE(user32, SystemParametersInfoA, 4) { return 1; }

static uint32_t getWindowLongImpl(uint32_t hwnd, int32_t idx) {
    GuestWindow *w = windowFor(hwnd);
    if (!w) { set_last_error(1400); return 0; }
    switch (idx) {
        case -4: return w->proc;
        case -6: return w->instance;
        case -16: return w->style;
        case -20: return w->exstyle;
        case -21: return w->userdata;
    }
    set_last_error(1413);
    return 0;
}
static uint32_t setWindowLongImpl(uint32_t hwnd, int32_t idx, uint32_t val) {
    GuestWindow *w = windowFor(hwnd);
    if (!w) { set_last_error(1400); return 0; }
    uint32_t old = 0;
    switch (idx) {
        case -4: old = w->proc; w->proc = val; return old;
        case -6: old = w->instance; w->instance = val; return old;
        case -16: old = w->style; w->style = val; return old;
        case -20: old = w->exstyle; w->exstyle = val; return old;
        case -21: old = w->userdata; w->userdata = val; return old;
    }
    set_last_error(1413);
    return 0;
}
NATIVE(user32, GetWindowLongA, 2) { return getWindowLongImpl(a[0], (int32_t)a[1]); }
NATIVE(user32, GetWindowLongW, 2) { return getWindowLongImpl(a[0], (int32_t)a[1]); }
NATIVE(user32, SetWindowLongA, 3) { return setWindowLongImpl(a[0], (int32_t)a[1], a[2]); }
NATIVE(user32, SetWindowLongW, 3) { return setWindowLongImpl(a[0], (int32_t)a[1], a[2]); }

NATIVE(user32, GetClientRect, 2) {
    GuestWindow *w = windowFor(a[0]);
    if (!w && a[0] != desktopHwnd) { set_last_error(1400); return 0; }
    if (!a[1]) { set_last_error(87); return 0; }
    int32_t r[4] = {0, 0, w ? w->width : (int32_t)g_display_w, w ? w->height : (int32_t)g_display_h};
    memcpy(P(a[1]), r, sizeof(r));
    return 1;
}
NATIVE(user32, GetWindowRect, 2) {
    GuestWindow *w = windowFor(a[0]);
    if (!w && a[0] != desktopHwnd) { set_last_error(1400); return 0; }
    if (!a[1]) { set_last_error(87); return 0; }
    int32_t x = w ? w->x : 0, y = w ? w->y : 0;
    int32_t rw = w ? w->width : (int32_t)g_display_w, rh = w ? w->height : (int32_t)g_display_h;
    int32_t r[4] = {x, y, x + rw, y + rh};
    memcpy(P(a[1]), r, sizeof(r));
    return 1;
}
NATIVE(user32, ClientToScreen, 2) { return a[1] != 0; }
NATIVE(user32, ScreenToClient, 2) { return a[1] != 0; }

NATIVE(user32, MoveWindow, 6) {
    GuestWindow *w = windowFor(a[0]);
    if (!w) { set_last_error(1400); return 0; }
    if ((int32_t)a[3] < 0 || (int32_t)a[4] < 0) { set_last_error(87); return 0; }
    bool resized = w->width != (int32_t)a[3] || w->height != (int32_t)a[4];
    w->x = (int32_t)a[1]; w->y = (int32_t)a[2]; w->width = (int32_t)a[3]; w->height = (int32_t)a[4];
    uint32_t handle = a[0];
    CGRect rect = CGRectMake(w->x, w->y, w->width, w->height);
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *view = g_views[@(handle)];
        if ([view isKindOfClass:DaisyGuestPanel.class]) {
            DaisyGuestPanel *panel = (DaisyGuestPanel *)view;
            panel.guestSize = CGSizeMake(MAX(1, rect.size.width), MAX(1, rect.size.height));
            panel.canvas.bounds = (CGRect){CGPointZero, panel.guestSize};
            [panel setNeedsLayout];
        } else {
            view.frame = rect;
        }
    });
    if (resized) sendWindowMessage(w, WM_SIZE, 0, (uint16_t)a[3] | ((uint32_t)(uint16_t)a[4] << 16));
    if (a[5]) postMessage((GuestMessage){.window = handle, .message = WM_PAINT});
    return 1;
}
NATIVE(user32, SetWindowPos, 7) {
    GuestWindow *w = windowFor(a[0]);
    if (!w) return 0;
    uint32_t flags = a[6];
    int32_t nx = (flags & 2) ? w->x : (int32_t)a[2];
    int32_t ny = (flags & 2) ? w->y : (int32_t)a[3];
    int32_t nw = (flags & 1) ? w->width : (int32_t)a[4];
    int32_t nh = (flags & 1) ? w->height : (int32_t)a[5];
    uint32_t mv[6] = {a[0], (uint32_t)nx, (uint32_t)ny, (uint32_t)nw, (uint32_t)nh, 1};
    return n_user32_MoveWindow(mv);
}
NATIVE(user32, InvalidateRect, 3) {
    if (!windowFor(a[0])) { set_last_error(1400); return 0; }
    postMessage((GuestMessage){.window = a[0], .message = WM_PAINT});
    return 1;
}
NATIVE(user32, GetAsyncKeyState, 1) {
    if (a[0] == 0x1b) {
        uint32_t esc = pe2_ios_movie_escape_state();
        if (esc) return esc;
    }
    if (a[0] == 1) {
        pthread_mutex_lock(&g_qlock);
        uint32_t st = (g_lbtn_down ? 0x8000u : 0u) | (g_lbtn_pressed ? 1u : 0u);
        g_lbtn_pressed = false;
        pthread_mutex_unlock(&g_qlock);
        return st;
    }
    if (a[0] == 2) {
        pthread_mutex_lock(&g_qlock);
        uint32_t st = (g_rbtn_down ? 0x8000u : 0u) | (g_rbtn_pressed ? 1u : 0u);
        g_rbtn_pressed = false;
        pthread_mutex_unlock(&g_qlock);
        return st;
    }
    return a[0] < 256 && pe2_vk[a[0]] ? 0x8000u : 0u;
}
NATIVE(user32, GetKeyState, 1) { return a[0] < 256 && pe2_vk[a[0]] ? 0x8000u : 0u; }
NATIVE(user32, GetKeyboardState, 1) { if (!a[0]) return 0; memcpy(P(a[0]), pe2_vk, 256); return 1; }
/* A key's place on the board (scan code), its virtual key, or the character on it: the US layout of hidToWin. */
static uint32_t mapKey(uint32_t code, uint32_t type) {
    static const struct { uint8_t vk, base, shift; } marks[] = {{0xba,';',':'},{0xbb,'=','+'},{0xbc,',','<'},{0xbd,'-','_'},{0xbe,'.','>'},
        {0xbf,'/','?'},{0xc0,'`','~'},{0xdb,'[','{'},{0xdc,'\\','|'},{0xdd,']','}'},{0xde,'\'','"'}};
    if (type == 2 || type == 5) {               // the character, 5 with Shift (5 is ours)
        if (code >= '0' && code <= '9') return type == 5 ? (uint32_t)")!@#$%^&*("[code - '0'] : code;
        for (size_t i = 0; i < sizeof marks / sizeof *marks; ++i) if (marks[i].vk == code) return type == 5 ? marks[i].shift : marks[i].base;
        return (code >= 'A' && code <= 'Z') || code == 8 || code == 9 || code == 13 || code == 27 || code == 32 ? code : 0;
    }
    if ((type == 0 || type == 4) && code == 0xa1) return 54;
    for (int hid = UIKeyboardHIDUsageKeyboardA; hid <= UIKeyboardHIDUsageKeyboardRightAlt; ++hid) {
        uint8_t vk = 0, scan = 0;
        if (!hidToWin(hid, &vk, &scan)) continue;
        if ((type == 0 || type == 4) && (vk == code || (code >= 0xa0 && code <= 0xa5 && vk == 0x10 + (code - 0xa0) / 2))) return scan & 0x7f;
        if ((type == 1 || type == 3) && (scan & 0x7f) == (code & 0x7f) && vk != 0x2c && vk != 0x13) return vk;      // * and Num Lock have the same
    }
    return 0;
}
NATIVE(user32, MapVirtualKeyA, 2) { return mapKey(a[0], a[1]); }
NATIVE(user32, MapVirtualKeyW, 2) { return mapKey(a[0], a[1]); }
NATIVE(user32, ToAscii, 5) {        // key, scan code, the state of all keys, where the character goes
    const uint8_t *keys = a[2] ? P(a[2]) : pe2_vk;
    bool shift = keys[0x10] & 0x80, letter = a[0] >= 'A' && a[0] <= 'Z';
    uint32_t c = mapKey(a[0], shift && !letter ? 5 : 2);
    if (!c || !a[3] || (a[1] & 0x8000)) return 0;           // 0x8000: the key goes up
    if (letter && (keys[0x11] & 0x80)) c -= 64;
    else if (letter && shift == !!(keys[0x14] & 1)) c += 32;
    *(uint16_t *)P(a[3]) = (uint16_t)c;
    return 1;
}
NATIVE(user32, GetCursorPos, 1) {
    if (!a[0]) return 0;
    pthread_mutex_lock(&g_qlock);
    int32_t pt[2] = {g_cursor_x, g_cursor_y};
    pthread_mutex_unlock(&g_qlock);
    memcpy(P(a[0]), pt, sizeof(pt));
    return 1;
}
NATIVE(user32, SetCursorPos, 2) {
    pthread_mutex_lock(&g_qlock);
    bool moves = g_cursor_x != (int32_t)a[0] || g_cursor_y != (int32_t)a[1];
    g_cursor_x = (int32_t)a[0]; g_cursor_y = (int32_t)a[1];
    bool wasRecentering=g_seen.count>=4;
    pointer_set(&g_seen, g_cursor_x, g_cursor_y, CACurrentMediaTime());
    if (wasRecentering!=(g_seen.count>=4)) requestMouseMode();
    pthread_mutex_unlock(&g_qlock);
#if TARGET_OS_MACCATALYST
    if (moves) pointerSet((int32_t)a[0], (int32_t)a[1]);     // a program that sets the place it was told moves nothing
#endif
    (void)moves;
    return 1;
}
NATIVE(user32, GetInputState, 0) {
    pthread_mutex_lock(&g_qlock);
    bool any = false;
    for (size_t i = 0; i < g_qcount; ++i)
        if (g_queue[i].message == 0xff || (g_queue[i].message >= 0x200 && g_queue[i].message <= 0x20e) ||
            (g_queue[i].message >= 0x100 && g_queue[i].message <= 0x108)) { any = true; break; }
    pthread_mutex_unlock(&g_qlock);
    return any;
}
NATIVE(user32, ShowCursor, 1) {
    pthread_mutex_lock(&g_qlock);
    int n=(g_cursor_show_count+=a[0]?1:-1);
    pthread_mutex_unlock(&g_qlock);
    requestMouseMode(); return (uint32_t)n;
}
/* DEVMODEA and DEVMODEW differ in the length of their two names */
static uint32_t displayMode(const uint32_t *a, uint32_t names) {
    uint32_t w = g_display_w, h = g_display_h, m[MODES_ROOM][2];
    if (!a[2]) return 0;
    if (a[1] < 0xfffffffeu) {
        if (a[1] >= (uint32_t)usual_modes((int)g_screen_w, (int)g_screen_h, daisy_lines_told(), MODES_D3D, m)) return 0;
        w = m[a[1]][0]; h = m[a[1]][1];
    }
    uint8_t *d = P(a[2]);
    uint32_t fields = 0x5c0000, bits = 32, v[4] = {w, h, 0, (uint32_t)daisy_refresh()};
    uint16_t size = (uint16_t)(92 + 2 * names);
    memcpy(d + names + 4, &size, 2); memcpy(d + names + 8, &fields, 4);
    memcpy(d + 2 * names + 40, &bits, 4); memcpy(d + 2 * names + 44, v, sizeof v);
    return 1;
}
NATIVE(user32, EnumDisplaySettingsA, 3) { return displayMode(a, 32); }
NATIVE(user32, EnumDisplaySettingsW, 3) { return displayMode(a, 64); }
NATIVE(user32, ChangeDisplaySettingsA, 2) {
    if (!a[0]) { g_display_w = g_screen_w; g_display_h = g_screen_h; return 0; }
    const uint8_t *mode = P(a[0]);
    uint16_t sz = 0; memcpy(&sz, mode + 36, sizeof(sz));
    if (sz < 116) return (uint32_t)-5;
    uint32_t dims[2]; memcpy(dims, mode + 108, sizeof(dims));
    if (!dims[0] || !dims[1] || dims[0] > 4096 || dims[1] > 4096) return (uint32_t)-2;
    if (!(a[1] & 2)) { g_display_w = dims[0]; g_display_h = dims[1]; }
    return 0;
}
NATIVE(user32, LoadCursorA, 2) { if (!a[0] && a[1] >= 32512 && a[1] <= 32651) return 0x30000u + a[1]; set_last_error(1814); return 0; }
NATIVE(user32, LoadCursorW, 2) { return n_user32_LoadCursorA(a); }
NATIVE(user32, LoadIconA, 2) {
    if (a[0] && a[1] && pe2_find_resource(a[0], a[1], 14, NULL)) return 0x40000u + (a[1] & 0xffffu);
    if (!a[0] && a[1] >= 32512 && a[1] <= 32518) return 0x40000u + a[1];
    set_last_error(1814);
    return 0;
}
NATIVE(user32, LoadIconW, 2) { return n_user32_LoadIconA(a); }
/* Handles only, as LoadIcon and LoadCursor give: nothing draws them. */
NATIVE(user32, LoadImageA, 6) {
    uint32_t b[2] = {a[0], a[1]};
    if (!(a[5] & 0x10) && a[2] == 1) return n_user32_LoadIconA(b);          // not LR_LOADFROMFILE
    if (!(a[5] & 0x10) && a[2] == 2) return n_user32_LoadCursorA(b);
    set_last_error(1814);
    return 0;
}
NATIVE(user32, LoadImageW, 6) { return n_user32_LoadImageA(a); }
/* A string table has 16 strings to a block, each with its length in front. */
static const uint16_t *stringResource(uint32_t module, uint32_t id, uint32_t *length) {
    extern uint32_t pe2_exe_base;
    uint32_t base = module ? module : pe2_exe_base, r = pe2_find_resource(base, ((id & 0xffff) >> 4) + 1, 6, NULL);
    *length = 0;
    if (!r) { set_last_error(1814); return NULL; }
    const uint16_t *s = P(base + *(uint32_t *)P(r));
    for (uint32_t i = 0; i < (id & 15); ++i) s += 1 + *s;
    *length = *s;
    return s + 1;
}
NATIVE(user32, LoadStringW, 4) {
    uint32_t n;
    const uint16_t *s = stringResource(a[0], a[1], &n);
    if (!s || !a[2]) return 0;
    if (!a[3]) { *(uint32_t *)P(a[2]) = A32(s); return n; }       // a size of 0 asks where the string is
    uint16_t *o = P(a[2]);
    n = MIN(n, a[3] - 1);
    memcpy(o, s, 2 * n); o[n] = 0;
    return n;
}
NATIVE(user32, LoadStringA, 4) {
    uint32_t n;
    const uint16_t *s = stringResource(a[0], a[1], &n);
    if (!s || !a[2] || !a[3]) return 0;
    char *o = P(a[2]);
    n = MIN(n, a[3] - 1);
    for (uint32_t i = 0; i < n; ++i) o[i] = s[i] < 256 ? (char)s[i] : '?';
    o[n] = 0;
    return n;
}
NATIVE(user32, FindWindowA, 2) {
    if (a[1]) return 0;
    NSString *cls = a[0] >= 0x10000 ? ansiText(a[0], -1) : @"";
    for (size_t i = 0; i < sizeof(g_windows) / sizeof(*g_windows); ++i) {
        const GuestWindow *w = &g_windows[i];
        if (!w->handle || w->parent) continue;
        if (!a[0]) return w->handle;
        for (unsigned j = 0; j < g_class_count; ++j)
            if (w->proc == g_classes[j].proc && classMatches(j, a[0], cls)) return w->handle;
    }
    return 0;
}
NATIVE(user32, FindWindowW, 2) { return a[1] ? 0 : n_user32_FindWindowA(a); }

static uint32_t showMessageBox(NSString *title, NSString *message, uint32_t flags) {
    // On one line: tools/port_setup.py why shows it to the person when the game has closed
    NSString *said = [[NSString stringWithFormat:@"%@ | %@", title ?: @"", message ?: @""] stringByReplacingOccurrencesOfString:@"\r" withString:@""];
    fprintf(stderr, "pe2: the game says: %.900s\n", [said stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block uint32_t choice = 1;
    unsigned style = flags & 0xfu;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
        void (^add)(NSString *, uint32_t, UIAlertActionStyle) = ^(NSString *n, uint32_t v, UIAlertActionStyle s) {
            [alert addAction:[UIAlertAction actionWithTitle:n style:s handler:^(UIAlertAction *act) {
                choice = v;
                dispatch_semaphore_signal(done);
            }]];
        };
        switch (style) {
            case 1: add(@"OK", 1, UIAlertActionStyleDefault); add(@"Cancel", 2, UIAlertActionStyleCancel); break;
            case 2: add(@"Abort", 3, UIAlertActionStyleDestructive); add(@"Retry", 4, UIAlertActionStyleDefault); add(@"Ignore", 5, UIAlertActionStyleDefault); break;
            case 3: add(@"Yes", 6, UIAlertActionStyleDefault); add(@"No", 7, UIAlertActionStyleDefault); add(@"Cancel", 2, UIAlertActionStyleCancel); break;
            case 4: add(@"Yes", 6, UIAlertActionStyleDefault); add(@"No", 7, UIAlertActionStyleCancel); break;
            case 5: add(@"Retry", 4, UIAlertActionStyleDefault); add(@"Cancel", 2, UIAlertActionStyleCancel); break;
            case 6: add(@"Cancel", 2, UIAlertActionStyleCancel); add(@"Try Again", 10, UIAlertActionStyleDefault); add(@"Continue", 11, UIAlertActionStyleDefault); break;
            default: add(@"OK", 1, UIAlertActionStyleDefault); break;
        }
        UIViewController *presenter = g_root_view.window.rootViewController;
        if (presenter && !presenter.presentedViewController) [presenter presentViewController:alert animated:YES completion:nil];
        else dispatch_semaphore_signal(done);
    });
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return choice;
}
/* ---- the windows that open and save a file: the picker of iOS (runtime/file_panel.h) ---- */
static uint32_t chooseFile(uint32_t *o, BOOL wide, BOOL save) {       // OPENFILENAME
    static const NSUInteger most = 32768;
    NSString *(^text)(uint32_t) = ^NSString *(uint32_t p) { return p ? wide ? wideText(p, -1) : ansiText(p, -1) : nil; };
    NSMutableArray *filter = [NSMutableArray array];
    for (uint32_t p = o[3]; p && (wide ? *(uint16_t *)P(p) : *(uint8_t *)P(p)); ) { [filter addObject:text(p) ?: @""]; p += wide ? 2 * (uint32_t)wlen(P(p)) + 2 : (uint32_t)strlen(P(p)) + 1; }
    NSArray *endings = panel_filter(filter); NSString *ending = text(o[15]);
    NSArray<NSString *> *paths = panel_paths(panel_ask(^{ return g_root_view.window.rootViewController; }, save, (o[13] & 0x200) != 0, NO, endings, panel_name(text(o[7]), ending.length ? ending : endings.firstObject)));
    fprintf(stderr, "pe2: a file window: %s\n", paths.count ? "chosen" : "cancelled");
    if (!paths.count || !o[7]) return 0;
    // Z: is the device's own root (win2host). Several files: their folder, then their names
    NSString *(^its)(NSString *) = ^(NSString *p) { return [@"Z:" stringByAppendingString:[p stringByReplacingOccurrencesOfString:@"/" withString:@"\\"]]; };
    NSMutableArray *parts = [NSMutableArray array];
    if (paths.count == 1) [parts addObject:its(paths[0])];
    else { [parts addObject:its(paths[0].stringByDeletingLastPathComponent)]; for (NSString *p in paths) [parts addObject:p.lastPathComponent]; }
    NSMutableData *all = [NSMutableData data];
    NSUInteger unit = wide ? 2 : 1; const uint16_t none = 0;
    for (NSString *p in parts) { [all appendData:[p dataUsingEncoding:wide ? NSUTF16LittleEndianStringEncoding : NSUTF8StringEncoding]]; [all appendBytes:&none length:unit]; }
    if (paths.count > 1) [all appendBytes:&none length:unit];
    if (all.length / unit > MIN((NSUInteger)o[8], most)) return 0;
    memcpy(P(o[7]), all.bytes, all.length);
    NSUInteger (^size)(NSString *) = ^NSUInteger(NSString *s) { return wide ? s.length : [s lengthOfBytesUsingEncoding:NSUTF8StringEncoding]; };
    NSString *first = parts[0], *name = paths[0].lastPathComponent;
    NSUInteger at = paths.count > 1 ? size(first) + 1 : size(first) - size(name);
    ((uint16_t *)o)[28] = (uint16_t)at;                                 // where the name is, and its ending
    ((uint16_t *)o)[29] = name.pathExtension.length ? (uint16_t)(at + size(name) - size(name.pathExtension)) : 0;
    if (o[9] && size(name) < o[10]) { NSData *d = [name dataUsingEncoding:wide ? NSUTF16LittleEndianStringEncoding : NSUTF8StringEncoding]; memcpy(P(o[9]), d.bytes, d.length); memcpy((char *)P(o[9]) + d.length, &none, unit); }
    return 1;
}
NATIVE(comdlg32, GetOpenFileNameA, 1) { return chooseFile(P(a[0]), NO, NO); }
NATIVE(comdlg32, GetOpenFileNameW, 1) { return chooseFile(P(a[0]), YES, NO); }
NATIVE(comdlg32, GetSaveFileNameA, 1) { return chooseFile(P(a[0]), NO, YES); }
NATIVE(comdlg32, GetSaveFileNameW, 1) { return chooseFile(P(a[0]), YES, YES); }
NATIVE(comdlg32, CommDlgExtendedError, 0) { return 0; }

NATIVE(user32, MessageBoxA, 4) { return showMessageBox(ansiText(a[2], -1), ansiText(a[1], -1), a[3]); }
NATIVE(user32, MessageBoxW, 4) { return showMessageBox(wideText(a[2], -1), wideText(a[1], -1), a[3]); }

static void destroyWindowImpl(GuestWindow *w) {
    if (w->destroying) return;
    w->destroying = true;
    uint32_t handle = w->handle;
    sendWindowMessage(w, WM_DESTROY, 0, 0);
    for (size_t i = 0; i < sizeof(g_windows) / sizeof(*g_windows); ++i)
        if (g_windows[i].handle && g_windows[i].parent == handle) destroyWindowImpl(&g_windows[i]);
    sendWindowMessage(w, WM_NCDESTROY, 0, 0);
    *w = (GuestWindow){0};
    if (g_active_hwnd == handle) g_active_hwnd = 0;
    validatePaint(handle);
    pe2_ios_drop_gdi_surface(handle);
    dispatch_async(dispatch_get_main_queue(), ^{
        [g_views[@(handle)] removeFromSuperview];
        [g_views removeObjectForKey:@(handle)];
        [g_paint_labels removeObjectForKey:@(handle)];
    });
}
NATIVE(user32, DestroyWindow, 1) {
    GuestWindow *w = windowFor(a[0]);
    if (!w) { set_last_error(1400); return 0; }
    destroyWindowImpl(w);
    return 1;
}
NATIVE(user32, DefWindowProcA, 4) {
    if (a[1] == WM_NCCREATE) return 1;
    GuestWindow *w = windowFor(a[0]);
    if (w && a[1] == WM_CLOSE) destroyWindowImpl(w);
    return 0;
}
/* A subclass often consumes only a few messages. Forward the rest (including
   mouse movement) to the previous guest procedure, just as on the Mac. */
NATIVE(user32, CallWindowProcA, 5) {
    if (!a[0]) return 0;
    if (isDefaultProc(a[0]))
        return n_user32_DefWindowProcA(a + 1);
    return (uint32_t)pe2_callback(a[0], a + 1, 4);
}
NATIVE(user32, CallWindowProcW, 5) { return n_user32_CallWindowProcA(a); }
NATIVE(user32, DefWindowProcW, 4) { return n_user32_DefWindowProcA(a); }

NATIVE(user32, ShowWindow, 2) {
    GuestWindow *w = windowFor(a[0]);
    if (!w) return 0;
    bool wasVis = w->visible, show = a[1] != 0;
    w->visible = show;
    uint32_t handle = a[0];
    dispatch_async(dispatch_get_main_queue(), ^{ g_views[@(handle)].hidden = !show; });
    if (show && !wasVis) {
        uint32_t sz = (uint16_t)w->width | ((uint32_t)(uint16_t)w->height << 16);
        sendWindowMessage(w, WM_SIZE, 0, sz);
        if (w->handle && !w->parent) postMessage((GuestMessage){.window = handle, .message = WM_PAINT});
    }
    return wasVis;
}
NATIVE(user32, UpdateWindow, 1) {
    GuestWindow *w = windowFor(a[0]);
    if (!w) { set_last_error(1400); return 0; }
    if (w->visible && validatePaint(a[0])) sendWindowMessage(w, WM_PAINT, 0, 0);
    return 1;
}
NATIVE(user32, SendMessageA, 4) {
    GuestWindow *w = windowFor(a[0]);
    if (!w) return 0;
    if (a[1] == WM_SETFONT) {
        uint32_t fidx = a[2] - fontBase, handle = a[0];
        UIFont *f = fidx < g_font_count ? g_fonts[fidx] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIView *v = g_views[@(handle)];
            if ([v isKindOfClass:UIButton.class] && f) ((UIButton *)v).titleLabel.font = f;
        });
        return 0;
    }
    return sendWindowMessage(w, a[1], a[2], a[3]);
}
NATIVE(user32, SendMessageW, 4) { return n_user32_SendMessageA(a); }
NATIVE(user32, PostMessageA, 4) { postMessage((GuestMessage){.window = a[0], .message = a[1], .wparam = a[2], .lparam = a[3]}); return 1; }
NATIVE(user32, PostMessageW, 4) { return n_user32_PostMessageA(a); }
NATIVE(user32, GetMessageA, 4) {
    if (!a[0]) { set_last_error(87); return UINT32_MAX; }
    readMessage(P(a[0]), a, true, true);
    return ((GuestMessage *)P(a[0]))->message != WM_QUIT;
}
NATIVE(user32, GetMessageW, 4) { return n_user32_GetMessageA(a); }
NATIVE(user32, PeekMessageA, 5) { return a[0] && readMessage(P(a[0]), a, (a[4] & 1) != 0, false); }
NATIVE(user32, PeekMessageW, 5) { return n_user32_PeekMessageA(a); }
/* Games rest in this while they are not in front. Handles and messages wake different conditions, so with handles to
   watch it looks at them every 5 ms. */
static uint32_t waitForMessage(uint32_t n, uint32_t handles, uint32_t all, uint32_t ms) {
    double end = ms == UINT32_MAX ? INFINITY : CACurrentMediaTime() + ms / 1e3;
    for (;;) {
        if (n) {
            if (pe2_child_wait(n, P(handles), ms)) return UINT32_MAX;
            uint32_t r = pe2_wait_handles(n, P(handles), all, 0);
            if (r != 0x102) return r;
        }
        double left = end - CACurrentMediaTime();
        if (n) left = MIN(left, .005);
        pthread_mutex_lock(&g_qlock);
        if (!g_qcount && left > 0) {
            if (left == INFINITY) pthread_cond_wait(&g_qready, &g_qlock);
            else {
                struct timespec t = {(time_t)left, (long)((left - (time_t)left) * 1e9)};
                pthread_cond_timedwait_relative_np(&g_qready, &g_qlock, &t);
            }
        }
        bool any = g_qcount > 0;
        pthread_mutex_unlock(&g_qlock);
        if (any) return n;
        if (CACurrentMediaTime() >= end) return 0x102;
    }
}
NATIVE(user32, MsgWaitForMultipleObjects, 5) { return waitForMessage(a[0], a[1], a[2], a[3]); }
NATIVE(user32, MsgWaitForMultipleObjectsEx, 5) { return waitForMessage(a[0], a[1], a[4] & 1, a[2]); }
NATIVE(user32, TranslateMessage, 1) { return 0; }
NATIVE(user32, DispatchMessageA, 1) {
    if (!a[0]) return 0;
    const GuestMessage *m = P(a[0]);
    return sendWindowMessage(windowFor(m->window), m->message, m->wparam, m->lparam);
}
NATIVE(user32, DispatchMessageW, 1) { return n_user32_DispatchMessageA(a); }
NATIVE(user32, PostQuitMessage, 1) { postMessage((GuestMessage){.message = WM_QUIT, .wparam = a[0]}); return 0; }
NATIVE(user32, SetTimer, 4) { return a[1] ? a[1] : 1; }
NATIVE(user32, KillTimer, 2) { return 1; }

NATIVE(user32, BeginPaint, 2) {
    GuestWindow *w = windowFor(a[0]);
    if (!w || !a[1]) return 0;
    validatePaint(a[0]);
    uint32_t paint[16] = {a[0], 0, 0, 0, (uint32_t)w->width, (uint32_t)w->height};
    memcpy(P(a[1]), paint, sizeof(paint));
    return a[0];
}
NATIVE(user32, EndPaint, 2) { return windowFor(a[0]) != NULL && a[1] != 0; }

static uint32_t drawTextImpl(uint32_t hwnd, NSString *text, uint32_t rectAddr, uint32_t flags) {
    GuestWindow *w = windowFor(hwnd);
    if (!w || !rectAddr) return 0;
    const int32_t *r = P(rectAddr);
    CGRect rect = CGRectMake(r[0], r[1], MAX(0, (double)r[2] - r[0]), MAX(0, (double)r[3] - r[1]));
    uint32_t fidx = w->font - fontBase;
    UIFont *font = (fidx < g_font_count ? g_fonts[fidx] : nil) ?: [UIFont systemFontOfSize:12];
    if (flags & 0x400) return (uint32_t)ceil(font.lineHeight);
    if (flags & 0x20) {
        CGFloat lh = MIN(ceil(font.lineHeight), rect.size.height);
        if (flags & 4) rect.origin.y += (rect.size.height - lh) / 2;
        else if (flags & 8) rect.origin.y += rect.size.height - lh;
        rect.size.height = lh;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *view = g_views[@(hwnd)];
        if (![view isKindOfClass:DaisyGuestPanel.class]) return;
        UILabel *label = g_paint_labels[@(hwnd)];
        if (!label) {
            label = [UILabel new];
            label.userInteractionEnabled = NO;
            label.textColor = UIColor.whiteColor;
            g_paint_labels[@(hwnd)] = label;
            [((DaisyGuestPanel *)view).canvas addSubview:label];
        }
        label.frame = rect;
        label.font = font;
        label.text = text;
        label.textAlignment = (flags & 1) ? NSTextAlignmentCenter : ((flags & 2) ? NSTextAlignmentRight : NSTextAlignmentLeft);
        label.numberOfLines = (flags & 0x20) ? 1 : 0;
    });
    return (uint32_t)ceil(font.lineHeight);
}
NATIVE(user32, DrawTextA, 5) { return drawTextImpl(a[0], ansiText(a[1], (int32_t)a[2]), a[3], a[4]); }
NATIVE(user32, DrawTextW, 5) { return drawTextImpl(a[0], wideText(a[1], (int32_t)a[2]), a[3], a[4]); }
