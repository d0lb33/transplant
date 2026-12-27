/* The Mac's displays, its screen-refresh callback and its keyboard layouts. */
#import "Kit.h"
#import "Keys.h"

// ---- displays ------------------------------------------------------------------------------------------------------

@interface KitMode : NSObject { @public NSSize size; }
@end
@implementation KitMode
@end
static NSSize native;                               // what the desktop was before the game chose another
static KitMode *modeOf(NSSize s) { KitMode *m = [KitMode new]; m->size = s; return m; }
static NSSize desk(void) { if (!native.width) native = kit_desktop; return kit_desktop; }
static CGRect bounds(void) { return (CGRect){CGPointZero, desk()}; }
#define MODE(m) ((__bridge KitMode *)(m))

uint32_t CGMainDisplayID(void) { return 1; }
CGRect CGDisplayBounds(uint32_t d) { return bounds(); }
size_t CGDisplayPixelsWide(uint32_t d) { return desk().width; }
size_t CGDisplayPixelsHigh(uint32_t d) { return desk().height; }
CGSize CGDisplayScreenSize(uint32_t d) { return CGSizeMake(desk().width * 0.2, desk().height * 0.2); }      // mm
static int list(uint32_t max, uint32_t *ids, uint32_t *n) { if (ids && max) ids[0] = 1; if (n) *n = 1; return 0; }
int CGGetActiveDisplayList(uint32_t max, uint32_t *ids, uint32_t *n) { return list(max, ids, n); }
int CGGetOnlineDisplayList(uint32_t max, uint32_t *ids, uint32_t *n) { return list(max, ids, n); }
int CGGetDisplaysWithPoint(CGPoint p, uint32_t max, uint32_t *ids, uint32_t *n) { return list(max, ids, n); }
int CGGetDisplaysWithRect(CGRect r, uint32_t max, uint32_t *ids, uint32_t *n) { return list(max, ids, n); }
uint32_t CGDisplayIsMain(uint32_t d) { return 1; }
uint32_t CGDisplayIsActive(uint32_t d) { return 1; }
uint32_t CGDisplayIsOnline(uint32_t d) { return 1; }
uint32_t CGDisplayIsAsleep(uint32_t d) { return 0; }
uint32_t CGDisplayIsBuiltin(uint32_t d) { return 1; }
uint32_t CGDisplayIsInMirrorSet(uint32_t d) { return 0; }
uint32_t CGDisplayMirrorsDisplay(uint32_t d) { return 0; }
uint32_t CGDisplayPrimaryDisplay(uint32_t d) { return 1; }
uint32_t CGDisplayIDToOpenGLDisplayMask(uint32_t d) { return 1; }
uint32_t CGOpenGLDisplayMaskToDisplayID(uint32_t m) { return 1; }
uint32_t CGDisplayModelNumber(uint32_t d) { return 1; }
uint32_t CGDisplayVendorNumber(uint32_t d) { return 0x610; }
uint32_t CGDisplaySerialNumber(uint32_t d) { return 0; }
uint32_t CGDisplayUnitNumber(uint32_t d) { return 0; }
double CGDisplayRotation(uint32_t d) { return 0; }
uint32_t CGDisplayIOServicePort(uint32_t d) { return 0; }
CFUUIDRef CGDisplayCreateUUIDFromDisplayID(uint32_t d) { return CFUUIDCreateFromString(NULL, CFSTR("7A3D5F10-52C1-4E0B-9E0E-5452414E5350")); }
uint32_t CGDisplayGetDisplayIDFromUUID(CFUUIDRef u) { return 1; }
CGColorSpaceRef CGDisplayCopyColorSpace(uint32_t d) { return CGColorSpaceCreateWithName(kCGColorSpaceSRGB); }
extern id MTLCreateSystemDefaultDevice(void);
void *CGDirectDisplayCopyCurrentMetalDevice(uint32_t d) { return (__bridge_retained void *)MTLCreateSystemDefaultDevice(); }

void *CGDisplayCopyDisplayMode(uint32_t d) { return (__bridge_retained void *)modeOf(desk()); }
CFArrayRef CGDisplayCopyAllDisplayModes(uint32_t d, CFDictionaryRef o) {
    desk();
    NSMutableArray *all = [NSMutableArray new];
    CGFloat shape = native.width / native.height;
    for (NSNumber *h in @[@600, @720, @800, @900, @1080, @1200, @1440]) [all addObject:modeOf(NSMakeSize(2 * round(h.doubleValue * shape / 2), h.doubleValue))];
    const int old[][2] = {{800, 600}, {1024, 768}, {1280, 720}, {1280, 800}, {1440, 900}, {1920, 1080}, {1920, 1200}};
    for (int i = 0; i < 7; i++) [all addObject:modeOf(NSMakeSize(old[i][0], old[i][1]))];
    return (__bridge_retained CFArrayRef)all;
}
size_t CGDisplayModeGetWidth(void *m) { return m ? MODE(m)->size.width : 0; }
size_t CGDisplayModeGetHeight(void *m) { return m ? MODE(m)->size.height : 0; }
size_t CGDisplayModeGetPixelWidth(void *m) { return CGDisplayModeGetWidth(m); }
size_t CGDisplayModeGetPixelHeight(void *m) { return CGDisplayModeGetHeight(m); }
double CGDisplayModeGetRefreshRate(void *m) { return kit_rate; }
uint32_t CGDisplayModeGetIOFlags(void *m) { return 0x7; }      // valid, safe, default
int32_t CGDisplayModeGetIODisplayModeID(void *m) { return m ? (int)MODE(m)->size.width * 10000 + (int)MODE(m)->size.height : 0; }
bool CGDisplayModeIsUsableForDesktopGUI(void *m) { return true; }
CFStringRef CGDisplayModeCopyPixelEncoding(void *m) { return CFSTR("--------RRRRRRRRGGGGGGGGBBBBBBBB"); }
void *CGDisplayModeRetain(void *m) { return m ? (void *)CFRetain(m) : NULL; }
void CGDisplayModeRelease(void *m) { if (m) CFRelease(m); }
CFTypeID CGDisplayModeGetTypeID(void) { return 0; }
int CGDisplaySetDisplayMode(uint32_t d, void *m, CFDictionaryRef o) {
    desk();
    if (!m) return 1001;
    NSSize s = MODE(m)->size;
    dispatch_block_t change = ^{ kit_set_desktop(s); };
    if (NSThread.isMainThread) change(); else dispatch_async(dispatch_get_main_queue(), change);
    return 0;
}
int CGBeginDisplayConfiguration(void **c) { if (c) *c = (void *)1; return 0; }
int CGConfigureDisplayWithDisplayMode(void *c, uint32_t d, void *m, CFDictionaryRef o) { return CGDisplaySetDisplayMode(d, m, o); }
int CGConfigureDisplayFadeEffect(void *c, float a, float b, float r, float g, float bl) { return 0; }
int CGCompleteDisplayConfiguration(void *c, int o) { return 0; }
int CGCancelDisplayConfiguration(void *c) { return 0; }
void CGRestorePermanentDisplayConfiguration(void) { if (native.width) CGDisplaySetDisplayMode(1, (__bridge void *)modeOf(native), NULL); }
#define OK(name, ...) int name(__VA_ARGS__) { return 0; }
OK(CGDisplayCapture, uint32_t d) OK(CGDisplayRelease, uint32_t d) OK(CGCaptureAllDisplays, void) OK(CGReleaseAllDisplays, void)
OK(CGDisplayRegisterReconfigurationCallback, void *f, void *u) OK(CGDisplayRemoveReconfigurationCallback, void *f, void *u)
OK(CGSetDisplayTransferByTable, uint32_t d, uint32_t n, const float *r, const float *g, const float *b) OK(CGDisplayFade, uint32_t t, float s, float a, float b, float c, float d, float e, uint32_t y)
OK(CGReleaseDisplayFadeReservation, uint32_t t) OK(CGSSetWindowBackgroundBlurRadius, int c, int w, int r) OK(CGSMainConnectionID, void)
int CGAcquireDisplayFadeReservation(float s, uint32_t *t) { if (t) *t = 1; return 0; }
void CGDisplayRestoreColorSyncSettings(void) { }
int CGGetDisplayTransferByTable(uint32_t d, uint32_t max, float *r, float *g, float *b, uint32_t *n) {
    uint32_t k = MIN(max, 256u);
    for (uint32_t i = 0; i < k; i++) { float v = k > 1 ? (float)i / (k - 1) : 0; if (r) r[i] = v; if (g) g[i] = v; if (b) b[i] = v; }
    if (n) *n = k;
    return 0;
}
uint32_t CGDisplayGammaTableCapacity(uint32_t d) { return 256; }
int CGShieldingWindowLevel(void) { return 2147483628; }
int CGWindowLevelForKey(int k) { return k == 0 ? INT32_MIN : k * 10; }
uint32_t CGShieldingWindowID(uint32_t d) { return 0; }
bool CGPreflightScreenCaptureAccess(void) { return false; }
bool CGRequestScreenCaptureAccess(void) { return false; }
CFArrayRef CGWindowListCopyWindowInfo(uint32_t o, uint32_t w) { return CFArrayCreate(NULL, NULL, 0, &kCFTypeArrayCallBacks); }
CFArrayRef CGWindowListCreate(uint32_t o, uint32_t w) { return CFArrayCreate(NULL, NULL, 0, NULL); }
CGImageRef CGWindowListCreateImageFromArray(CGRect r, CFArrayRef w, uint32_t o) { return NULL; }
CFDictionaryRef CGSessionCopyCurrentDictionary(void) { return CFDictionaryCreate(NULL, (const void *[]){CFSTR("kCGSSessionOnConsoleKey")}, (const void *[]){kCFBooleanTrue}, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks); }

// ---- the pointer ---------------------------------------------------------------------------------------------------

static CGPoint down(void) { return CGPointMake(kit_pointer.x, desk().height - kit_pointer.y); }     // these count from the top
int CGWarpMouseCursorPosition(CGPoint p) { kit_pointer = NSMakePoint(p.x, desk().height - p.y); return 0; }
int CGDisplayMoveCursorToPoint(uint32_t d, CGPoint p) { return CGWarpMouseCursorPosition(p); }
int CGAssociateMouseAndMouseCursorPosition(uint32_t on) { kit_capture(!on); return 0; }
static _Atomic int hides;
int CGDisplayHideCursor(uint32_t d) { hides++; kit_show_pointer(NO); return 0; }
int CGDisplayShowCursor(uint32_t d) { if (hides > 0 && --hides == 0) kit_show_pointer(YES); return 0; }
bool CGCursorIsVisible(void) { return true; }
void CGGetLastMouseDelta(int32_t *x, int32_t *y) { if (x) *x = 0; if (y) *y = 0; }
void *CGEventCreate(void *s) { return (__bridge_retained void *)[NSEvent new]; }
CGPoint CGEventGetLocation(void *e) { return down(); }
CGPoint CGEventGetUnflippedLocation(void *e) { return kit_pointer; }
uint64_t CGEventGetFlags(void *e) { return kit_flags(); }
uint32_t CGEventGetType(void *e) { return e ? (uint32_t)((__bridge NSEvent *)e).type : 0; }
int64_t CGEventGetIntegerValueField(void *e, uint32_t f) {
    NSEvent *v = (__bridge NSEvent *)e;
    switch (f) { case 4: return (int64_t)v.deltaX; case 5: return (int64_t)v.deltaY; case 8: return v.isARepeat; case 9: return v.keyCode; case 3: return v.buttonNumber; case 11: case 96: return (int64_t)v.deltaY; case 12: case 97: return (int64_t)v.deltaX; default: return 0; }
}
double CGEventGetDoubleValueField(void *e, uint32_t f) { return CGEventGetIntegerValueField(e, f); }
void *CGEventSourceCreate(int s) { return (__bridge_retained void *)[NSObject new]; }
void CGEventSourceSetLocalEventsSuppressionInterval(void *s, double t) { }
bool CGEventSourceKeyState(int s, uint16_t k) { return kit_key_down(k); }
bool CGEventSourceButtonState(int s, uint32_t b) { return [NSEvent pressedMouseButtons] >> b & 1; }
uint64_t CGEventSourceFlagsState(int s) { return kit_flags(); }
double CGEventSourceSecondsSinceLastEventType(int s, uint32_t t) { return 0; }
void CGEventPost(int tap, void *e) { }
void *CGEventTapCreate(int a, int b, int c, uint64_t m, void *f, void *u) { return NULL; }

// ---- the screen's refresh ------------------------------------------------------------------------------------------

typedef int32_t (*LinkCall)(void *link, const CVTimeStamp *now, const CVTimeStamp *out, uint64_t in, uint64_t *flags, void *user);
@interface KitLink : NSObject { @public LinkCall call; void *user; int32_t (^block)(void *, const CVTimeStamp *, const CVTimeStamp *, uint64_t, uint64_t *); }
@property(atomic) BOOL on;
@property(atomic) int refs;
@end
static NSHashTable<KitLink *> *links;
@implementation KitLink { NSRecursiveLock *_busy; int _turn; }
- (instancetype)init { if ((self = [super init])) { _busy = [NSRecursiveLock new]; _refs = 1; @synchronized (KitLink.class) { if (!links) links = [NSHashTable weakObjectsHashTable]; [links addObject:self]; } } return self; }
static uint64_t ticks(double s) { static mach_timebase_info_data_t t; if (!t.denom) mach_timebase_info(&t); return (uint64_t)(s * 1e9 * t.denom / t.numer); }
static CVTimeStamp stamp(double at, double each) {
    CVTimeStamp t = {.version = 0, .videoTimeScale = 1000000, .videoTime = (int64_t)(at * 1e6), .hostTime = ticks(at), .rateScalar = 1, .videoRefreshPeriod = (int64_t)(each * 1e6), .flags = kCVTimeStampVideoHostTimeValid | kCVTimeStampRateScalarValid};
    return t;
}
- (void)start {
    int turn;
    @synchronized (self) { if (self.on) return; self.on = YES; turn = ++_turn; }
    NSThread *t = [[NSThread alloc] initWithBlock:^{ [self work:turn]; }];
    t.qualityOfService = NSQualityOfServiceUserInteractive;
    t.name = @"CVDisplayLink";
    [t start];
}
/* The game may free what its routine uses right after this, so a call that runs is waited for, as on a Mac. */
- (void)stop { @synchronized (self) { if (!self.on) return; self.on = NO; _turn++; } [_busy lock]; [_busy unlock]; }
- (BOOL)now:(int)turn { @synchronized (self) { return self.on && _turn == turn; } }
- (void)work:(int)turn { @autoreleasepool {
    CADisplayLink *l = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
    l.preferredFrameRateRange = CAFrameRateRangeMake(MIN(30, kit_rate), kit_rate, kit_rate);
    [l addToRunLoop:NSRunLoop.currentRunLoop forMode:NSRunLoopCommonModes];
    while ([self now:turn]) @autoreleasepool { [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.25]]; if (![self now:turn]) [l invalidate]; }
    [l invalidate];
} }
- (void)tick:(CADisplayLink *)l {
    [_busy lock];
    if (!self.on) { [_busy unlock]; return; }
    CVTimeStamp now = stamp(l.timestamp, l.duration), out = stamp(l.targetTimestamp, l.duration);
    uint64_t f = 0;
    if (block) block((__bridge void *)self, &now, &out, 0, &f);
    else if (call) call((__bridge void *)self, &now, &out, 0, &f, user);
    [_busy unlock];
}
@end
#define LINK(l) ((__bridge KitLink *)(l))
int32_t CVDisplayLinkCreateWithActiveCGDisplays(void **l) { if (!l) return -6661; *l = (__bridge_retained void *)[KitLink new]; return 0; }
int32_t CVDisplayLinkCreateWithCGDisplay(uint32_t d, void **l) { return CVDisplayLinkCreateWithActiveCGDisplays(l); }
int32_t CVDisplayLinkCreateWithCGDisplays(uint32_t *d, long n, void **l) { return CVDisplayLinkCreateWithActiveCGDisplays(l); }
int32_t CVDisplayLinkCreateWithOpenGLDisplayMask(uint32_t m, void **l) { return CVDisplayLinkCreateWithActiveCGDisplays(l); }
int32_t CVDisplayLinkSetCurrentCGDisplay(void *l, uint32_t d) { return 0; }
uint32_t CVDisplayLinkGetCurrentCGDisplay(void *l) { return 1; }
int32_t CVDisplayLinkSetCurrentCGDisplayFromOpenGLContext(void *l, void *c, void *p) { return 0; }
int32_t CVDisplayLinkSetOutputCallback(void *l, LinkCall f, void *u) { if (!l) return -6661; LINK(l)->call = f; LINK(l)->user = u; return 0; }
int32_t CVDisplayLinkSetOutputHandler(void *l, id b) { if (!l) return -6661; LINK(l)->block = [b copy]; return 0; }
int32_t CVDisplayLinkStart(void *l) { if (!l) return -6661; [LINK(l) start]; return 0; }
int32_t CVDisplayLinkStop(void *l) { if (!l) return -6661; [LINK(l) stop]; return 0; }
void kit_stop_links(void) { NSArray *all; @synchronized (KitLink.class) { all = links.allObjects; } for (KitLink *l in all) l.on = NO; }
bool CVDisplayLinkIsRunning(void *l) { return l && LINK(l).on; }
CVTime CVDisplayLinkGetNominalOutputVideoRefreshPeriod(void *l) { return (CVTime){(int64_t)(1e6 / kit_rate), 1000000, 0}; }
double CVDisplayLinkGetActualOutputVideoRefreshPeriod(void *l) { return 1 / kit_rate; }
int32_t CVDisplayLinkGetCurrentTime(void *l, CVTimeStamp *t) { if (t) *t = stamp(CACurrentMediaTime(), 1 / kit_rate); return 0; }
void *CVDisplayLinkRetain(void *l) { if (!l) return NULL; @synchronized (LINK(l)) { LINK(l).refs++; } return (void *)CFRetain(l); }
void CVDisplayLinkRelease(void *l) {
    if (!l) return;
    BOOL last;
    @synchronized (LINK(l)) { last = --LINK(l).refs == 0; }
    if (last) [LINK(l) stop];           // its thread holds it
    CFRelease(l);
}
CFTypeID CVDisplayLinkGetTypeID(void) { return 0; }

// ---- keyboard layouts: a US one ------------------------------------------------------------------------------------

#define TEXT(n) const CFStringRef n = CFSTR(#n);
TEXT(kTISPropertyUnicodeKeyLayoutData) TEXT(kTISPropertyLocalizedName) TEXT(kTISPropertyInputSourceID) TEXT(kTISPropertyInputSourceType) TEXT(kTISPropertyInputSourceLanguages)
TEXT(kTISPropertyInputSourceIsASCIICapable) TEXT(kTISPropertyInputSourceCategory) TEXT(kTISTypeKeyboardLayout) TEXT(kTISTypeKeyboardInputMode) TEXT(kTISCategoryKeyboardInputSource)
TEXT(kTISNotifySelectedKeyboardInputSourceChanged) TEXT(kTISPropertyInputModeID) TEXT(kTISPropertyInputSourceIsSelected)
static CFTypeRef layout(void) { static CFTypeRef l; static dispatch_once_t once; dispatch_once(&once, ^{ l = CFBridgingRetain([NSObject new]); }); return l; }
CFTypeRef TISCopyCurrentKeyboardLayoutInputSource(void) { return CFRetain(layout()); }
CFTypeRef TISCopyCurrentKeyboardInputSource(void) { return CFRetain(layout()); }
CFTypeRef TISCopyCurrentASCIICapableKeyboardLayoutInputSource(void) { return CFRetain(layout()); }
CFTypeRef TISCopyCurrentASCIICapableKeyboardInputSource(void) { return CFRetain(layout()); }
CFTypeRef TISCopyInputSourceForLanguage(CFStringRef s) { return CFRetain(layout()); }
CFArrayRef TISCreateInputSourceList(CFDictionaryRef d, uint8_t all) { return CFBridgingRetain(@[(__bridge id)layout()]); }
int TISSelectInputSource(CFTypeRef s) { return 0; }
const void *TISGetInputSourceProperty(CFTypeRef s, CFStringRef k) {
    static NSDictionary *d; static dispatch_once_t once;
    dispatch_once(&once, ^{ d = @{@"kTISPropertyUnicodeKeyLayoutData": [NSMutableData dataWithLength:64], @"kTISPropertyLocalizedName": @"U.S.", @"kTISPropertyInputSourceID": @"com.apple.keylayout.US",
        @"kTISPropertyInputSourceType": @"kTISTypeKeyboardLayout", @"kTISPropertyInputSourceLanguages": @[@"en"], @"kTISPropertyInputSourceIsASCIICapable": @YES, @"kTISPropertyInputSourceCategory": @"kTISCategoryKeyboardInputSource", @"kTISPropertyInputSourceIsSelected": @YES}; });
    return (__bridge const void *)d[(__bridge NSString *)k];
}
uint8_t LMGetKbdType(void) { return 40; }
int KBGetLayoutType(short t) { return 'ANSI'; }
int UCKeyTranslate(const void *l, uint16_t key, uint16_t action, uint32_t mods, uint32_t type, uint32_t opts, uint32_t *dead, unsigned long max, unsigned long *n, unichar *out) {
    unichar c = [kit_text(key, @"") length] ? [kit_text(key, @"") characterAtIndex:0] : kit_letter(key, (mods & 0x22) != 0);
    if (dead) *dead = 0;
    if (c && c < 0xF700 && max) { out[0] = c; *n = 1; } else if (n) *n = 0;
    return 0;
}

// ---- others --------------------------------------------------------------------------------------------------------

int LSOpenCFURLRef(CFURLRef u, CFURLRef *opened) { return [[NSClassFromString(@"NSWorkspace") performSelector:@selector(sharedWorkspace)] performSelector:@selector(openURL:) withObject:(__bridge id)u] ? 0 : -10814; }
int LSOpenFromURLSpec(const void *spec, CFURLRef *o) { return -10814; }
int LSRegisterURL(CFURLRef u, uint8_t f) { return 0; }
int LSSetDefaultHandlerForURLScheme(CFStringRef s, CFStringRef b) { return -10814; }
int TransformProcessType(const void *p, uint32_t t) { return 0; }
int SetFrontProcess(const void *p) { return 0; }
int GetCurrentProcess(uint32_t *p) { if (p) p[0] = 0, p[1] = 2; return 0; }
uint8_t UAZoomEnabled(void) { return 0; }
CFDictionaryRef IODisplayCreateInfoDictionary(uint32_t s, uint32_t o) { return CFBridgingRetain(@{@"DisplayProductName": @{@"en_US": @"Transplant"}}); }
int FFIsForceFeedback(uint32_t d) { return -1; }
int clGetPlatformIDs(unsigned n, void **p, unsigned *count) { if (count) *count = 0; return -1001; }
int clGetDeviceIDs(void *p, uint64_t t, unsigned n, void **d, unsigned *count) { if (count) *count = 0; return -1; }
