/* What a Mac game finds in place of the parts of macOS that iOS lacks. docs/MAC-GAMES.md describes the whole.
 *
 * The game's own code runs as it is. Its libraries' names all lead to this one (tools/mac_image.py), which passes on what
 * iOS has and defines the rest. A symbol defined here also wins over the one of iOS with the same name, for the game only. */
#pragma once
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreVideo/CoreVideo.h>
#import <mach/mach_time.h>

#define SAY(...) kit_say([NSString stringWithFormat:__VA_ARGS__])
void kit_say(NSString *line);
void kit_once(NSString *line);                      /* each line one time */
BOOL kit_from_game(const void *address);            /* code of the game, not of iOS or Transplant */
void *kit_real(const char *name);                   /* iOS's function where this library has one of the same name */
void kit_swap(Class cls, SEL sel, IMP (^with)(IMP old));
void kit_metal(void);
void kit_frames(void); void kit_pads(void); void kit_commands(id work);        /* Controls.m */
BOOL kit_waits(void); void kit_wait(void);          /* the library is open over the game, or the app is in the background */
void kit_active(BOOL on); void kit_sound(BOOL on);
void kit_tell(dispatch_block_t news); void kit_news(void);  /* what a game hears between its events: never while it stands still in the middle of a frame */
void kit_press(unsigned short code, BOOL down, NSString *text, NSString *plain); void kit_button(int which, BOOL down); BOOL kit_shift(void);
int kit_tap(UIWindow *from, CGPoint at, int right); int kit_scroll(UIWindow *from, CGPoint at, double by); int kit_where(UIWindow *to, CGPoint *at);
void kit_move(double dx, double dy); void kit_wheel(int notches); int kit_presses(NSSet<UIPress *> *presses, BOOL down);
void kit_capture(BOOL on); void kit_show_pointer(BOOL on);
void kit_forward(void);
void kit_prefs(void); void kit_keep_prefs(void);     /* Prefs.m */
void kit_want_pad(void);                            /* the game looked for a controller */
BOOL kit_own_pad(id controller);                    /* the one on the screen, of Apple's kind */
void kit_hid_other(void);                           /* the game uses Apple's controllers: Hid.m has none for it */
void kit_leave(int code) __attribute__((noreturn)); /* the game is over: what exit does on a Mac, then back to the library */
void kit_rest(void); void kit_silence(void); void kit_stop_links(void);        /* what the game leaves running stands still */
void kit_wake(void);                                /* any thread: the main one looks for events again */
void kit_check_leave(void);                         /* on the main thread: whether another thread ended the game */
extern NSURL *kit_app, *kit_data;                   /* the game's folder in the package, and where it can write */

typedef CGRect NSRect; typedef CGPoint NSPoint; typedef CGSize NSSize;
#define NSMakeRect CGRectMake
#define NSMakePoint CGPointMake
#define NSMakeSize CGSizeMake
#define NSZeroPoint CGPointZero
#define NSZeroSize CGSizeZero
#define NSZeroRect CGRectZero

/* A message that nobody wrote an answer for is logged once and answered with zero. respondsToSelector: still says no. */
@interface KitObject : NSObject
@end
id kit_nothing(NSString *cls, SEL sel, BOOL isClass);

@class NSWindow, NSView, NSScreen, NSCursor, NSMenu, NSGraphicsContext, NSImage;

typedef NS_ENUM(NSUInteger, NSEventType) {
    NSEventTypeLeftMouseDown = 1, NSEventTypeLeftMouseUp, NSEventTypeRightMouseDown, NSEventTypeRightMouseUp, NSEventTypeMouseMoved,
    NSEventTypeLeftMouseDragged, NSEventTypeRightMouseDragged, NSEventTypeMouseEntered, NSEventTypeMouseExited, NSEventTypeKeyDown,
    NSEventTypeKeyUp, NSEventTypeFlagsChanged, NSEventTypeAppKitDefined, NSEventTypeSystemDefined, NSEventTypeApplicationDefined,
    NSEventTypePeriodic, NSEventTypeCursorUpdate, NSEventTypeScrollWheel = 22, NSEventTypeOtherMouseDown = 25, NSEventTypeOtherMouseUp,
    NSEventTypeOtherMouseDragged };

@interface NSEvent : KitObject <NSCopying>
@property(nonatomic) NSEventType type;
@property(nonatomic) NSUInteger modifierFlags;
@property(nonatomic) NSTimeInterval timestamp;
@property(nonatomic) NSPoint locationInWindow, screenPoint;
@property(nonatomic) NSInteger windowNumber, clickCount, buttonNumber, eventNumber, data1, data2;
@property(nonatomic) short subtype;
@property(nonatomic) unsigned short keyCode;
@property(nonatomic, copy) NSString *characters, *charactersIgnoringModifiers;
@property(nonatomic, getter=isARepeat) BOOL aRepeat;
@property(nonatomic) CGFloat deltaX, deltaY, deltaZ;
@property(nonatomic) float pressure;
@property(nonatomic) NSUInteger phase, momentumPhase;
@property(nonatomic) BOOL hasPreciseScrollingDeltas;
@property(nonatomic, readonly) NSWindow *window;
+ (NSUInteger)pressedMouseButtons;
@end

@interface NSResponder : KitObject
@property(nonatomic, unsafe_unretained) NSResponder *nextResponder;
@property(nonatomic, strong) NSMenu *menu;
@end

@interface NSApplication : NSResponder
@property(nonatomic, unsafe_unretained) id delegate;
@property(nonatomic, strong) NSMenu *mainMenu, *windowsMenu, *servicesMenu, *helpMenu;
@property(nonatomic, strong) NSImage *applicationIconImage;
@property(nonatomic, readonly) NSArray<NSWindow *> *windows, *orderedWindows;
@property(nonatomic, readonly) NSWindow *keyWindow, *mainWindow;
@property(nonatomic, readonly, getter=isActive) BOOL active;
@property(nonatomic, readonly, getter=isRunning) BOOL running;
@property(nonatomic, strong) NSEvent *currentEvent;
+ (NSApplication *)sharedApplication;
- (void)finishLaunching;
- (NSWindow *)windowWithNumber:(NSInteger)number;
- (void)sendEvent:(NSEvent *)event;
- (void)postEvent:(NSEvent *)event atStart:(BOOL)first;
@end
extern NSApplication *NSApp;

@interface NSWindow : NSResponder
@property(nonatomic) NSRect frame;
@property(nonatomic, strong) NSView *contentView;
@property(nonatomic, unsafe_unretained) id delegate;
@property(nonatomic, copy) NSString *title;
@property(nonatomic) NSUInteger styleMask, collectionBehavior, tabbingMode;
@property(nonatomic) NSInteger level;
@property(nonatomic, strong) NSResponder *firstResponder;
@property(nonatomic, readonly) NSInteger windowNumber;
@property(nonatomic, readonly, getter=isVisible) BOOL visible;
@property(nonatomic, readonly, getter=isKeyWindow) BOOL keyWindow;
@property(nonatomic) BOOL acceptsMouseMovedEvents, ignoresMouseEvents, releasedWhenClosed, hasShadow, opaque, restorable;
@property(nonatomic) CGFloat alphaValue;
@property(nonatomic) NSSize minSize, maxSize, contentMinSize, contentMaxSize, contentAspectRatio, aspectRatio, contentResizeIncrements;
- (void)sendEvent:(NSEvent *)event;
- (void)setFrame:(NSRect)frame display:(BOOL)display;
- (void)orderOut:(id)sender;
- (void)makeKeyAndOrderFront:(id)sender;
- (void)displayIfNeeded;
- (void)close;
@end

@interface NSPanel : NSWindow
@end

@interface NSView : NSResponder
@property(nonatomic) NSRect frame, bounds;
@property(nonatomic, readonly) NSArray<NSView *> *subviews;
@property(nonatomic, unsafe_unretained, readonly) NSView *superview;
@property(nonatomic, unsafe_unretained, readonly) NSWindow *window;
@property(nonatomic) BOOL wantsLayer, needsDisplay, autoresizesSubviews, postsFrameChangedNotifications, wantsBestResolutionOpenGLSurface;
@property(nonatomic, strong) CALayer *layer;
@property(nonatomic) NSUInteger autoresizingMask;
@property(nonatomic, getter=isHidden) BOOL hidden;
@property(nonatomic) CGFloat alphaValue;
- (instancetype)initWithFrame:(NSRect)frame;
- (CALayer *)makeBackingLayer;
- (BOOL)isFlipped;
- (NSView *)hitTest:(NSPoint)point;
- (void)addSubview:(NSView *)view;
- (void)removeFromSuperview;
@end

@interface NSScreen : KitObject
+ (NSScreen *)mainScreen;
@property(nonatomic, readonly) NSRect frame;
@end

/* The one desktop. Its points are the game's pixels: a Mac without a Retina display. */
extern NSSize kit_desktop;
extern NSPoint kit_pointer;                         /* on it, up from the bottom left as in AppKit */
extern BOOL kit_captured;                           /* the game asked for movement instead of a pointer */
extern double kit_rate;                             /* of the device's screen */
void kit_open(UIView *in);                          /* the view that shows the desktop and takes touches and keys */
void kit_keyboard(BOOL show);
void kit_set_desktop(NSSize size);
void kit_pump(double seconds);
NSUInteger kit_flags(void);
BOOL kit_key_down(unsigned short key);
