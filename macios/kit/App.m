/* NSApplication, windows, views and events over UIKit. A window of the game is a tree of layers in one view of the app,
 * scaled so that the largest window fills the screen. */
#import "Kit.h"
#import <GameController/GameController.h>
#import "Keys.h"
#import "../../runtime/key_repeat.h"
#import <objc/runtime.h>
#import <objc/message.h>

NSApplication *NSApp;
NSSize kit_desktop;
NSPoint kit_pointer;
BOOL kit_captured;
double kit_rate = 60;
static NSMutableArray<NSEvent *> *queue;
static NSMutableArray<NSWindow *> *windows;         // front to back
static NSMutableArray *monitors;
static NSWindow *keyWindow;
static NSMutableSet<NSNumber *> *held;
static NSUInteger flags, buttons;
static NSMutableOrderedSet<NSString *> *idle;

#define OBJ(x) ((__bridge void *)(x))

// ---- an answer to every message -----------------------------------------------------------------------------------

typedef struct { double v[4]; } Zeros;
__attribute__((naked)) static void zero(void) { __asm__("mov x0, #0\n mov x1, #0\n movi d0, #0\n movi d1, #0\n movi d2, #0\n movi d3, #0\n ret"); }
@interface KitZero : NSObject
@end
@implementation KitZero
+ (BOOL)resolveInstanceMethod:(SEL)sel { return class_addMethod(self, sel, (IMP)zero, "@@:"); }
@end
id kit_nothing(NSString *cls, SEL sel, BOOL isClass) {
    static KitZero *z; static dispatch_once_t once;
    dispatch_once(&once, ^{ z = [KitZero new]; });
    kit_once([NSString stringWithFormat:@"unanswered %c[%@ %@]", isClass ? '+' : '-', cls, NSStringFromSelector(sel)]);
    return z;
}
@implementation KitObject
- (id)forwardingTargetForSelector:(SEL)sel { return kit_nothing(NSStringFromClass(self.class), sel, NO); }
+ (id)forwardingTargetForSelector:(SEL)sel { return kit_nothing(NSStringFromClass(self), sel, YES); }
@end

/* The Mac also adds methods to classes that iOS has: pictures of an NSBundle, drawing of an NSString. They are answered in
 * the same way, unless the object has an answer of its own for what it does not know. */
void kit_forward(void) {
    for (int k = 0; k < 2; k++) kit_swap(k ? object_getClass(NSObject.class) : NSObject.class, @selector(forwardingTargetForSelector:), ^IMP(IMP old) {
        return imp_implementationWithBlock(^id(id me, SEL sel) {
            id other = ((id (*)(id, SEL, SEL))old)(me, @selector(forwardingTargetForSelector:), sel);
            return other || [me methodSignatureForSelector:sel] ? other : kit_nothing(NSStringFromClass([me class]), sel, k);
        });
    });
}

// ---- events --------------------------------------------------------------------------------------------------------

NSUInteger kit_flags(void) { return flags; }
BOOL kit_key_down(unsigned short key) { @synchronized (held) { return [held containsObject:@(key)]; } }

@implementation NSEvent
- (id)copyWithZone:(NSZone *)zone { return self; }
- (NSWindow *)window { return [NSApp windowWithNumber:_windowNumber]; }
- (CGFloat)scrollingDeltaX { return _deltaX; }
- (CGFloat)scrollingDeltaY { return _deltaY; }
- (BOOL)isDirectionInvertedFromDevice { return NO; }
- (NSInteger)trackingNumber { return 0; }
- (void *)userData { return NULL; }
- (NSSet *)touchesMatchingPhase:(NSUInteger)phase inView:(id)view { return [NSSet set]; }
- (NSString *)charactersByApplyingModifiers:(NSUInteger)f { return f & (1 << 17) ? _charactersIgnoringModifiers.uppercaseString : _charactersIgnoringModifiers; }
- (void *)CGEvent { return OBJ(self); }
- (const void *)eventRef { return OBJ(self); }
- (NSUInteger)associatedEventsMask { return 0; }
+ (NSEvent *)eventWithCGEvent:(void *)event { id e = (__bridge id)event; return [e isKindOfClass:self] ? e : nil; }
+ (NSEvent *)eventWithEventRef:(const void *)event { return [self eventWithCGEvent:(void *)event]; }
+ (NSPoint)mouseLocation { return kit_pointer; }
+ (NSUInteger)pressedMouseButtons { return buttons; }
+ (NSUInteger)modifierFlags { return flags; }
+ (NSTimeInterval)doubleClickInterval { return 0.35; }
+ (NSTimeInterval)keyRepeatDelay { return 0.4; }
+ (NSTimeInterval)keyRepeatInterval { return 0.05; }
+ (BOOL)isMouseCoalescingEnabled { return NO; }
+ (void)setMouseCoalescingEnabled:(BOOL)on { }
+ (NSEvent *)of:(NSEventType)type at:(NSPoint)p flags:(NSUInteger)f time:(NSTimeInterval)t window:(NSInteger)w {
    NSEvent *e = [NSEvent new];
    e.type = type; e.locationInWindow = p; e.modifierFlags = f; e.timestamp = t; e.windowNumber = w;
    return e;
}
+ (NSEvent *)otherEventWithType:(NSEventType)type location:(NSPoint)p modifierFlags:(NSUInteger)f timestamp:(NSTimeInterval)t windowNumber:(NSInteger)w
                        context:(id)c subtype:(short)s data1:(NSInteger)a data2:(NSInteger)b {
    NSEvent *e = [self of:type at:p flags:f time:t window:w];
    e.subtype = s; e.data1 = a; e.data2 = b;
    return e;
}
+ (NSEvent *)mouseEventWithType:(NSEventType)type location:(NSPoint)p modifierFlags:(NSUInteger)f timestamp:(NSTimeInterval)t windowNumber:(NSInteger)w
                        context:(id)c eventNumber:(NSInteger)n clickCount:(NSInteger)clicks pressure:(float)pressure {
    NSEvent *e = [self of:type at:p flags:f time:t window:w];
    e.eventNumber = n; e.clickCount = clicks; e.pressure = pressure;
    return e;
}
+ (NSEvent *)keyEventWithType:(NSEventType)type location:(NSPoint)p modifierFlags:(NSUInteger)f timestamp:(NSTimeInterval)t windowNumber:(NSInteger)w
                      context:(id)c characters:(NSString *)s charactersIgnoringModifiers:(NSString *)plain isARepeat:(BOOL)again keyCode:(unsigned short)key {
    NSEvent *e = [self of:type at:p flags:f time:t window:w];
    e.characters = s; e.charactersIgnoringModifiers = plain; e.aRepeat = again; e.keyCode = key;
    return e;
}
+ (id)addLocalMonitorForEventsMatchingMask:(NSUInteger)mask handler:(NSEvent *(^)(NSEvent *))block {
    id m = @[@(mask), [block copy]];
    monitors = [monitors ?: @[] mutableCopy];
    [monitors addObject:m];
    return m;
}
+ (id)addGlobalMonitorForEventsMatchingMask:(NSUInteger)mask handler:(id)block { return NSNull.null; }     // other apps' events
+ (void)removeMonitor:(id)m { monitors = [monitors mutableCopy]; [monitors removeObjectIdenticalTo:m]; }
@end

static void nothing(void *u) { }
/* Waking a run loop does not make it return, a source with work does. */
void kit_wake(void) {
    static CFRunLoopSourceRef news; static dispatch_once_t once;
    dispatch_once(&once, ^{ CFRunLoopSourceContext c = {.perform = nothing}; news = CFRunLoopSourceCreate(NULL, 0, &c); CFRunLoopAddSource(CFRunLoopGetMain(), news, kCFRunLoopDefaultMode); });
    CFRunLoopSourceSignal(news);
    CFRunLoopWakeUp(CFRunLoopGetMain());
}
static void enqueue(NSEvent *e) { @synchronized (queue) { [queue addObject:e]; } kit_wake(); }
static NSEvent *event(NSEventType type) {
    NSPoint o = keyWindow ? keyWindow.frame.origin : NSZeroPoint;
    NSEvent *e = [NSEvent of:type at:NSMakePoint(kit_pointer.x - o.x, kit_pointer.y - o.y) flags:flags time:NSProcessInfo.processInfo.systemUptime window:keyWindow.windowNumber];
    e.screenPoint = kit_pointer;
    return e;
}
static void key(unsigned short code, BOOL down, NSString *text, NSString *plain, BOOL again) {
    @synchronized (held) { if (down) [held addObject:@(code)]; else [held removeObject:@(code)]; }
    NSUInteger bit = kit_modifier(code);
    if (bit) {
        if (code == 57) flags ^= down ? bit : 0; else flags = down ? flags | bit : flags & ~bit;
        // a side of a key has its own low bit, and both sides share the high one
        flags = (flags & ~(NSUInteger)0x1E0000) | (flags & 0x6 ? 1 << 17 : 0) | (flags & 0x2001 ? 1 << 18 : 0) | (flags & 0x60 ? 1 << 19 : 0) | (flags & 0x18 ? 1 << 20 : 0);
    }
    if (!bit && flags & 1 << 17 && code == 48) text = plain = @"\x19";                       // Tab with Shift
    unichar letter = !bit && flags & 1 << 18 ? kit_letter(code, NO) : 0;
    if (letter >= 'a' && letter <= 'z') text = [NSString stringWithFormat:@"%c", letter & 31];   // with Control: no letter to type
    NSEvent *e = event(bit ? NSEventTypeFlagsChanged : down ? NSEventTypeKeyDown : NSEventTypeKeyUp);
    e.keyCode = code; e.characters = text ?: @""; e.charactersIgnoringModifiers = plain ?: @""; e.aRepeat = again;
    enqueue(e);
}
/* A key that can be held: a real one, or one of the deck. */
static void press(unsigned short code, BOOL down, NSString *text, NSString *plain) {
    key(code, down, text, plain, NO);
    key_repeats(code, down, kit_modifier(code) != 0, ^{
        @synchronized (held) { if (![held containsObject:@(code)]) return 0; }
        key(code, YES, text, plain, YES);
        return 1;
    });
}
static void pointer(NSPoint to, BOOL drag, CGFloat dx, CGFloat dy) {
    if (!kit_captured) kit_pointer = NSMakePoint(MIN(MAX(to.x, 0), kit_desktop.width - 1), MIN(MAX(to.y, 0), kit_desktop.height - 1));
    NSEvent *e = event(!drag ? NSEventTypeMouseMoved : buttons & 1 ? NSEventTypeLeftMouseDragged : buttons & 2 ? NSEventTypeRightMouseDragged : NSEventTypeMouseMoved);
    e.deltaX = dx; e.deltaY = dy; e.buttonNumber = buttons & 1 ? 0 : 1;
    enqueue(e);
}
static void button(int which, BOOL down) {
    static NSTimeInterval last; static NSPoint where; static int clicks = 1;
    if (((buttons >> which) & 1) == down) return;
    buttons = down ? buttons | 1u << which : buttons & ~(1u << which);
    if (down) {
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        clicks = now - last < 0.35 && hypot(where.x - kit_pointer.x, where.y - kit_pointer.y) < 20 ? clicks + 1 : 1;
        last = now; where = kit_pointer;
    }
    NSEvent *e = event(which == 0 ? (down ? NSEventTypeLeftMouseDown : NSEventTypeLeftMouseUp) : which == 1 ? (down ? NSEventTypeRightMouseDown : NSEventTypeRightMouseUp)
                                  : (down ? NSEventTypeOtherMouseDown : NSEventTypeOtherMouseUp));
    e.buttonNumber = which; e.clickCount = clicks; e.pressure = down;
    enqueue(e);
}

// ---- responders ----------------------------------------------------------------------------------------------------

@implementation NSResponder
#define PASS(name) - (void)name:(NSEvent *)e { [self.nextResponder name:e]; }
PASS(mouseDown) PASS(mouseUp) PASS(mouseMoved) PASS(mouseDragged) PASS(rightMouseDown) PASS(rightMouseUp) PASS(rightMouseDragged)
PASS(otherMouseDown) PASS(otherMouseUp) PASS(otherMouseDragged) PASS(scrollWheel) PASS(keyDown) PASS(keyUp) PASS(flagsChanged)
PASS(mouseEntered) PASS(mouseExited) PASS(cursorUpdate) PASS(magnifyWithEvent) PASS(rotateWithEvent) PASS(swipeWithEvent)
PASS(touchesBeganWithEvent) PASS(touchesMovedWithEvent) PASS(touchesEndedWithEvent) PASS(touchesCancelledWithEvent) PASS(pressureChangeWithEvent)
#undef PASS
- (instancetype)initWithCoder:(NSCoder *)c { return [self init]; }
- (BOOL)acceptsFirstResponder { return NO; }
- (BOOL)becomeFirstResponder { return YES; }
- (BOOL)resignFirstResponder { return YES; }
- (BOOL)performKeyEquivalent:(NSEvent *)e { return NO; }
- (BOOL)tryToPerform:(SEL)sel with:(id)what {
    for (NSResponder *r = self; r; r = r.nextResponder) if ([r respondsToSelector:sel]) { ((void (*)(id, SEL, id))objc_msgSend)(r, sel, what); return YES; }
    return NO;
}
- (void)doCommandBySelector:(SEL)sel { if ([self respondsToSelector:sel]) ((void (*)(id, SEL, id))objc_msgSend)(self, sel, nil); }
- (NSUndoManager *)undoManager { return nil; }
/* Text that keys make, and the commands of the keys that make none, as an input method on a Mac gives them. */
- (void)interpretKeyEvents:(NSArray<NSEvent *> *)events {
    for (NSEvent *e in events) {
        if (e.type != NSEventTypeKeyDown) continue;
        SEL command = e.keyCode == 48 && e.modifierFlags & 1 << 17 ? NSSelectorFromString(@"insertBacktab:") : kit_command(e.keyCode);
        if (command) { [self doCommandBySelector:command]; continue; }
        if (!e.characters.length || flags & (1 << 20) || [e.characters characterAtIndex:0] < 32) continue;
        if ([self respondsToSelector:@selector(insertText:replacementRange:)]) ((void (*)(id, SEL, id, NSRange))objc_msgSend)(self, @selector(insertText:replacementRange:), e.characters, NSMakeRange(NSNotFound, 0));
        else if ([self respondsToSelector:@selector(insertText:)]) [(id)self insertText:e.characters];
    }
}
@end

// ---- the application -----------------------------------------------------------------------------------------------

static void note(id object, NSString *name, id listener, SEL sel) {
    NSNotification *n = [NSNotification notificationWithName:name object:object];
    if (sel && [listener respondsToSelector:sel]) ((void (*)(id, SEL, id))objc_msgSend)(listener, sel, n);
    [NSNotificationCenter.defaultCenter postNotification:n];
}
#define NOTE(object, name, sel) note(object, @"NS" #name "Notification", [object delegate], @selector(sel))

void kit_pump(double seconds) {
    if (!NSThread.isMainThread) { if (seconds > 0) [NSThread sleepForTimeInterval:MIN(seconds, 0.01)]; return; }
    kit_check_leave();
    kit_wait();
    kit_news();
    double end = CACurrentMediaTime() + seconds;
    // Each source once, then wait for the next one if there is time
    while (CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, true) == kCFRunLoopRunHandledSource && CACurrentMediaTime() < end + 0.004) { }
    double left = end - CACurrentMediaTime();
    if (left > 0) { BOOL some; @synchronized (queue) { some = queue.count > 0; } if (!some) CFRunLoopRunInMode(kCFRunLoopDefaultMode, MIN(left, 0.25), true); }
    kit_check_leave();
}

@implementation NSApplication { BOOL _launched, _stop, _active, _running; NSInteger _modal; }
+ (NSApplication *)sharedApplication {
    if (!NSApp) { NSApp = [[self alloc] init]; }
    return NSApp;
}
- (instancetype)init { if ((self = [super init])) { if (!NSApp) NSApp = self; _active = YES; } return self; }
- (NSArray *)windows { return [windows copy]; }
- (NSArray *)orderedWindows { return [windows copy]; }
- (NSWindow *)keyWindow { return keyWindow; }
- (NSWindow *)mainWindow { return keyWindow; }
- (BOOL)isActive { return _active; }
- (BOOL)isHidden { return NO; }
- (BOOL)isRunning { return _running; }
- (NSWindow *)windowWithWindowNumber:(NSInteger)n { return [self windowWithNumber:n]; }
- (NSWindow *)windowWithNumber:(NSInteger)n { for (NSWindow *w in windows) if (w.windowNumber == n) return w; return nil; }
- (BOOL)setActivationPolicy:(NSInteger)p { return YES; }
- (NSInteger)activationPolicy { return 0; }
- (NSUInteger)presentationOptions { return 0; }
- (NSUInteger)currentSystemPresentationOptions { return 0; }
- (NSUInteger)occlusionState { return 2; }
- (NSInteger)userInterfaceLayoutDirection { return 0; }
- (void)activateIgnoringOtherApps:(BOOL)f { }
- (NSInteger)requestUserAttention:(NSInteger)kind { return 1; }
- (void)turn:(BOOL)on {
    if (on == _active) return;
    _active = on;
    if (!on) { NSSet *down; @synchronized (held) { down = [held copy]; } for (NSNumber *k in down) key(k.unsignedShortValue, NO, @"", @"", NO); for (int b = 0; b < 3; b++) button(b, NO); }
    if (on) NOTE(self, ApplicationDidBecomeActive, applicationDidBecomeActive:); else { NOTE(self, ApplicationWillResignActive, applicationWillResignActive:); NOTE(self, ApplicationDidResignActive, applicationDidResignActive:); }
    if (!keyWindow) return;
    if (on) NOTE(keyWindow, WindowDidBecomeKey, windowDidBecomeKey:); else NOTE(keyWindow, WindowDidResignKey, windowDidResignKey:);
}
- (void)finishLaunching {
    if (_launched) return;
    _launched = YES;
    NOTE(self, ApplicationWillFinishLaunching, applicationWillFinishLaunching:);
    NOTE(self, ApplicationDidFinishLaunching, applicationDidFinishLaunching:);
    NOTE(self, ApplicationDidBecomeActive, applicationDidBecomeActive:);
}
- (void)run {
    BOOL outer = _running;
    _running = YES; _stop = NO;
    [self finishLaunching];                         // a game may stop it from there already
    while (!_stop) @autoreleasepool {
        NSEvent *e = [self nextEventMatchingMask:NSUIntegerMax untilDate:NSDate.distantFuture inMode:NSDefaultRunLoopMode dequeue:YES];
        if (e) [self sendEvent:e];
        [self updateWindows];
    }
    _stop = NO; _running = outer;
}
- (void)updateWindows { for (NSWindow *w in windows.copy) [w displayIfNeeded]; }
- (void)stop:(id)sender { _stop = YES; enqueue(event(NSEventTypeApplicationDefined)); }
- (void)stopModal { [self stopModalWithCode:-1000]; }
- (void)abortModal { [self stopModalWithCode:-1001]; }
- (void)stopModalWithCode:(NSInteger)code { _modal = code; _stop = YES; enqueue(event(NSEventTypeApplicationDefined)); }
- (NSInteger)runModalForWindow:(NSWindow *)w { [(id)w makeKeyAndOrderFront:nil]; _modal = -1000; [self run]; return _modal; }
- (void)terminate:(id)sender {
    // 0: no, 1: yes, 2: once the game says so (replyToApplicationShouldTerminate:)
    if ([_delegate respondsToSelector:@selector(applicationShouldTerminate:)] && ((NSUInteger (*)(id, SEL, id))objc_msgSend)(_delegate, @selector(applicationShouldTerminate:), self) != 1) return;
    NOTE(self, ApplicationWillTerminate, applicationWillTerminate:);
    kit_leave(0);
}
- (void)replyToApplicationShouldTerminate:(BOOL)yes { if (yes) { NOTE(self, ApplicationWillTerminate, applicationWillTerminate:); kit_leave(0); } }
- (BOOL)applicationShouldTerminate:(id)app { return YES; }
- (void)postEvent:(NSEvent *)e atStart:(BOOL)first {
    if (!e) return;
    @synchronized (queue) { if (first) [queue insertObject:e atIndex:0]; else [queue addObject:e]; }
    kit_wake();
}
- (void)discardEventsMatchingMask:(NSUInteger)mask beforeEvent:(NSEvent *)last {
    @synchronized (queue) {
        for (NSUInteger i = 0; i < queue.count && queue[i] != last;) if (mask >> queue[i].type & 1) [queue removeObjectAtIndex:i]; else i++;
    }
}
- (NSEvent *)take:(NSUInteger)mask remove:(BOOL)remove {
    @synchronized (queue) {
        for (NSUInteger i = 0; i < queue.count; i++) {
            NSEvent *e = queue[i];
            if (!(mask >> e.type & 1)) continue;
            if (remove) [queue removeObjectAtIndex:i];
            return e;
        }
    }
    return nil;
}
- (NSEvent *)nextEventMatchingMask:(NSUInteger)mask untilDate:(NSDate *)date inMode:(NSString *)mode dequeue:(BOOL)remove {
    double end = date ? date.timeIntervalSinceNow + CACurrentMediaTime() : 0;
    NSEvent *e = [self take:mask remove:remove];
    if (!e) for (kit_pump(0); !(e = [self take:mask remove:remove]) && !_stop; ) {
        double left = end - CACurrentMediaTime();
        if (left <= 0) break;
        kit_pump(left);
    }
    if (!e || !remove) return e;
    for (NSArray *m in monitors) if ([m[0] unsignedIntegerValue] >> e.type & 1) { e = ((NSEvent *(^)(NSEvent *))m[1])(e); if (!e) return nil; }
    self.currentEvent = e;
    return e;
}
- (void)sendEvent:(NSEvent *)e { [(e.window ?: keyWindow) sendEvent:e]; }
- (BOOL)sendAction:(SEL)sel to:(id)target from:(id)sender {
    if (!sel) return NO;
    for (id t in target ? @[target] : @[keyWindow.firstResponder ?: NSNull.null, keyWindow ?: NSNull.null, self, _delegate ?: NSNull.null])
        if ([t respondsToSelector:sel]) { ((void (*)(id, SEL, id))objc_msgSend)(t, sel, sender); return YES; }
    return NO;
}
- (id)targetForAction:(SEL)sel { return [self respondsToSelector:sel] ? self : nil; }
- (NSResponder *)nextResponder { return nil; }
@end

void NSApplicationLoad(void) { [NSApplication sharedApplication]; }

// ---- the screen ----------------------------------------------------------------------------------------------------

@interface KitHost : UIView <UIKeyInput>
- (void)place;
@end
static KitHost *host;

@implementation NSScreen
+ (NSScreen *)mainScreen { static NSScreen *s; static dispatch_once_t once; dispatch_once(&once, ^{ s = [NSScreen new]; }); return s; }
+ (NSArray *)screens { return @[self.mainScreen]; }
+ (NSScreen *)deepestScreen { return self.mainScreen; }
+ (BOOL)screensHaveSeparateSpaces { return NO; }
- (NSRect)frame { return (NSRect){{0, 0}, kit_desktop}; }
- (NSRect)visibleFrame { return self.frame; }
- (CGFloat)backingScaleFactor { return 1; }
- (CGFloat)userSpaceScaleFactor { return 1; }
- (NSDictionary *)deviceDescription {
    return @{@"NSScreenNumber": @1, @"NSDeviceSize": [NSValue valueWithCGSize:kit_desktop], @"NSDeviceResolution": [NSValue valueWithCGSize:NSMakeSize(72, 72)],
             @"NSDeviceIsScreen": @"YES", @"NSDeviceColorSpaceName": @"NSDeviceRGBColorSpace", @"NSDeviceBitsPerSample": @8};
}
- (int)depth { return 520; }
- (NSString *)localizedName { return @"Transplant"; }
- (NSInteger)maximumFramesPerSecond { return (NSInteger)kit_rate; }
- (NSTimeInterval)minimumRefreshInterval { return 1 / kit_rate; }
- (NSTimeInterval)maximumRefreshInterval { return 1 / kit_rate; }
- (NSTimeInterval)displayUpdateGranularity { return 0; }
- (CGFloat)maximumExtendedDynamicRangeColorComponentValue { return 1; }
- (CGFloat)maximumPotentialExtendedDynamicRangeColorComponentValue { return 1; }
- (CGFloat)maximumReferenceExtendedDynamicRangeColorComponentValue { return 0; }
- (UIEdgeInsets)safeAreaInsets { return UIEdgeInsetsZero; }
- (BOOL)canRepresentDisplayGamut:(NSInteger)g { return g == 1; }
- (id)colorSpace { return [NSClassFromString(@"NSColorSpace") performSelector:@selector(sRGBColorSpace)]; }
- (NSRect)convertRectToBacking:(NSRect)r { return r; }
- (NSRect)convertRectFromBacking:(NSRect)r { return r; }
- (NSRect)backingAlignedRect:(NSRect)r options:(NSUInteger)o { return CGRectIntegral(r); }
- (CADisplayLink *)displayLinkWithTarget:(id)t selector:(SEL)s { return [CADisplayLink displayLinkWithTarget:t selector:s]; }
@end

/* What the screen shows: the largest window. Smaller ones keep their place beside it. */
static NSRect shown(void) {
    NSRect best = NSZeroRect;
    for (NSWindow *w in windows) if (w.visible && w.frame.size.width * w.frame.size.height > best.size.width * best.size.height) best = w.frame;
    return best.size.width < 1 || best.size.height < 1 ? (NSRect){{0, 0}, kit_desktop} : best;
}

// ---- views ---------------------------------------------------------------------------------------------------------

@interface NSView () { @public NSMutableArray<NSView *> *_kids; NSMutableArray *_areas; }
@property(nonatomic, unsafe_unretained, readwrite) NSView *superview;
@property(nonatomic, unsafe_unretained, readwrite) NSWindow *window;
@end
@implementation NSView
@synthesize frame = _frame;
- (instancetype)init { return [self initWithFrame:NSZeroRect]; }
- (instancetype)initWithFrame:(NSRect)f {
    if ((self = [super init])) { _frame = f; _bounds = (NSRect){{0, 0}, f.size}; _kids = [NSMutableArray new]; _areas = [NSMutableArray new]; _autoresizesSubviews = YES; _alphaValue = 1; _postsFrameChangedNotifications = YES; }
    return self;
}
- (NSArray *)subviews { return [_kids copy]; }
- (void)setSubviews:(NSArray *)all { for (NSView *v in _kids.copy) if (![all containsObject:v]) [v removeFromSuperview]; for (NSView *v in all) if (v.superview != self) [self addSubview:v]; }
- (CALayer *)makeBackingLayer { return [CALayer layer]; }
- (BOOL)isFlipped { return NO; }
- (BOOL)isOpaque { return NO; }
- (BOOL)wantsUpdateLayer { return NO; }
- (void)updateLayer { }
- (void)drawRect:(NSRect)r { }
- (BOOL)canDrawConcurrently { return NO; }
- (BOOL)inLiveResize { return NO; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (BOOL)isInFullScreenMode { return NO; }
- (NSInteger)tag { return -1; }
- (NSResponder *)nextResponder { return [super nextResponder] ?: _superview ?: (NSResponder *)_window; }
- (NSRect)visibleRect { return _bounds; }
- (NSScreen *)screen { return NSScreen.mainScreen; }
- (void)setWantsLayer:(BOOL)on { _wantsLayer = on; if (on) [self backed]; }
- (CALayer *)backed {
    if (!_layer) { self.layer = [self makeBackingLayer]; }
    return _layer;
}
- (void)setLayer:(CALayer *)l {
    if (l == _layer) return;
    [_layer removeFromSuperlayer];
    _layer = l;
    if (!l) return;
    if (!l.delegate) l.actions = @{@"bounds": NSNull.null, @"position": NSNull.null, @"contents": NSNull.null, @"hidden": NSNull.null, @"sublayers": NSNull.null};
    l.hidden = _hidden; l.opacity = _alphaValue;
    for (NSView *v in _kids) [l addSublayer:v.backed];
    [self attach];
}
/* Layers follow the views, with y the other way round where AppKit has it so. */
- (void)attach {
    if (_superview) { CALayer *up = _superview.backed; if (_layer && _layer.superlayer != up) [up addSublayer:_layer]; }
    [self settle];
}
- (void)settle {
    if (!_layer) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CGFloat tall = _superview.bounds.size.height;
    NSRect r = _frame;
    if (_superview && !_superview.isFlipped) r.origin.y = tall - r.origin.y - r.size.height;
    if (!_superview) r.origin = NSZeroPoint;
    _layer.frame = r;
    [CATransaction commit];
    for (NSView *v in _kids) [v settle];
}
- (void)setHidden:(BOOL)h { _hidden = h; _layer.hidden = h; }
- (BOOL)isHiddenOrHasHiddenAncestor { return _hidden || _superview.isHiddenOrHasHiddenAncestor; }
- (void)setAlphaValue:(CGFloat)a { _alphaValue = a; _layer.opacity = a; }
- (void)setFrameSize:(NSSize)s {
    NSSize old = _frame.size;
    _frame.size = s; _bounds.size = s;
    if (!CGSizeEqualToSize(old, s)) {
        if (_autoresizesSubviews) for (NSView *v in _kids.copy) [v resizeWithOldSuperviewSize:old];
        [self settle];
        if (_postsFrameChangedNotifications) [NSNotificationCenter.defaultCenter postNotificationName:@"NSViewFrameDidChangeNotification" object:self];
        [self updateTrackingAreas];
        self.needsDisplay = YES;
    }
}
- (void)setFrameOrigin:(NSPoint)p { _frame.origin = p; [self settle]; }
- (void)setFrame:(NSRect)f { _frame.origin = f.origin; [self setFrameSize:f.size]; [self settle]; }
- (void)setBoundsSize:(NSSize)s { _bounds.size = s; }
- (void)resizeWithOldSuperviewSize:(NSSize)old {
    NSSize now = _superview.bounds.size;
    NSRect r = _frame;
    NSUInteger m = _autoresizingMask;
    CGFloat dx = now.width - old.width, dy = now.height - old.height;
    int nx = !!(m & 1) + !!(m & 2) + !!(m & 4), ny = !!(m & 8) + !!(m & 16) + !!(m & 32);
    if (nx) { if (m & 1) r.origin.x += dx / nx; if (m & 2) r.size.width += dx / nx; }
    if (ny) { if (m & 8) r.origin.y += dy / ny; if (m & 16) r.size.height += dy / ny; }
    self.frame = r;
}
- (void)resizeSubviewsWithOldSize:(NSSize)old { for (NSView *v in _kids.copy) [v resizeWithOldSuperviewSize:old]; }
- (void)enter:(NSWindow *)w {
    if (w == _window) return;
    [self viewWillMoveToWindow:w];
    _window = w;
    for (NSView *v in _kids.copy) [v enter:w];
    [self viewDidMoveToWindow];
    if (w) { [self viewDidChangeBackingProperties]; [self updateTrackingAreas]; }
}
- (void)viewWillMoveToWindow:(NSWindow *)w { }
- (void)viewDidMoveToWindow { }
- (void)viewWillMoveToSuperview:(NSView *)v { }
- (void)viewDidMoveToSuperview { }
- (void)viewDidChangeBackingProperties { }
- (void)viewWillStartLiveResize { }
- (void)viewDidEndLiveResize { }
- (void)didAddSubview:(NSView *)v { }
- (void)willRemoveSubview:(NSView *)v { }
- (void)addSubview:(NSView *)v { [self addSubview:v positioned:1 relativeTo:nil]; }
- (void)addSubview:(NSView *)v positioned:(NSInteger)where relativeTo:(NSView *)other {
    if (!v) return;
    if (v->_superview) { NSView *keep = v; [keep removeFromSuperview]; }
    [v viewWillMoveToSuperview:self];
    NSUInteger at = other ? [_kids indexOfObjectIdenticalTo:other] : NSNotFound;
    at = at == NSNotFound ? (where < 0 ? 0 : _kids.count) : where < 0 ? at : at + 1;
    [_kids insertObject:v atIndex:at];
    v->_superview = self;
    [self.backed insertSublayer:v.backed atIndex:(unsigned)MIN(at, _layer.sublayers.count)];
    [v settle];
    [v enter:_window];
    [v viewDidMoveToSuperview];
    [self didAddSubview:v];
}
- (void)removeFromSuperview {
    NSView *up = _superview;
    if (!up) return;
    NSView *me = self;                              // the array may hold the last reference
    [up willRemoveSubview:me];
    [me viewWillMoveToSuperview:nil];
    if (_window.firstResponder == me) _window.firstResponder = _window;
    [up->_kids removeObjectIdenticalTo:me];
    [me->_layer removeFromSuperlayer];
    me->_superview = nil;
    [me enter:nil];
    [me viewDidMoveToSuperview];
}
- (void)removeFromSuperviewWithoutNeedingDisplay { [self removeFromSuperview]; }
- (void)replaceSubview:(NSView *)old with:(NSView *)v { [self addSubview:v positioned:1 relativeTo:old]; [old removeFromSuperview]; }
- (BOOL)isDescendantOf:(NSView *)v { for (NSView *me = self; me; me = me->_superview) if (me == v) return YES; return NO; }
- (NSPoint)toBase:(NSPoint)p {
    for (NSView *v = self; v; v = v->_superview) {
        if (v.isFlipped != (v->_superview ? v->_superview.isFlipped : NO)) p.y = v->_bounds.size.height - p.y;
        p.x += v->_frame.origin.x; p.y += v->_frame.origin.y;
    }
    return p;
}
- (NSPoint)fromBase:(NSPoint)p {
    if (_superview) p = [_superview fromBase:p];
    p.x -= _frame.origin.x; p.y -= _frame.origin.y;
    if (self.isFlipped != (_superview ? _superview.isFlipped : NO)) p.y = _bounds.size.height - p.y;
    return p;
}
- (NSPoint)convertPoint:(NSPoint)p fromView:(NSView *)v { return [self fromBase:v ? [v toBase:p] : p]; }
- (NSPoint)convertPoint:(NSPoint)p toView:(NSView *)v { p = [self toBase:p]; return v ? [v fromBase:p] : p; }
static NSRect corners(NSPoint a, NSPoint b) { return NSMakeRect(MIN(a.x, b.x), MIN(a.y, b.y), fabs(a.x - b.x), fabs(a.y - b.y)); }
- (NSRect)convertRect:(NSRect)r fromView:(NSView *)v { return corners([self convertPoint:r.origin fromView:v], [self convertPoint:NSMakePoint(CGRectGetMaxX(r), CGRectGetMaxY(r)) fromView:v]); }
- (NSRect)convertRect:(NSRect)r toView:(NSView *)v { return corners([self convertPoint:r.origin toView:v], [self convertPoint:NSMakePoint(CGRectGetMaxX(r), CGRectGetMaxY(r)) toView:v]); }
- (NSSize)convertSize:(NSSize)s fromView:(NSView *)v { return s; }
- (NSSize)convertSize:(NSSize)s toView:(NSView *)v { return s; }
#define SAME(type, name) - (type)name:(type)x { return x; }
SAME(NSRect, convertRectToBacking) SAME(NSRect, convertRectFromBacking) SAME(NSSize, convertSizeToBacking) SAME(NSSize, convertSizeFromBacking)
SAME(NSPoint, convertPointToBacking) SAME(NSPoint, convertPointFromBacking) SAME(NSRect, convertRectToLayer) SAME(NSRect, convertRectFromLayer) SAME(NSRect, centerScanRect)
SAME(NSPoint, convertPointToLayer) SAME(NSPoint, convertPointFromLayer) SAME(NSSize, convertSizeToLayer) SAME(NSSize, convertSizeFromLayer) SAME(NSPoint, convertPointToBase) SAME(NSPoint, convertPointFromBase)
- (BOOL)mouse:(NSPoint)p inRect:(NSRect)r { return CGRectContainsPoint(r, p); }
- (NSView *)hitTest:(NSPoint)p {
    if (_hidden) return nil;
    NSPoint q = NSMakePoint(p.x - _frame.origin.x, p.y - _frame.origin.y);
    if (self.isFlipped != (_superview ? _superview.isFlipped : NO)) q.y = _bounds.size.height - q.y;
    if (!CGRectContainsPoint(_bounds, q)) return nil;
    for (NSView *v in _kids.reverseObjectEnumerator) { NSView *hit = [v hitTest:q]; if (hit) return hit; }
    return self;
}
- (void)setNeedsDisplayInRect:(NSRect)r { self.needsDisplay = YES; }
- (void)display { self.needsDisplay = YES; [self displayIfNeeded]; }
/* Drawing with Core Graphics, for a view whose class has a drawRect: of its own. */
- (void)displayIfNeeded {
    if (_needsDisplay && _window && !_hidden) {
        _needsDisplay = NO;
        if (self.wantsUpdateLayer) [self updateLayer];
        else if (class_getMethodImplementation(self.class, @selector(drawRect:)) != class_getMethodImplementation(NSView.class, @selector(drawRect:)) && _bounds.size.width >= 1 && _bounds.size.height >= 1) {
            size_t w = _bounds.size.width, h = _bounds.size.height;
            CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
            CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, 0, space, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
            CGColorSpaceRelease(space);
            if (c) {
                if (self.isFlipped) { CGContextTranslateCTM(c, 0, h); CGContextScaleCTM(c, 1, -1); }
                Class ctx = NSClassFromString(@"NSGraphicsContext");
                id was = [ctx performSelector:@selector(currentContext)];
                [ctx performSelector:@selector(setCurrentContext:) withObject:((id (*)(id, SEL, void *, BOOL))objc_msgSend)(ctx, @selector(graphicsContextWithCGContext:flipped:), c, self.isFlipped)];
                [self drawRect:_bounds];
                [ctx performSelector:@selector(setCurrentContext:) withObject:was];
                CGImageRef image = CGBitmapContextCreateImage(c);
                if (![self.backed isKindOfClass:CAMetalLayer.class]) _layer.contents = (__bridge id)image;
                CGImageRelease(image);
                CGContextRelease(c);
            }
        }
    }
    for (NSView *v in _kids.copy) [v displayIfNeeded];
}
- (NSArray *)trackingAreas { return [_areas copy]; }
- (void)addTrackingArea:(id)a { if (a) [_areas addObject:a]; }
- (void)removeTrackingArea:(id)a { [_areas removeObjectIdenticalTo:a]; }
- (void)updateTrackingAreas { }
- (NSInteger)addTrackingRect:(NSRect)r owner:(id)o userData:(void *)d assumeInside:(BOOL)in { return 1; }
- (void)removeTrackingRect:(NSInteger)t { }
- (void)addCursorRect:(NSRect)r cursor:(id)c { }
- (void)discardCursorRects { }
- (void)resetCursorRects { }
- (void)registerForDraggedTypes:(NSArray *)t { }
- (void)unregisterDraggedTypes { }
- (id)inputContext { return [self respondsToSelector:@selector(insertText:replacementRange:)] ? [NSClassFromString(@"NSTextInputContext") performSelector:@selector(shared)] : nil; }
- (BOOL)enterFullScreenMode:(id)screen withOptions:(id)o { [_window setFrame:NSScreen.mainScreen.frame display:YES]; return YES; }
- (void)exitFullScreenModeWithOptions:(id)o { }
- (CADisplayLink *)displayLinkWithTarget:(id)t selector:(SEL)s { return [CADisplayLink displayLinkWithTarget:t selector:s]; }
@end

// ---- windows -------------------------------------------------------------------------------------------------------

@implementation NSWindow { BOOL _sized, _closing, _turning; NSRect _before; __unsafe_unretained NSView *_pressed; }
static NSInteger numbers;
+ (NSRect)frameRectForContentRect:(NSRect)r styleMask:(NSUInteger)m { return r; }
+ (NSRect)contentRectForFrameRect:(NSRect)r styleMask:(NSUInteger)m { return r; }
+ (CGFloat)minFrameWidthWithTitle:(id)t styleMask:(NSUInteger)m { return 1; }
+ (void)setAllowsAutomaticWindowTabbing:(BOOL)a { }
+ (NSInteger)windowNumberAtPoint:(NSPoint)p belowWindowWithWindowNumber:(NSInteger)n { for (NSWindow *w in windows) if (w.visible && w.windowNumber != n && CGRectContainsPoint(w.frame, p)) return w.windowNumber; return 0; }
- (instancetype)init { return [self initWithContentRect:NSMakeRect(0, 0, 640, 480) styleMask:0 backing:2 defer:NO]; }
- (instancetype)initWithContentRect:(NSRect)r styleMask:(NSUInteger)m backing:(NSUInteger)b defer:(BOOL)d { return [self initWithContentRect:r styleMask:m backing:b defer:d screen:nil]; }
- (instancetype)initWithContentRect:(NSRect)r styleMask:(NSUInteger)m backing:(NSUInteger)b defer:(BOOL)d screen:(NSScreen *)s {
    if ((self = [super init])) {
        _frame = r; _styleMask = m; _alphaValue = 1; _opaque = YES; _releasedWhenClosed = YES; _title = @"";
        _maxSize = _contentMaxSize = NSMakeSize(FLT_MAX, FLT_MAX);
        _windowNumber = ++numbers;
        [windows addObject:self];
        self.contentView = [[NSView alloc] initWithFrame:(NSRect){{0, 0}, r.size}];
        _firstResponder = self;
        SAY(@"window %ld: %g x %g", (long)_windowNumber, r.size.width, r.size.height);
    }
    return self;
}
- (NSRect)frameRectForContentRect:(NSRect)r { return r; }
- (NSRect)contentRectForFrameRect:(NSRect)r { return r; }
- (NSRect)contentLayoutRect { return (NSRect){{0, 0}, _frame.size}; }
- (NSResponder *)nextResponder { return [super nextResponder]; }
- (NSScreen *)screen { return NSScreen.mainScreen; }
- (NSScreen *)deepestScreen { return NSScreen.mainScreen; }
- (CGFloat)backingScaleFactor { return 1; }
- (CGFloat)userSpaceScaleFactor { return 1; }
- (NSUInteger)occlusionState { return _visible && NSApp.isActive ? 2 : 0; }
- (NSUInteger)backingType { return 2; }
- (id)colorSpace { return [NSScreen.mainScreen performSelector:@selector(colorSpace)]; }
- (id)standardWindowButton:(NSUInteger)b { return nil; }
- (BOOL)isKeyWindow { return keyWindow == self; }
- (BOOL)isMainWindow { return keyWindow == self; }
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
- (BOOL)isMiniaturized { return NO; }
- (BOOL)isZoomed { return NO; }
- (BOOL)isOnActiveSpace { return YES; }
- (BOOL)isDocumentEdited { return NO; }
- (BOOL)isSheet { return NO; }
- (BOOL)inLiveResize { return NO; }
- (BOOL)isMovable { return NO; }
- (BOOL)worksWhenModal { return YES; }
- (BOOL)hidesOnDeactivate { return NO; }
- (NSArray *)childWindows { return @[]; }
- (void)setContentView:(NSView *)v {
    if (v == _contentView) return;
    NSView *old = _contentView;
    _contentView = v;
    [old.layer removeFromSuperlayer];
    [old enter:nil];
    if (_firstResponder == old) _firstResponder = self;
    if (!v) return;
    if (v.superview) [v removeFromSuperview];
    v.frame = (NSRect){{0, 0}, _frame.size};
    [v backed];
    [v enter:self];
    [host place];
}
- (void)setStyleMask:(NSUInteger)m { _styleMask = m; }
- (void)take:(NSRect)f {
    BOOL moved = !CGPointEqualToPoint(f.origin, _frame.origin), sized = !CGSizeEqualToSize(f.size, _frame.size);
    if (!moved && !sized) return;
    _frame = f;
    if (sized) _contentView.frame = (NSRect){{0, 0}, f.size};
    [host place];
    if (sized) { SAY(@"window %ld: now %g x %g", (long)_windowNumber, f.size.width, f.size.height); NOTE(self, WindowDidResize, windowDidResize:); }
    if (moved) NOTE(self, WindowDidMove, windowDidMove:);
}
- (void)setFrame:(NSRect)f { [self setFrame:f display:YES]; }
- (void)setFrame:(NSRect)f display:(BOOL)d {
    if (!CGSizeEqualToSize(f.size, _frame.size) && [_delegate respondsToSelector:@selector(windowWillResize:toSize:)])
        f.size = ((NSSize (*)(id, SEL, id, NSSize))objc_msgSend)(_delegate, @selector(windowWillResize:toSize:), self, f.size);
    [self take:f];
}
- (void)setFrame:(NSRect)f display:(BOOL)d animate:(BOOL)a { [self setFrame:f display:d]; }
- (void)setContentSize:(NSSize)s { [self setFrame:(NSRect){{_frame.origin.x, CGRectGetMaxY(_frame) - s.height}, s} display:YES]; }
- (void)setFrameOrigin:(NSPoint)p { [self take:(NSRect){p, _frame.size}]; }
- (void)setFrameTopLeftPoint:(NSPoint)p { [self setFrameOrigin:NSMakePoint(p.x, p.y - _frame.size.height)]; }
- (NSPoint)cascadeTopLeftFromPoint:(NSPoint)p { return p; }
- (void)center { [self setFrameOrigin:NSMakePoint(round((kit_desktop.width - _frame.size.width) / 2), round((kit_desktop.height - _frame.size.height) / 2))]; }
- (BOOL)setFrameUsingName:(id)n { return NO; }
- (BOOL)setFrameAutosaveName:(id)n { return NO; }
- (void)show:(BOOL)on {
    if (on == _visible) return;
    _visible = on;
    if (!on && keyWindow == self) {
        keyWindow = nil;
        NOTE(self, WindowDidResignKey, windowDidResignKey:); NOTE(self, WindowDidResignMain, windowDidResignMain:);
        for (NSWindow *w in windows) if (w.visible && w.canBecomeKeyWindow) { [w makeKeyWindow]; break; }
    }
    [host place];
    if (on) { NOTE(self, WindowDidExpose, windowDidExpose:); NOTE(self, WindowDidChangeOcclusionState, windowDidChangeOcclusionState:); }
}
- (void)front { NSWindow *me = self; [windows removeObjectIdenticalTo:me]; [windows insertObject:me atIndex:0]; [self show:YES]; [host place]; }
- (void)makeKeyWindow {
    if (keyWindow == self || !self.canBecomeKeyWindow) return;
    NSWindow *old = keyWindow;
    keyWindow = self;
    if (old) { NOTE(old, WindowDidResignKey, windowDidResignKey:); NOTE(old, WindowDidResignMain, windowDidResignMain:); }
    NOTE(self, WindowDidBecomeKey, windowDidBecomeKey:); NOTE(self, WindowDidBecomeMain, windowDidBecomeMain:);
}
- (void)becomeKeyWindow { [self makeKeyWindow]; }
- (void)makeMainWindow { [self makeKeyWindow]; }
- (void)makeKeyAndOrderFront:(id)sender { [self front]; [self makeKeyWindow]; }
- (void)orderFront:(id)sender { [self front]; }
- (void)orderFrontRegardless { [self front]; }
- (void)orderBack:(id)sender { [self show:YES]; }
- (void)orderWindow:(NSInteger)how relativeTo:(NSInteger)other { if (how) [self front]; else [self show:NO]; }
- (void)orderOut:(id)sender { [self show:NO]; }
- (void)close {
    if (_closing) return;
    _closing = YES;
    NSWindow *me = self;
    NOTE(me, WindowWillClose, windowWillClose:);
    [me show:NO];
    [me->_contentView.layer removeFromSuperlayer];
    [windows removeObjectIdenticalTo:me];
    [host place];
    if (!windows.count && [NSApp.delegate respondsToSelector:@selector(applicationShouldTerminateAfterLastWindowClosed:)] &&
        ((BOOL (*)(id, SEL, id))objc_msgSend)(NSApp.delegate, @selector(applicationShouldTerminateAfterLastWindowClosed:), NSApp)) [NSApp terminate:nil];
}
- (void)performClose:(id)sender {
    if ([_delegate respondsToSelector:@selector(windowShouldClose:)] && !((BOOL (*)(id, SEL, id))objc_msgSend)(_delegate, @selector(windowShouldClose:), self)) return;
    [self close];
}
/* On a Mac this takes a moment, and the new size comes from the run loop. Games count on that: one that asks while it starts
   can not take the size yet, and would draw at its old one from then on. */
- (void)toggleFullScreen:(id)sender {
    if (_turning) return;
    _turning = YES;
    BOOL full = _styleMask & (1 << 14);
    if (full) NOTE(self, WindowWillExitFullScreen, windowWillExitFullScreen:);
    else NOTE(self, WindowWillEnterFullScreen, windowWillEnterFullScreen:);
    dispatch_async(dispatch_get_main_queue(), ^{ kit_tell(^{
        self->_turning = NO;
        if (self->_closing) return;
        if (full) {
            self->_styleMask &= ~(NSUInteger)(1 << 14);
            [self take:self->_before];
            NOTE(self, WindowDidExitFullScreen, windowDidExitFullScreen:);
        } else {
            self->_before = self->_frame;
            self->_styleMask |= 1 << 14;
            [self take:NSScreen.mainScreen.frame];
            NOTE(self, WindowDidEnterFullScreen, windowDidEnterFullScreen:);
        }
    }); });
}
- (void)zoom:(id)sender { [self take:NSScreen.mainScreen.frame]; }
- (BOOL)makeFirstResponder:(NSResponder *)r {
    if (r == _firstResponder) return YES;
    if (_firstResponder && _firstResponder != self && !_firstResponder.resignFirstResponder) return NO;
    _firstResponder = self;
    if (r && r != self) { if (!r.becomeFirstResponder) return NO; _firstResponder = r; }
    return YES;
}
- (NSEvent *)nextEventMatchingMask:(NSUInteger)m { return [NSApp nextEventMatchingMask:m untilDate:NSDate.distantFuture inMode:NSDefaultRunLoopMode dequeue:YES]; }
- (NSEvent *)nextEventMatchingMask:(NSUInteger)m untilDate:(NSDate *)d inMode:(NSString *)mode dequeue:(BOOL)q { return [NSApp nextEventMatchingMask:m untilDate:d inMode:mode dequeue:q]; }
- (void)postEvent:(NSEvent *)e atStart:(BOOL)a { [NSApp postEvent:e atStart:a]; }
- (NSEvent *)currentEvent { return NSApp.currentEvent; }
- (NSPoint)mouseLocationOutsideOfEventStream { return NSMakePoint(kit_pointer.x - _frame.origin.x, kit_pointer.y - _frame.origin.y); }
- (NSRect)convertRectToScreen:(NSRect)r { return CGRectOffset(r, _frame.origin.x, _frame.origin.y); }
- (NSRect)convertRectFromScreen:(NSRect)r { return CGRectOffset(r, -_frame.origin.x, -_frame.origin.y); }
- (NSPoint)convertPointToScreen:(NSPoint)p { return NSMakePoint(p.x + _frame.origin.x, p.y + _frame.origin.y); }
- (NSPoint)convertPointFromScreen:(NSPoint)p { return NSMakePoint(p.x - _frame.origin.x, p.y - _frame.origin.y); }
- (NSPoint)convertBaseToScreen:(NSPoint)p { return [self convertPointToScreen:p]; }
- (NSPoint)convertScreenToBase:(NSPoint)p { return [self convertPointFromScreen:p]; }
SAME(NSRect, convertRectToBacking) SAME(NSRect, convertRectFromBacking) SAME(NSPoint, convertPointToBacking) SAME(NSPoint, convertPointFromBacking)
- (NSRect)backingAlignedRect:(NSRect)r options:(NSUInteger)o { return CGRectIntegral(r); }
- (NSRect)constrainFrameRect:(NSRect)r toScreen:(id)s { return r; }
- (void)displayIfNeeded { [_contentView displayIfNeeded]; }
- (void)display { [_contentView display]; }
- (CADisplayLink *)displayLinkWithTarget:(id)t selector:(SEL)s { return [CADisplayLink displayLinkWithTarget:t selector:s]; }
- (void)sendEvent:(NSEvent *)e {
    NSResponder *first = _firstResponder ?: self;
    NSView *under = nil;
    if (e.type <= NSEventTypeRightMouseDragged || e.type >= NSEventTypeScrollWheel) under = [_contentView hitTest:e.locationInWindow] ?: _contentView;
    switch (e.type) {
        case NSEventTypeKeyDown: if (e.modifierFlags & (1 << 20) && [_contentView performKeyEquivalent:e]) break; [first keyDown:e]; break;
        case NSEventTypeKeyUp: [first keyUp:e]; break;
        case NSEventTypeFlagsChanged: [first flagsChanged:e]; break;
        case NSEventTypeLeftMouseDown:
            _pressed = under;
            if (under != first && under.acceptsFirstResponder) [self makeFirstResponder:under];
            [under mouseDown:e]; break;
        case NSEventTypeLeftMouseUp: [_pressed ?: under mouseUp:e]; _pressed = nil; break;
        case NSEventTypeLeftMouseDragged: [_pressed ?: under mouseDragged:e]; break;
        case NSEventTypeRightMouseDown: [under rightMouseDown:e]; break;
        case NSEventTypeRightMouseUp: [under rightMouseUp:e]; break;
        case NSEventTypeRightMouseDragged: [under rightMouseDragged:e]; break;
        case NSEventTypeOtherMouseDown: [under otherMouseDown:e]; break;
        case NSEventTypeOtherMouseUp: [under otherMouseUp:e]; break;
        case NSEventTypeOtherMouseDragged: [under otherMouseDragged:e]; break;
        case NSEventTypeScrollWheel: [under scrollWheel:e]; break;
        case NSEventTypeMouseMoved: {
            // Views hear of movement as first responder or through a tracking area, whose owner can be another object
            NSMutableSet *told = [NSMutableSet new];
            for (NSView *v = under; v; v = v.superview) for (id a in v.trackingAreas) {
                id owner = [a valueForKey:@"owner"];
                if (([[a valueForKey:@"options"] unsignedIntegerValue] & 2) && owner && ![told containsObject:[NSValue valueWithNonretainedObject:owner]] && [owner respondsToSelector:@selector(mouseMoved:)]) {
                    [told addObject:[NSValue valueWithNonretainedObject:owner]]; [owner mouseMoved:e];
                }
            }
            if (!told.count && _acceptsMouseMovedEvents) [first mouseMoved:e];
            break;
        }
        default: break;
    }
}
@end
@interface NSPanel ()
@end
@implementation NSPanel
@end

// ---- the view on the device ----------------------------------------------------------------------------------------

void kit_set_desktop(NSSize size) {
    if (CGSizeEqualToSize(size, kit_desktop)) return;
    kit_desktop = size;
    kit_pointer = NSMakePoint(size.width / 2, size.height / 2);
    SAY(@"desktop %g x %g", size.width, size.height);
    for (NSWindow *w in windows.copy) if (w.styleMask & (1 << 14)) [w setFrame:NSScreen.mainScreen.frame display:YES];
    if (NSApp) { NOTE(NSApp, ApplicationDidChangeScreenParameters, applicationDidChangeScreenParameters:); }
    [host place];
}

@implementation KitHost { CALayer *_desk; NSRect _shows; CGFloat _scale; UITouch *_main; CGPoint _start, _last; NSTimeInterval _began; BOOL _moved, _two, _waits; }
- (instancetype)initWithFrame:(CGRect)f {
    if ((self = [super initWithFrame:f])) {
        self.multipleTouchEnabled = YES;
        self.backgroundColor = UIColor.blackColor;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _desk = [CALayer layer];
        _desk.anchorPoint = CGPointZero;
        [self.layer addSublayer:_desk];
        [self addGestureRecognizer:[[UIHoverGestureRecognizer alloc] initWithTarget:self action:@selector(hover:)]];
        UIPanGestureRecognizer *scroll = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(scroll:)];
        scroll.minimumNumberOfTouches = 2;
        scroll.allowedScrollTypesMask = UIScrollTypeMaskAll;
        scroll.cancelsTouchesInView = NO;
        [self addGestureRecognizer:scroll];
        UITapGestureRecognizer *right = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(right:)];
        right.numberOfTouchesRequired = 2;
        right.cancelsTouchesInView = NO;
        UITapGestureRecognizer *keys = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(keys:)];
        keys.numberOfTouchesRequired = 3;
        keys.cancelsTouchesInView = NO;
        [right requireGestureRecognizerToFail:keys];
        [self addGestureRecognizer:right];
        [self addGestureRecognizer:keys];
    }
    return self;
}
- (BOOL)canBecomeFirstResponder { return YES; }
- (void)layoutSubviews { [super layoutSubviews]; [self place]; }
/* Puts the desktop so that what shown() names fills the view, with the same scale both ways. */
- (void)place {
    CGSize room = self.bounds.size;
    if (room.width < 1 || !kit_desktop.width) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _shows = shown();
    _scale = MIN(room.width / _shows.size.width, room.height / _shows.size.height);
    _desk.affineTransform = CGAffineTransformMakeScale(_scale, _scale);
    _desk.position = CGPointMake((room.width - _shows.size.width * _scale) / 2, (room.height - _shows.size.height * _scale) / 2);
    NSMutableArray *layers = [NSMutableArray new];
    for (NSWindow *w in windows.reverseObjectEnumerator) {
        CALayer *l = w.contentView.layer;
        if (!l) continue;
        l.hidden = !w.visible || w.contentView.isHidden;
        l.frame = NSMakeRect(w.frame.origin.x - _shows.origin.x, CGRectGetMaxY(_shows) - CGRectGetMaxY(w.frame), w.frame.size.width, w.frame.size.height);
        [layers addObject:l];
    }
    if (![_desk.sublayers ?: @[] isEqualToArray:layers]) _desk.sublayers = layers;
    [CATransaction commit];
}
- (NSPoint)desk:(CGPoint)p { return NSMakePoint((p.x - _desk.position.x) / _scale + _shows.origin.x, CGRectGetMaxY(_shows) - (p.y - _desk.position.y) / _scale); }
- (CGFloat)scale { return _scale > 0 ? _scale : 1; }
- (CGPoint)view:(NSPoint)p { return CGPointMake((p.x - _shows.origin.x) * _scale + _desk.position.x, (CGRectGetMaxY(_shows) - p.y) * _scale + _desk.position.y); }
- (void)move:(CGPoint)p drag:(BOOL)drag { NSPoint to = [self desk:p]; pointer(to, drag, (p.x - _last.x) / _scale, (p.y - _last.y) / _scale); _last = p; }
- (void)hover:(UIHoverGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateBegan) _last = [g locationInView:self];
    if (g.state == UIGestureRecognizerStateBegan || g.state == UIGestureRecognizerStateChanged) [self move:[g locationInView:self] drag:buttons != 0];
}
- (void)scroll:(UIPanGestureRecognizer *)g {
    CGPoint d = [g translationInView:self];
    [g setTranslation:CGPointZero inView:self];
    if (g.state != UIGestureRecognizerStateChanged) return;
    NSEvent *e = event(NSEventTypeScrollWheel);
    e.deltaX = d.x / _scale; e.deltaY = d.y / _scale; e.hasPreciseScrollingDeltas = YES; e.phase = 4;
    enqueue(e);
}
- (void)right:(id)g { [self move:[g locationInView:self] drag:NO]; button(1, YES); button(1, NO); }
- (void)keys:(id)g { kit_keyboard(!_typing); }
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)e {
    if (!self.isFirstResponder) [self becomeFirstResponder];
    UITouch *t = touches.anyObject;
    if (t.type == UITouchTypeIndirectPointer) {
        _main = t;
        [self move:[t locationInView:self] drag:NO];
        for (int b = 0; b < 3; b++) button(b, e.buttonMask >> b & 1);
        return;
    }
    if (_main || touches.count > 1) {               // a second finger is a gesture, so the first one lets go
        _two = YES;
        if (!kit_captured && !_waits) button(0, NO);
        _waits = NO;
        return;
    }
    _main = t; _moved = _two = NO; _began = t.timestamp;
    _start = _last = [t locationInView:self];
    if (kit_captured) return;
    [self move:_start drag:NO];
    // Two fingers seldom land at once. A press that comes a moment later is not one if it was the first of two
    _waits = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ if (self->_main == t) [self press]; });
}
- (void)press { if (_waits) { _waits = NO; button(0, YES); } }
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)e {
    if (!_main || ![touches containsObject:_main] || _two) return;
    CGPoint p = [_main locationInView:self];
    if (hypot(p.x - _start.x, p.y - _start.y) > 8) { _moved = YES; [self press]; }
    [self move:p drag:buttons != 0];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)e {
    if (!_main || ![touches containsObject:_main]) return;
    if (_main.type == UITouchTypeIndirectPointer) { for (int b = 0; b < 3; b++) button(b, NO); }
    else if (!_two) {
        BOOL quick = _waits;
        if (kit_captured && !_moved && _main.timestamp - _began < 0.3) { quick = YES; button(0, YES); }      // looking around: a tap is a click
        [self press];
        // A game that asks once a frame whether the button is down has to find it so
        if (quick) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 34 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ if (!self->_main || self->_waits) button(0, NO); });
        else button(0, NO);
    }
    _waits = NO;
    _main = nil;
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)e { if ([touches containsObject:_main]) { for (int b = 0; b < 3; b++) button(b, NO); _main = nil; _waits = NO; } }
- (void)presses:(NSSet<UIPress *> *)presses down:(BOOL)down event:(UIPressesEvent *)e {
    BOOL mine = NO;
    for (UIPress *p in presses) {
        int code = p.key ? kit_key(p.key.keyCode) : -1;
        if (code < 0) continue;
        mine = YES;
        // UIKit has words such as UIKeyInputLeftArrow for the characters of keys that type none
        NSString *text = p.key.characters, *plain = p.key.charactersIgnoringModifiers;
        press((unsigned short)code, down, kit_text((unsigned short)code, [text hasPrefix:@"UIKeyInput"] ? @"" : text),
              kit_text((unsigned short)code, [plain hasPrefix:@"UIKeyInput"] ? @"" : plain));
    }
    if (!mine) { if (down) [super pressesBegan:presses withEvent:e]; else [super pressesEnded:presses withEvent:e]; }
}
- (void)pressesBegan:(NSSet<UIPress *> *)p withEvent:(UIPressesEvent *)e { [self presses:p down:YES event:e]; }
- (void)pressesEnded:(NSSet<UIPress *> *)p withEvent:(UIPressesEvent *)e { [self presses:p down:NO event:e]; }
- (void)pressesCancelled:(NSSet<UIPress *> *)p withEvent:(UIPressesEvent *)e { [self presses:p down:NO event:e]; }
// The keyboard on the screen. It is up only while the player or the game asks for it.
static BOOL _typing;
- (UIView *)inputView { return _typing ? nil : [UIView new]; }
- (UIView *)inputAccessoryView { return nil; }
- (BOOL)hasText { return YES; }
- (UITextAutocorrectionType)autocorrectionType { return UITextAutocorrectionTypeNo; }
- (UITextAutocapitalizationType)autocapitalizationType { return UITextAutocapitalizationTypeNone; }
- (UITextSpellCheckingType)spellCheckingType { return UITextSpellCheckingTypeNo; }
- (void)insertText:(NSString *)text {
    if (!_typing) return;                           // a real keyboard's text comes with its key
    if ([text isEqual:@"\n"]) text = @"\r";
    BOOL shift;
    unsigned short code = kit_key_of(text, &shift);
    if (shift) key(56, YES, @"", @"", NO);
    key(code, YES, text, text.lowercaseString, NO); key(code, NO, text, text.lowercaseString, NO);
    if (shift) key(56, NO, @"", @"", NO);
}
- (void)deleteBackward { if (_typing) { key(51, YES, @"\x7f", @"\x7f", NO); key(51, NO, @"\x7f", @"\x7f", NO); } }
@end

void kit_keyboard(BOOL show) {
    dispatch_block_t change = ^{ _typing = show; [host becomeFirstResponder]; [host reloadInputViews]; };
    if (NSThread.isMainThread) change(); else dispatch_async(dispatch_get_main_queue(), change);
}

/* 720 rows, or as many as make 1280 columns on a screen that is nearly square. Mac games lay out their menus for no less. */
static NSSize fitting(CGSize room) {
    CGFloat wide = MAX(room.width, room.height), tall = MIN(room.width, room.height);
    CGFloat h = MAX(720, 1280 * tall / wide);
    return NSMakeSize(2 * round(h * wide / tall / 2), 2 * round(h / 2));
}

void kit_mice(void);
static BOOL resigned;                               // another app or a panel of iOS is in front
void kit_open(UIView *in) {
    queue = [NSMutableArray new]; windows = [NSMutableArray new]; held = [NSMutableSet new];
    UIScreen *screen = in.window.windowScene.screen;
    kit_rate = screen.maximumFramesPerSecond ?: 60;
    host = [[KitHost alloc] initWithFrame:in.bounds];
    [in addSubview:host];
    kit_set_desktop(fitting(in.bounds.size));
    [host becomeFirstResponder];
    kit_mice();
    NSNotificationCenter *c = NSNotificationCenter.defaultCenter;
    [c addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(id n) { resigned = NO; kit_tell(^{ if (!resigned && !kit_waits()) [NSApp turn:YES]; }); }];
    [c addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:nil usingBlock:^(id n) { resigned = YES; kit_tell(^{ if (resigned) [NSApp turn:NO]; }); }];
}

// ---- what the app's controls do (Controls.m) -----------------------------------------------------------------------

static BOOL hidden;                                 // the game's own wish
void kit_show_pointer(BOOL on) { hidden = !on; }
void kit_active(BOOL on) {
    kit_tell(^{ if (on && kit_waits()) return; [NSApp turn:on]; if (on) [host becomeFirstResponder]; });
}
void kit_press(unsigned short code, BOOL down, NSString *text, NSString *plain) { press(code, down, text, plain); }
void kit_button(int which, BOOL down) { button(which, down); }
BOOL kit_shift(void) { return (flags & 1 << 17) != 0; }
static CGPoint within(UIWindow *from, CGPoint p) { return [host convertPoint:[host.window convertPoint:p fromWindow:from] fromView:nil]; }
int kit_tap(UIWindow *from, CGPoint at, int right) {
    if (!host || kit_waits()) return 0;
    if (!kit_captured) [host move:within(from, at) drag:NO];
    button(right != 0, YES);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ button(right != 0, NO); });    // a game that looks once a frame sees it
    return 1;
}
int kit_scroll(UIWindow *from, CGPoint at, double by) {
    if (!host || kit_captured) return 0;
    [host move:within(from, at) drag:NO];
    NSEvent *e = event(NSEventTypeScrollWheel);
    e.deltaY = by; e.hasPreciseScrollingDeltas = YES; e.phase = 4;
    enqueue(e);
    return 1;
}
void kit_wheel(int notches) { NSEvent *e = event(NSEventTypeScrollWheel); e.deltaY = notches; enqueue(e); }
void kit_move(double dx, double dy) {
    CGFloat s = [host scale];
    pointer(NSMakePoint(kit_pointer.x + dx / s, kit_pointer.y - dy / s), buttons != 0, dx / s, dy / s);
}
int kit_where(UIWindow *to, CGPoint *at) {
    if (kit_captured) return 2;
    if (hidden || !host.window) return 0;
    *at = [to convertPoint:[host convertPoint:[host view:kit_pointer] toView:nil] fromWindow:host.window];
    return 1;
}
int kit_presses(NSSet<UIPress *> *presses, BOOL down) { if (!host) return 0; [host presses:presses down:down event:nil]; return 1; }
/* A game that turns a view holds the pointer. iOS then hides its own, and a mouse only says how it moved. */
void kit_capture(BOOL on) {
    if (kit_captured == on) return;
    kit_captured = on;
    dispatch_async(dispatch_get_main_queue(), ^{ [host.window.rootViewController setNeedsUpdateOfPrefersPointerLocked]; });
}
void kit_mice(void) {
    void (^learn)(GCMouse *) = ^(GCMouse *m) {
        GCMouseInput *i = m.mouseInput;
        i.mouseMovedHandler = ^(GCMouseInput *in, float dx, float dy) { if (kit_captured && !kit_waits()) pointer(kit_pointer, buttons != 0, dx, -dy); };
        GCControllerButtonInput *all[] = {i.leftButton, i.rightButton, i.middleButton};
        for (int b = 0; b < 3; b++) all[b].pressedChangedHandler = ^(GCControllerButtonInput *in, float v, BOOL down) { if (kit_captured && !kit_waits()) button(b, down); };
    };
    for (GCMouse *m in GCMouse.mice) learn(m);
    [NSNotificationCenter.defaultCenter addObserverForName:GCMouseDidConnectNotification object:nil queue:nil usingBlock:^(NSNotification *n) { learn(n.object); }];
}
